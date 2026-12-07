import Foundation
import Network

struct Candidate: Identifiable {
    let id = UUID()
    let ip: String
    let source: String
    let latency: TimeInterval?
}

struct DomainProbe: Identifiable {
    let id = UUID()
    let domain: String
    let candidates: [Candidate]
    var bestIP: String? { candidates.filter { $0.latency != nil }.min { $0.latency! < $1.latency! }?.ip }
    var bestLatency: TimeInterval? { candidates.compactMap(\.latency).min() }
}

enum IPSelector {
    static let domains = [
        "github.com",
        "github.githubassets.com",
        "avatars.githubusercontent.com",
        "raw.githubusercontent.com",
        "codeload.github.com",
        "objects.githubusercontent.com",
        "camo.githubusercontent.com",
        "api.github.com",
        "gist.github.com",
    ]

    private static let probeQueue = DispatchQueue(label: "ipselector.probe", attributes: .concurrent)

    /// GitHub 官方历史 IP 池，仅作为候选，必须通过 TLS 实测才会被使用。
    private static let fallbackPool: [String: [String]] = [
        "github.com": [
            "140.82.112.3", "140.82.113.3", "140.82.114.3", "140.82.116.3",
            "140.82.121.3", "20.205.243.166", "20.27.177.113", "20.200.245.247",
            "20.248.137.48", "4.208.26.197", "20.26.156.215",
        ],
        "codeload.github.com": [
            "140.82.112.9", "140.82.113.9", "140.82.114.9", "140.82.116.9",
            "140.82.121.9", "20.205.243.165",
        ],
        "raw.githubusercontent.com": [
            "185.199.108.133", "185.199.109.133", "185.199.110.133", "185.199.111.133",
        ],
        "avatars.githubusercontent.com": [
            "185.199.108.133", "185.199.109.133", "185.199.110.133", "185.199.111.133",
        ],
        "github.githubassets.com": [
            "185.199.108.154", "185.199.109.154", "185.199.110.154", "185.199.111.154",
        ],
    ]

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 4
        return URLSession(configuration: config)
    }()

    static func probeAll() async -> [DomainProbe] {
        await withTaskGroup(of: DomainProbe.self, returning: [DomainProbe].self) { group in
            for domain in domains {
                group.addTask { await probe(domain: domain) }
            }
            var results: [DomainProbe] = []
            for await r in group { results.append(r) }
            return domains.compactMap { d in results.first { $0.domain == d } }
        }
    }

    private static func probe(domain: String) async -> DomainProbe {
        async let ali = doh(name: domain, server: "https://dns.alidns.com/resolve", source: "AliDNS")
        async let pod = doh(name: domain, server: "https://doh.pub/dns-query", source: "DNSPod")
        async let cf = doh(name: domain, server: "https://1.1.1.1/dns-query", source: "Cloudflare")
        async let gg = doh(name: domain, server: "https://dns.google/resolve", source: "Google")
        async let sys = systemResolve(domain)
        let batches = await [ali, pod, cf, gg, sys]

        var seen = Set<String>()
        var entries: [(ip: String, source: String)] = []
        for batch in batches {
            for (ip, source) in batch where seen.insert(ip).inserted {
                entries.append((ip, source))
            }
        }
        for ip in fallbackPool[domain] ?? [] where seen.insert(ip).inserted {
            entries.append((ip, "IP 池"))
        }
        entries = Array(entries.prefix(16))

        let candidates: [Candidate] = await withTaskGroup(of: Candidate.self, returning: [Candidate].self) { group in
            for entry in entries {
                group.addTask {
                    let latency = await tlsProbe(ip: entry.ip, domain: domain)
                    return Candidate(ip: entry.ip, source: entry.source, latency: latency)
                }
            }
            var out: [Candidate] = []
            for await c in group { out.append(c) }
            return out.sorted { ($0.latency ?? .infinity) < ($1.latency ?? .infinity) }
        }
        return DomainProbe(domain: domain, candidates: candidates)
    }

    private static func doh(name: String, server: String, source: String) async -> [(String, String)] {
        var comps = URLComponents(string: server)!
        comps.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "type", value: "A")]
        var req = URLRequest(url: comps.url!)
        req.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let answers = json?["Answer"] as? [[String: Any]] ?? []
            return answers.compactMap { a in
                guard (a["type"] as? Int) == 1, let ip = a["data"] as? String else { return nil }
                return (ip, source)
            }
        } catch {
            return []
        }
    }

    private static func systemResolve(_ host: String) async -> [(String, String)] {
        await withCheckedContinuation { cont in
            probeQueue.async {
                var hints = addrinfo()
                hints.ai_family = AF_INET
                hints.ai_socktype = SOCK_STREAM
                var result: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, "443", &hints, &result) == 0, let first = result else {
                    cont.resume(returning: [])
                    return
                }
                defer { freeaddrinfo(result) }
                var ips: [(String, String)] = []
                var cur: UnsafeMutablePointer<addrinfo>? = first
                while let node = cur {
                    if let addr = node.pointee.ai_addr {
                        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                            var a = sin.pointee.sin_addr
                            inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
                        }
                        let ip = String(cString: buf)
                        if !ip.isEmpty { ips.append((ip, "系统 DNS")) }
                    }
                    cur = node.pointee.ai_next
                }
                cont.resume(returning: ips)
            }
        }
    }

    /// 完整 TLS 握手测速：部分 IP 能建立 TCP 但 TLS 被阻断，只有握手成功才算可达。
    private static func tlsProbe(ip: String, domain: String, timeout: TimeInterval = 3.0) async -> TimeInterval? {
        await withCheckedContinuation { (cont: CheckedContinuation<TimeInterval?, Never>) in
            guard let port = NWEndpoint.Port(rawValue: 443) else {
                cont.resume(returning: nil)
                return
            }
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, domain)
            let conn = NWConnection(host: NWEndpoint.Host(ip), port: port, using: NWParameters(tls: tls))
            let start = DispatchTime.now()
            let flag = OnceFlag()
            @Sendable func finish(_ value: TimeInterval?) {
                guard flag.tryClaim() else { return }
                cont.resume(returning: value)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
                    finish(elapsed)
                    conn.cancel()
                case .failed:
                    finish(nil)
                    conn.cancel()
                case .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            conn.start(queue: probeQueue)
            probeQueue.asyncAfter(deadline: .now() + timeout) {
                finish(nil)
                conn.cancel()
            }
        }
    }
}
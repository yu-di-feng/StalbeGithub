import Foundation
import Network

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var isClaimed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return done
    }
    func tryClaim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// 仅监听 127.0.0.1 的 CONNECT 代理：把指定域名定向到优选 IP，其余域名正常直连。
/// TLS 由浏览器与 GitHub 端到端完成，代理只转发字节流，不解密、不校验证书。
final class LocalProxy {
    private let queue = DispatchQueue(label: "localproxy", attributes: .concurrent)
    private let lock = NSLock()
    private var overrides: [String: [String]] = [:]
    private var listener: NWListener?
    private(set) var port: UInt16 = 0

    func updateOverrides(_ map: [String: [String]]) {
        lock.lock()
        overrides = map
        lock.unlock()
    }

    private func candidates(for host: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return overrides[host.lowercased()] ?? []
    }

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params)
        listener = l

        return try await withCheckedThrowingContinuation { cont in
            let flag = OnceFlag()
            @Sendable func resumeOnce(_ result: Result<UInt16, Error>) {
                guard flag.tryClaim() else { return }
                cont.resume(with: result)
            }
            l.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let p = l.port?.rawValue {
                        self?.port = p
                        resumeOnce(.success(p))
                    } else {
                        resumeOnce(.failure(ProxyError.noPort))
                    }
                case .failed(let error):
                    resumeOnce(.failure(error))
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handleClient(conn)
            }
            l.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) {
                resumeOnce(.failure(ProxyError.startTimeout))
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    enum ProxyError: Error { case noPort, startTimeout, badRequest }

    // MARK: - Client handling

    private func handleClient(_ client: NWConnection) {
        client.start(queue: queue)
        receiveHeader(client, buffer: Data())
    }

    private func receiveHeader(_ client: NWConnection, buffer: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { client.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                let header = String(data: buf[..<range.lowerBound], encoding: .utf8) ?? ""
                let leftover = Data(buf[range.upperBound...])
                self.connectUpstream(client, header: header, leftover: leftover)
            } else if isComplete || error != nil || buf.count > 65536 {
                client.cancel()
            } else {
                self.receiveHeader(client, buffer: buf)
            }
        }
    }

    private func connectUpstream(_ client: NWConnection, header: String, leftover: Data) {
        let firstLine = header.components(separatedBy: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0].uppercased() == "CONNECT" else {
            client.send(content: Data("HTTP/1.1 400 Bad Request\r\n\r\n".utf8), completion: .contentProcessed { _ in client.cancel() })
            return
        }
        let hostPort = parts[1].split(separator: ":")
        let host = String(hostPort[0]).lowercased()
        let portNum = hostPort.count > 1 ? UInt16(hostPort[1]) ?? 443 : 443
        guard let port = NWEndpoint.Port(rawValue: portNum) else { client.cancel(); return }

        let dialHosts = candidates(for: host) + [host]
        dialWave(client, hosts: dialHosts, start: 0, port: port, leftover: leftover)
    }

    /// Happy Eyeballs：每波 3 个候选并发拨号，先连通者胜出；整波 3 秒无果则换下一波。
    private func dialWave(_ client: NWConnection, hosts: [String], start: Int, port: NWEndpoint.Port, leftover: Data) {
        guard start < hosts.count else {
            client.send(content: Data("HTTP/1.1 502 Bad Gateway\r\n\r\n".utf8), completion: .contentProcessed { _ in client.cancel() })
            return
        }
        let batch = Array(hosts[start..<min(start + 3, hosts.count)])
        let winner = OnceFlag()
        let group = DispatchGroup()
        var pending: [(conn: NWConnection, settled: OnceFlag)] = []

        for host in batch {
            group.enter()
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.enableKeepalive = true
            tcpOptions.keepaliveIdle = 15
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            let upstream = NWConnection(host: NWEndpoint.Host(host), port: port, using: params)
            let settled = OnceFlag()

            upstream.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard settled.tryClaim() else { return }
                    group.leave()
                    if winner.tryClaim() {
                        upstream.stateUpdateHandler = { s in
                            if case .failed = s { client.cancel() }
                            if case .cancelled = s { client.cancel() }
                        }
                        let ok = Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8)
                        client.send(content: ok, completion: .contentProcessed { _ in
                            if !leftover.isEmpty {
                                upstream.send(content: leftover, completion: .contentProcessed { _ in })
                            }
                            self?.pipe(from: client, to: upstream)
                            self?.pipe(from: upstream, to: client)
                        })
                    } else {
                        upstream.cancel()
                    }
                case .failed:
                    guard settled.tryClaim() else { return }
                    group.leave()
                    upstream.cancel()
                case .cancelled:
                    if settled.tryClaim() { group.leave() }
                default:
                    break
                }
            }
            upstream.start(queue: queue)
            pending.append((upstream, settled))
        }

        queue.asyncAfter(deadline: .now() + 3) {
            guard !winner.isClaimed else { return }
            for (conn, settled) in pending where settled.tryClaim() {
                group.leave()
                conn.cancel()
            }
        }
        group.notify(queue: queue) { [weak self] in
            guard !winner.isClaimed else { return }
            self?.dialWave(client, hosts: hosts, start: start + 3, port: port, leftover: leftover)
        }
    }

    private func pipe(from source: NWConnection, to dest: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            if let data, !data.isEmpty {
                dest.send(content: data, completion: .contentProcessed { sendError in
                    if isComplete || error != nil || sendError != nil {
                        source.cancel()
                        dest.cancel()
                    } else {
                        self?.pipe(from: source, to: dest)
                    }
                })
            } else if isComplete || error != nil {
                source.cancel()
                dest.cancel()
            } else {
                self?.pipe(from: source, to: dest)
            }
        }
    }
}
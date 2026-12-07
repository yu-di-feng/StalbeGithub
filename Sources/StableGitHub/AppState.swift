import Foundation
import WebKit
import SwiftUI
import Network

@MainActor
final class AppState: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case smart = "智能优选"
        case direct = "直连"
        case system = "跟随系统"
        var id: String { rawValue }
    }

    static let homeURL = URL(string: "https://github.com")!

    @Published var mode: Mode = .smart
    @Published var addressText = ""
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var pageTitle = "StableGitHub"
    @Published var isProbing = false
    @Published var probes: [DomainProbe] = []
    @Published var lastProbe: Date?
    @Published var online = true
    @Published var banner: String?
    @Published var statusMessage: String?
    @Published private(set) var webView: WKWebView
    @Published private(set) var webViewID = UUID()

    let proxy = LocalProxy()
    private let monitor = NetworkMonitor()
    private var coordinator: WebViewCoordinator?
    private var observations: [NSKeyValueObservation] = []
    private var failureStreak = 0
    private var started = false
    private var addressEditing = false
    private var probeLoop: Task<Void, Never>?

    private lazy var smartStore: WKWebsiteDataStore = {
        let s = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "5A1B1C01-0000-0000-0000-000000000001")!)
        var config = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: proxy.port)!))
        config.allowFailover = true
        config.matchDomains = ["github.com", "githubusercontent.com", "githubassets.com"]
        s.proxyConfigurations = [config]
        return s
    }()

    private lazy var directStore: WKWebsiteDataStore = {
        let s = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "5A1B1C01-0000-0000-0000-000000000002")!)
        s.proxyConfigurations = []
        return s
    }()

    init() {
        webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    }

    func startup() async {
        guard !started else { return }
        started = true
        do {
            _ = try await proxy.start()
        } catch {
            banner = "本地代理启动失败，已回退到跟随系统模式"
            mode = .system
        }
        makeWebView()
        loadURL(Self.homeURL)
        monitor.onChange = { [weak self] online in
            guard let self else { return }
            let wasOffline = !self.online
            self.online = online
            if online && wasOffline {
                Task {
                    await self.runProbe()
                    if self.webView.url != nil { self.webView.reload() } else { self.loadURL(Self.homeURL) }
                }
            }
        }
        monitor.start()
        await runProbe()
        if mode == .smart { webView.reload() }
        probeLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.runProbe()
            }
        }
    }

    // MARK: - WebView lifecycle

    private func makeWebView() {
        let config = WKWebViewConfiguration()
        switch mode {
        case .smart: config.websiteDataStore = smartStore
        case .direct: config.websiteDataStore = directStore
        case .system: config.websiteDataStore = .default()
        }
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let wv = WKWebView(frame: .zero, configuration: config)
        let coord = WebViewCoordinator(appState: self)
        wv.navigationDelegate = coord
        wv.uiDelegate = coord
        wv.allowsBackForwardNavigationGestures = true
        coordinator = coord
        observations.removeAll()
        observations = [
            wv.observe(\.url) { [weak self] wv, _ in
                DispatchQueue.main.async { self?.syncAddress(wv.url) }
            },
            wv.observe(\.title) { [weak self] wv, _ in
                DispatchQueue.main.async { self?.pageTitle = wv.title ?? "StableGitHub" }
            },
            wv.observe(\.isLoading) { [weak self] wv, _ in
                DispatchQueue.main.async { self?.isLoading = wv.isLoading }
            },
            wv.observe(\.canGoBack) { [weak self] wv, _ in
                DispatchQueue.main.async { self?.canGoBack = wv.canGoBack }
            },
            wv.observe(\.canGoForward) { [weak self] wv, _ in
                DispatchQueue.main.async { self?.canGoForward = wv.canGoForward }
            },
        ]
        webView = wv
        webViewID = UUID()
    }

    private func syncAddress(_ url: URL?) {
        guard !addressEditing, let url else { return }
        addressText = url.absoluteString
    }

    func setAddressEditing(_ editing: Bool) { addressEditing = editing }

    // MARK: - Navigation

    func loadURL(_ url: URL) {
        banner = nil
        webView.load(URLRequest(url: url))
    }

    func loadAddress(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var urlString = trimmed
        if !urlString.contains("://") {
            if urlString.contains(" ") || !urlString.contains(".") {
                let q = urlString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? urlString
                urlString = "https://github.com/search?q=\(q)"
            } else {
                urlString = "https://" + urlString
            }
        }
        guard let url = URL(string: urlString) else {
            banner = "无法识别的地址：\(trimmed)"
            return
        }
        loadURL(url)
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { banner = nil; webView.reload() }
    func stopLoading() { webView.stopLoading() }
    func goHome() { loadURL(Self.homeURL) }

    func setMode(_ newMode: Mode) {
        guard newMode != mode else { return }
        let current = webView.url ?? Self.homeURL
        mode = newMode
        failureStreak = 0
        banner = nil
        makeWebView()
        loadURL(current)
    }

    // MARK: - Probing & failover

    func runProbe() async {
        guard !isProbing else { return }
        isProbing = true
        let results = await IPSelector.probeAll()
        probes = results
        var map: [String: [String]] = [:]
        for r in results {
            let reachable = r.candidates.filter { $0.latency != nil }.map(\.ip)
            if !reachable.isEmpty { map[r.domain] = reachable }
        }
        proxy.updateOverrides(map)
        lastProbe = Date()
        isProbing = false
        if map["github.com"] == nil {
            banner = "github.com 所有候选 IP 均不可达，建议切换「跟随系统」走代理，或检查网络"
        }
    }

    func handleLoadError(_ error: Error) {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
        if mode == .smart && failureStreak < 2 {
            failureStreak += 1
            banner = "加载失败，正在重新测速切换 IP…（第 \(failureStreak) 次重试）"
            Task {
                await runProbe()
                webView.reload()
            }
        } else {
            banner = "加载失败：\(ns.localizedDescription)。可尝试「重新测速」或切换连接模式"
        }
    }

    func handleLoadSuccess() {
        failureStreak = 0
        if banner?.hasPrefix("加载失败") == true { banner = nil }
    }

    var githubSummary: String {
        guard let p = probes.first(where: { $0.domain == "github.com" }) else { return "未测速" }
        if let ip = p.bestIP, let ms = p.bestLatency {
            return "\(ip) · \(Int(ms * 1000)) ms"
        }
        return "不可达"
    }
}
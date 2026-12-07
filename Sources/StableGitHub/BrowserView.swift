import SwiftUI

struct BrowserView: View {
    @EnvironmentObject var appState: AppState
    @State private var showProbeSheet = false
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if !appState.online {
                statusBanner("网络已断开，恢复后将自动重新测速并刷新", color: .red)
            } else if let banner = appState.banner {
                statusBanner(banner, color: .orange)
            }
            WebViewContainer(webView: appState.webView)
                .id(appState.webViewID)
            Divider()
            statusBar
        }
        .navigationTitle(appState.pageTitle)
        .sheet(isPresented: $showProbeSheet) {
            ProbeSheet().environmentObject(appState)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button(action: appState.goBack) { Image(systemName: "chevron.left") }
                .disabled(!appState.canGoBack)
            Button(action: appState.goForward) { Image(systemName: "chevron.right") }
                .disabled(!appState.canGoForward)
            Button(action: appState.isLoading ? appState.stopLoading : appState.reload) {
                Image(systemName: appState.isLoading ? "xmark" : "arrow.clockwise")
            }
            Button(action: appState.goHome) { Image(systemName: "house") }

            TextField("输入 GitHub 地址或搜索内容", text: $appState.addressText)
                .textFieldStyle(.roundedBorder)
                .focused($addressFocused)
                .onSubmit { appState.loadAddress(appState.addressText) }
                .onChange(of: addressFocused) { _, focused in
                    appState.setAddressEditing(focused)
                }

            Menu {
                Button("GitHub 首页") { appState.loadAddress("https://github.com") }
                Button("Trending") { appState.loadAddress("https://github.com/trending") }
                Button("Explore") { appState.loadAddress("https://github.com/explore") }
                Button("Notifications") { appState.loadAddress("https://github.com/notifications") }
                Button("Pull requests") { appState.loadAddress("https://github.com/pulls") }
                Button("Issues") { appState.loadAddress("https://github.com/issues") }
            } label: {
                Image(systemName: "bookmark")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Picker("", selection: Binding(get: { appState.mode }, set: { appState.setMode($0) })) {
                ForEach(AppState.Mode.allCases) { m in Text(m.rawValue).tag(m) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .help("智能优选：本地代理定向最快 IP；直连：不走任何代理；跟随系统：使用系统代理设置")

            Button {
                Task { await appState.runProbe() }
            } label: {
                if appState.isProbing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "speedometer")
                }
            }
            .disabled(appState.isProbing)
            .help("重新测速")
        }
        .padding(8)
    }

    private func statusBanner(_ text: String, color: Color) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
            Text(text).font(.callout)
            Spacer()
            Button("关闭") { appState.banner = nil }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(color.opacity(0.15))
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(appState.online ? Color.green : Color.red)
                .frame(width: 8, height: 8)
            Text(appState.online ? "网络正常" : "离线")
            Text("模式：\(appState.mode.rawValue)")
            Button {
                showProbeSheet = true
            } label: {
                Text("github.com → \(appState.githubSummary)")
                    .underline()
            }
            .buttonStyle(.plain)
            .help("点击查看各域名测速详情")
            if let last = appState.lastProbe {
                Text("测速于 \(last.formatted(date: .omitted, time: .standard))")
                    .foregroundColor(.secondary)
            }
            Spacer()
            if let msg = appState.statusMessage {
                Text(msg).foregroundColor(.secondary)
            }
            if appState.isLoading {
                ProgressView().controlSize(.mini)
            }
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }
}

struct ProbeSheet: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("GitHub 域名测速详情").font(.headline)
                Spacer()
                Button("重新测速") { Task { await appState.runProbe() } }
                    .disabled(appState.isProbing)
                Button("关闭") { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(appState.probes) { probe in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(probe.domain).font(.system(.body, design: .monospaced).bold())
                            if probe.candidates.isEmpty {
                                Text("未解析到任何 IP").foregroundColor(.red).font(.caption)
                            }
                            ForEach(probe.candidates) { c in
                                HStack {
                                    Text(c.ip).font(.system(.caption, design: .monospaced))
                                        .frame(width: 140, alignment: .leading)
                                    Text(c.source).font(.caption).foregroundColor(.secondary)
                                        .frame(width: 90, alignment: .leading)
                                    if let ms = c.latency {
                                        Text("\(Int(ms * 1000)) ms").font(.caption)
                                            .foregroundColor(ms < 0.15 ? .green : (ms < 0.4 ? .orange : .red))
                                    } else {
                                        Text("超时/失败").font(.caption).foregroundColor(.red)
                                    }
                                    if c.ip == probe.bestIP {
                                        Text("✓ 使用中").font(.caption).foregroundColor(.green)
                                    }
                                    Spacer()
                                }
                            }
                        }
                        .padding(8)
                        .background(Color.secondary.opacity(0.08))
                        .cornerRadius(6)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 560, height: 480)
    }
}
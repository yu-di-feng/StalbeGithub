# StableGitHub

一个专为 GitHub 打造的 macOS 浏览器。通过本机回环代理 + 域名 IP 优选，缓解 GitHub 访问不稳定（页面打不开、头图与静态资源加载失败、速度慢）的问题。

## 功能特性

- **内置浏览器**：基于 WKWebView，支持地址栏、前进/后退、刷新、主页、导航菜单与常用快捷键
- **智能优选**：为 9 个 GitHub 相关域名自动收集候选 IP 并做 TLS 实测，把连接定向到最快的可用 IP
- **三种连接模式**：
  - 智能优选：经本机代理使用优选 IP
  - 直连：完全绕过代理
  - 跟随系统：使用系统网络设置（含系统代理）
  - 三种模式使用各自独立的 Web 数据存储，登录态互不干扰
- **测速详情面板**：展示每个域名的全部候选 IP、来源（AliDNS / DNSPod / Cloudflare / Google / 系统 DNS / 内置 IP 池）与 TLS 握手延迟，并标记当前正在使用的 IP
- **自动维护**：启动时测速，此后每 5 分钟自动复测；网络恢复时自动重新测速并刷新页面
- **故障自愈**：智能模式下加载失败会自动重新测速并重试（最多 2 次），仍失败则提示切换模式
- **下载支持**：内置 WKDownload 处理，可下载 Release 资源等文件

## 工作原理

1. **候选 IP 收集**：对每个域名并行查询 AliDNS、DNSPod、Cloudflare、Google 四个 DoH 服务与系统 DNS，再与内置的 GitHub 官方 IP 池合并去重，每个域名最多取 16 个候选
2. **TLS 实测**：对每个候选 IP 使用正确的 SNI 发起完整 TLS 握手（3 秒超时）。只建立 TCP 但 TLS 被阻断的 IP 会被判定为不可用，仅握手成功的 IP 参与延迟排序
3. **本机代理**：一个仅监听 `127.0.0.1` 的 CONNECT 代理，按域名映射把连接定向到优选 IP，未配置的域名正常直连。TLS 由浏览器与 GitHub 端到端完成，代理只转发字节流，**不解密、不校验证书**
4. **按域名生效**：仅 WebView 的 GitHub 域名（`github.com`、`githubusercontent.com`、`githubassets.com`）走代理，并允许失败时回退直连

## 系统要求

- macOS 14.0 (Sonoma) 及以上
- Swift 5.9+（Xcode 15+）

## 构建与运行

开发运行：

```bash
swift run
```

打包为 .app：

```bash
./Scripts/make_app.sh            # 生成 build/StableGitHub.app（ad-hoc 签名）
./Scripts/make_app.sh --install  # 安装到 /Applications 并启动
```

## 使用说明

- 工具栏下拉框可切换连接模式，切换后自动以当前页面重建 WebView
- 地址栏输入关键词会转为 GitHub 搜索；输入域名会自动补全 `https://`
- 测速详情：菜单「导航 → 重新测速」或 `⇧⌘T`，面板中可查看各候选 IP 的实时延迟

| 快捷键 | 功能 |
| --- | --- |
| `⌘[` | 后退 |
| `⌘]` | 前进 |
| `⌘R` | 刷新 |
| `⇧⌘H` | GitHub 首页 |
| `⇧⌘T` | 重新测速 |

## 隐私与安全

- 代理只监听 `127.0.0.1`，不对局域网或外网开放，也不修改系统代理设置，仅对应用内 WebView 生效
- 代理只做 TCP 字节流转发，不终止 TLS，不读取也不修改任何内容
- DoH 查询会将 GitHub 域名发送给所选的 DoH 服务商（阿里、DNSPod、Cloudflare、Google）

## 项目结构

```
Package.swift
Sources/StableGitHub/
  StableGitHubApp.swift   应用入口与菜单命令
  AppState.swift          全局状态、模式切换、测速调度、失败重试
  BrowserView.swift       浏览器界面、地址栏、测速详情面板
  WebView.swift           WKWebView 封装与导航/下载代理
  ProxyServer.swift       本机 CONNECT 代理
  IPSelector.swift        候选 IP 收集与 TLS 测速
  NetworkMonitor.swift    网络状态监听
Scripts/make_app.sh       打包 .app
```

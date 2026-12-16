import SwiftUI
import WebKit
import Network

enum NodeTestSite: CaseIterable, Sendable {
    case atlas, bing
    var label: String { self == .atlas ? "法典" : "必应" }
    var url: URL { URL(string: self == .atlas ? Settings.atlas : "https://www.bing.com/")! }
    var authority: String { url.host! + ":443" }

    private enum Event: Sendable {
        case completed(NodeTestSite, String?)
        case expired
    }

    // The deadline is shared by the two checks. Cancelling the sibling also cancels its URLSession task.
    static func firstVerified(timeout: Duration = .seconds(12),
                              check: @escaping @Sendable (NodeTestSite) async -> String?) async throws
        -> (winner: NodeTestSite?, issues: [String]) {
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of: Event.self,
            returning: (winner: NodeTestSite?, issues: [String]).self) { group in
            defer { group.cancelAll() }
            for site in allCases {
                group.addTask { .completed(site, await check(site)) }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return .expired
            }
            var failures = [NodeTestSite: String]()
            while failures.count < allCases.count, let event = try await group.next() {
                try Task.checkCancellation()
                guard case let .completed(site, issue) = event else { break }
                guard let issue else { return (site, []) }
                failures[site] = issue
            }
            return (nil, allCases.map { $0.label + " " + (failures[$0] ?? "超时") })
        }
    }
}

@MainActor final class ResearchNode: ObservableObject {
    static let shared = ResearchNode()
    private let storageKey = "studio.research-node.v1"
    @Published private(set) var address: ResearchAddress?
    @Published private(set) var route: ResearchRoute?
    @Published private(set) var startupError = ""
    private var tunnel: ResearchTunnel?
    private var restored = false
    private var atlasStore: WKWebsiteDataStore?
    private var publicStore: WKWebsiteDataStore?
    var snapshot: ResearchTunnel.Counters { tunnel?.counters ?? .init() }
    var imageBudget: Int { enabled ? snapshot.imageLimit : 2 }
    func checkLatency() { tunnel?.checkLatency() }

    private func resetCaches() {
        atlasStore = nil
        publicStore = nil
        Task { await PublicDanTransport.shared.resetDownloads() }
        Task { await VisionSource.shared.resetDownloads() }
    }

    var enabled: Bool { route != nil }

    func restore() async {
        guard !restored else { return }
        restored = true
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return }
        do {
            let saved = try JSONDecoder().decode(ResearchAddress.self, from: data)
            address = saved
            try await activate(saved, test: false)
            tunnel?.checkLatency()
        } catch {
            // Preserve the user's routing choice even if the Keychain is temporarily locked.
            route = ResearchRoute(port: 1, password: UUID().uuidString)
            startupError = "检索节点启动失败，请在连接与参数中重新测试或关闭节点。"
        }
    }

    @discardableResult
    func activate(_ input: ResearchAddress, test: Bool = true,
                  progress: @escaping (String) -> Void = { _ in }) async throws -> String {
        let next = try input.checked()
        if test, next == address, let tunnel, let route {
            let snapshot=tunnel.counters
            let age=ProcessInfo.processInfo.systemUptime-max(snapshot.sampledAt,snapshot.lastTransfer)
            // Only reuse a demonstrably live transport. On a stale route test
            // a fresh candidate and preserve the old settings until verified.
            if snapshot.forwarded && snapshot.failure.isEmpty && age<8 {
                return try await Self.probe(route, tunnel: tunnel, progress: progress)
            }
        }
        let candidate = try ResearchTunnel(next)
        do {
            let proposed = try await candidate.start()
            var report = ""
            if test {
                report = try await Self.probe(proposed, tunnel: candidate, progress: progress)
            }
            try Task.checkCancellation()
            let data = try JSONEncoder().encode(next)
            let previous = tunnel
            tunnel = candidate
            address = next
            route = proposed
            startupError = ""
            UserDefaults.standard.set(data, forKey: storageKey)
            previous?.stop()
            resetCaches()
            return report
        } catch {
            candidate.stop()
            throw error
        }
    }

    func deactivate() {
        UserDefaults.standard.removeObject(forKey: storageKey)
        address = nil
        route = nil
        startupError = ""
        tunnel?.stop()
        tunnel = nil
        resetCaches()
    }

    func suspend() { tunnel?.suspend() }
    func resume() { tunnel?.resume() }

    @discardableResult
    static func probe(_ route: ResearchRoute, tunnel: ResearchTunnel,
                      progress: @escaping (String) -> Void = { _ in }) async throws -> String {
        let config = URLSessionConfiguration.ephemeral
        config.proxyConfigurations = [route.configuration]
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: DanRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let initial = tunnel.counters
        let initialTime = ProcessInfo.processInfo.systemUptime
        let monitor = Task { @MainActor in
            var last = ""
            while !Task.isCancelled {
                let state = tunnel.counters
                let stage: String
                if state.forwarded { stage = "已通过 SSH 配对，正在验证法典和必应" }
                else if state.connected { stage = "正在核对主机指纹和设备公钥" }
                else { stage = "正在连接 SSH 服务器" }
                let seconds = Int(ProcessInfo.processInfo.systemUptime - initialTime)
                let text = stage + " · \(seconds) 秒"
                if text != last { progress(text); last = text }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        defer { monitor.cancel() }

        let result = try await NodeTestSite.firstVerified { site in
            var request = URLRequest(url: site.url)
            request.httpMethod = "HEAD"
            for attempt in 0...1 {
                if Task.isCancelled { return "已取消" }
                do {
                    let (_, response) = try await session.data(for: request)
                    guard let http = response as? HTTPURLResponse else { return "响应格式错误" }
                    guard (200...399).contains(http.statusCode) else { return "HTTP \(http.statusCode)" }
                    let count = tunnel.counters.verified[site.authority, default: 0]
                    guard count > initial.verified[site.authority, default: 0] else { return "未收到节点确认" }
                    return nil
                } catch let error as URLError {
                    if error.code == .timedOut { return "超时" }
                    guard attempt==0,!Task.isCancelled,tunnel.counters.failure.isEmpty,
                          [.networkConnectionLost,.notConnectedToInternet,.cannotConnectToHost].contains(error.code)
                    else { return "未接通 (\(error.code.rawValue))" }
                    try? await Task.sleep(for:.milliseconds(450))
                } catch { return "未接通" }
            }
            return "未接通"
        }
        try Task.checkCancellation()
        let ms = Int((ProcessInfo.processInfo.systemUptime - initialTime) * 1000)
        if let site = result.winner { return "\(site.label)经节点验证成功 · \(ms) 毫秒" }

        let state = tunnel.counters
        if !state.connected && !state.failure.isEmpty {
            throw StudioError("节点未启用 · "+state.failure)
        }
        if !state.connected {
            throw StudioError("SSH 连接失败，请核对主机和外部 SSH 端口 · \(ms) 毫秒")
        }
        if !state.forwarded {
            let reason = state.failure.isEmpty ? "请检查设备公钥配对和服务器节点服务" : state.failure
            throw StudioError("SSH 验证或转发失败 · " + reason)
        }
        throw StudioError("SSH 已接通 · " + result.issues.joined(separator:" · "))
    }

    func apply(to config: WKWebViewConfiguration, publicPage: Bool = false) {
        guard let route else { return }
        // Reuse the ephemeral HTTP image cache across page recreations. Different
        // stores for public research and atlas, neither shared with leisure browsing.
        if let existing = publicPage ? publicStore : atlasStore {
            config.websiteDataStore = existing
        } else {
            let isolated = WKWebsiteDataStore.nonPersistent()
            isolated.proxyConfigurations = [route.configuration]
            config.websiteDataStore = isolated
            if publicPage { publicStore = isolated } else { atlasStore = isolated }
        }
        let script = WKUserScript(source: BrowserEngine.imagePriorityScript,
                                  injectionTime:.atDocumentStart, forMainFrameOnly:true, in:.defaultClient)
        config.userContentController.addUserScript(script)
    }
}

// URLSession copies its configuration. Invalidate the old pool whenever the node changes.
struct ResearchSessionPool {
    private var lastRoute: ResearchRoute?
    private var active: URLSession?
    private let configuration: URLSessionConfiguration
    init(_ configuration: URLSessionConfiguration) { self.configuration = configuration }
    mutating func reset() {
        active?.invalidateAndCancel()
        active = nil
        lastRoute = nil
    }
    mutating func session(for route: ResearchRoute?) -> URLSession {
        if let active, route == lastRoute { return active }
        active?.invalidateAndCancel()
        configuration.proxyConfigurations = route.map { [$0.configuration] } ?? []
        let session = URLSession(configuration: configuration, delegate: DanRedirectPolicy(), delegateQueue: nil)
        active = session
        lastRoute = route
        return session
    }
}

struct ResearchNodeSettings: View {
    @ObservedObject var store: StudioStore
    @ObservedObject private var node = ResearchNode.shared
    @State private var address = ResearchAddress()
    @State private var report = ""
    @State private var pending: Task<Void, Never>?
    @State private var initialized = false
    private var savedSSH: InferenceConnection? {
        guard let saved = store.settings.inference, saved.route == .ssh, !saved.host.isEmpty else { return nil }
        return saved
    }
    private func useServer(_ config: InferenceConnection) {
        address = ResearchAddress(host: config.host, port: config.port, fingerprint: config.fingerprint)
    }
    var body: some View {
        Form {
            Section {
                Label(node.enabled ? "已启用检索节点" : "当前使用直连", systemImage: node.enabled ? "network" : "globe")
                if let saved = node.address {
                    Text("\(saved.host) · wujie-web").font(.caption).textSelection(.enabled)
                }
                if !node.startupError.isEmpty { Text(node.startupError).foregroundStyle(.orange) }
            } footer: {
                Text("法典、公开网页、社区画师串和 D 站检索与样图通过节点访问。模型 API、生图、私有反推和独立「浏览」页使用各自的连接。")
            }
            if node.enabled {
                Section {
                    NodeTelemetry(compact:false)
                } footer: {
                    Text("延迟为复用 SSH 时打开转发通道的耗时。下载统计检索流量，样图缓存计数仅含客户端直接下载的样图。")
                }
            }
            Section("配对设备") {
                Button("复制本机 SSH 公钥") {
                    do {
                        UIPasteboard.general.string = try InferenceSSH.publicKey(create: true)
                        report = "公钥已复制，请在服务器上为 wujie-web 配对。"
                    } catch { report = error.localizedDescription }
                }
                if let saved = savedSSH {
                    Button("填入私有反推服务器的地址和指纹") { useServer(saved) }
                }
            }.disabled(pending != nil)
            Section("SSH 节点 · wujie-web") {
                TextField("主机名或 IP", text: $address.host)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    Text("SSH 端口")
                    TextField("端口", value: $address.port, format: .number.grouping(.never))
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                }
                TextField("主机指纹 SHA256:…", text: $address.fingerprint, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }.disabled(pending != nil)
            Section {
                if let pending {
                    HStack {
                        ProgressView()
                        Spacer()
                        Button("取消测试") {
                            pending.cancel()
                            report = "测试已取消"
                        }
                    }
                } else {
                    Button("测试并启用节点") {
                        let input = address
                        report = "正在建立本机连接…"
                        pending = Task {
                            defer { pending = nil }
                            do {
                                let result = try await node.activate(input) { message in
                                    report = message
                                }
                                report = "已启用 · " + result
                            } catch {
                                report = Task.isCancelled ? "测试已取消" : error.localizedDescription
                            }
                        }
                    }.accessibilityIdentifier("enableResearchNode")
                }
                if node.enabled && pending == nil {
                    Button("关闭节点，恢复直连") {
                        node.deactivate()
                        report = "已恢复直连。"
                    }
                }
                if !report.isEmpty { Text(report).font(.footnote).textSelection(.enabled) }
            } footer: {
                Text("启用后，节点不可用时会报告错误。切换线路会关闭已打开的检索页面。")
            }
        }
        .disabled(store.busy)
        .navigationTitle("检索节点")
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if let saved = node.address { address = saved }
            else if let saved = savedSSH { useServer(saved) }
        }
        .onDisappear { pending?.cancel() }
    }
}

// The two views poll their own snapshots, so network activity never repaints the
// WebKit container or publishes byte counters through the entire studio model.
struct NodeTelemetry: View {
    let compact: Bool
    @ObservedObject private var node = ResearchNode.shared
    @Environment(\.scenePhase) private var phase
    @State private var state = ResearchTunnel.Counters()
    @State private var stamp = ProcessInfo.processInfo.systemUptime
    @State private var hits = 0

    private var latency: String {
        guard state.readyLinks > 0, let ms = state.channelMS, stamp - state.sampledAt < 18 else { return "—" }
        return "\(ms) ms"
    }
    private var rate: String {
        let value = Double(state.rate(at:stamp)) / 1024
        if value >= 1024 { return String(format:"%.1f MiB/s",value/1024) }
        return String(format:"%.0f KiB/s",value)
    }
    private var accent: Color {
        state.readyLinks == 0 ? .secondary : (state.width(at:stamp)==1 ? .orange : Theme.cyan)
    }
    var body: some View {
        Group {
            if compact {
                HStack(spacing:8) {
                    Image(systemName:"waveform.path.ecg").foregroundStyle(accent)
                    Text("SSH \(state.readyLinks)/3")
                    Text(latency)
                    Spacer(minLength:2)
                    Text("↓ \(rate)")
                    Text("↻ \(state.reconnects)").foregroundStyle(.secondary)
                }
                .font(.caption2.monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.78)
                .padding(.horizontal,18).padding(.vertical,3)
                .accessibilityElement(children:.combine)
            } else {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Label("隧道实时状态",systemImage:"waveform.path.ecg").foregroundStyle(accent)
                        Spacer()
                        Text("SSH \(state.readyLinks) / 3").font(.caption.monospacedDigit())
                    }
                    HStack(spacing:12) {
                        metric("通道延迟",latency)
                        metric("下载",rate)
                        metric("已重连","\(state.reconnects) 次")
                    }
                    Text("网页 \(state.activeStreams - state.mediaStreams)  ·  图片 \(state.mediaStreams)  ·  排队 \(state.queueDepth)  ·  样图并发 \(state.width(at:stamp))")
                        .font(.caption.monospacedDigit())
                    Text("\(state.lastEvent)  ·  样图缓存命中 \(hits) 次")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical,5)
            }
        }
        .task(id:node.route?.port) {
            var tick = 0
            while !Task.isCancelled {
                if phase == .active {
                    stamp = ProcessInfo.processInfo.systemUptime
                    state = node.snapshot
                    if !compact { hits = await PublicDanTransport.shared.imageHits }
                    if tick % 8 == 0 && stamp - state.sampledAt > 4 { node.checkLatency() }
                    tick += 1
                }
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
            }
        }
    }

    private func metric(_ label:String, _ value:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.subheadline.monospacedDigit().weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

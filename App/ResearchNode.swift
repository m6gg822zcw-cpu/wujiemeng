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

    var enabled: Bool { route != nil }

    func restore() async {
        guard !restored else { return }
        restored = true
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return }
        do {
            let saved = try JSONDecoder().decode(ResearchAddress.self, from: data)
            address = saved
            try await activate(saved, test: false)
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
        if test, next == address, let tunnel, let route, tunnel.counters.forwarded {
            return try await Self.probe(route, tunnel: tunnel, progress: progress)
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
    }

    func suspend() { tunnel?.suspend() }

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
            do {
                let (_, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { return "响应格式错误" }
                guard (200...399).contains(http.statusCode) else { return "HTTP \(http.statusCode)" }
                let count = tunnel.counters.verified[site.authority, default: 0]
                guard count > initial.verified[site.authority, default: 0] else { return "未收到节点确认" }
                return nil
            } catch let error as URLError where error.code == .timedOut {
                return "超时"
            } catch {
                return "未接通"
            }
        }
        try Task.checkCancellation()
        let ms = Int((ProcessInfo.processInfo.systemUptime - initialTime) * 1000)
        if let site = result.winner { return "\(site.label)经节点验证成功 · \(ms) 毫秒" }

        let state = tunnel.counters
        if !state.connected {
            throw StudioError("SSH 连接失败，请核对主机和外部 SSH 端口 · \(ms) 毫秒")
        }
        if !state.forwarded {
            let reason = state.failure.isEmpty ? "请检查设备公钥配对和服务器节点服务" : state.failure
            throw StudioError("SSH 验证或转发失败 · " + reason)
        }
        throw StudioError("SSH 已接通 · " + result.issues.joined(separator:" · "))
    }

    func apply(to config: WKWebViewConfiguration) {
        guard let route else { return }
        let isolated = WKWebsiteDataStore.nonPersistent()
        isolated.proxyConfigurations = [route.configuration]
        config.websiteDataStore = isolated
    }
}

// URLSession copies its configuration. Invalidate the old pool whenever the node changes.
struct ResearchSessionPool {
    private var lastRoute: ResearchRoute?
    private var active: URLSession?
    private let configuration: URLSessionConfiguration
    init(_ configuration: URLSessionConfiguration) { self.configuration = configuration }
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

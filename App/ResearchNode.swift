import SwiftUI
import WebKit
import Network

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

    func activate(_ input: ResearchAddress, test: Bool = true) async throws {
        let next = try input.checked()
        let candidate = try ResearchTunnel(next)
        do {
            let proposed = try await candidate.start()
            if test {
                try await Self.probe(proposed, tunnel: candidate)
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

    static func probe(_ route: ResearchRoute, tunnel: ResearchTunnel) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.proxyConfigurations = [route.configuration]
        config.timeoutIntervalForRequest = 23
        config.timeoutIntervalForResource = 28
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: DanRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        // This domain is deliberately rejected before DNS. A rejection from our SSH
        // child proves that iOS selected the relay, even where direct internet works.
        let baseline = tunnel.counters.denied
        _ = try? await session.data(from: URL(string: "https://check.wujiemeng.invalid/")!)
        try Task.checkCancellation()
        guard tunnel.counters.denied > baseline else {
            let issue = tunnel.counters.failure
            throw StudioError(issue.isEmpty ? "检索隧道未接通，请核对服务器配对和 SSH 入口" : issue)
        }
        for site in [Settings.atlas, "https://www.bing.com/"] {
            try Task.checkCancellation()
            var request = URLRequest(url: URL(string: site)!)
            request.httpMethod = "HEAD"
            if let (_, response) = try? await session.data(for: request),
               let http = response as? HTTPURLResponse, (200...399).contains(http.statusCode),
               tunnel.counters.accepted > 0 { return }
        }
        throw StudioError("SSH 已接通，但法典和搜索站点都未通过 HTTPS 检查，请检查服务器出口")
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
            }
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
            }
            Section {
                Button("测试并启用节点") {
                    let input = address
                    report = "正在核对 SSH 指纹、设备配对和网页连接…"
                    pending = Task {
                        defer { pending = nil }
                        do {
                            try await node.activate(input)
                            report = "已通过 SSH 和 HTTPS 检查，检索节点已启用。"
                        } catch {
                            if !Task.isCancelled { report = error.localizedDescription }
                        }
                    }
                }.accessibilityIdentifier("enableResearchNode")
                if node.enabled {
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
        .disabled(pending != nil || store.busy)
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

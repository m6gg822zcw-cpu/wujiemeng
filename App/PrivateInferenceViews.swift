import SwiftUI

private struct ONNXModelList: View {
    let health: InferenceHealth

    var body: some View {
        ForEach(health.inventory) { item in
            VStack(alignment: .leading, spacing: 6) {
                Label(item.statusLabel, systemImage: item.state == "ready" ? "checkmark.circle.fill" : "cpu")
                    .font(.caption.bold())
                    .foregroundStyle(item.state == "ready" ? Color.teal : Color.secondary)
                Text(item.name).font(.headline).textSelection(.enabled)
                Text(details(item)).font(.caption).foregroundStyle(.secondary)
                if let revision = item.revision, !revision.isEmpty {
                    Text("版本 " + String(revision.prefix(12))).font(.caption.monospaced()).textSelection(.enabled)
                }
            }.padding(.vertical, 3)
            .contextMenu {
                Button("复制模型名称") { UIPasteboard.general.string = item.name }
            }
        }
        if health.models == nil {
            Text("旧版服务仅报告当前模型。更新服务器后可查看其他已下载的 ONNX 文件。").font(.footnote)
        }
        ForEach(health.notices ?? [], id: \.self) { note in
            Text(note).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func details(_ item: ServerModel) -> String {
        var values = [item.source]
        if let size = item.bytes { values.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
        if let width = item.input_size { values.append("\(width) × \(width)") }
        if let count = item.label_count { values.append("\(count) 个标签") }
        if let provider = item.provider { values.append(provider) }
        return values.joined(separator: " · ")
    }
}

struct InferenceSettingsView: View {
    @ObservedObject var store: StudioStore
    @State private var cfg: InferenceConnection
    @State private var auth: InferenceSecrets
    @State private var message = ""
    @State private var connecting = false
    @State private var health: InferenceHealth?
    @Environment(\.dismiss) private var dismiss
    init(store: StudioStore) {
        self.store = store
        let current = store.settings.inference ?? InferenceConnection()
        _cfg = State(initialValue:current)
        _auth = State(initialValue:.load(current))
    }
    var body: some View {
        Form {
            Section("连接方式") {
                Picker("通道",selection:$cfg.route) {
                    Text("App 内 SSH 隧道").tag(InferenceConnection.Route.ssh)
                    Text("HTTPS 反代").tag(InferenceConnection.Route.https)
                }
                if cfg.route == .ssh {
                    TextField("SSH 主机",text:$cfg.host)
                    TextField("SSH 端口",value:$cfg.port,format:.number.grouping(.never)).keyboardType(.numberPad)
                    TextField("SSH 用户",text:$cfg.user)
                    TextField("服务器指纹 SHA256:…",text:$cfg.fingerprint)
                    Button("生成或复制本机 SSH 公钥") {
                        do { UIPasteboard.general.string = try InferenceSSH.publicKey(create:true); message = "公钥已复制，请在服务器上运行配对脚本。" }
                        catch { message = error.localizedDescription }
                    }
                } else {
                    TextField("https://tag.example.com",text:$cfg.origin).keyboardType(.URL)
                }
            }
            Section("服务器凭据") {
                SecureField("服务口令 WUJIE_TOKEN",text:$auth.token)
                if cfg.route == .https {
                    TextField("Cloudflare Access Client ID（可选）",text:$auth.clientID)
                    SecureField("Cloudflare Access Client Secret（可选）",text:$auth.clientSecret)
                }
            }
            Section("服务器 ONNX 模型") {
                Button(health == nil ? "读取服务器模型" : "刷新服务器模型") {
                    Task { await refreshModels() }
                }
                if connecting { ProgressView("正在读取模型…") }
                if let health { ONNXModelList(health: health) }
                if !message.isEmpty { Text(message).font(.footnote).textSelection(.enabled) }
            }
            Section {
                Toggle("独立反推配方时自动调用服务器",isOn:$cfg.automatic)
                Button("测试私有连接") { Task { await refreshModels() } }
                Button("清除当前连接配置",role:.destructive) {
                    do { try Keychain.write(cfg.credentialSlot,value:""); store.settings.inference = nil; dismiss() }
                    catch { message = error.localizedDescription }
                }
            }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(connecting)
        .onChange(of:cfg.credentialSlot) { _, _ in auth = .load(cfg); message = ""; health = nil }
        .onChange(of: auth.token) { _, _ in health = nil; message = "" }
        .onChange(of: auth.clientID) { _, _ in health = nil; message = "" }
        .onChange(of: auth.clientSecret) { _, _ in health = nil; message = "" }
        .task {
            if !auth.token.isEmpty && cfg == store.settings.inference { await refreshModels() }
        }
        .navigationTitle("私有反推服务器")
        .toolbar {
            ToolbarItem(placement:.confirmationAction) {
                Button("保存连接") {
                    do {
                        if cfg.route == .https { _ = try cfg.checkedURL("health") }
                        else if cfg.host.isEmpty || cfg.user.isEmpty || !(1...65535).contains(cfg.port) || !cfg.fingerprint.hasPrefix("SHA256:") {
                            throw StudioError("请完整填写 SSH 地址、用户和主机指纹")
                        }
                        guard !auth.token.isEmpty else { throw StudioError("请填写服务口令") }
                        try auth.save(cfg); store.settings.inference = cfg; dismiss()
                    } catch { message = error.localizedDescription }
                }.disabled(connecting)
            }
        }
    }
    @MainActor private func refreshModels() async {
        guard !connecting else { return }
        connecting = true
        health = nil
        message = ""
        defer { connecting = false }
        do {
            let result = try await InferenceClient.health(cfg, auth, inventory: true)
            try Task.checkCancellation()
            health = result
            let state = result.status == "ready" ? "模型已就绪" : result.status == "loading" ? "模型加载中" : result.detail
            message = "通道已连通 · " + state + "\n" + result.mirror
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }
}

struct InferenceResultView: View {
    @ObservedObject var store: StudioStore
    @State private var task: Task<Void,Never>?
    @State private var top = 10
    @State private var threshold = 0.35
    @State private var weights: [String:Int] = [:]
    @State private var status = ""
    @Environment(\.dismiss) private var dismiss
    private var report: InferenceResult? { store.inferenceReport }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink(store.settings.inference == nil ? "配置私有服务器" : "查看服务器 ONNX 模型") {
                        InferenceSettingsView(store:store)
                    }
                    Stepper("标签数量 \(top)",value:$top,in:3...15)
                    LabeledContent("分数阈值",value:threshold.formatted(.percent.precision(.fractionLength(0))))
                    Slider(value:$threshold,in:0...1,step:0.05)
                    Button(task == nil ? "反推这张参考图" : "正在反推…") { start() }
                        .disabled(task != nil || store.settings.inference == nil || store.reference == nil)
                    if task != nil { Button("取消请求") { task?.cancel() } }
                    if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
                }
                if let r = report {
                    Section("画面标签") {
                        ForEach(r.tags,id:\.tag) { t in
                            row(t.tag, detail:t.score.formatted(.percent.precision(.fractionLength(1))))
                        }
                        Button("复制 NAI 标签串") { copy(r.tags.map(\.tag)) }.disabled(r.tags.isEmpty)
                    }
                    Section("画风相近的画师") {
                        if r.artists.isEmpty { Text("这张图的风格证据不足，可继续用法典查找画师。") }
                        ForEach(r.artists,id:\.tag) { a in row(a.tag,detail:a.evidence + " · " + a.source + " · " + a.model_fit) }
                        Button("复制画师串") { copy(r.artists.map(\.tag)) }.disabled(r.artists.isEmpty)
                    }
                    Text("\(r.model) · \(r.cache_hit ? "命中缓存" : "本次推理")").font(.caption)
                }
            }
            .navigationTitle("服务器反推")
            .toolbar { Button("完成") { dismiss() } }
            .onDisappear { task?.cancel() }
            .onChange(of:store.referenceRevision) { _,_ in task?.cancel(); weights = [:]; status = "" }
        }
    }
    private func start() {
        guard let cfg = store.settings.inference, let image = store.reference else { return }
        let revision = store.referenceRevision, model = store.settings.naiModel
        store.inferenceReport = nil; weights = [:]; status = ""
        task = Task {
            defer { task = nil }
            do {
                let result = try await InferenceClient.predict(image,model:model,connection:cfg,top:top,threshold:threshold)
                try Task.checkCancellation()
                guard revision == store.referenceRevision, cfg == store.settings.inference, model == store.settings.naiModel else { return }
                store.inferenceReport = result
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
    private func weighted(_ tag: String) -> String {
        let n = weights[tag,default:0]
        return String(repeating:n < 0 ? "[" : "{",count:abs(n)) + tag + String(repeating:n < 0 ? "]" : "}",count:abs(n))
    }
    private func row(_ tag: String, detail: String) -> some View {
        HStack {
            VStack(alignment:.leading) { Text(weighted(tag)); Text(detail).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Button("−") { weights[tag] = max(-4,weights[tag,default:0]-1) }.buttonStyle(.borderless)
            Button("+") { weights[tag] = min(4,weights[tag,default:0]+1) }.buttonStyle(.borderless)
        }
    }
    private func copy(_ tags:[String]) { UIPasteboard.general.string = tags.map(weighted).joined(separator:", "); status = "已复制" }
}

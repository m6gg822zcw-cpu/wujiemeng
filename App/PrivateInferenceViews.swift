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
                NavigationLink("持续学习") { LearningSettings(connection:$cfg,health:health?.learning) }
            }
            Section("反推与测图") {
                Toggle("独立反推配方时自动调用服务器",isOn:$cfg.automatic)
                Picker("提示词整理", selection: Binding(get: { cfg.preferVLM ?? false }, set: { cfg.preferVLM = $0 })) {
                    Text("服务器 TIPO-500M").tag(false)
                    Text("App 主模型看图精修").tag(true)
                }
                Text("使用 Camie + Kaloscope 服务。选择主模型时，点工坊的反推配方完成精修。")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("每次测图后与原图对比", isOn: Binding(get: { cfg.compares }, set: { cfg.compareTests = $0 }))
                if cfg.compares {
                    Text("保存后将当前参考图和测图发送到私有服务器，结果保存在画廊。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("单张测图后由主模型调整权重", isOn: Binding(get: { cfg.tunes }, set: { cfg.tuneWeights = $0 }))
                    if cfg.tunes {
                        Text("额外调用一次主模型并发送两张图。只另存调整后的配方，不自动生图。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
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
            if cfg == store.settings.inference, let cached = store.inferenceReport,
               result.status == "ready", !cached.matches(result) {
                store.inferenceReport = nil
                store.log("私有反推","服务器模型版本已变化，请重新反推。")
            }
            let state = result.status == "ready" ? "模型已就绪" : result.status == "loading" ? "模型加载中" : result.detail
            message = "通道已连通 · " + state + "\n" + result.mirror
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }
}

struct InferenceResultView: View {
    @ObservedObject var agent: AgentEngine
    @ObservedObject var store: StudioStore
    @State private var task: Task<Void,Never>?
    private var top: Int { store.settings.inferenceTop ?? 10 }
    private var threshold: Double { store.settings.inferenceThreshold ?? 0.35 }
    @State private var weights: [String:Int] = [:]
    @State private var status = ""
    @Environment(\.dismiss) private var dismiss
    private var report: InferenceResult? { store.currentInference }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink(store.settings.inference == nil ? "配置私有服务器" : "查看服务器 ONNX 模型") {
                        InferenceSettingsView(store:store)
                    }
                    Stepper("标签数量 \(top)",value:Binding(get:{top},set:{store.settings.inferenceTop=$0}),in:3...15)
                        .disabled(task != nil || store.busy)
                    LabeledContent("分数阈值",value:threshold.formatted(.percent.precision(.fractionLength(0))))
                    Slider(value:Binding(get:{threshold},set:{store.settings.inferenceThreshold=$0}),in:0...1,step:0.05)
                        .disabled(task != nil || store.busy)
                    if store.inferenceReport != nil && report == nil {
                        Text(store.settings.inference?.automatic == true ?
                             "旧报告不适用，下次自动反推时补取。" : "反推条件已变化，请手动重新反推。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(task == nil ? "反推这张参考图" : "正在反推…") { start() }
                        .disabled(task != nil || store.busy || store.settings.inference == nil || store.reference == nil)
                    if task != nil { Button("取消请求") { task?.cancel() } }
                    if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
                }
                if store.settings.inference?.preferences.enabled == true {
                    Section("本机学习") { LearningStrip(store:store,learning:store.learning) }
                }
                if let r = report {
                    Section("多源画师检索") {
                        Button("按画风检索并组装画师串") { dismiss(); agent.start() }
                            .disabled(store.busy || task != nil || store.reference == nil)
                        Text("使用本次反推标签查找更多候选，结合当前目标重新组装。检索范围可在画风进化中调整。").font(.footnote)
                    }
                    if let report=r.fusion, report.contract=="fusion-v1" {
                        Section("区域画风线索") {
                            ForEach(report.regions,id:\.region) { item in
                                LabeledContent(item.region,value:item.artists.isEmpty ? "无独立候选":item.artists.joined(separator:"、"))
                            }
                            Text("按位置裁切分析，部位和画师分工由视觉模型核对。").font(.footnote)
                        }
                    } else if store.settings.evo.depth>0 { Text("未返回区域线索，继续使用整图和法典。").font(.caption) }
                    if let list=r.artist_candidates { Text("服务器候选 \(list.count) 位 · 可在工坊交叉核验").font(.caption) }
                    if let plan = r.displayPipeline {
                        Section(plan.mode == "tipo" ? "TIPO-500M · NAI 提示词" : "主模型精修前 · 候选串") {
                            Text(plan.prompt).font(.callout).textSelection(.enabled)
                            Text(plan.note).font(.footnote).foregroundStyle(.secondary)
                            Button(r.maySaveWeightedDraft ? "复制完整提示词" : "复制主体提示词") {
                                UIPasteboard.general.string = plan.prompt; status = "已复制提示词"
                            }.disabled(plan.prompt.isEmpty)
                            Button("仅保存服务器草案（不查法典）") {
                                do {
                                    let artists = try store.pipelineArtists(r)
                                    var draft = Recipe(name:"服务器反推", artists:artists, scene:plan.scene, style:"", negative:"", analysis:plan.note)
                                    draft.targetImageModel = r.target_nai_model
                                    try draft.prepareAutoNegative(store.settings,library:store.state.artists)
                                    try store.addRecipe(draft)
                                    status = "已保存，可在配方中调权重或测图"
                                } catch { status = error.localizedDescription }
                            }.disabled(store.busy || task != nil || !r.maySaveWeightedDraft)
                        }
                    }
                    Section("画面标签") {
                        ForEach(r.tags,id:\.tag) { t in
                            row(t.tag, detail:t.score.formatted(.percent.precision(.fractionLength(1))))
                        }
                        Button("复制 NAI 标签串") { copy(r.tags.map(\.tag)) }.disabled(r.tags.isEmpty)
                    }
                    if r.weakRanking {
                        Section("待核对的画师线索") {
                            Text("分数偏低或接近，名次不能决定权重。请先对照法典样图。").font(.footnote)
                            ForEach(r.artist_candidates ?? r.artists,id:\.tag) { a in
                                VStack(alignment:.leading) {
                                    Text(a.tag).textSelection(.enabled)
                                    Text(a.evidence + " · " + a.source).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        Section("画风相近的画师") {
                            if r.artists.isEmpty { Text("这张图的风格证据不足，可继续用法典查找画师。") }
                            ForEach(r.artists,id:\.tag) { a in row(a.tag,detail:a.evidence + " · " + a.source + " · " + a.model_fit) }
                            Button("复制画师串") { copy(r.artists.map(\.tag)) }.disabled(r.artists.isEmpty)
                        }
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
        let need = store.settings.inferenceRequest(cfg)
        store.inferenceReport = nil; weights = [:]; status = ""
        task = Task {
            defer { task = nil }
            do {
                try await QualityCheck.validate([image])
                try Task.checkCancellation()
                guard revision==store.referenceRevision else { return }
                let result = try await InferenceClient.predict(image,model:model,connection:cfg,
                    top:need.top,threshold:need.threshold,candidateCount:need.count,fusionDepth:need.depth)
                try Task.checkCancellation()
                guard revision == store.referenceRevision, cfg == store.settings.inference, result.covers(store.settings.inferenceRequest(cfg)) else { return }
                store.inferenceReport = result
                if cfg.preferences.enabled {
                    try await store.learning.prepare([image],settings:store.settings,fresh:true)
                    let candidates = (result.weakRanking ? [] : result.artists).compactMap { artist -> LearnedArtist? in
                        let key = PromptBuilder.artistKey(artist.tag).replacingOccurrences(of:" ",with:"_")
                        guard let w=artist.weight, (0.05...5).contains(w), key.range(of:#"^[\w.()~!+'@&\-]{1,113}$"#,options:.regularExpression) != nil else { return nil }
                        return LearnedArtist(tag:"artist:"+key,weight:(w*100).rounded()/100)
                    }
                    _ = await store.learning.retrieve(stage:"compose",artists:candidates,explicit:result.tags.map(\.tag),continuing:false)
                }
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

extension StudioStore {
    func pipelineArtists(_ result: InferenceResult) throws -> [ArtistWeight] {
        guard result.maySaveWeightedDraft else { throw StudioError("画师证据不足，请先对照独立样图") }
        var keys = Set<String>()
        for artist in result.artists {
            _ = try PromptBuilder.validTag(artist.tag)
            guard !artist.source.isEmpty, keys.insert(PromptBuilder.artistKey(artist.tag)).inserted,
                  let weight = artist.weight, weight.isFinite, (0.05...5).contains(weight) else {
                throw StudioError("画师来源、标签或权重异常")
            }
        }
        return try result.artists.map { artist in
            let record = try addArtist(tag:artist.tag, source:artist.source, evidence:artist.evidence, note:artist.model_fit)
            return ArtistWeight(id:record.id, weight:artist.weight ?? 1, source:artist.source)
        }
    }
}

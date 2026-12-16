import SwiftUI

struct SettingsPane: View {
    @ObservedObject var store: StudioStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft:ConnectionDraft
    @State private var loadIssue=false
    @State private var legacy=false
    init(store:StudioStore) {
        self.store=store
        let loaded=try? ConnectionSecrets.load()
        let value=ConnectionDraft(store.settings,secrets:loaded ?? ConnectionSecrets())
        _draft=State(initialValue:value)
        _loadIssue=State(initialValue:loaded==nil)
        _legacy=State(initialValue:(value.modelKey.isEmpty && !Keychain.read("model").isEmpty) ||
                        (value.naiKey.isEmpty && !Keychain.read("nai").isEmpty))
    }
    private func address(_ service:ConnectionSecrets.Service)->Binding<String> {
        Binding(get:{service == .model ? draft.apiBase:draft.naiBase},set:{ value in
            draft.move(service,to:value)
            if service == .model {models=[]; status=""}
        })
    }
    @State private var models: [String] = []
    @State private var testing = false
    @State private var status = ""

    @State private var cacheStats: ModelCache.Stats?

    private var officialNAI: Bool {
        draft.official
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink("私有反推服务器") { InferenceSettingsView(store: store) }
                    NavigationLink("检索节点") { ResearchNodeSettings(store: store) }
                        .disabled(store.busy)
                    NavigationLink { DanAuthorizationView(store:store) } label: {
                        Label("D 站登录与授权",systemImage:"person.crop.circle.badge.checkmark")
                    }
                }
                Section {
                    Text("模型接收参考图和网页截图，调用 App 工具完成任务。使用支持视觉与工具调用的 Chat Completions 兼容 API。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if legacy {Text("旧版密钥没有绑定地址。请核对地址，重新填写相应密钥并保存。").foregroundStyle(.orange).font(.footnote)}
                    if loadIssue {Text("钥匙串未能读取，请解锁后重新打开设置。").foregroundStyle(.red)}
                    Text("主模型和 NAI 连接点保存后生效。切换地址会切换到该地址独立的密钥。").font(.footnote)
                    TextField("模型 API 基础地址，包含 /v1", text: address(.model))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("模型 API Key", text: $draft.modelKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("模型 ID", text: $draft.model).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(testing ? "正在连接…" : "连接并读取模型列表") {
                        Diagnostics.shared.mark("读取模型列表")
                        let settings=draft.applying(to:store.settings)
                        let token=draft.modelKey
                        testing = true
                        Task {
                            defer { testing = false }
                            do {
                                let found=try await APIClient().models(settings:settings,key:token)
                                guard draft.apiBase.trimmingCharacters(in:.whitespacesAndNewlines)==settings.apiBase,
                                      draft.modelKey==token else {return}
                                models=found
                                status = "连接成功，读取到 \(models.count) 个模型。列表成功不代表模型支持视觉与工具调用。"
                            } catch { status = error.localizedDescription }
                        }
                    }.disabled(testing || loadIssue)
                    if !models.isEmpty {
                        Picker("选择模型", selection: $draft.model) {
                            Text(draft.model.isEmpty ? "手动填写" : draft.model).tag(draft.model)
                            ForEach(models.filter { $0 != draft.model }, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
                } header: { Text("主模型 · 视觉决策与组装") }.disabled(testing)

                Section("检索与学习") {
                    NavigationLink { NegativeManager(store:store) } label: {
                        Label("负面词管理",systemImage:"slider.horizontal.3")
                    }
                    NavigationLink { DanSearchView(store:store) } label: {
                        Label("D 站画师与 TAG",systemImage:"photo.stack")
                    }
                    NavigationLink { Form { DanControls(store:store) }.navigationTitle("画质与来源") } label: {
                        Label("画质与来源",systemImage:"checkmark.shield")
                    }
                    NavigationLink { NAICatalogView(store:store) } label: {
                        Label("NAI 本地资料库",systemImage:"books.vertical")
                    }
                    NavigationLink { VisualSettings(store:store,primaryKey:ConnectionSecrets.reader(store.settings)("model")) } label: {
                        Label("测图自动复盘",systemImage:"photo.on.rectangle.angled")
                        Spacer()
                        if let mode=store.settings.visualChoice {
                            Text(mode.valid(store.settings) ? (mode.secondary ? "副 API" : "自评") : "已暂停")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("本地模型缓存") {
                    Toggle("复用已完成的模型分析", isOn: Binding(
                        get: { store.settings.useModelCache ?? true },
                        set: { store.settings.useModelCache = $0 }
                    ))
                    if let stats = cacheStats {
                        let total = stats.hits + stats.misses
                        Text("本次启动命中 \(stats.hits) / \(total) · 已保存 \(stats.entries) 条")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("可复用相同输入的协作分析、复核、描述转 TAG 和只读检索决策。命中会跳过该次模型请求，测图仍按次调用 NAI。结果最多保留 7 天。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("清除本地缓存") {
                        Task {
                            do { try await ModelCache.shared.clear(); store.state.assessments=[]; store.save() }
                            catch { status = error.localizedDescription }
                            cacheStats = await ModelCache.shared.stats()
                        }
                    }
                }.task { cacheStats = await ModelCache.shared.stats() }
                StorageManager(store:store)
                Section("多模型分析") {
                    Toggle("启用并行分析与复核", isOn: Binding(
                        get: { store.settings.parallelAnalysis ?? false },
                        set: { store.settings.parallelAnalysis = $0 }
                    ))
                    NavigationLink("协作模型（\(store.settings.reviewers?.count ?? 0)）") {
                        ReviewerSettings(store: store, primaryKey: ConnectionSecrets.reader(store.settings)("model"))
                    }
                    Text("开启后，主模型与协作模型会分别收到需求和参考图，独立分析并复核草案。每个模型分别消耗 API 额度。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    TextField("NAI 基础地址", text: address(.nai))
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Persistent API Token", text: $draft.naiKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Picker("NAI 图像模型", selection: $draft.naiModel) {
                        Text("V5 Full").tag(Settings.full5)
                        Text("V4.5 Full").tag("nai-diffusion-4-5-full")
                        Text("V4.5 Curated").tag("nai-diffusion-4-5-curated")
                        Text("V4 Full").tag("nai-diffusion-4-full")
                        Text("V4 Curated Preview").tag("nai-diffusion-4-curated-preview")
                    }
                    Text("NAI Token 可在官网账户设置的 API Token 中获取。支持 V5 Full、V4.5 和 V4 文生图。")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("网关允许模型自动测图", isOn: $draft.automated).disabled(officialNAI)
                    Text(officialNAI
                         ? "官方直连时，在任务栏逐张确认测图。自主决策会根据每次对比结果选择下一步。"
                         : "仅适用于提供 NAI generate-image 协议并允许自动化的网关。开启后可自动测图并产生费用，默认不限次数，可随时停止。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(store.settings.limitDescription).font(.footnote)
                } header: { Text("NAI 生图连接") }

                Section("法典与操作") {
                    NavigationLink("模型自主决策设置") { DirectorSettings(store:store) }
                    TextField("法典网址", text: $store.settings.codexURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    NavigationLink("画风进化与调用预算") { EvolutionView(store:store,learning:store.learning) }
                    OutputLimit(value:$store.settings.maxTokens,previous:store.settings.previousTokenLimit)
                    Picker("输出长度参数", selection: $store.settings.tokenField) {
                        Text("max_tokens").tag("max_tokens")
                        Text("max_completion_tokens").tag("max_completion_tokens")
                    }
                    Toggle("发送 parallel_tool_calls 参数", isOn: $store.settings.sendParallelToolParameter)
                    Text("模型 API 需支持 tools、tool_choice 与图片消息。无论是否发送并行参数，App 都会串行执行工具。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("生图参数") {
                    Toggle("使用模型为配方选择的参数", isOn: Binding(
                        get: { store.settings.automaticParameters ?? true },
                        set: { store.settings.automaticParameters = $0 }
                    ))
                    DirectorSizeLock(store:store)
                    HStack {
                        Text("宽度")
                        Spacer()
                        TextField("832", value: Binding(get:{store.settings.width},set:{store.settings.width=$0;store.settings.fixedOutputSize=true}), format: .number).multilineTextAlignment(.trailing).keyboardType(.numberPad)
                    }
                    HStack {
                        Text("高度")
                        Spacer()
                        TextField("1216", value: Binding(get:{store.settings.height},set:{store.settings.height=$0;store.settings.fixedOutputSize=true}), format: .number).multilineTextAlignment(.trailing).keyboardType(.numberPad)
                    }
                    Stepper("步数 \(store.settings.steps)", value: $store.settings.steps, in: 1...50)
                    HStack {
                        Text("CFG")
                        Slider(value: $store.settings.scale, in: 0...10, step: 0.1)
                        Text(store.settings.scale, format: .number.precision(.fractionLength(1)))
                    }
                    HStack {
                        Text("CFG Rescale")
                        Slider(value: Binding(get: { store.settings.cfgRescale ?? 0 }, set: { store.settings.cfgRescale = $0 }), in: 0...1, step: 0.05)
                        Text((store.settings.cfgRescale ?? 0).formatted(.number.precision(.fractionLength(2))))
                    }
                    Picker("采样器", selection: $store.settings.sampler) {
                        Text("Euler Ancestral").tag("k_euler_ancestral")
                        Text("Euler").tag("k_euler")
                        Text("DPM++ 2M").tag("k_dpmpp_2m")
                        Text("DPM++ SDE").tag("k_dpmpp_sde")
                        Text("DPM++ 2M SDE").tag("k_dpmpp_2m_sde")
                        Text("DPM++ 2S Ancestral").tag("k_dpmpp_2s_ancestral")
                    }
                    Picker("噪声调度",selection:Binding(get:{store.settings.noiseSchedule ?? GenerationParameters.defaultNoise},set:{store.settings.noiseSchedule=$0})) {
                        ForEach(GenerationParameters.noiseSchedules,id:\.self) { name in Text(verbatim:name).tag(name) }
                    }
                    HStack {
                        Text("Seed")
                        Spacer()
                        TextField("42", value: $store.settings.seed, format: .number).multilineTextAlignment(.trailing).keyboardType(.numberPad)
                        Button { store.settings.seed = UInt32.random(in: 0...UInt32.max) } label: {
                            Image(systemName: "dice")
                        }.accessibilityLabel("随机 Seed")
                    }
                    Text("允许调参时，模型可根据实测结果更改参数并随配方保存。手动填写宽高会锁定尺寸。网关不支持所选噪声调度时，可改回 karras。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("扩展") {
                    NavigationLink("反推扩展 · 已启用 \(store.extensions.filter(\.enabled).count)") {
                        ExtensionCenter(store:store)
                    }
                }
                if !store.archivedModules.isEmpty {
                    Section("版本迁移") {
                        NavigationLink("旧版归档 · \(store.archivedModules.count)") { LegacyArchive(store:store) }
                    }
                }
                Section("追加工作要求") {
                    TextEditor(text: $store.settings.systemAddition).frame(minHeight: 100)
                }
                Section {
                    Text("密钥保存在本机钥匙串，不注入法典网页，不包含在配方导出中。切后台会停止任务；回前台后可基于当前配方继续。")
                        .font(.caption).foregroundStyle(.secondary)
                    Link("NAI 官方接口文档", destination: URL(string: "https://image.novelai.net/docs/index.html")!)
                    Button("恢复 QuickTagCloud 法典地址") { store.settings.codexURL = Settings.atlas }
                    Text("无间梦境 6.0.0 · iOS 17+").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(store.busy)
            .onAppear { Diagnostics.shared.mark("打开连接设置") }
            .navigationTitle("连接与参数")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            store.settings = try draft.saved(over:store.settings)
                            dismiss()
                        } catch { status = error.localizedDescription }
                    }.disabled(store.busy || testing || loadIssue).accessibilityIdentifier("settingsSave")
                }
            }
        }
    }
}

private struct StorageManager:View {
    @ObservedObject var store:StudioStore
    @State private var plan:StoragePreview?
    @State private var working=false
    @State private var confirming=false
    @State private var note=""
    private func size(_ bytes:Int)->String {ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file)}
    private func scan(_ names:Set<String> = []) {
        guard !working else {return}
        working=true
        note=""
        Task {
            defer {working=false}
            do {
                plan=try await store.storagePreview(removing:names)
                if !names.isEmpty {note="清理完成，仍被引用的图片已保留。"}
            } catch {plan=nil; note=error.localizedDescription}
        }
    }
    var body:some View {
        Section("图片占用与清理") {
            Button("检查图片占用"){scan()}
            if working {ProgressView("正在核对任务、画廊与评价…")}
            if let plan {
                LabeledContent("参考图副本",value:size(plan.sourceBytes))
                LabeledContent("配方预览",value:size(plan.formulaBytes))
                LabeledContent("原生法典缓存",value:size(plan.cachedBytes))
                Text("法典缓存最多 256 MiB，优先淘汰最久未用的条目。").font(.footnote)
                Button("清理无引用副本 · "+size(plan.reclaimable),role:.destructive){confirming=true}
                    .disabled(plan.removable.isEmpty)
                    .confirmationDialog("仅清理未被使用的参考图副本与配方预览，共 "+String(plan.removable.count)+" 项。保留画廊原图。",isPresented:$confirming,titleVisibility:.visible) {
                        Button("确认清理",role:.destructive){scan(Set(plan.removable.keys))}
                        Button("取消",role:.cancel){}
                    }
            }
            if !note.isEmpty {Text(note).font(.footnote)}
        }.disabled(working)
    }
}

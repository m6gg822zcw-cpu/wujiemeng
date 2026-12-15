import SwiftUI

struct SettingsPane: View {
    @ObservedObject var store: StudioStore
    @Environment(\.dismiss) private var dismiss
    @State private var modelKey = Keychain.read("model")
    @State private var naiKey = Keychain.read("nai")
    @State private var models: [String] = []
    @State private var testing = false
    @State private var status = ""

    @State private var cacheStats: ModelCache.Stats?

    private var officialNAI: Bool {
        URL(string: store.settings.naiBase)?.host?.lowercased() == "image.novelai.net"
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
                    TextField("模型 API 基础地址，包含 /v1", text: $store.settings.apiBase)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("模型 API Key", text: $modelKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("模型 ID", text: $store.settings.model).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(testing ? "正在连接…" : "连接并读取模型列表") {
                        Diagnostics.shared.mark("读取模型列表")
                        testing = true
                        Task {
                            defer { testing = false }
                            do {
                                models = try await APIClient().models(settings: store.settings, key: modelKey)
                                status = "连接成功，读取到 \(models.count) 个模型。列表成功不代表模型支持视觉与工具调用。"
                            } catch { status = error.localizedDescription }
                        }
                    }.disabled(testing)
                    if !models.isEmpty {
                        Picker("选择模型", selection: $store.settings.model) {
                            Text(store.settings.model.isEmpty ? "手动填写" : store.settings.model).tag(store.settings.model)
                            ForEach(models.filter { $0 != store.settings.model }, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    if !status.isEmpty { Text(status).font(.caption).foregroundStyle(.secondary) }
                } header: { Text("主模型 · 检索与组装") }

                Section("检索与学习") {
                    NavigationLink { DanSearchView(store:store) } label: {
                        Label("D 站画师与 TAG",systemImage:"photo.stack")
                    }
                    NavigationLink { Form { DanControls(store:store) }.navigationTitle("画质与来源") } label: {
                        Label("画质与来源",systemImage:"checkmark.shield")
                    }
                    NavigationLink { NAICatalogView(store:store) } label: {
                        Label("NAI 本地资料库",systemImage:"books.vertical")
                    }
                    NavigationLink { VisualSettings(store:store,primaryKey:modelKey) } label: {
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
                Section("多模型分析") {
                    Toggle("启用并行分析与复核", isOn: Binding(
                        get: { store.settings.parallelAnalysis ?? false },
                        set: { store.settings.parallelAnalysis = $0 }
                    ))
                    NavigationLink("协作模型（\(store.settings.reviewers?.count ?? 0)）") {
                        ReviewerSettings(store: store, primaryKey: modelKey)
                    }
                    Text("开启后，主模型与协作模型会分别收到需求和参考图，独立分析并复核草案。每个模型分别消耗 API 额度。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    TextField("NAI 基础地址", text: $store.settings.naiBase)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Persistent API Token", text: $naiKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Picker("NAI 图像模型", selection: $store.settings.naiModel) {
                        Text("V5 Full").tag(Settings.full5)
                        Text("V4.5 Full").tag("nai-diffusion-4-5-full")
                        Text("V4.5 Curated").tag("nai-diffusion-4-5-curated")
                        Text("V4 Full").tag("nai-diffusion-4-full")
                        Text("V4 Curated Preview").tag("nai-diffusion-4-curated-preview")
                    }
                    Text("NAI Token 可在官网账户设置的 API Token 中获取。支持 V5 Full、V4.5 和 V4 文生图。")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("网关允许模型自动测图", isOn: $store.settings.automatedTests).disabled(officialNAI)
                    Text(officialNAI
                         ? "官方直连时，在任务栏逐张确认测图。每次都会对比参考图，未达标会自动补搜替代画师。"
                         : "仅适用于提供 NAI generate-image 协议并允许自动化的网关。开启后可自动测图并产生费用，默认不限次数，可随时停止。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(store.settings.limitDescription).font(.footnote)
                } header: { Text("NAI 生图连接") }

                Section("法典与操作") {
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
                    HStack {
                        Text("Seed")
                        Spacer()
                        TextField("42", value: $store.settings.seed, format: .number).multilineTextAlignment(.trailing).keyboardType(.numberPad)
                        Button { store.settings.seed = UInt32.random(in: 0...UInt32.max) } label: {
                            Image(systemName: "dice")
                        }.accessibilityLabel("随机 Seed")
                    }
                    Text("开启后使用配方保存的模型参数。旧配方或关闭时，使用这里的参数。")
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
                    Text("无间梦境 4.2.1 · iOS 17+").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(store.busy)
            .onAppear { Diagnostics.shared.mark("打开连接设置") }
            .navigationTitle("连接与参数")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            _ = try APIURL.endpoint(store.settings.apiBase, path: "models")
                            _ = try APIURL.endpoint(store.settings.naiBase, path: "ai/generate-image")
                            try Keychain.write("model", value: modelKey)
                            try Keychain.write("nai", value: naiKey)
                            if officialNAI { store.settings.automatedTests = false }
                            dismiss()
                        } catch { status = error.localizedDescription }
                    }.disabled(store.busy).accessibilityIdentifier("settingsSave")
                }
            }
        }
    }
}

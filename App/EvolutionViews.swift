import SwiftUI

struct EvolutionView:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var learning:LearningStore
    @State private var showClear=false
    private var mode:Exploration { store.settings.evo.mode }
    var body:some View {
        Form {
            if store.newDirector {
                Section("渐进复现 · 自主决策") {
                    NavigationLink("决策设置") { DirectorSettings(store:store) }
                    Text("模型按实测差异决定是否查法典。下方固定选人、自动检索和空跑策略仅用于原流程。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section("画师选择模式") {
                ArtistModePicker(store:store)
                Text(store.settings.evo.selection.note).font(.footnote).foregroundStyle(.secondary)
            }
            StylePluginControls(store:store)
            FusionControls(store:store)
            DiscoveryControls(store:store)
            StudyControls(store:store)
            Section("多源画师检索") {
                Text(store.newDirector ? "法典来源开关决定模型能否调用检索。自动检索与单画师定稿条件仅用于原流程。":"渐进反推按画法自动搜索法典网页，同时载入同代原生分册。分别比较单画师和画风组，合并原方后复核。视觉请求计入预算，可在工坊查看检索明细。").font(.footnote).foregroundStyle(.secondary)
                if !store.settings.evo.atlasOnly {
                Toggle("自动查法典和社区画师串",isOn:Binding(get:{ store.settings.evo.webDiscovery ?? true },set:{ store.settings.evo.webDiscovery=$0 }))
                }
                Toggle("允许单画师定稿",isOn:Binding(get:{ store.settings.evo.solo ?? false },set:{ store.settings.evo.solo=$0 }))
                if !store.settings.evo.visualFirst {
                Text("独立反推会查本机资料。法典检索按画风词查找同代社区配方，可与全网检索分别开关。启用 D 站后还会按风格查近期作品。同图授权单独管理。").font(.footnote).foregroundStyle(.secondary)
                Text("按融合模式选择互补画师，未匹配时补搜其他来源并换画师。反推须实测达标才能定稿，未指定复盘模型时由主模型对比原图与测图。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section("画师交叉核验") {
                if store.settings.evo.visualFirst {
                    Label("视觉选画师已开启独立核验",systemImage:"eye")
                } else { Toggle("独立反推时自动核验",isOn:$store.settings.evo.cross) }
                Picker("检索深度",selection:$store.settings.evo.mode) {
                    ForEach(Exploration.allCases,id:\.self) { level in Text(level.title).tag(level) }
                }.pickerStyle(.segmented)
                Text("每批最多 \(store.settings.evo.verifyCount) 位画师，每位最多 \(mode.samples) 张去重样图").font(.headline)
                Text(store.settings.evo.visualFirst ? "按画风词逐项查询，每批共看最多 \(mode.atlasViews) 屏。无结果时改用英文词，仍无匹配再浏览分册。作品跨词去重。":"每位画师、每种画风分开查。每个词最多查看 \(mode.pageDepth) 页搜索结果、\(mode.atlasViews) 屏法典。D 站跨页选图，页数不足时分散取样。操作记录可查实际读取页数和样图数量。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("按首张参考图核验。可用本机同底模的单画师测图、法典中的单画师示例，以及已启用的 D 站作品。各张样图携带来源，复盘模型对照原图评分。未选复盘接口时使用主模型。评分格式有误时会复核一次，补搜和测图会增加请求，可能计费。")
                    .font(.footnote).foregroundStyle(.secondary)
                if store.settings.evo.cross && !store.settings.dOptions.enabled {
                    Label("当前用单画师测图和法典样图核验，成图单独对照原图评分",systemImage:"photo.on.rectangle")
                }
                DisclosureGroup("十二维评分与筛选") {
                    ForEach(StyleMatch.axes.indices,id:\.self) { i in
                        LabeledContent(StyleMatch.axes[i],value:"\(StyleMatch.weights[i])%")
                    }
                    Text("法典和本机样图的画质至少 \(ArtistSample.minimumQuality) 分。D 站作品按该来源的画质设置筛选。严重缺陷会排除。每项取中位数，优先整体匹配，再按互补度筛选。综合达到 65 或十二维中单项达到 88 可入围。").font(.footnote)
                }
            }
            Section("调用预算") {
                LimitField(title:"工具轮数",value:$store.settings.maxRounds,unlimited:0)
                LimitField(title:"自动测图",value:$store.settings.maxImages,unlimited:-1)
                LimitField(title:"模型请求",value:$store.settings.evo.budget,unlimited:0)
                Text("默认均不限次数。模型请求按单次任务的主模型与副模型实际提交计数，缓存命中不计。自动测图只适用于已开启自动化的网关，可能持续扣费。可在工坊停止，服务商额度仍生效。").font(.footnote).foregroundStyle(.secondary)
            }
            Section("实测与经验") {
                Toggle("在本机保留原图用于贡献测试",isOn:$store.settings.evo.track)
                Text("打开后，新测图会关联本机参考图和参数。也可沿用持续学习的归档。请在测图画廊里选择一张图，逐位降低权重并对比。").font(.footnote).foregroundStyle(.secondary)
                NavigationLink("画师档案 · "+store.settings.naiLabel) { ProfileList(store:store,learning:learning) }
                NavigationLink("经验库 · 正向、反向、待验证、隔离") { EvidenceList(store:store,learning:learning) }
            }
            Section("评分缓存") {
                Toggle("同步到已绑定的私有学习库",isOn:$store.settings.evo.sync)
                Text("仅同步检索摘要、底模、画师名、原帖编号和画风评分。需开启学习同步及缓存。关闭记忆的任务跳过存取。有效期 48 小时。")
                    .font(.footnote).foregroundStyle(.secondary)
                let rows=(store.state.assessments ?? []).filter { $0.fresh && $0.model==store.settings.naiModel }
                ForEach(rows.prefix(10)) { item in
                    DisclosureGroup(item.artist+" · "+String(format:"%.1f",item.total)) {
                        Text(item.detail).font(.footnote)
                        ForEach(item.evidenceSources,id:\.id) { source in
                            if let link=source.webURL { Link(source.label,destination:link) }
                            else { Text(source.label).font(.caption) }
                        }
                    }
                }
                Button("清除本机评分缓存",role:.destructive){showClear=true}
                    .confirmationDialog("清除所有底模的本机评分？",isPresented:$showClear) {
                        Button("清除",role:.destructive){store.state.assessments=[];store.save()}
                    }
            }
        }.navigationTitle("画风进化").navigationBarTitleDisplayMode(.inline)
    }
}

struct LimitField:View {
    let title:String
    @Binding var value:Int
    let unlimited:Int
    var body:some View {
        Toggle(title+"不限次数",isOn:Binding(get:{ value==unlimited },set:{ value=$0 ? unlimited : 1 }))
        if value != unlimited {
            HStack {
                Text(title+"上限")
                TextField("次数",value:$value,format:.number.grouping(.never)).keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .onChange(of:value) { _,new in
                        if new != unlimited { value=max(new,unlimited==0 ? 1:0) }
                    }
            }
        }
    }
}

private struct ProfileList:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var learning:LearningStore
    @State private var query=""
    @State private var model=""
    private var current:String { model.isEmpty ? store.settings.naiModel:model }
    private var models:[String] {
        var names=Set(store.state.images.map { $0.settings.naiModel })
        names.formUnion([Settings.full5,"nai-diffusion-4-5-full",store.settings.naiModel])
        names.formUnion((store.state.studies ?? []).map(\.model))
        names.formUnion((store.state.assessments ?? []).map(\.model))
        return names.sorted()
    }
    var body:some View {
        let trials=TrialEvidence.collect(learning.active,model:current)
        let rows=ArtistProfile.make(store.state,model:current,trials:trials)
        List {
            Picker("生图底模",selection:Binding(get:{current},set:{model=$0})) {
                ForEach(models,id:\.self) { name in Text(name).tag(name) }
            }
            if current != store.settings.naiModel { Text("其他底模只读显示本机记录。切换生图底模后可查看对应的人工验证。").font(.footnote) }
            if rows.isEmpty { Text("暂无档案。开启核验或贡献测试后，合格样本将按底模分开统计。").foregroundStyle(.secondary) }
            ForEach(rows.filter{query.isEmpty || $0.tag.localizedCaseInsensitiveContains(query)}) { item in
                NavigationLink {
                    List {
                        if !item.studies.isEmpty {
                            Section("独立样图") { ForEach(item.studies) { study in StudyArt(item:study) } }
                        }
                        Section("仅供观察") {
                            Text("合格测图 \(item.uses) 张")
                            Text("常见风格 · "+item.common.prefix(8).map(LearningRules.label).joined(separator:"、"))
                            Text("常见搭配 · "+item.partners.prefix(5).joined(separator:"、"))
                            Text("共同出现次数不能证明画师互相增强。").font(.footnote)
                        }
                        Section("人工实测") {
                            Text(item.tested)
                            ForEach(item.trials.filter{$0.pool != .pending}) { row in TrialRow(row:row) }
                        }
                        Section("近期样图核验") {
                            ForEach(item.matches) { row in
                                Text(row.strongest).font(.subheadline.bold())
                                Text(row.detail)
                                Text(row.evidenceSources.map(\.label).joined(separator:" / ")).font(.caption)
                            }
                        }
                    }.navigationTitle(item.tag).navigationBarTitleDisplayMode(.inline)
                } label: {
                    VStack(alignment:.leading) {
                        Text(item.tag)
                        Text("\(item.uses) 张测图 · \(item.matches.count) 次核验").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.searchable(text:$query,prompt:"输入画师名").navigationTitle("画师档案")
    }
}

private struct TrialRow:View {
    let row:TrialEvidence
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Text(row.summary).font(.subheadline.bold())
            Text(row.experiment.partners.joined(separator:" + ")).font(.caption.monospaced())
            Text(row.experiment.tags.map(LearningRules.label).joined(separator:"、")+" · "+LearningRules.label(row.experiment.issue)).font(.caption)
            if row.pool == .good { Label("此组合支持该调整",systemImage:"checkmark.circle").foregroundStyle(.green) }
            if row.pool == .bad { Label("此组合下该调整可能有冲突",systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
        }
    }
}

private struct EvidenceList:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var learning:LearningStore
    @State private var pool=TrialEvidence.Pool.pending
    var body:some View {
        let model=store.settings.naiModel
        let trials=TrialEvidence.collect(learning.active,model:model).filter { $0.pool==pool }
        let images=store.state.images.filter { test in
            guard test.settings.naiModel==model else { return false }
            if pool == .held { return test.qualityHold != nil }
            return pool == .pending && test.usableForAnalysis && test.origin?.optedOut != true &&
                (test.visualLesson != nil || test.comparison != nil)
        }
        List {
            Picker("经验分类",selection:$pool) {
                ForEach(TrialEvidence.Pool.allCases,id:\.self) { p in Text(p.rawValue).tag(p) }
            }.pickerStyle(.segmented)
            Text("同一底模、风格、画师组合及单项调权，至少 3 组独立参考图且人工投票同向达到 75% 才归入正向或反向。自动意见始终待验证。")
                .font(.footnote).foregroundStyle(.secondary)
            if trials.isEmpty && images.isEmpty { Text("当前底模暂无此类记录").foregroundStyle(.secondary) }
            ForEach(trials) { row in TrialRow(row:row) }
            ForEach(images) { sample in
                DisclosureGroup(sample.recipe.name) {
                    GalleryImage(name:sample.file,limit:320)
                    if let reason=sample.qualityHold { Text(reason).foregroundStyle(.orange) }
                    else {
                        if let lesson=sample.visualLesson {
                            Text("优点 · "+lesson.strengths)
                            Text("不足 · "+lesson.weaknesses)
                            Text("尝试 · "+lesson.next)
                        }
                        if let result=sample.serverReview { Text(result).font(.caption) }
                    }
                }
            }
        }.navigationTitle("经验库 · "+store.settings.naiLabel).navigationBarTitleDisplayMode(.inline)
    }
}

struct ContributionPanel:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var agent:AgentEngine
    let test:TestImage
    let close:()->Void
    @State private var selected:Int?
    @State private var batch=false
    private var configurable:[Int] {
        test.recipe.artists.indices.filter { i in
            let artist=test.recipe.artists[i]
            return artist.locked != true && artist.weight>0.05
        }
    }
    private func start(_ index:Int,all:Bool=false) {
        close()
        agent.retest(test,index:index,weight:Contribution.reduced(test.recipe.artists[index].weight),batch:all)
    }
    var body:some View {
        if let shot=test.snapshot, shot.controls_hash != nil,shot.artists.count==test.recipe.artists.count,
           test.usableForAnalysis, test.origin?.optedOut==false, test.origin?.files.count==1 {
            DisclosureGroup("画师贡献测试") {
                VStack(alignment:.leading,spacing:10) {
                    Text("每次只降低一位画师，固定原种子、场景和其他参数。新图另存，保留原配方。").font(.footnote)
                    ForEach(shot.artists.indices,id:\.self) { i in
                        let item=shot.artists[i]
                        let weight=Contribution.reduced(item.weight)
                        Button(item.tag+"  "+String(format:"%.2f → %.2f",item.weight,weight)) { selected=i }
                            .disabled(!configurable.contains(i))
                        if let b=store.state.images.first(where:{Contribution.changed(test,$0)==i}) {
                            HStack {
                                GalleryImage(name:test.file,limit:360)
                                GalleryImage(name:b.file,limit:360)
                            }
                            Text("基准 A 与复测 B · "+String(format:"%.2f → %.2f",item.weight,b.snapshot?.artists[i].weight ?? weight)).font(.caption)
                            if let report=Contribution.report(test,b) {
                                Text("与参考图的偏差缩小量，正值表示更接近").font(.caption)
                                Text(report).font(.caption.monospaced())
                            } else { Text("开启服务器测图对比后可查看数值变化。").font(.caption) }
                        }
                    }
                    if store.settings.automatedTests && URL(string:store.settings.naiBase)?.host?.lowercased() != "image.novelai.net" && configurable.count>1 {
                        Button("逐位测试全部 · \(configurable.count) 张") { batch=true }
                            .disabled(store.settings.maxImages>=0 && configurable.count>store.settings.maxImages)
                            .confirmationDialog("将按原参数逐位生成 \(configurable.count) 张，可能扣费",isPresented:$batch,titleVisibility:.visible) {
                                Button("开始逐位测试") { if let i=configurable.first { start(i,all:true) } }
                            }
                    }
                }.buttonStyle(.bordered).disabled(store.busy)
                .confirmationDialog("将生成 1 张复测图，可能扣费",isPresented:Binding(get:{selected != nil},set:{if !$0 { selected=nil }}),titleVisibility:.visible,presenting:selected) { i in
                    Button("确认单张测图") {start(i)}
                }
            }
        }
    }
}

private struct DiscoveryControls:View {
    @ObservedObject var store:StudioStore
    private var options:EvolutionOptions { store.settings.evo }
    var body:some View {
        Section {
            if !options.atlasOnly {
            Toggle("检索画皮原始配方",isOn:Binding(get:{ store.settings.useHuaPi != false },set:{ store.settings.useHuaPi=$0 }))
            Toggle(isOn:Binding(get:{ options.allowsSearch },set:{ store.settings.evo.publicSearch=$0 })) {
                Label("允许模型全网检索",systemImage:"globe.asia.australia")
            }
            if options.allowsSearch {
                Picker("搜索引擎",selection:Binding(get:{ options.searchEngine ?? .automatic },set:{ store.settings.evo.searchEngine=$0 })) {
                    ForEach(ResearchProvider.allCases,id:\.self) { provider in
                        Text(provider.rawValue).tag(provider)
                    }
                }
                Text("自动模式先查必应，无可读结果时再查 DuckDuckGo。手机会将公开关键词发送到搜索引擎，并读取结果网页。搜索不附带参考图和 API 密钥，相关网页摘要可能发送给主模型。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            }
            Picker("低分调整方式",selection:Binding(get:{ options.targeted ? 0:options.adaptiveSwap==true ? 2:1 },set:{ store.settings.evo.adaptiveSwap=$0==0 ? nil:($0==2) })) {
                Text("定向微调").tag(0)
                Text("单人替换").tag(1)
                Text("按分数换人").tag(2)
            }
            if options.targeted {
                Text("先只改一位未锁定画师的权重，以相同种子复测。仍有偏差时优先使用已核验的替补，缺人再按弱项查找，保留历史最佳配方。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if options.adaptiveSwap==true {
                DisclosureGroup("低分时怎么换画师") {
                    LabeledContent("低于 60 分",value:"重选全部未锁定画师")
                    LabeledContent("60 至不足 78 分",value:"优先换约一半")
                    LabeledContent("78 分及以上",value:"优先修正最弱项")
                    Text("有三项低于 75 分或连续两次无改善会扩大替换范围。连续四次无改善且最佳分低于 85 时重选全组。按最佳配方判断，锁定画师和原位置权重保持不变。候选不足时只替换有来源的部分。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("每次替换一位未锁定画师，保留其余位置和原有权重。").font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("全网搜索与实测优化")
        } footer: {
            Text("多页检索需要更多时间，附带样图可能增加模型费用。模型调用和自动测图受下方预算约束。")
        }
        .disabled(store.busy)
    }
}

struct ArtistModePicker:View {
    @ObservedObject var store:StudioStore
    var body:some View {
        Picker("画师选择模式",selection:Binding(get:{ store.settings.evo.selection },set:{ store.settings.evo.picking=$0 })) {
            ForEach(ArtistSelection.allCases,id:\.self) { choice in Text(choice.title).tag(choice) }
        }.pickerStyle(.segmented).disabled(store.busy).accessibilityIdentifier("selectionMode")
    }
}

private struct StudyControls:View {
    @ObservedObject var store:StudioStore
    @State private var confirm=false
    private var options:EvolutionOptions { store.settings.evo }
    var body:some View {
        Section("单画师空跑") {
            Toggle("缺少独立样图时补画",isOn:Binding(get:{ options.probeMissing ?? true },set:{ store.settings.evo.probeMissing=$0 }))
            if options.probeMissing ?? true {
                Stepper("每位 \(options.studyCount) 张",value:Binding(get:{ options.studyCount },set:{ store.settings.evo.perArtist=$0 }),in:1...3)
                Stepper("每轮最多 \(options.studyLimit) 张",value:Binding(get:{ options.studyLimit },set:{ store.settings.evo.studyBudget=$0 }),in:0...30)
                Toggle("同时放入测图画廊",isOn:Binding(get:{ options.showStudies ?? false },set:{ store.settings.evo.showStudies=$0 }))
                Text("仅在核验时使用，固定当前底模、尺寸和参数。第一张用当前种子，后续依次加一。每张都会调用生图接口，计入测图预算，预留一张组合实测。官方 NAI 逐张确认。")
                    .font(.footnote).foregroundStyle(.secondary)
                if !options.grading { Label("综合检索需先开启自动核验",systemImage:"info.circle").font(.footnote) }
            }
            Toggle("保存并复用独立样图",isOn:Binding(get:{ options.useStudies },set:{ store.settings.evo.retainStudies=$0 }))
            Text("启用缓存时，最多保留 160 张法典、作品来源与空跑样图。换参考图会重新评分。关闭记忆的任务不存取。")
                .font(.footnote).foregroundStyle(.secondary)
            if let saved=store.state.studies,!saved.isEmpty {
                Button("清除本机独立样图（\(saved.count) 张）",role:.destructive) { confirm=true }
                    .confirmationDialog("清除所有底模的独立样图和关联评分？画廊中的副本保留。",isPresented:$confirm) {
                        Button("确认清除",role:.destructive) {
                            guard !store.busy else { return }
                            let items=store.state.studies ?? []
                            store.state.studies=[]
                            store.state.assessments=store.state.assessments?.filter { $0.referenceScope==nil }
                            store.save()
                            Task.detached(priority:.utility) {
                                for item in items { if let url=item.url { try? FileManager.default.removeItem(at:url) } }
                            }
                        }
                    }
            }
        }.disabled(store.busy)
    }
}

private struct StudyArt:View {
    let item:ArtistStudy
    @State private var image:UIImage?
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            if let image {
                Image(uiImage:image).resizable().scaledToFit().frame(maxHeight:370).clipShape(RoundedRectangle(cornerRadius:12))
            }
            Label(item.source.label,systemImage:item.generated ? "paintbrush.pointed":"photo")
                .font(.caption).foregroundStyle(.secondary)
            Text(item.created,style:.date).font(.caption2).foregroundStyle(.secondary)
        }
        .task(id:item.id) {
            guard let url=item.url else { return }
            let decoded=await Task.detached(priority:.utility) { ImageLoader.load(url,limit:900) }.value
            if !Task.isCancelled { image=decoded }
        }.onDisappear { image=nil }
    }
}

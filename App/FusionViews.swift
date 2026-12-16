import SwiftUI

struct FusionControls:View {
    @ObservedObject var store:StudioStore
    var body:some View {
        Section("多画师融合") {
            Picker("画师组合",selection:Binding(get:{store.settings.evo.fusionMode},set:{store.settings.evo.blend=$0})) {
                ForEach(BlendMode.allCases,id:\.self) { mode in Text(mode.title).tag(mode) }
            }
            Picker("新配方写法",selection:Binding(get:{store.settings.evo.nameFormat ?? .standard},set:{store.settings.evo.nameFormat=$0})) {
                ForEach(NameFormat.allCases,id:\.self) { fmt in Text(fmt.rawValue).tag(fmt) }
            }
            Toggle("私有服务器区域分析",isOn:Binding(get:{store.settings.evo.regions ?? true},set:{store.settings.evo.regions=$0}))
            NavigationLink("画师别名与查证") { AliasEditor(store:store) }
            NavigationLink("十二维复盘与组合经验") { FusionJournal(store:store) }
            NavigationLink("选择自动复盘接口") { VisualSettings(store:store,primaryKey:ConnectionSecrets.reader(store.settings)("model")) }
            Text("人数是建议范围，证据不足会减少人数。精细检索配合深度或自由模式可核验 12 或 16 位。服务器按检索深度最多额外分析 1、2 或 3 个区域。").font(.footnote).foregroundStyle(.secondary)
            Text(store.settings.visualChoice==nil ? "反推实测默认由主模型对比原图与测图。可另选副 API，普通单张测图的自动复盘当前关闭。" : "同参考图、底模、场景、种子和生成参数下，用原图、历史最佳和本次结果对比。每次复盘最多发三张缩略图。").font(.footnote).foregroundStyle(.secondary)
            Toggle("同步融合经验到私有学习库",isOn:Binding(get:{store.settings.evo.syncFusion ?? false},set:{store.settings.evo.syncFusion=$0}))
            Text("需已绑定并开启学习同步。只发送本次测试编号、底模、风格标签、画师权重和分数。服务器独立保留最近 512 条，关闭同步不删除旧记录。").font(.footnote).foregroundStyle(.secondary)
        }.disabled(store.busy)
    }
}

struct AliasEditor:View {
    @ObservedObject var store:StudioStore
    @State private var from=""
    @State private var to=""
    @State private var notice=""
    @State private var results=[String]()
    @State private var searching=false
    private var aliases:[String:String] { store.settings.evo.aliases ?? [:] }
    var body:some View {
        Form {
            Section("查证画师标签") {
                TextField("旧名或别名",text:$from).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("确认后的画师名",text:$to).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("在 D 站核对相似拼写") {
                    Task { await checkName() }
                }.disabled(searching || !store.settings.dOptions.enabled || from.isEmpty)
                ForEach(results,id:\.self) { tag in Button(tag) { to=tag } }
                Text("空格和下划线自动统一。相近拼写仅列为候选，核实是同一人后再保存。已保存配方保持原样。").font(.footnote)
                Button("保存本机别名") {
                    guard let old=FusionNames.clean(from),let new=FusionNames.clean(to),old != new else { notice="名称无效或两种写法已经等价";return }
                    var next=aliases
                    next[old]=new
                    guard next.count<=1000,FusionNames.resolve(old,next) != nil else { notice="别名重复指向或数量过多";return }
                    store.settings.evo.aliases=next
                    from="";to="";results=[];notice="已保存，新配方将使用确认后的名称"
                }
                if !notice.isEmpty { Text(notice).font(.caption) }
            }
            Section("已确认") {
                ForEach(aliases.keys.sorted(),id:\.self) { key in
                    LabeledContent(key,value:aliases[key] ?? "").swipeActions {
                        Button("删除",role:.destructive) { var a=aliases; a.removeValue(forKey:key);store.settings.evo.aliases=a }
                    }
                }
            }
        }.navigationTitle("画师别名").disabled(store.busy)
    }
    private func checkName() async {
        guard let word=try? DanAPI.word(from),word.count>=2 else { notice="请填写至少两个字符的标签";return }
        searching=true
        defer { searching=false }
        let options=store.settings.dOptions
        guard options.enabled else { return }
        results=[]
        do {
            let rows=try await DanAPI().search(String(word.prefix(max(2,word.count-2))),kind:.artist,options:options)
            guard store.settings.dOptions==options,(try? DanAPI.word(from))==word else { return }
            results=Array(Set(rows.tags.map(\.name))).sorted()
            notice=results.isEmpty ? "未找到对应前缀，可手动填写":"点选只会填入候选名"
        } catch { notice="D 站查证未完成，没有变更映射" }
    }
}

struct FusionPaste:View {
    @ObservedObject var store:StudioStore
    @Environment(\.dismiss) private var dismiss
    @State private var raw=""
    @State private var error=""
    @State private var parsed=[FusionNames.Pick]()
    var body:some View {
        NavigationStack {
            Form {
                Section("粘贴纯画师串") {
                    TextEditor(text:$raw).frame(minHeight:112).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .onChange(of:raw) { _,_ in parsed=[]; error="" }
                    Text("仅粘贴画师名和权重，以逗号或换行分隔。支持 1.2::viov_0::、artist:viov 0。负数将按绝对值加入负面提示词。").font(.footnote)
                    Button("解析并预览") {
                        let rows=FusionNames.parse(raw,aliases:store.settings.evo.aliases ?? [:],userList:true)
                        let count=raw.components(separatedBy:CharacterSet(charactersIn:",，\n")).filter{ !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }.count
                        guard raw.count<=20000,count==rows.count,rows.contains(where:{$0.weight>0}),rows.count<=16 else { error="请检查名称、权重和人数。最多 16 位，至少一位正向画师。";return }
                        guard Set(rows.map(\.tag)).count==rows.count else { error="存在同名、别名重复或正负冲突，请合并后再试";return }
                        error="";parsed=rows
                    }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                if !parsed.isEmpty {
                    Section("确认名单") {
                        ForEach(parsed) { p in
                            LabeledContent(p.tag,value:String(format:"%+.2f",p.weight))
                        }
                        Button("保存为可编辑配方") {
                            do { try save(); dismiss() } catch { self.error=error.localizedDescription }
                        }.disabled(store.busy)
                    }
                }
            }.navigationTitle("导入画师串").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
    private func save() throws {
        var library=store.state.artists,weights=[ArtistWeight]()
        for p in parsed where p.weight>0 {
            let existing=library.first { PromptBuilder.artistKey($0.tag)==PromptBuilder.artistKey(p.tag) }
            let item=existing ?? ArtistRecord(tag:p.tag,source:"本机导入",evidence:p.rendered,note:"用户确认画师串")
            if existing==nil { library.append(item) }
            weights.append(ArtistWeight(id:item.id,weight:p.weight,source:"本机导入",outputTag:FusionNames.output(p.tag,format:store.settings.evo.nameFormat)))
        }
        var draft=Recipe(name:"导入融合 · \(weights.count) 位",artists:weights,scene:"",style:"",
                         negative:parsed.filter{$0.weight<0}.map(\.rendered).joined(separator:", "),analysis:"手动导入，待补充画面 TAG")
        draft.targetImageModel=store.settings.naiModel
        _=try PromptBuilder.build(draft,library:library)
        store.state.artists=library
        try store.addRecipe(draft)
    }
}

struct FusionJournal:View {
    @ObservedObject var store:StudioStore
    @State private var remote=[FusionTrial]()
    @State private var note=""
    private var images:[TestImage] {
        store.state.images.filter { $0.settings.naiModel==store.settings.naiModel && $0.usableForAnalysis && $0.fusionReview?.valid==true && $0.origin?.optedOut != true && $0.excludeFromLearning != true }
    }
    var body:some View {
        List {
            Section("本机 · "+store.settings.naiLabel) {
                if images.isEmpty { Text("完成十二维复盘后会在这里显示组合和变化。").foregroundStyle(.secondary) }
                ForEach(images) { item in
                    if let r=item.fusionReview {
                        DisclosureGroup(item.recipe.name+" · "+r.summary) {
                            Text(r.detail).font(.footnote)
                            Text(item.prompt).font(.caption).textSelection(.enabled)
                            Button("选用此配方") {
                                if store.state.recipes.contains(where:{$0.id==item.recipe.id}) { store.currentRecipeID=item.recipe.id }
                                else { var copy=item.recipe; copy.id=UUID();do { try store.addRecipe(copy) } catch { note=error.localizedDescription } }
                            }
                        }
                    }
                }
            }
            Section("已绑定的私有学习库") {
                Button("查看当前底模的最近记录") { Task { await update(nil) } }
                if !note.isEmpty { Text(note).font(.footnote) }
                ForEach(remote) { item in
                    Text(item.note).font(.footnote).swipeActions {
                        Button("删除",role:.destructive) { Task { await update(item.id) } }
                    }
                }
            }
        }.navigationTitle("融合经验").disabled(store.busy)
    }
    private func update(_ id:UUID?) async {
        guard let cfg=store.settings.inference,let key=store.learning.bound,store.learning.enabled,cfg.preferences.sync,!store.learning.skip else { note="请先启用并绑定学习同步，且本次允许使用记忆";return }
        let model=store.settings.naiModel
        do {
            if let id { _=try await FusionExchange(op:"remove",store_id:key,model:model,id:id).send(cfg) }
            let list=try await FusionExchange(op:"read",store_id:key,model:model).send(cfg)
            guard cfg==store.settings.inference,key==store.learning.bound,model==store.settings.naiModel else { return }
            remote=list;note="共读取 \(list.count) 条，左滑可删除服务器记录"
        } catch { note="读取失败，请检查私有服务器是否支持 fusion-v1" }
    }
}

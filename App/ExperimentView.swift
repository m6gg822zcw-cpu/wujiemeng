import SwiftUI

struct PrecisionBar:View {
    @ObservedObject var store:StudioStore
    @State private var custom=false
    private var cap:String {
        let s=store.settings
        var n=LabRun.batch(s)
        if s.maxImages>=0 { n=min(n,s.maxImages) }
        if s.maxRounds>0 { n=min(n,s.maxRounds) }
        return n==Int.max ? "不限":"\(n) 张"
    }
    var body:some View {
        VStack(spacing:8) {
            HStack {
                Menu {
                    Button("V5 Full"){ store.settings.naiModel=Settings.full5 }
                    Button("V4.5 Full"){ store.settings.naiModel="nai-diffusion-4-5-full" }
                    Button("V4.5 Curated"){ store.settings.naiModel="nai-diffusion-4-5-curated" }
                    Button("V4 Full"){ store.settings.naiModel="nai-diffusion-4-full" }
                    Button("V4 Curated Preview"){ store.settings.naiModel="nai-diffusion-4-curated-preview" }
                } label:{ Label(store.settings.naiLabel,systemImage:"photo.badge.sparkles") }
                Spacer()
                Button("每批上限 · "+cap){custom=true}
            }.font(.subheadline)
            if !store.newDirector {BenchSettings(store:store)}
            Picker("复现精度",selection:Binding(get:{store.settings.evo.mode},set:{
                store.settings.evo.mode=$0
                store.settings.labLimit=nil
            })) {
                Text("快速").tag(Exploration.eco)
                Text("标准").tag(Exploration.standard)
                Text("精细").tag(Exploration.maximum)
            }.pickerStyle(.segmented)
        }.disabled(store.busy)
        .sheet(isPresented:$custom) {
            NavigationStack {
                Form {
                    Section("每批实测") {
                        Stepper("自定义 · \(max(1,min(100,LabRun.batch(store.settings)))) 张",value:Binding(get:{
                            max(1,min(100,LabRun.batch(store.settings)))
                        },set:{store.settings.labLimit=$0}),in:1...100)
                        Button("按精度设置"){ store.settings.labLimit=nil }
                        Button("不限制本批张数"){ store.settings.labLimit = -1 }
                        Text("默认每批快速 6 张、标准 16 张、精细 32 张。按实际生成次数计费。全局轮数和生图上限仍有效。").font(.footnote)
                    }
                    Section("模型用量") {
                        if store.newDirector {
                            Text("每轮对比原图和实测图，再决定是否调整、检索或复测。模型请求和生图分别计费，可在「决策设置」查看上限。").font(.footnote)
                        } else if store.settings.evo.stylePlugin ?? true {
                            Toggle("用视觉模型核对局部",isOn:Binding(get:{store.settings.evo.planStyle ?? true},set:{store.settings.evo.planStyle=$0}))
                        }
                        if !store.newDirector {
                            Text("快速档也可进行原图观察、局部分类和疑难复核。关闭局部核对可省去这三步。内容解析、选图和测图复盘另计。跨主体测图包含在本批张数内。").font(.footnote)
                        }
                        Text("任务结束后，操作记录会分列主模型、协作模型、NAI 提交和缓存命中次数。").font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("本机记录画师与负面词调试效果",isOn:$store.settings.evo.track)
                    Text("至少两张不同原图的同类试验才会用于新任务。已排除学习的任务不会写入。").font(.caption)
                }.navigationTitle("精度与用量")
                    .toolbar { Button("完成"){custom=false} }
            }.presentationDetents([.medium,.large])
        }
    }
}

struct SourceLibrary:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var agent:AgentEngine
    enum Destination:Int,Identifiable {
        case index,huapi,dan,settings,inference,vision
        var id:Int { rawValue }
    }
    @State private var destination:Destination?
    private var catalogue:some View {
        VStack(alignment:.leading,spacing:12) {
            DreamHeading(title:"资料库",detail:"按画法查找")
            Text("画法与画师").font(.headline)
            DreamEntry(title:"视觉研习",symbol:"viewfinder",value:"画法档案与模型盲测") {
                destination = .vision
            }.accessibilityIdentifier("vision-center")
            DreamEntry(title:"双库检索",symbol:"magnifyingglass",value:"技法、画师与作品量") {
                destination = .index
            }.accessibilityIdentifier("library-index")
            DreamEntry(title:"画皮资料",symbol:"paintpalette",value:"画师串与原始参数") { destination = .huapi }
            DreamEntry(title:"D 站画师与标签",symbol:"photo.stack") { destination = .dan }.disabled(store.busy)
        }
    }
    private var sources:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("检索与分析").font(.headline)
            if store.newDirector {
                Text("自主决策 · "+(store.settings.directorCanSearch ? "按需检索法典":"法典检索已关闭")).font(.footnote).foregroundStyle(Theme.cyan)
            } else { ArtistModePicker(store:store) }
            DreamEntry(title:"来源与进阶参数",symbol:"slider.horizontal.3",value:store.settings.evo.mode.title) {
                destination = .settings
            }.disabled(store.busy)
            DreamEntry(title:"私有服务反推",symbol:"server.rack",value:store.reference==nil ? "先上传原图":"") {
                destination = .inference
            }.disabled(store.busy || store.reference==nil)
        }
    }
    @ViewBuilder private func page(_ item:Destination)->some View {
        switch item {
        case .index:
            NavigationStack {
                StyleLookupView().toolbar {
                    ToolbarItem(placement:.confirmationAction) { Button("完成"){destination=nil} }
                }
            }
        case .huapi: HuaPiBrowser(store:store,agent:agent)
        case .dan: DanSheet(store:store)
        case .vision: VisionCenter(store:store,agent:agent)
        case .inference: InferenceResultView(agent:agent,store:store)
        case .settings:
            NavigationStack {
                EvolutionView(store:store,learning:store.learning).toolbar {
                    ToolbarItem(placement:.confirmationAction) { Button("完成"){destination=nil} }
                }
            }
        }
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                catalogue
                Divider()
                sources
                Divider()
                LocalTrialHistory(store:store)
            }.padding(20).frame(maxWidth:820)
        }.sheet(item:$destination) { item in page(item) }
    }
}

private struct LocalTrialHistory:View {
    @ObservedObject var store:StudioStore
    @State private var confirmClear=false
    private var history:[TrialMemory] { store.state.localTrials ?? [] }
    private var negativeCount:Int {store.state.negativeEffects?.count ?? 0}
    private func row(_ item:TrialMemory)->some View {
        let status:String=item.accepted ? "保留":"回退"
        return VStack(alignment:.leading) {
            Text(item.change).font(.subheadline)
            Text("\(item.feature) · \(item.delta) 分 · \(status)").font(.caption).foregroundStyle(.secondary)
        }
    }
    private var tracking:Binding<Bool> {
        Binding(get:{store.settings.evo.track},set:{store.settings.evo.track=$0})
    }
    var body:some View {
        DisclosureGroup("本机单项试验 · \(history.count + negativeCount + (store.state.formulaEffects?.count ?? 0)) 条") {
            VStack(alignment:.leading,spacing:10) {
                Toggle("记录画师与负面词调试效果",isOn:tracking).disabled(store.busy)
                ForEach(0..<min(30,history.count),id:\.self) { index in
                    if history.indices.contains(index) { row(history[index]) }
                }
                FormulaHistory(rows:store.state.formulaEffects ?? [])
                Text("负面词对照 \(negativeCount) 条 · 同底模、画法、画师和原负面词下，至少两张不同原图结果一致才调整顺序，三张及以上全部倒退时跳过该词。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("清除本机单项记录",role:.destructive){confirmClear=true}.disabled(store.busy)
            }.padding(.vertical,8)
        }
        .confirmationDialog("清除所有本机单项试验记录？",isPresented:$confirmClear) {
            Button("清除",role:.destructive){store.state.localTrials=nil;store.state.formulaEffects=nil;store.state.negativeEffects=nil;store.save()}
        }
    }
}

private struct ComparisonPhoto:View {
    let reference:UIImage?
    let test:TestImage?
    let index:Int
    let size:Int
    var body:some View {
        Group {
            if index==0,let reference {
                Image(uiImage:reference).resizable().scaledToFit()
            } else if let test {
                GalleryImage(name:test.file,limit:size)
            } else { Image(systemName:"photo").foregroundStyle(.secondary) }
        }
    }
}

private struct MagnifiedTrial:View {
    let reference:UIImage?
    let test:TestImage?
    let index:Int
    @State private var scale:CGFloat=1
    @State private var previous:CGFloat=1
    var body:some View {
        GeometryReader { frame in
            ScrollView([.horizontal,.vertical],showsIndicators:false) {
                ComparisonPhoto(reference:reference,test:test,index:index,size:2048)
                    .frame(width:frame.size.width*scale,height:frame.size.height*scale)
            }.scrollDisabled(scale<=1)
                .simultaneousGesture(MagnificationGesture().onChanged { value in
                    scale=max(1,min(previous*value,5))
                }.onEnded { _ in previous=scale })
                .onTapGesture(count:2) { scale=scale>1 ? 1:2;previous=scale }
        }
    }
}

struct ExperimentPanel:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var agent:AgentEngine
    let run:LabRun
    @State private var zoom=false
    @State private var page=0
    @State private var retry=false
    @State private var manual=false
    private var best:TestImage? { store.labImage(run.best) }
    private var current:TestImage? { store.labImage(run.current) }
    private var peak:TestImage? { store.labImage(run.highestSingle) }
    private var captions:[String] {
        let confirmed=best?.trial?.confirmation
        if confirmed != nil,confirmed==run.current,let peak,peak.id != run.best {
            return ["原图","单张最高","通过首图","第二种子"]
        }
        return ["原图","历史最佳","本轮"]
    }
    private func test(_ index:Int)->TestImage? {
        if captions.count==4 {return index==1 ? peak:index==2 ? best:current}
        return index==1 ? best:current
    }
    private var strip:some View {
        HStack(alignment:.top,spacing:8) {
            ForEach(captions.indices,id:\.self) { i in
                Button { page=i;zoom=true } label: {
                    VStack(spacing:5) {
                        ComparisonPhoto(reference:store.reference,test:test(i),index:i,size:450)
                            .frame(maxWidth:.infinity).frame(height:126)
                            .background(Theme.panel,in:RoundedRectangle(cornerRadius:10))
                        Text(captions[i]).font(.caption.bold()).foregroundStyle(i==1 ? Theme.cyan:Theme.ink)
                        if i==0 { Text("内容 / 画风").font(.caption2).foregroundStyle(.secondary) }
                        else if let grade=test(i)?.trial?.grade {
                            Text("\(grade.structure) / \(grade.match)").font(.caption.monospacedDigit())
                            if captions.count==4 { Text(grade.weak).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }.buttonStyle(.plain).disabled(i != 0 && test(i)==nil)
            }
        }
        .fullScreenCover(isPresented:$zoom) {
            NavigationStack {
                TabView(selection:$page) {
                    ForEach(captions.indices,id:\.self) { i in
                        MagnifiedTrial(reference:store.reference,test:test(i),index:i).tag(i)
                    }
                }.tabViewStyle(.page).navigationTitle(captions.indices.contains(page) ? captions[page]:"实测对照").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成"){zoom=false} }
            }.preferredColorScheme(.dark)
        }
    }
    private var resumeTitle:String {
        if run.hasSavedReview {return "仅复盘已存图"}
        if run.repair.waiting && run.pending==nil && !run.frozen {return "重新规划"}
        return "继续实测"
    }
    @ViewBuilder private var controls:some View {
        if !store.busy && !run.finished {
            if run.needsRollback==true {
                Label("关键图已删除，请在下方历史中回退。没有可用轮次时请新建试验。",systemImage:"exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else if run.blocked {
                Text("任务 "+run.shortTaskName+" · 请先在服务端核对扣费及出图记录。").font(.caption)
                if run.bench?.blocked==true {
                    Button("略过未确认的独立样图，保留原任务") {
                        var next=run
                        if let ticket=next.bench?.pending {
                            next.bench?.finish(ticket,nil,"上次结果未确认，已跳过")
                            next.status="已跳过独立样图 · 等待手动继续"
                            store.checkpoint(next)
                        }
                    }
                }
                Button("核对上次请求并决定是否重试"){retry=true}
                    .confirmationDialog("上次生图可能已扣费。确认再次提交同一张？",isPresented:$retry) {
                        Button("确认重新提交") {
                            var next=run
                            if next.bench?.blocked==true {
                                next.bench?.pending?.sent=false
                            } else {
                                if let key=next.pending?.key { next.keys.remove(key) }
                                next.pending?.sent=false
                                next.pending?.explicitRetry=true
                            }
                            store.checkpoint(next)
                            agent.start(progressive:true,resume:true)
                        }
                    }
            } else {
                HStack {
                    Button(resumeTitle) {
                        if run.repair.waiting {
                            var copy=run
                            copy.prepareReplan()
                            store.checkpoint(copy)
                        }
                        agent.start(progressive:true,resume:true,reviewOnly:run.hasSavedReview)
                    }
                        .buttonStyle(.borderedProminent).foregroundStyle(Theme.paper)
                    if run.usesDirector {
                        if let best,!best.recipe.artists.isEmpty,run.pending==nil {
                            Button("锁定画师"){manual=true}.buttonStyle(.bordered)
                        }
                    } else if !run.hasSavedReview {
                        Button("手动调整"){manual=true}.buttonStyle(.bordered)
                    }
                    if best != nil && !run.hasSavedReview {
                        Button("结束并保存") {
                            do {
                                try store.saveWinner(run)
                                var done=run
                                done.finished=true
                                done.status="已保存当前最佳 · 手动结束"
                                done.next=""
                                done.pending=nil
                                store.checkpoint(done)
                            } catch { store.notice=error.localizedDescription }
                        }
                    }
                }.font(.subheadline)
            }
        }
    }
    private var timeline:some View {
        DisclosureGroup("试验历史与回退 · \(run.history.count)") {
            LazyVStack(alignment:.leading,spacing:12) {
                ForEach(Array(run.history.reversed()),id:\.self) { id in
                    if let test=store.labImage(id),let trial=test.trial {
                        HStack {
                            GalleryImage(name:test.file,limit:170).frame(width:44,height:64)
                            VStack(alignment:.leading,spacing:3) {
                                Text(run.usesDirector ? "第 \(run.directorIndex(id) ?? 0) 轮 · "+trial.label:trial.label).font(.subheadline)
                                Text(test.id==run.best ? "当前最佳":trial.kind=="confirm" ? "独立复测":trial.kept ? "曾保留":"已回退")
                                    .font(.caption).foregroundStyle(Theme.cyan)
                                Text("内容 \(trial.grade.structure) · 画风 \(trial.grade.match)").font(.caption)
                            }
                            Spacer()
                            if trial.kept && (test.id != run.best || store.prompt != test.prompt || store.recipe?.negative != test.negative || store.recipe?.parameters != test.recipe.parameters) && !run.blocked && !run.hasSavedReview {
                                Button("回到此轮"){ restore(test,trial) }.font(.caption).disabled(store.busy)
                            }
                        }
                    }
                }
            }.padding(.vertical,8)
        }
    }
    private func restore(_ test:TestImage,_ report:TrialResult) {
        guard report.run==run.id,report.kept,report.grade.valid,test.recipe.id==run.id,
              test.proofReference==run.reference,test.usableForAnalysis,
              FileManager.default.fileExists(atPath:Disk.imageURL(test.file).path) else {
            store.notice="这轮试验的图片缺失或不匹配，请选择其他轮次。"
            return
        }
        var next=run
        if next.usesDirector {
            do { _=try store.directorTrial(test.id,run:run,settings:store.settings) }
            catch { store.notice=error.localizedDescription;return }
            next.director?.decision=nil
            next.director?.cursor=test.id
            next.director?.feedback=""
            next.director?.add(DirectorEvent(round:run.directorIndex(test.id) ?? 0,action:"手动回退",
                difference:report.grade.reason,reason:"已选择这张实测图作为继续调整的起点。",
                change:report.label,image:test.id))
        }
        next.workingID=nil
        next.branches=nil
        next.needsRollback=nil
        if next.usesStyleFirst {
            if test.recipe.style.isEmpty {next.styleAnchor=nil}
            else if let root=run.history.compactMap({store.labImage($0)}).last(where:{
                $0.trial?.kind=="styleBase" && $0.recipe.style==test.recipe.style && $0.trial?.grade.ready==true
            }) {next.styleAnchor=root.id}
            else {store.notice="纯画风词对照图已移除，请选择内容基准或新建任务";return}
        }
        next.best=test.id
        next.current=test.id
        next.pending=nil
        next.scene=test.recipe.scene
        next.activeSeed=test.seed
        next.recovery=nil
        next.refining=nil
        next.contentProgress=report.grade.ready ? "已锁定构图":"待校准"
        next.frozen=report.grade.ready
        next.finished=false
        next.misses=0
        next.locked.formIntersection(Set(test.recipe.artists.map(\.id)))
        next.detail=report.grade.reason
        next.status="已恢复 · "+report.label
        next.next="从此轮继续"
        do { try store.saveWinner(next);store.checkpoint(next) }
        catch { store.notice=error.localizedDescription }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text(run.finished ? "复现记录":run.usesDirector ? "自主复现":run.frozen ? "画风微调":"内容校准").font(.headline)
                Spacer()
                Text("累计 \(run.tries) 次提交").font(.caption).foregroundStyle(.secondary)
            }
            if run.hasSavedReview {
                Text("已保存待评图片。仅复盘会调用评分模型，不会提交新的生图。").font(.caption).foregroundStyle(Theme.cyan)
            }
            strip
            if run.usesDirector {
                DirectorMonitor(store:store,agent:agent,run:run)
            } else {
                WorkflowProgress(agent:agent,run:run)
            }
            if !run.usesDirector && run.usesStyleFirst {
                if let root=store.labImage(run.styleAnchor),let grade=root.trial?.grade {
                    DisclosureGroup("纯画风词 \(grade.match) 分 · 最佳配方 \(best?.recipe.artists.count ?? 0) 位画师") {
                        ComparisonPhoto(reference:nil,test:root,index:1,size:640)
                            .frame(height:180)
                        Text(root.recipe.style).textSelection(.enabled)
                        Text(grade.reason).foregroundStyle(.secondary)
                    }.font(.footnote)
                } else {
                    Text("画风词优先 · 完成画风对照后逐位测试画师").font(.caption).foregroundStyle(Theme.cyan)
                }
            }
            if let board=run.bench {BenchDetails(store:store,run:run,board:board)}
            Text(run.status).font(.subheadline.bold()).foregroundStyle(Theme.cyan)
            if !run.detail.isEmpty && (!run.usesDirector || run.director?.events.last?.difference != run.detail) {
                Text(run.detail).font(.footnote).foregroundStyle(.secondary)
            }
            if !run.next.isEmpty { Text(run.next).font(.footnote).foregroundStyle(Theme.violet) }
            controls
            FormulaTrialSummary(store:store,run:run)
            if let id=run.workingID,let branch=run.branches?[id],let source=run.sources.first(where:{$0.id==id}) {
                Text("当前配方 · "+source.title+" · 微调 \(branch.editsTried.count) 次").font(.caption)
                if let current,current.review.contains("同配方画风") {
                    Text(current.review).font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let grade=current?.trial?.grade {
                DisclosureGroup("本轮逐项评分") {
                    scoreRows(LabGrade.contentAxes,grade.content)
                    Divider()
                    scoreRows(LabGrade.axes,grade.style)
                }
            }
            if !run.features.isEmpty {
                DisclosureGroup("主辅画法与检索依据") {
                    Text(run.features).font(.footnote).textSelection(.enabled)
                    ForEach(run.options.prefix(5)) { artist in
                        Text(artist.tag+" · "+artist.evidence).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            timeline
            Divider()
        }.font(.subheadline)
            .sheet(isPresented:$manual){TrialEditor(store:store,run:run)}
    }
    private func scoreRows(_ names:[String],_ values:[Int])->some View {
        ForEach(Array(zip(names,values)),id:\.0) { name,value in
            if value>=0 {
                HStack {
                    Text(name).frame(width:70,alignment:.leading)
                    ProgressView(value:Double(value),total:100).tint(Theme.cyan)
                    Text(String(value)).monospacedDigit().frame(width:30)
                }.font(.caption)
            }
        }
    }
}

private struct TrialEditor:View {
    @ObservedObject var store:StudioStore
    let run:LabRun
    @Environment(\.dismiss) private var dismiss
    @State private var remove=""
    @State private var add=""
    @State private var problem=""
    private var best:TestImage? { store.labImage(run.best) }
    var body:some View {
        NavigationStack {
            Form {
                Section("当前编辑基底与参数") {
                    if run.best != nil && run.current != run.best {
                        Text("在历史最佳的内容词上修改，当前图的独有词不在此列。").font(.caption)
                    }
                    Text(run.scene).textSelection(.enabled)
                    if let params=best?.recipe.parameters { Text(params.summary).font(.caption) }
                }
                if run.frozen || run.usesDirector,let best {
                    Section("锁定画师") {
                        ForEach(best.recipe.artists) { artist in
                            let title=store.state.artists.first(where:{$0.id==artist.id})?.tag ?? "画师"
                            Button {
                                var copy=run
                                if !copy.locked.insert(artist.id).inserted { copy.locked.remove(artist.id) }
                                if copy.usesDirector {
                                    guard run.pending==nil else {return}
                                    copy.director?.decision=nil
                                    copy.director?.cursor=best.id
                                    copy.next="继续后按新锁定项重新决策"
                                }
                                copy.pending=nil
                                store.checkpoint(copy)
                                dismiss()
                            } label:{Label(title,systemImage:run.locked.contains(artist.id) ? "lock.fill":"lock.open")}
                        }
                    }
                    if run.usesDirector {
                        Text("锁定画师会同时保留其位置和权重。继续实测时，模型可以调整其他画师。").font(.footnote)
                    } else {
                        Section("指定下一轮 · 每次一项") {
                            let choices=run.usesStyleFirst ? store.styleAlternatives(run):LabCompiler.choices(run,best:best.recipe,library:store.state.artists+run.options,precision:store.settings.evo.mode)
                            ForEach(choices,id:\.key) { step in Button(step.label){queue(step)} }
                            if choices.isEmpty { Text("先继续实测，让模型检索候选。") }
                        }
                    }
                } else if !run.usesDirector {
                    Section("修正一项内容") {
                        TextField("原标签，新增时留空",text:$remove)
                        TextField("新标签，删除时留空",text:$add)
                        Button("加入下一轮"){
                            do {
                                let artists=Set(store.state.artists.map{StyleFilter.core(PromptBuilder.artistKey($0.tag))})
                                guard let text=LabCompiler.corrected(scene:run.scene,remove:remove,add:add,artists:artists) else {
                                    throw StudioError("请检查原词并填写一项有效英文内容标签")
                                }
                                var recipe=LabCompiler.base(run,settings:store.settings)
                                if let base=store.labImage(run.best ?? run.current) {
                                    recipe.negative=base.negative
                                    guard !NegativeExperiment.newConflict(negative:base.negative,from:base.prompt,to:text) else {
                                        throw StudioError("新内容与已有负面词冲突，请更换内容词")
                                    }
                                }
                                recipe.scene=text
                                let step=try LabStep.make(recipe,"手动修正 · "+remove+" → "+add,"content",store.state.artists)
                                guard !run.keys.contains(step.key) else { throw StudioError("本轮已试过相同内容") }
                                queue(step)
                            } catch {problem=error.localizedDescription}
                        }
                    }
                }
                if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            }.navigationTitle(run.usesDirector ? "锁定画师":"手动调整").toolbar { Button("取消"){dismiss()} }
        }
    }
    private func queue(_ step:LabStep) {
        var copy=run
        copy.pending=step
        copy.repair.waiting=false
        copy.next=step.label
        copy.status="已排入下一轮 · 点击继续实测"
        store.checkpoint(copy)
        dismiss()
    }
}


struct ContinueOptimization:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var agent:AgentEngine
    let draft:Recipe
    let restored:()->Void
    @State private var adjusting=false
    @State private var restoring=false
    private var saved:LabRun? {store.state.progress(for:draft.id)}
    private var hasTrials:Bool { store.state.images.contains{$0.trial?.run==draft.id} }
    private var exact:Bool {
        let method=saved?.strategy ?? store.settings.reproduction ?? .progressive
        return method == .exact && saved?.pending==nil &&
            (draft.formula != nil || !draft.style.isEmpty || !draft.artists.isEmpty)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            if let saved,store.matchingLab==nil || store.reference==nil {
                Text(draft.name+" · 已保存 \(saved.history.count) 轮，当前原图、目标或生成参数已更改。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("恢复原任务设置"){restoring=true}.buttonStyle(.bordered)
                    .confirmationDialog("恢复这份配方的原图、目标、底模和参数？保留当前连接与用量上限，本次不会生图。",isPresented:$restoring) {
                        Button("恢复原任务设置") {
                            Task {
                                do {try await store.restoreLabInputs(saved);restored()}
                                catch {store.notice=error.localizedDescription}
                            }
                        }
                    }
            } else if let saved,saved.blocked || saved.hasSavedReview || saved.needsRollback==true {
                Text("请在上方试验记录处理当前任务 · "+saved.recoveryLabel).font(.caption).foregroundStyle(Theme.cyan)
            } else if store.reference != nil && saved==nil && !hasTrials {
                Text("这份配方没有实测进度。可指定为新任务基底，再点击开始反推。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("设为新任务基底 · "+draft.name) {
                    guard let item=StyleFormula.saved(draft,library:store.state.artists,model:store.settings.naiModel) else {
                        store.notice="请先选择与当前底模一致的配方";return
                    }
                    store.preferredFormula=item
                }.buttonStyle(.bordered)
            } else {
                if let saved {
                    Text("沿用 \(saved.history.count) 轮记录 · "+(saved.pending?.image != nil ? "优先复盘已生成图":saved.usesDirector ? "继续由模型自主决策":saved.frozen ? "保留构图和历史最佳配方":"接着校正内容与构图"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    if exact && store.reference != nil {adjusting=true}
                    else {agent.start(optimizingCurrent:true)}
                } label: {
                    Label("继续优化 · "+draft.name,systemImage:"slider.horizontal.3")
                }.buttonStyle(.bordered).accessibilityIdentifier("resume-recipe")
                .confirmationDialog("原方复现已锁定。保留原文和实测记录，允许在历史最佳配方上逐项微调？",isPresented:$adjusting) {
                    Button("转为渐进微调并继续"){agent.start(optimizingCurrent:true,allowAdjustment:true)}
                }
            }
        }
    }
}

struct UnfinishedLabPicker:View {
    @ObservedObject var store:StudioStore
    let restored:()->Void
    @State private var open=false
    @State private var problem=""
    private var tasks:[LabRun] {store.state.unfinishedLabs}
    var body:some View {
        if !tasks.isEmpty {
            Button {problem="";open=true} label:{
                HStack {
                    Label("未完成任务 · \(tasks.count)",systemImage:"clock.arrow.circlepath")
                    Spacer()
                    if let urgent=tasks.first(where:{$0.blocked || $0.hasSavedReview}) {
                        Text(urgent.blocked ? "待核对请求":"有图待复盘").font(.caption).foregroundStyle(.orange)
                    }
                    Image(systemName:"chevron.right")
                }
            }.font(.subheadline).accessibilityIdentifier("unfinished-labs")
                .sheet(isPresented:$open) {
                    NavigationStack {
                        List {
                            Text("打开会恢复原图、目标、底模和参数，保留当前连接和预算。不会提交生图。").font(.footnote).foregroundStyle(.secondary)
                            ForEach(tasks,id:\.id) { task in
                                Button {load(task)} label:{
                                    HStack(alignment:.top) {
                                        if let shot=store.labImage(task.pending?.image ?? task.bench?.pending?.image ?? task.current) {
                                            GalleryImage(name:shot.file,limit:200).frame(width:56,height:74)
                                        }
                                        VStack(alignment:.leading,spacing:4) {
                                            Text(task.shortTaskName).font(.subheadline.bold()).foregroundStyle(Theme.ink)
                                            Text(task.recoveryLabel).foregroundStyle(task.blocked ? Color.orange:Theme.cyan)
                                            Text("提交 \(task.tries) 张 · 已评 \(task.history.count) 轮").foregroundStyle(.secondary)
                                            Text(task.status).lineLimit(2).foregroundStyle(.secondary)
                                        }.font(.caption)
                                    }
                                }.disabled(store.busy)
                            }
                        }.navigationTitle("未完成任务")
                            .toolbar {Button("关闭"){open=false}}
                            .alert("未能恢复任务",isPresented:Binding(get:{!problem.isEmpty},set:{if !$0 {problem=""}})) {
                                Button("知道了"){problem=""}
                            } message:{Text(problem)}
                    }
                }
        }
    }
    private func load(_ task:LabRun) {
        Task {
            do {try await store.restoreLabInputs(task);restored();open=false}
            catch {problem=error.localizedDescription}
        }
    }
}

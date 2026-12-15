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
            BenchSettings(store:store)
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
                    Toggle("本机记录画师调试效果",isOn:$store.settings.evo.track)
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
            ArtistModePicker(store:store)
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
        DisclosureGroup("本机单项试验 · \(history.count) 条") {
            VStack(alignment:.leading,spacing:10) {
                Toggle("记录画师调试效果",isOn:tracking).disabled(store.busy)
                ForEach(0..<min(30,history.count),id:\.self) { index in
                    if history.indices.contains(index) { row(history[index]) }
                }
                FormulaHistory(rows:store.state.formulaEffects ?? [])
                Button("清除本机单项记录",role:.destructive){confirmClear=true}.disabled(store.busy)
            }.padding(.vertical,8)
        }
        .confirmationDialog("清除所有本机单项试验记录？",isPresented:$confirmClear) {
            Button("清除",role:.destructive){store.state.localTrials=nil;store.state.formulaEffects=nil;store.save()}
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
    private let captions=["原图","历史最佳","本轮"]
    private var best:TestImage? { store.labImage(run.best) }
    private var current:TestImage? { store.labImage(run.current) }
    private func test(_ index:Int)->TestImage? { index==1 ? best:current }
    private var strip:some View {
        HStack(alignment:.top,spacing:8) {
            ForEach(0..<3,id:\.self) { i in
                Button { page=i;zoom=true } label: {
                    VStack(spacing:5) {
                        ComparisonPhoto(reference:store.reference,test:test(i),index:i,size:450)
                            .frame(maxWidth:.infinity).frame(height:126)
                            .background(Theme.panel,in:RoundedRectangle(cornerRadius:10))
                        Text(captions[i]).font(.caption.bold()).foregroundStyle(i==1 ? Theme.cyan:Theme.ink)
                        if i==0 { Text("内容 / 画风").font(.caption2).foregroundStyle(.secondary) }
                        else if let grade=test(i)?.trial?.grade {
                            Text("\(grade.structure) / \(grade.match)").font(.caption.monospacedDigit())
                        }
                    }
                }.buttonStyle(.plain).disabled(i != 0 && test(i)==nil)
            }
        }
        .fullScreenCover(isPresented:$zoom) {
            NavigationStack {
                TabView(selection:$page) {
                    ForEach(0..<3,id:\.self) { i in
                        MagnifiedTrial(reference:store.reference,test:test(i),index:i).tag(i)
                    }
                }.tabViewStyle(.page).navigationTitle(captions[page]).navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成"){zoom=false} }
            }.preferredColorScheme(.dark)
        }
    }
    private var resumeTitle:String {
        if run.pending?.image != nil {return "继续复盘"}
        if run.repair.waiting && run.pending==nil && !run.frozen {return "重新规划"}
        return "继续实测"
    }
    @ViewBuilder private var controls:some View {
        if !store.busy && !run.finished {
            if run.blocked {
                if run.bench?.blocked==true {
                    Button("略过未确认的独立样图，继续原任务") {
                        var next=run
                        if let ticket=next.bench?.pending {
                            next.bench?.finish(ticket,nil,"上次结果未确认，已跳过")
                            store.checkpoint(next)
                            agent.start(progressive:true,resume:true)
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
                        agent.start(progressive:true,resume:true)
                    }
                        .buttonStyle(.borderedProminent).foregroundStyle(Theme.paper)
                    if run.pending?.image==nil {
                        Button("手动调整"){manual=true}.buttonStyle(.bordered)
                    }
                    if best != nil {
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
                                Text(trial.label).font(.subheadline)
                                Text(test.id==run.best ? "当前最佳":trial.kind=="confirm" ? "独立复测":trial.kept ? "曾保留":"已回退")
                                    .font(.caption).foregroundStyle(Theme.cyan)
                                Text("内容 \(trial.grade.structure) · 画风 \(trial.grade.match)").font(.caption)
                            }
                            Spacer()
                            if trial.kept && (test.id != run.best || store.prompt != test.prompt || store.recipe?.negative != test.negative || store.recipe?.parameters != test.recipe.parameters) && !run.blocked {
                                Button("回到此轮"){ restore(test,trial) }.font(.caption).disabled(store.busy)
                            }
                        }
                    }
                }
            }.padding(.vertical,8)
        }
    }
    private func restore(_ test:TestImage,_ report:TrialResult) {
        var next=run
        next.workingID=nil
        next.branches=nil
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
                Text(run.finished ? "复现记录":run.frozen ? "画风微调":"内容校准").font(.headline)
                Spacer()
                Text("累计 \(run.tries) 次提交").font(.caption).foregroundStyle(.secondary)
            }
            strip
            WorkflowProgress(agent:agent,run:run)
            if let board=run.bench {BenchDetails(store:store,run:run,board:board)}
            Text(run.status).font(.subheadline.bold()).foregroundStyle(Theme.cyan)
            if !run.detail.isEmpty { Text(run.detail).font(.footnote).foregroundStyle(.secondary) }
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
                if run.frozen,let best {
                    Section("锁定画师") {
                        ForEach(best.recipe.artists) { artist in
                            let title=store.state.artists.first(where:{$0.id==artist.id})?.tag ?? "画师"
                            Button {
                                var copy=run
                                if !copy.locked.insert(artist.id).inserted { copy.locked.remove(artist.id) }
                                copy.pending=nil
                                store.checkpoint(copy)
                                dismiss()
                            } label:{Label(title,systemImage:run.locked.contains(artist.id) ? "lock.fill":"lock.open")}
                        }
                    }
                    Section("指定下一轮 · 每次一项") {
                        let choices=LabCompiler.choices(run,best:best.recipe,library:store.state.artists+run.options,precision:store.settings.evo.mode)
                        ForEach(choices,id:\.key) { step in Button(step.label){queue(step)} }
                        if choices.isEmpty { Text("先继续实测，让模型检索候选。") }
                    }
                } else {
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
                                recipe.scene=text
                                let step=try LabStep.make(recipe,"手动修正 · "+remove+" → "+add,"content",store.state.artists)
                                guard !run.keys.contains(step.key) else { throw StudioError("本轮已试过相同内容") }
                                queue(step)
                            } catch {problem=error.localizedDescription}
                        }
                    }
                }
                if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            }.navigationTitle("手动调整").toolbar { Button("取消"){dismiss()} }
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
                    Text("沿用 \(saved.history.count) 轮记录 · "+(saved.pending?.image != nil ? "优先复盘已生成图":saved.frozen ? "保留构图和历史最佳配方":"接着校正内容与构图"))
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

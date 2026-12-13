import SwiftUI

struct LearningSettings: View {
    @Binding var connection: InferenceConnection
    let health: LearningCapability?
    @State private var consent=false
    private var options: Binding<LearningOptions> {
        Binding(get:{connection.preferences},set:{connection.learning=$0})
    }
    var body: some View {
        Form {
            Section {
                Toggle("持续学习",isOn:Binding(get:{connection.preferences.enabled},set:{ flag in
                    if flag { consent=true } else { options.wrappedValue.enabled=false }
                })).accessibilityIdentifier("learningEnable")
                if connection.preferences.enabled {
                    Picker("默认目标",selection:options.mode) {
                        Text("忠于原图").tag("match")
                        Text("个人审美").tag("taste")
                    }
                    Picker("学习文本预算",selection:options.budget) {
                        Text("极致节省 · 约 200 token").tag(200)
                        Text("均衡学习 · 约 600 token").tag(600)
                    }
                    Toggle("自动保存明确评价",isOn:options.automatic)
                    Toggle("同步待发送评价与撤回",isOn:options.sync)
                }
            } footer: {
                Text("回到上一页点「保存连接」生效。关闭学习会暂停队列。学习只在已有决策中增加少量输入，不会额外调用主模型或生图。单张测图自动调权与手动复测仍可能计费。")
            }
            Section("私有服务") {
                Text(health?.available == true ? "learning-v1 · 服务可用" : "请先测试连接。旧版本可继续反推，升级后支持跨任务检索。")
                Text("学习接口只传测图和配方标识、画师与权重、底模、风格词、参数和图组摘要、偏差与评价。原图和完整配方留在本机。原有反推与对比仍按设置发送图片。")
                Text("重装或更换设备后，可能无法查看原设备的图片。清理临时缓存会保留评价。")
            }.font(.footnote)
        }.navigationTitle("持续学习")
        .alert("允许记录明确评价？",isPresented:$consent) {
            Button("启用学习") { options.wrappedValue.enabled=true }
            Button("取消",role:.cancel) {}
        } message: {
            Text("手机会保留参考图副本。确认评价后，将画师、权重、风格、底模、标识、哈希摘要和评价同步至你的私有服务。学习接口不传原图、完整提示词或 API 密钥。")
        }
    }
}

private struct StyleEditor: View {
    @Binding var styles:[String]
    var body:some View {
        LazyVGrid(columns:[GridItem(.adaptive(minimum:78),spacing:8)],spacing:8) {
            ForEach(LearningRules.styles,id:\.self) { tag in
                let selected=styles.contains(tag)
                Button {
                    if selected { styles.removeAll{$0==tag} }
                    else if styles.count < 12 { styles.append(tag) }
                } label: {
                    Text(LearningRules.label(tag)).font(.callout).frame(maxWidth:.infinity,minHeight:40)
                        .foregroundStyle(selected ? Theme.paper : Theme.ink)
                        .background(selected ? Theme.cyan : Theme.rim.opacity(0.65),in:RoundedRectangle(cornerRadius:11))
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

private struct IssuePicker: View {
    @Binding var issue:String
    var body:some View {
        Picker("主要偏差",selection:$issue) {
            ForEach(LearningRules.issues,id:\.self) { Text(LearningRules.label($0)).tag($0) }
        }
    }
}

struct LearningStrip:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var learning:LearningStore
    @State private var details=false
    @State private var showStyles=false
    @State private var baseline:LearningOrigin?
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Menu {
                    Button("忠于原图") { learning.skip=false;learning.mode="match" }
                    Button("个人审美") { learning.skip=false;learning.mode="taste" }
                    Button("仅本次不用") { learning.skip=true }
                } label: {
                    Label(learning.skip ? "本次不用记忆" : (learning.mode=="match" ? "忠于原图" : "个人审美"),systemImage:"brain")
                }
                Spacer()
                if !learning.items.isEmpty { Button("查看依据") { details=true } }
            }.buttonStyle(.borderless)
            Text(learning.status).font(.footnote).foregroundStyle(.secondary)
            if !learning.skip {
                DisclosureGroup(learning.styles.isEmpty ? "可选画风标签" : learning.styles.map(LearningRules.label).joined(separator:" · "),isExpanded:$showStyles) {
                    StyleEditor(styles:$learning.styles)
                    HStack { IssuePicker(issue:$learning.issue); Spacer() }
                    Text("至少两个共同风格词、同一明确偏差，才可能给出调权方向。").font(.caption).foregroundStyle(.secondary)
                    if learning.origin?.files.count == 1 {
                        Menu("将本次裁切图归入已有原图组") {
                            ForEach(Array(store.state.images.filter{$0.origin?.files.count==1 && $0.settings.naiModel==store.settings.naiModel}.prefix(30))) { image in
                                Button(image.recipe.name+" · "+image.createdAt.formatted()) { baseline=image.origin }
                            }
                        }
                    }
                }.font(.subheadline)
            }
        }.disabled(store.busy)
        .sheet(isPresented:$details) { NavigationStack { ProofList(store:store,learning:learning) } }
        .alert("作为同源裁切图？",isPresented:Binding(get:{baseline != nil},set:{if !$0 {baseline=nil}}),presenting:baseline) { value in
            Button("归为同组") { learning.groupWith(value) }
            Button("取消",role:.cancel) {}
        } message:{ _ in Text("后续测图按同一原图组计算，不增加独立票数。") }
    }
}

private struct ProofList: View {
    @ObservedObject var store:StudioStore
    @ObservedObject var learning:LearningStore
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        List {
            ForEach(learning.items) { item in
                NavigationLink {
                    EvidencePage(item:item,store:store,learning:learning)
                } label: {
                    VStack(alignment:.leading,spacing:6) {
                        Text(item.style_tags.map(LearningRules.label).joined(separator:" · ")).font(.headline)
                        Text(LearningRules.label(item.issue)+" · \(item.support_groups) 组支持 / \(item.oppose_groups) 组反对").font(.subheadline)
                        if let tag=item.artist_tag,let delta=item.delta {
                            Text("可尝试 "+tag+String(format:" %+.2f",delta)).foregroundStyle(Theme.cyan)
                        } else { Text("相似案例 · 不据此改变权重").foregroundStyle(.secondary) }
                    }
                }
            }
        }.navigationTitle("最近依据")
        .toolbar { Button("完成") { dismiss() } }
    }
}

private struct EvidencePage:View {
    let item:LearningItem
    @ObservedObject var store:StudioStore
    @ObservedObject var learning:LearningStore
    @State private var ids:[UUID]=[]
    @State private var note="正在核对有效评价…"
    var body:some View {
        List {
            Text(note).font(.footnote)
            ForEach(ids,id:\.self) { id in
                if let test=store.state.images.first(where:{$0.id==id}) {
                    GalleryImage(name:test.file,limit:640)
                    Text(test.recipe.name)
                } else { Text("本机没有这张测图").foregroundStyle(.secondary) }
            }
        }.navigationTitle("实测记录")
        .task(id:item.id) {
            do {
                let result=try await learning.proof(item)
                ids=Array(result.test_ids.prefix(20))
                note="关联 \(result.event_ids.count) 条脱敏评价"
            } catch { note=error.localizedDescription }
        }
    }
}

struct LearningCenter:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var learning:LearningStore
    @Binding var share:SharePayload?
    @State private var filter=""
    @State private var details=false
    @State private var editing:LearningRow?
    @State private var withdrawing:LearningRow?
    @State private var settings=false
    private var history:[LearningRow] { learning.journal.rows.filter { filter.isEmpty || $0.feedback.target_nai_model==filter } }
    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:16) {
                HStack {
                    Text("学习中心").font(.title2.bold())
                    Spacer()
                    Button("设置",systemImage:"gearshape") { settings=true }.disabled(store.busy)
                }
                DisclosureGroup("自动复盘 · 本机 \(store.state.images.filter { $0.visualLesson != nil }.count) 条") {
                    Text("在「连接与参数 → 测图自动复盘」选择识图模型。图库里可查看和删除单条总结。复盘不会增加人工票数。").font(.footnote).foregroundStyle(.secondary)
                    ForEach(store.state.images.filter { $0.visualLesson != nil }.prefix(10)) { entry in
                        DisclosureGroup(entry.recipe.name+" · "+entry.settings.naiLabel) {
                            LessonDetail(store:store,id:entry.id)
                        }
                    }
                }
                Text("人工评价").font(.headline)
                Text(store.settings.naiLabel+" · "+(learning.enabled ? (learning.mode=="taste" ? "个人审美":"忠于原图"):"学习已关闭"))
                    .font(.headline).foregroundStyle(Theme.cyan)
                Text(learning.enabled ? learning.status : "服务器只学习你明确保存的实测评价。可在私有反推服务器设置中开启。").font(.subheadline)
                HStack {
                    metric("本机有效",learning.active.count)
                    metric("服务端经验",learning.stats?.verified_count)
                    metric("待同步操作",learning.pendingCount)
                }.padding(.vertical,8)
                if let stats=learning.stats {
                    Text("当前底模 · 服务端 \(stats.active_events) 条有效评价，\(stats.case_count) 个案例 · 版本 \(stats.memory_version)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !learning.syncNote.isEmpty { Text(learning.syncNote).font(.caption).foregroundStyle(.secondary) }
                HStack {
                    Button(learning.syncing ? "同步中…" : "刷新状态") { learning.refresh() }.disabled(!learning.enabled || learning.syncing || store.busy)
                    if !learning.items.isEmpty { Button("最近依据") { details=true } }
                    Spacer()
                    Button("脱敏导出") {
                        do { share=SharePayload(items:[try learning.export()]) } catch { store.notice=error.localizedDescription }
                    }.disabled(learning.journal.rows.isEmpty)
                }.buttonStyle(.bordered).font(.subheadline)
                Divider()
                HStack {
                    Text("本机评价").font(.headline)
                    Spacer()
                    Picker("筛选底模",selection:$filter) {
                        Text("全部底模").tag("")
                        ForEach(Set(learning.journal.rows.map{$0.feedback.target_nai_model}).sorted(),id:\.self) { Text($0).tag($0) }
                    }.labelsHidden()
                }
                if history.isEmpty { Text("去画廊选择一张测图，或比较同一任务的两张结果。").foregroundStyle(.secondary) }
                ForEach(history) { row in
                    historyItem(row)
                    Divider()
                }
            }.padding(20).frame(maxWidth:850).frame(maxWidth:.infinity)
        }
        .sheet(isPresented:$settings) { NavigationStack { InferenceSettingsView(store:store) } }
        .sheet(isPresented:$details) { NavigationStack { ProofList(store:store,learning:learning) } }
        .sheet(item:$editing) { row in
            FeedbackEditor(store:store,learning:learning,prior:row,first:nil,second:nil)
        }
        .alert("撤回这条评价？",isPresented:Binding(get:{withdrawing != nil},set:{if !$0 {withdrawing=nil}}),presenting:withdrawing) { row in
            Button("撤回",role:.destructive) {
                do { try learning.revoke([row.id]) } catch { store.notice=error.localizedDescription }
            }
            Button("取消",role:.cancel) {}
        } message:{ _ in Text("本机立即停止使用相关经验，联网并启用同步后从原库撤回。") }
    }
    private func metric(_ title:String,_ value:Int?) -> some View {
        VStack(alignment:.leading,spacing:5) {
            Text(value.map{String($0)} ?? "—").font(.title.bold()).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func historyItem(_ row:LearningRow) -> some View {
        let entry=row.feedback
        let a=store.state.images.first{$0.id==entry.a.test_id}
        let b=store.state.images.first{$0.id==entry.b?.test_id}
        let local=learning.active.contains{$0.id==row.id}
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(entry.b==nil ? "单图评价":"A/B 对比").font(.headline)
                Spacer()
                Text((row.revoked ? "已撤回" : (row.eligibility=="direction" ? "方向证据":"案例"))+(row.pending ? " · 待同步":"")).font(.caption)
            }
            HStack {
                ShotThumbnail(name:a?.origin?.files.first ?? b?.origin?.files.first,title:"参考")
                ShotThumbnail(name:a?.file,title:"A")
                if entry.b != nil { ShotThumbnail(name:b?.file,title:"B") }
            }
            Text(entry.target_nai_model+" · "+LearningRules.label(entry.issue)).font(.caption).foregroundStyle(.secondary)
            Text(entry.b == nil ? (entry.single_rating=="close" ? "足够像":"仍有偏差") :
                "还原度 "+voteName(entry.match_vote)+" · 审美 "+voteName(entry.taste_vote)).font(.subheadline)
            if !row.revoked {
                HStack {
                    Button("查看与改评") { editing=row }.disabled(!local || store.busy)
                    Spacer()
                    Button("撤回",role:.destructive) { withdrawing=row }.disabled(store.busy)
                }.buttonStyle(.borderless)
                if !local { Text("切回原底模和学习库后可改评").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

private func voteName(_ code:String) -> String { ["a":"A","b":"B","tie":"差不多","skip":"跳过"][code] ?? "跳过" }

private struct ShotThumbnail:View {
    let name:String?
    let title:String
    var body:some View {
        VStack(spacing:5) {
            if let name { GalleryImage(name:name,limit:460).frame(height:124).clipShape(RoundedRectangle(cornerRadius:10)) }
            else { Text("图片缺失").font(.caption).foregroundStyle(.secondary).frame(height:124) }
            Text(title).font(.caption.bold())
        }.frame(maxWidth:.infinity)
    }
}

struct GalleryLearning: View {
    @ObservedObject var store:StudioStore
    @ObservedObject var learning:LearningStore
    @ObservedObject var agent:AgentEngine
    let test:TestImage
    let close:()->Void
    @State private var editing=false
    @State private var choice:UUID?
    @State private var retest=false
    private var candidates:[TestImage] {
        guard let source=test.origin, !source.optedOut else { return [] }
        return store.state.images.filter { sample in
            sample.qualityHold == nil && sample.id != test.id && sample.origin?.task == source.task && sample.origin?.group==source.group &&
            sample.settings.naiModel==test.settings.naiModel && sample.snapshot != nil && sample.origin?.optedOut==false
        }.sorted { abs($0.createdAt.timeIntervalSince(test.createdAt)) < abs($1.createdAt.timeIntervalSince(test.createdAt)) }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if test.qualityHold == nil, let source=test.origin, test.snapshot != nil {
                if source.optedOut { Text("此任务已选择不用记忆。") }
                else if learning.enabled && test.settings.naiModel==store.settings.naiModel {
                    Text("实测评价").font(.headline)
                    Button("评价这张图") { choice=nil; editing=true }
                    if let adjacent=candidates.first {
                        Button("对比 A/B · 相邻版本") { choice=adjacent.id;editing=true }
                        if candidates.count>1 {
                            Menu("选择同任务的其他测图") {
                                ForEach(candidates) { other in
                                    Button(other.recipe.name+" · "+other.createdAt.formatted()) { choice=other.id;editing=true }
                                }
                            }
                        }
                    }
                    if test.snapshot?.controls_hash != nil && source.files.count==1 {
                        Button("控制变量复测") { retest=true }
                    }
                    if learning.bound==nil { Text("请在学习中心连接支持学习的服务。").font(.footnote).foregroundStyle(.secondary) }
                } else { Text("启用学习并切回原底模后可评价。") }
            } else { Text("没有原图关联或实际请求摘要，仅供回看。").foregroundStyle(.secondary) }
        }.buttonStyle(.bordered).disabled(store.busy)
        .sheet(isPresented:$editing) {
            let pair=([test]+candidates.filter{$0.id==choice}).sorted{$0.createdAt<$1.createdAt}
            let second:TestImage? = pair.count>1 ? pair.last:nil
            let prior=learning.active.first { $0.feedback.a.test_id==pair.first?.id && $0.feedback.b?.test_id==second?.id }
            FeedbackEditor(store:store,learning:learning,prior:prior,first:pair.first,second:second)
        }
        .sheet(isPresented:$retest) {
            RetestView(test:test,library:store.state.artists) { index,weight in
                retest=false
                close()
                agent.retest(test,index:index,weight:weight)
            }
        }
    }
}

private struct RetestView:View {
    let test:TestImage
    let library:[ArtistRecord]
    let submit:(Int,Double)->Void
    @State private var index=0
    @State private var offset=0
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            Form {
                Section("仅调整一位画师") {
                    Picker("画师",selection:$index) {
                        ForEach(test.recipe.artists.indices,id:\.self) { i in
                            let artist=test.recipe.artists[i]
                            Text((library.first{$0.id==artist.id}?.tag ?? "画师缺失")+(artist.locked==true ? " · 已锁定":"")).tag(i)
                        }
                    }
                    if test.recipe.artists.indices.contains(index) {
                        let artist=test.recipe.artists[index]
                        let target=(artist.weight*100).rounded()/100+Double(offset)/100
                        Stepper(String(format:"%.2f → %.2f",artist.weight,target),value:$offset,in:-15...15,step:5)
                        Button("确认付费测一张") { submit(index,target) }
                            .disabled(artist.locked==true || offset==0 || !(0.05...5).contains(target))
                    }
                }
                Text("沿用当次实际请求的场景、负面词、种子、尺寸、采样器等全部参数。提交前再次核对摘要。只生一张，超时不重发，也不额外调用主模型。")
                Text("Seed \(test.seed) · \(test.settings.width) × \(test.settings.height) · \(test.settings.steps) 步")
            }.navigationTitle("控制变量复测")
            .toolbar { Button("取消") { dismiss() } }
        }
    }
}

private struct FeedbackEditor:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var learning:LearningStore
    let prior:LearningRow?
    let first, second:TestImage?
    @Environment(\.dismiss) private var dismiss
    @State private var rating="skip"
    @State private var match="skip"
    @State private var taste="skip"
    @State private var styles:[String]=[]
    @State private var issue="none"
    @State private var confirm=false
    @State private var error=""
    @State private var slot=""
    @State private var key:UUID?
    @State private var initialized=false
    private var a:TestImage? { first ?? store.state.images.first{$0.id==prior?.feedback.a.test_id} }
    private var b:TestImage? { second ?? store.state.images.first{$0.id==prior?.feedback.b?.test_id} }
    private var paired:Bool { second != nil || prior?.feedback.b != nil }
    private var valid:Bool { paired ? match != "skip" || taste != "skip" : rating != "skip" }
    private var controlled:Bool {
        guard let x=prior?.feedback.a ?? a?.snapshot,let y=prior?.feedback.b ?? b?.snapshot else { return false }
        return (prior?.feedback.group_size ?? a?.origin?.files.count)==1 && x.comparable(y)
    }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        ShotThumbnail(name:a?.origin?.files.first ?? b?.origin?.files.first,title:"参考")
                        ShotThumbnail(name:a?.file,title:paired ? "A · 基线":"测图")
                        if paired { ShotThumbnail(name:b?.file,title:"B · 调整") }
                    }
                    if paired {
                        Text(controlled ? "同参数 · 仅一位画师权重变化" : "条件有差异或不完整，仅记组合效果").font(.footnote)
                        if let left=a, let right=b {
                            Text("Seed \(left.seed) / \(right.seed)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if paired {
                    vote("哪张更像原图",choice:$match)
                    vote("哪张更合你心意",choice:$taste)
                } else {
                    Section("还原度") {
                        Picker("还原度",selection:$rating) {
                            Text("足够像").tag("close")
                            Text("仍有偏差").tag("off")
                            Text("跳过").tag("skip")
                        }.pickerStyle(.segmented)
                    }
                }
                Section("风格与偏差") {
                    IssuePicker(issue:$issue)
                    StyleEditor(styles:$styles).disabled(prior != nil)
                    if styles.isEmpty { Text("不选风格词时仅供本次回顾。").font(.footnote) }
                    if ["none","content"].contains(issue) { Text("此偏差不用于数值调权。").font(.footnote) }
                }
                Section {
                    Button(prior==nil ? "提交评价":"保存改评") {
                        if store.settings.inference?.preferences.automatic == true { commit() } else { confirm=true }
                    }.disabled(!valid || key==nil || store.busy)
                    if key==nil { Text("首次保存前需成功连接学习库。") }
                    if !error.isEmpty { Text(error).foregroundStyle(.red) }
                } footer: { Text("跳过不计票。只同步评价与脱敏摘要，不发送图片。") }
            }.navigationTitle(paired ? "对比 A/B":"单图评价").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("取消") { dismiss() } }
            .onAppear {
                guard !initialized else { return }
                initialized=true
                key=prior?.feedback.store_id ?? learning.bound
                slot=prior?.service ?? store.settings.inference?.credentialSlot ?? ""
                if let entry=prior?.feedback {
                    match=entry.match_vote; taste=entry.taste_vote; rating=entry.single_rating
                    styles=entry.style_tags;issue=entry.issue
                } else { styles=a?.styleTags ?? [];issue=a?.learningIssue ?? "none" }
            }
            .alert("记住这次评价？",isPresented:$confirm) {
                Button("记住") { commit() }
                Button("取消",role:.cancel) {}
            } message: { Text("评价将用于同底模的相似画风，可在学习中心改评和撤回。") }
        }
    }
    private func vote(_ title:String,choice:Binding<String>) -> some View {
        Section(title) {
            Picker(title,selection:choice) {
                ForEach(["a","b","tie","skip"],id:\.self) { Text(voteName($0)).tag($0) }
            }.pickerStyle(.segmented)
        }
    }
    private func commit() {
        do {
            var row:LearningFeedback
            if var old=prior?.feedback {
                old.revision+=1
                row=old
            } else {
                guard let key, let a, let origin=a.origin, !origin.optedOut,let snapshot=a.snapshot,
                      !paired || (b?.snapshot != nil && b?.origin?.task==origin.task && b?.origin?.group==origin.group),
                      origin.files.allSatisfy({FileManager.default.fileExists(atPath:Disk.imageURL($0).path)}),
                      [a,b].compactMap({$0}).allSatisfy({FileManager.default.fileExists(atPath:Disk.imageURL($0.file).path)}) else {
                    throw StudioError("缺少关联原图或实测信息，本次未入库")
                }
                row=LearningFeedback(store_id:key,event_id:UUID(),task_id:origin.task,revision:1,
                    reference_group:origin.group,target_nai_model:origin.model,group_size:origin.files.count,
                    style_tags:LearningRules.normalize(styles),issue:issue,match_vote:match,taste_vote:taste,
                    single_rating:rating,is_evaluation:false,a:snapshot,b:b?.snapshot)
            }
            row.issue=issue; row.match_vote=match; row.taste_vote=taste; row.single_rating=rating
            try learning.remember(row,service:slot)
            dismiss()
        } catch { self.error=error.localizedDescription }
    }
}

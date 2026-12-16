import SwiftUI

/// Applies to the next reference-based task. Existing checkpoints retain their own mode.
struct DirectorSwitch:View {
    @ObservedObject var store:StudioStore
    @State private var show=false

    private var summary:String {
        let s=store.settings
        let tuning=s.automaticParameters == false ? "固定参数":"自动调参"
        return tuning+" · "+(s.directorCanSearch ? "按需查法典":"不查法典")
    }

    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            Toggle(isOn:Binding(get:{store.settings.autonomous ?? true},set:{store.settings.autonomous=$0})) {
                Label("模型自主决策",systemImage:"wand.and.stars")
                    .font(.subheadline.weight(.semibold))
            }.tint(Theme.violet).accessibilityIdentifier("director-mode")
            if store.newDirector {
                Button {show=true} label:{
                    HStack {
                        Text(summary).foregroundStyle(.secondary)
                        Spacer()
                        Text("决策设置")
                        Image(systemName:"chevron.right").font(.caption2)
                    }.font(.footnote).frame(minHeight:32).contentShape(Rectangle())
                }.accessibilityIdentifier("director-settings")
                if store.matchingLab?.usesDirector==false {
                    Text("当前任务仍沿用原流程，重新建立基准后生效。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Toggle("新任务先测画风词，再逐位加画师",isOn:Binding(
                    get:{store.settings.styleFirst ?? true},set:{store.settings.styleFirst=$0}))
                    .font(.subheadline).tint(Theme.violet).accessibilityIdentifier("style-first")
                if store.matchingLab?.usesDirector==true {
                    Text("当前任务仍由模型决策，新任务采用原流程。").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented:$show) {
            NavigationStack {
                DirectorSettings(store:store)
                    .toolbar {
                        ToolbarItem(placement:.confirmationAction) {
                            Button("完成"){show=false}.accessibilityIdentifier("director-settings-close")
                        }
                    }
            }
        }
    }
}

struct DirectorSettings:View {
    @ObservedObject var store:StudioStore
    var body:some View {
        Form {
            Section {
                Text("在渐进复现中上传原图，模型会先看基准图与原图的差别。之后每次测图都能重新选择画风词、画师组合、负面词和参数，也可以回到较早的配方。")
                Text("指定基底、原方复现与深度融合仍使用原流程。切换决策模式只影响新任务。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Toggle("允许按需查法典",isOn:Binding(get:{store.settings.directorCanSearch},set:{store.settings.directorAtlas=$0}))
                    .disabled(!AtlasRoute.allowed(store.settings)).accessibilityIdentifier("director-search")
                if !AtlasRoute.allowed(store.settings) {
                    Text("资料来源已关闭法典。需要使用时，请先在「资料库 → 来源与进阶参数」开启法典检索。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: {Text("资料来源")} footer: {
                Text("开启后，模型可针对具体差异查找画师或画风组。关闭后仍可用模型提出的画师和画风词。")
            }
            Section {
                NavigationLink {NegativeManager(store:store)} label:{
                    LabeledContent("负面词",value:store.settings.ucProfile.enabled
                                   ? (store.settings.ucProfile.autoTune ? "模型增删与调权":"固定"):"停用")
                }
                Toggle("允许模型调整生图参数",isOn:Binding(
                    get:{store.settings.automaticParameters ?? true},set:{store.settings.automaticParameters=$0}))
                    .accessibilityIdentifier("director-parameters")
                DirectorSizeLock(store:store)
            } header: {Text("配方与参数")} footer: {
                Text("调参开关与「连接与参数」同步。模型可改步数、CFG、采样器、噪声调度和种子等。关闭后沿用手动参数，独立复测仍需更换种子。增加步数或尺寸可能增加费用。")
            }
            Section("调用上限") {
                LimitField(title:"模型请求",value:$store.settings.evo.budget,unlimited:0)
                LimitField(title:"自动测图",value:$store.settings.maxImages,unlimited:-1)
                Text("视觉复盘和检索均可能消耗模型额度。工坊「每批上限」限制本批图片总数，达到上限时保留进度。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("决策设置").navigationBarTitleDisplayMode(.inline).disabled(store.busy)
    }
}

struct DirectorSizeLock:View {
    @ObservedObject var store:StudioStore
    var body:some View {
        Toggle("锁定尺寸 · \(store.settings.width) × \(store.settings.height)",isOn:Binding(
            get:{store.settings.fixedOutputSize==true},set:{value in
                var s=store.settings
                s.fixedOutputSize=value
                s.followAspect=false
                store.settings=s
            })).accessibilityIdentifier("director-size-lock")
    }
}

/// A persisted, user-visible account of changes. No inferred scores or estimated charges.
struct DirectorMonitor:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var agent:AgentEngine
    let run:LabRun
    @State private var archive=false
    private var events:[DirectorEvent] {run.director?.events ?? []}
    private var live:Bool {agent.progressive && agent.running && store.state.lab?.id==run.id}
    private var budget:String {
        let s=store.settings
        let cap=s.sharedImageCap
        let images=cap==Int.max ? "张数不限":live ? "本批余 \(max(0,cap-agent.attempts)) 张":"每批至多 \(cap) 张"
        let calls=s.evo.budget<=0 ? "模型请求不限":live ? "模型余 \(agent.directorRequestsLeft) 次":"模型至多 \(s.evo.budget) 次"
        return images+" · "+calls
    }
    private var report:AtlasSearch? {
        if live,let active=agent.atlasReport,active.runID==run.id {return active}
        return run.atlas
    }

    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Label("模型决策",systemImage:"wand.and.stars").font(.subheadline.bold()).foregroundStyle(Theme.violet)
                Spacer()
                if !events.isEmpty {
                    Button("查看记录 · \(events.count)"){archive=true}
                        .font(.footnote).accessibilityIdentifier("director-history")
                }
            }
            if let latest=events.last {
                DirectorEventSummary(record:latest).lineLimit(5)
            } else {
                Text("首张基准图复盘后显示画面差异与调整依据。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if live {
                Text(agent.stage).font(.caption.bold()).foregroundStyle(Theme.cyan)
                    .accessibilityIdentifier("director-live-stage")
            }
            if !run.finished {
                Text(budget).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if let report,report.active || report.pass>0 || !report.routes.isEmpty {
                AtlasPanel(store:store,agent:agent,browser:agent.browser,run:run)
            } else {
                Label(store.settings.directorCanSearch ? "本任务尚未检索法典":"法典检索已关闭",systemImage:"books.vertical")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.sheet(isPresented:$archive) {
            DirectorHistory(store:store,fallback:run)
        }
    }
}

private struct DirectorEventSummary:View {
    let record:DirectorEvent
    @ViewBuilder private func line(_ title:String,_ value:String,tint:Color=Theme.ink)->some View {
        if !value.isEmpty {
            HStack(alignment:.firstTextBaseline,spacing:8) {
                Text(title).font(.caption).foregroundStyle(.secondary).fixedSize()
                Text(verbatim:value).font(.footnote).foregroundStyle(tint)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Text("第 \(record.round) 轮 · "+record.action).font(.subheadline.bold())
            line("差异",record.difference)
            line("依据",record.reason)
            line("调整",record.change,tint:Theme.cyan)
            line("结果",record.result,tint:Theme.violet)
        }.textSelection(.enabled)
    }
}

private struct DirectorHistory:View {
    @ObservedObject var store:StudioStore
    let fallback:LabRun
    @Environment(\.dismiss) private var dismiss
    private var run:LabRun {store.state.progress(for:fallback.id) ?? fallback}
    private var entries:[DirectorEvent] {Array((run.director?.events ?? []).reversed())}
    var body:some View {
        NavigationStack {
            List(entries) { event in
                VStack(alignment:.leading,spacing:10) {
                    DirectorEventSummary(record:event)
                    if let id=event.image,let image=store.labImage(id),image.trial?.run==run.id {
                        if let grade=image.trial?.grade {
                            HStack {
                                GalleryImage(name:image.file,limit:150).frame(width:44,height:58)
                                Text("内容 \(grade.structure) · 画风 \(grade.match)")
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        RequestDetails(recipe:image.recipe,prompt:image.prompt,negative:image.negative)
                    }
                }.padding(.vertical,6)
            }
            .navigationTitle("决策记录").navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.confirmationAction){Button("完成"){dismiss()}}}
        }
    }
}

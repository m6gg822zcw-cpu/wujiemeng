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
                Text("模型将实测图与原图对照，可调词、换画师、改参数或回看历史图片。模型根据画面差异选出最佳轮次，自主决定是否换种子复测、继续调整或定稿。")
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
                if store.settings.evo.atlasOnly {
                    Text(store.settings.directorCanSearch
                         ? "「法典视觉」仅允许使用本任务从法典样图中选出的画师。模型也可只使用画风词。"
                         : "「法典视觉」限制画师来源。检索已关闭，只能使用已选出的法典画师或纯画风词。")
                } else {
                    Text("开启后，模型可以选择检索渠道和页码。关闭后仍可自行组合画师和画风词。")
                }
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
    private var reviewed:TestImage? {
        let id=run.finished ? run.best:run.history.last
        return store.labImage(id)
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
            if let reviewed,let trial=reviewed.trial,trial.run==run.id,
               let round=run.directorIndex(reviewed.id),let focus=trial.grade.focus,!focus.isEmpty {
                DirectorFocusRows(title:"第 \(round) 轮 · 模型评分依据",measures:focus)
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

private struct DirectorFocusRows:View {
    let title:String
    let measures:[DirectorMeasure]
    var body:some View {
        DisclosureGroup(title) {
            ForEach(measures.indices,id:\.self) { i in
                let row=measures[i]
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    Text(verbatim:row.title).frame(maxWidth:.infinity,alignment:.leading)
                    Text(String(format:"%.2f 分",row.score)).foregroundStyle(Theme.cyan)
                    Text(String(format:"权重 %.5g",row.weight))
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit().padding(.vertical,2)
            }
        }.font(.footnote)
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
                                VStack(alignment:.leading,spacing:3) {
                                    Text(grade.directorScore).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    if run.best==id {
                                        Text(run.finished && run.director?.finalChoice==id ? "模型定稿所选轮次":"当前最佳")
                                            .font(.caption.bold()).foregroundStyle(Theme.cyan)
                                    }
                                }
                            }
                            if let focus=grade.focus,!focus.isEmpty {
                                DirectorFocusRows(title:"模型评分依据",measures:focus)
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

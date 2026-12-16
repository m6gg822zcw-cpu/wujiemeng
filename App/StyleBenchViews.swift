import SwiftUI

struct BenchSettings:View {
    @ObservedObject var store:StudioStore
    private var limit:Int {store.settings.benchPolicy.limit}
    private var eligible:Bool {
        !store.newStyleFirst && store.settings.reproduction != .exact && store.preferredFormula==nil && AtlasRoute.allowed(store.settings)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            Menu {
                Picker("独立测图用量",selection:Binding(get:{store.settings.benchMode ?? .adaptive},set:{store.settings.benchMode=$0})) {
                    ForEach(BenchMode.allCases,id:\.self) { mode in Text(mode.rawValue).tag(mode) }
                }
            } label:{
                HStack {
                    Label("跨主体画法验证",systemImage:"square.stack.3d.up")
                    Spacer()
                    Text(limit==0 ? "关闭":eligible ? "最多 \(limit) 张":"本次跳过")
                    Image(systemName:"chevron.up.chevron.down").font(.caption2)
                }.font(.subheadline)
            }.accessibilityIdentifier("bench-settings")
            if limit>0 && eligible {
                Text("按生成张数和模型调用计费，计入每批上限。仅测试入选原方，可关闭。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else if limit>0 {
                Text(store.newStyleFirst ? "画风词优先时，按同一主体逐位测试画师。":"原方复现、指定配方或关闭自动查法典时，沿用原流程。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct BenchDetails:View {
    @ObservedObject var store:StudioStore
    let run:LabRun
    let board:StyleBench
    @State private var open=false
    var body:some View {
        Button {open=true} label:{
            HStack {
                Label("验证记录",systemImage:"list.bullet.rectangle")
                Spacer()
                Text("\(board.results.count) 项 · 已提交 \(board.spent) 张")
                Image(systemName:"chevron.right")
            }.font(.subheadline).foregroundStyle(Theme.cyan)
        }.accessibilityIdentifier("bench-report")
        .sheet(isPresented:$open) {
            BenchHistory(store:store,fallback:run)
        }
    }
}

private struct BenchHistory:View {
    @ObservedObject var store:StudioStore
    let fallback:LabRun
    @Environment(\.dismiss) private var dismiss
    private var run:LabRun {store.state.progress(for:fallback.id) ?? fallback}
    private func label(_ source:String,board:StyleBench)->String {
        if board.eliminated(source) {return "本轮不再自动试用"}
        if board.rank(source)>0 {return "优先在原构图实测"}
        if board.rank(source)<0 {return "有分歧，降低优先级"}
        return "待核实"
    }
    var body:some View {
        let snapshot=run
        let board=snapshot.bench ?? StyleBench()
        NavigationStack {
            List {
                Section {
                    Text(board.note)
                    Text("所有候选使用相同主体、参数和种子，各自保留完整正负向。只比较可见画法，最终配方仍须在原构图上复测。")
                        .font(.footnote).foregroundStyle(.secondary)
                } header:{Text("独立验证 · 已提交 \(board.spent) 张")}
                if let evidence=snapshot.finding?.evidence,!evidence.isEmpty {
                    Section("原图局部依据") {
                        ForEach(evidence,id:\.axis) {row in
                            VStack(alignment:.leading,spacing:5) {
                                Text(row.axis+" · "+row.region).foregroundStyle(Theme.cyan)
                                Text(row.observation)
                                Text("需排除 · "+row.alternative).foregroundStyle(.secondary)
                            }.font(.subheadline)
                        }
                    }
                } else if let finding=snapshot.finding {
                    Section("原图观察") {Text(finding.summary).font(.footnote)}
                }
                ForEach(board.shortlist,id:\.self) { key in
                    if let source=snapshot.sources.first(where:{$0.id==key}) {
                        Section {
                            NavigationLink {
                                ScrollView {FormulaOverview(item:source).padding()}.navigationTitle("完整原方")
                            } label:{Text(source.title)}
                            ForEach(board.results.filter{$0.ticket.source==key}) { item in
                                BenchRow(store:store,item:item)
                            }
                        } header: {Text(label(key,board:board))}
                    }
                }
            }.navigationTitle("画法验证").navigationBarTitleDisplayMode(.inline)
                .toolbar{ToolbarItem(placement:.confirmationAction) {Button("完成"){dismiss()}}}
        }.preferredColorScheme(.dark)
    }
}

private struct BenchRow:View {
    @ObservedObject var store:StudioStore
    let item:BenchResult
    var body:some View {
        let shot=store.labImage(item.ticket.image)
        VStack(alignment:.leading,spacing:8) {
            if let shot {
                NavigationLink {
                    ScrollView {
                        GalleryImage(name:shot.file,limit:1900)
                        Text(shot.review).frame(maxWidth:.infinity,alignment:.leading)
                        RequestDetails(recipe:shot.recipe,prompt:shot.prompt,negative:shot.negative)
                    }.padding().navigationTitle(item.ticket.scene.rawValue)
                } label:{
                    HStack {
                        GalleryImage(name:shot.file,limit:180).frame(width:54,height:70)
                        VStack(alignment:.leading) {
                            Text(item.ticket.scene.rawValue)
                            Text("Seed \(String(shot.seed))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let grade=item.grade {
                Text(grade.summary).foregroundStyle(grade.supported ? Theme.cyan:Theme.violet)
                Text(grade.region+" · "+grade.evidence)
                Text("鉴别 · "+grade.contrast).foregroundStyle(.secondary)
                DisclosureGroup("分项判断") {
                    ForEach(PaintEvidence.axes.indices,id:\.self) { i in
                        if grade.axes.indices.contains(i) {
                            HStack {
                                Text(PaintEvidence.axes[i])
                                Spacer()
                                Text(grade.axes[i]<0 ? "无可比证据":String(grade.axes[i]))
                            }.font(.caption)
                        }
                    }
                }
            } else {Text(item.note).foregroundStyle(.secondary)}
        }.font(.subheadline)
    }
}


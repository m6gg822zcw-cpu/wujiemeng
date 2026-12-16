import SwiftUI

struct AtlasPanel:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var agent:AgentEngine
    @ObservedObject var browser:BrowserEngine
    let run:LabRun
    @State private var expanded=false
    @State private var confirm=false

    private var result:AtlasSearch {
        if agent.progressive,let report=agent.atlasReport,report.runID==run.id {return report}
        if let saved=run.atlas,saved.runID==run.id {return saved}
        var empty=AtlasSearch(runID:run.id)
        empty.headline=AtlasRoute.allowed(store.settings) ? "保留现有配方，可单独补搜":"自动查法典已关闭"
        return empty
    }
    private func totals(_ rows:[AtlasTrail],page:Bool)->some View {
        let tasks=rows.filter{$0.route.page==page}
        let count=tasks.reduce(0){$0+$1.compared}
        let matched=tasks.reduce(0){$0+$1.valid}
        return VStack(alignment:.leading,spacing:3) {
            Label(page ? "法典网页":"原生索引",systemImage:page ? "safari":"books.vertical")
                .font(.caption).foregroundStyle(page ? Theme.cyan:Theme.violet)
            Text(tasks.isEmpty ? "—":"\(count) 张 · \(matched) 套").font(.subheadline.monospacedDigit())
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        let state=result
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("法典检索",systemImage:"text.magnifyingglass").font(.headline)
                Spacer()
                if state.pass>0 {Text("第 \(state.pass) 次").font(.caption).foregroundStyle(.secondary)}
                if state.active {ProgressView().controlSize(.small).tint(Theme.cyan)}
            }
            if !state.routes.isEmpty {
                HStack(spacing:14) {
                    totals(state.routes,page:true)
                    Divider().frame(height:32)
                    totals(state.routes,page:false)
                }
                ProgressView(value:Double(state.completed),total:Double(state.routes.count)).tint(Theme.cyan)
            }
            Text(state.headline).font(.subheadline).foregroundStyle(Theme.cyan)
                .accessibilityIdentifier("atlas-search-stage")
            if !state.active,!state.primary.isEmpty {
                Text("候选 · "+state.primary).font(.footnote).lineLimit(2)
            }
            HStack(spacing:15) {
                Button("检索明细"){expanded=true}.accessibilityIdentifier("atlas-search-details")
                if browser.requested && browser.publicVisit==nil {
                    Button("查看网页"){store.tab=1}
                }
                Spacer()
                if !run.usesDirector && !store.busy && run.pending==nil && AtlasRoute.allowed(store.settings) {
                    Button("补搜法典"){confirm=true}.accessibilityIdentifier("atlas-search-more")
                }
            }.font(.subheadline.weight(.medium)).foregroundStyle(Theme.cyan)
        }.padding(.vertical,8)
        .sheet(isPresented:$expanded) {
            AtlasDetails(store:store,agent:agent,browser:browser,fallback:state)
        }
        .confirmationDialog("保留原图、实测进度和当前配方，按薄弱项补搜。将调用视觉模型核对样图并消耗额度，本次不生图。",isPresented:$confirm,titleVisibility:.visible) {
            Button("只补搜，不生图"){agent.supplementAtlas(run.id)}
            Button("取消",role:.cancel){}
        }
    }
}

struct AtlasDetails:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var agent:AgentEngine
    @ObservedObject var browser:BrowserEngine
    let fallback:AtlasSearch
    @Environment(\.dismiss) private var dismiss
    private var report:AtlasSearch {
        if let live=agent.atlasReport,live.runID==fallback.runID {return live}
        return fallback
    }
    private func channel(_ item:AtlasTrail)->some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(item.route.label).font(.subheadline.bold()).foregroundStyle(item.route.page ? Theme.cyan:Theme.violet)
                Spacer()
                Text("\(item.compared) 张 · \(item.valid) 套").font(.caption.monospacedDigit())
            }
            if item.duplicates != nil || item.unreadable != nil {
                Text("新增比对 \(item.compared) 张 · 跳过重复 \(item.duplicates ?? 0) 张 · 读取失败 \(item.unreadable ?? 0) 张")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !item.queries.isEmpty {Text(item.queries.joined(separator:" / ")).font(.caption).textSelection(.enabled)}
            Text(item.state).font(.footnote).foregroundStyle(.secondary)
        }.padding(.vertical,5)
    }
    private func resultRow(_ pick:AtlasNomination)->some View {
        HStack(spacing:12) {
            if let file=pick.preview,file.hasPrefix("formula-"),!file.contains("/") {
                GalleryImage(name:file,limit:150).frame(width:54,height:68).clipShape(RoundedRectangle(cornerRadius:6))
            }
            VStack(alignment:.leading,spacing:4) {
                Text(pick.title).font(.subheadline.weight(.medium)).lineLimit(2)
                let page=pick.routes.contains(where:{$0.page})
                let native=pick.routes.contains(where:{!$0.page})
                let origin=page && native ? "双来源":page ? "网页":"原生"
                Text(origin+" · "+pick.kind+" · \(pick.artists) 位").font(.caption).foregroundStyle(.secondary)
                if pick.selected {Label("优先实测",systemImage:"checkmark.circle").font(.caption).foregroundStyle(Theme.cyan)}
            }
        }
    }
    var body:some View {
        let state=report
        NavigationStack {
            List {
                Section {
                    Text(state.headline).font(.headline)
                    if !state.groups.isEmpty {Text(state.groups.joined(separator:"、")).font(.subheadline)}
                    if browser.requested && browser.publicVisit==nil {
                        Button("查看法典网页"){dismiss();store.tab=1}
                    }
                } header: { Text("第 \(state.pass) 次检索") }
                Section {
                    ForEach(state.routes,id:\.route) {row in channel(row)}
                } header: {Text("检索进度")} footer: {
                    Text("按实际送审的样图计数。同一原方可来自两处，候选按底模和完整正负向原文合并。")
                }
                Section {
                    ForEach(state.picks) {pick in
                        if let formula=agent.atlasCandidate(pick.id,run:state.runID) {
                            NavigationLink {
                                ScrollView {FormulaOverview(item:formula).padding()}.navigationTitle("完整原方")
                            } label:{resultRow(pick)}
                        } else {resultRow(pick)}
                    }
                } header:{Text("候选 \(state.picks.count) 套 · 已合并 \(state.repeated) 次")}
                Section {
                    ForEach(state.events.indices,id:\.self) {i in
                        Text(state.events[i]).font(.footnote).textSelection(.enabled)
                    }
                } header:{Text("搜索与筛选记录 · 最新在前")}
            }
            .navigationTitle("法典检索明细").navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.confirmationAction) {Button("完成"){dismiss()}}}
        }.preferredColorScheme(.dark)
    }
}


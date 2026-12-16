import SwiftUI
import UniformTypeIdentifiers

struct NegativeWorkbenchEntry:View {
    @ObservedObject var store:StudioStore
    @State private var open=false
    private var status:String {
        let value=store.settings.ucProfile
        if store.newDirector {
            guard value.enabled else {return "自主决策 · 停用"}
            return value.autoTune ? "模型增删与调权":"仅保留锁定词"
        }
        guard value.enabled else { return "旧版默认" }
        if store.settings.reproduction == .exact { return "原方复现 · 暂停对照" }
        return value.autoTune ? "自动对照 · 至多 \(value.maxTests) 张":"仅基础词"
    }
    var body:some View {
        DreamEntry(title:"负面词管理",symbol:"slider.horizontal.3",value:status) { open=true }
            .accessibilityIdentifier("negativeManager")
            .sheet(isPresented:$open) {
                NavigationStack {
                    NegativeManager(store:store)
                        .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成"){ open=false } } }
                }
            }
    }
}

struct NegativeManager:View {
    @ObservedObject var store:StudioStore
    private var profile:NegativeProfile { store.settings.ucProfile }
    var body:some View {
        Form {
            controls
            Section("分组与权重") {
                ForEach(NegativeGroup.allCases,id:\.rawValue) { group in
                    let rows=profile.rules.filter { $0.group==group }
                    NavigationLink {
                        NegativeGroupList(store:store,group:group)
                    } label: {
                        LabeledContent(group.rawValue,value:"\(rows.filter(\.enabled).count) / \(rows.count) 启用")
                    }
                }
            }
            NegativePreview(store:store)
            Section {
                NavigationLink {
                    NegativeComparisons(store:store)
                } label: {
                    Label("对照实测记录",systemImage:"rectangle.split.2x1")
                }
                Text(store.settings.evo.track
                     ? "本机学习已开。同底模、画法与画师组合积累至少两张不同原图的记录后，才会影响后续选词。"
                     : "本机学习已关。在工坊点「每批上限」可开启调试效果记录。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            NegativeTransfer(store:store)
        }.navigationTitle("负面词管理").navigationBarTitleDisplayMode(.inline)
    }
    private var controls:some View {
        Section {
            Toggle("启用负面词配置",isOn:$store.settings.ucProfile.enabled)
            if profile.enabled {
                Toggle(store.newDirector ? "允许模型增删和调整权重":"根据缺陷自动做对照",isOn:$store.settings.ucProfile.autoTune)
                if !store.newDirector && profile.autoTune {
                    Stepper("每个任务至多 \(profile.maxTests) 张",value:$store.settings.ucProfile.maxTests,in:1...3)
                }
            }
        } footer: {
            VStack(alignment:.leading,spacing:5) {
                if store.busy { Text("任务运行中，可查看配置和实测结果，结束后再编辑。").foregroundStyle(Theme.cyan) }
                if store.newDirector {
                    Text(profile.enabled ? "自主决策的新基准只带启用且锁定的词。允许调权时，模型可根据每张图的差异自由增删其他词，包括词库外的词。锁定词及权重始终保留。":"自主决策的新基准将负面词留空并关闭调整。")
                    Text("本页开关也会影响原流程的基础词与缺陷对照。")
                } else {
                    Text(profile.enabled ? "新任务按此配置组装，法典原方首测保留原文。已有配方不会被改写。" : "新建基准沿用旧版默认词，暂停负面词对照。")
                }
                if !store.newDirector && profile.enabled && profile.autoTune {
                    Text("发现缺陷后才会尝试，每次只改一个词，沿用正面、主体、种子与参数。对照图计入原有生图上限。")
                    if store.settings.reproduction == .exact { Text("当前为原方复现，切换到渐进复现或深度融合即可测试负面词。").foregroundStyle(Theme.violet) }
                }
            }
        }.disabled(store.busy)
    }
}

private struct NegativePreview:View {
    @ObservedObject var store:StudioStore
    var body:some View {
        let profile=store.settings.ucProfile
        let pending=store.matchingLab?.pending?.recipe
        let recipe=pending ?? store.recipe
        let prompt=recipe.flatMap { try? PromptBuilder.build($0,library:store.state.artists+(store.selectedLab?.options ?? [])) }
        let baseline=store.newDirector ? DirectorRecipe.baseNegative(store.settings):NegativeEngine.baseline(profile:profile,positive:prompt ?? "")
        Section("负面词预览") {
            if let recipe {
                DisclosureGroup(pending == nil ? "当前配方原文":"当前待测配方") {
                    tokens(recipe.negative)
                }
            }
            VStack(alignment:.leading,spacing:6) {
                Text(store.newDirector ? "自主决策 · 新建基准":prompt == nil ? "新建基准 · 暂无正面词":"新建基准 · 已按当前正面词排除冲突").font(.caption).foregroundStyle(Theme.cyan)
                tokens(baseline)
                if let prompt,profile.enabled,!store.newDirector {
                    let active=Set(NegativeEngine.baseRules(profile:profile,positive:prompt).map(\.id))
                    let skipped=profile.rules.filter { $0.enabled && ($0.locked || $0.issue==nil) && !active.contains($0.id) }
                    if !skipped.isEmpty {
                        Text("已避开冲突词 · "+skipped.map(\.tag).joined(separator:", ")).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        }
    }
    private func tokens(_ value:String)->some View {
        Text(verbatim:value.isEmpty ? "空":value).font(.footnote.monospaced()).textSelection(.enabled)
    }
}

private struct NegativeGroupList:View {
    @ObservedObject var store:StudioStore
    let group:NegativeGroup
    @State private var editing:NegativeRule?
    private var rows:[NegativeRule] { store.settings.ucProfile.rules.filter { $0.group==group } }
    var body:some View {
        List {
            Section {
                ForEach(rows) { row in
                    HStack {
                        Button { editing=row } label: {
                            VStack(alignment:.leading,spacing:5) {
                                Text(verbatim:NegativeEngine.formatted(row)).font(.body.monospaced())
                                Text(row.locked ? "已锁定":row.issue==nil ? "基础常用":"按缺陷触发")
                                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.cyan)
                                if !row.reason.isEmpty { Text(verbatim:row.reason).font(.footnote).foregroundStyle(.secondary) }
                            }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Toggle("启用 "+row.tag,isOn:Binding(get:{ row.enabled },set:{ setEnabled($0,id:row.id) }))
                            .labelsHidden().disabled(row.locked || store.busy)
                    }
                }
                Button { editing=NegativeRule(tag:"",group:group) } label: {
                    Label("添加负面词",systemImage:"plus")
                }.disabled(store.busy || store.settings.ucProfile.rules.count>=64)
            } footer: {
                Text(store.newDirector ? "点词条可编辑、锁定或删除。先启用再锁定，可保留该词和权重。":"点词条可编辑、锁定或删除。锁定后保留启用状态，已启用的锁定词进入新基准，遇到正面冲突仍会跳过。")
            }
        }.navigationTitle(group.rawValue)
            .toolbar {
                ToolbarItem(placement:.primaryAction) {
                    Menu("批量") {
                        Button("启用未锁定词"){ setEnabled(true) }
                        Button("停用未锁定词"){ setEnabled(false) }
                    }.disabled(store.busy || rows.allSatisfy(\.locked))
                }
            }
            .sheet(item:$editing) { row in
                NegativeEditor(store:store,rule:row)
            }
    }
    private func setEnabled(_ enabled:Bool,id:UUID?=nil) {
        guard !store.busy else { return }
        var profile=store.settings.ucProfile
        for i in profile.rules.indices {
            let row=profile.rules[i]
            if row.group==group && !row.locked && (id==nil || id==row.id) { profile.rules[i].enabled=enabled }
        }
        store.settings.ucProfile=profile
    }
}

private struct NegativeEditor:View {
    @ObservedObject var store:StudioStore
    @Environment(\.dismiss) private var dismiss
    @State var rule:NegativeRule
    @State private var error=""
    @State private var deleting=false
    private var original:NegativeRule? { store.settings.ucProfile.rules.first { $0.id==rule.id } }
    var body:some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("锁定此词",isOn:$rule.locked)
                    Toggle("启用",isOn:$rule.enabled).disabled(rule.locked)
                }
                fields.disabled(rule.locked)
                if !error.isEmpty { Text(error).foregroundStyle(.orange).font(.footnote) }
                if original != nil {
                    Button("删除此词",role:.destructive){ deleting=true }
                        .disabled(rule.locked)
                        .confirmationDialog("删除这个词？",isPresented:$deleting) {
                            Button("确认删除",role:.destructive) { save(removing:true) }
                        }
                }
            }.disabled(store.busy)
                .navigationTitle(original==nil ? "添加负面词":"编辑负面词")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button("取消"){ dismiss() } }
                    ToolbarItem(placement:.confirmationAction) { Button("保存"){ save() }.disabled(store.busy) }
                }
        }
    }
    private var fields:some View {
        Section {
            TextField("单个英文 TAG",text:$rule.tag).textInputAutocapitalization(.never).autocorrectionDisabled()
            Picker("分组",selection:$rule.group) {
                ForEach(NegativeGroup.allCases,id:\.rawValue) { group in Text(group.rawValue).tag(group) }
            }
            Picker("加入时机",selection:$rule.issue) {
                Text("基础常用").tag(nil as String?)
                ForEach(NegativeEngine.defaults.filter { $0.issue != nil }) { row in
                    Text(row.reason.isEmpty ? row.tag:row.reason).tag(row.issue)
                }
            }.pickerStyle(.navigationLink)
            Stepper("权重 · "+String(format:"%.2f",rule.weight),value:Binding(get:{ rule.weight },set:{ rule.weight=($0*100).rounded()/100 }),in:0.50...1.80,step:0.05)
            Text(verbatim:NegativeEngine.formatted(rule)).font(.footnote.monospaced()).foregroundStyle(Theme.violet)
            TextField("添加原因（可选）",text:$rule.reason,axis:.vertical).lineLimit(1...4)
        } footer: {
            Text("每项填写一个标签，权重由软件自动生成。选择缺陷后，仅在自动对照时尝试。锁定并启用会改为常用。")
        }
    }
    private func save(removing:Bool=false) {
        guard !store.busy else { return }
        var next=store.settings.ucProfile
        var row=rule
        row.tag=row.tag.trimmingCharacters(in:.whitespacesAndNewlines)
        row.reason=row.reason.trimmingCharacters(in:.whitespacesAndNewlines)
        row.weight=(row.weight*100).rounded()/100
        if let i=next.rules.firstIndex(where:{$0.id==row.id}) {
            if removing { next.rules.remove(at:i) } else { next.rules[i]=row }
        } else if !removing { next.rules.append(row) }
        do {
            try NegativeEngine.validate(next)
            store.settings.ucProfile=next
            dismiss()
        } catch { self.error=error.localizedDescription }
    }
}

private struct NegativeComparisons:View {
    @ObservedObject var store:StudioStore
    var body:some View {
        let images=store.state.images.filter { $0.trial?.negativeEdit != nil }
        List {
            if images.isEmpty {
                ContentUnavailableView("还没有对照图",systemImage:"photo.on.rectangle.angled",
                    description:Text("自动对照完成后，这里会按时间显示每个词的添加依据、分数变化和实际效果。"))
            }
            ForEach(images) { image in
                if let trial=image.trial,let edit=trial.negativeEdit {
                    NegativeComparisonRow(image:image,trial:trial,edit:edit,anchor:store.labImage(edit.anchor))
                }
            }
        }.navigationTitle("对照实测记录")
    }
}

private struct NegativeComparisonRow:View {
    let image:TestImage
    let trial:TrialResult
    let edit:NegativeEdit
    let anchor:TestImage?
    @State private var expanded=false
    private func signed(_ n:Int)->String { n>0 ? "+\(n)":String(n) }
    var body:some View {
        DisclosureGroup(isExpanded:$expanded) {
            if expanded {
                HStack(alignment:.top) {
                    if let anchor { shot(anchor,"调整前") }
                    shot(image,"调整后")
                }
                Text(verbatim:trial.grade.reason).font(.footnote)
                Text(verbatim:image.negative).textSelection(.enabled).font(.caption.monospaced())
            }
        } label: {
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    Text(verbatim:NegativeEngine.formatted(edit.rule)).font(.subheadline.monospaced().bold())
                    Spacer()
                    Text(trial.kept ? "本轮保留":"已回退").font(.caption.bold()).foregroundStyle(trial.kept ? Theme.cyan:Color.orange)
                }
                Text(verbatim:edit.issue.evidence).font(.footnote)
                if let before=anchor?.trial?.grade {
                    Text("内容 \(signed(trial.grade.structure-before.structure))  ·  画风 \(signed(trial.grade.match-before.match))")
                        .monospacedDigit().foregroundStyle(Theme.violet)
                } else {
                    Text("原对照记录已不可用").font(.caption).foregroundStyle(.secondary)
                }
                Text(image.settings.naiLabel+" · 种子 "+String(image.seed)+" · "+image.createdAt.formatted(date:.abbreviated,time:.shortened))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical,4)
        }
    }
    private func shot(_ item:TestImage,_ label:String)->some View {
        VStack {
            GalleryImage(name:item.file,limit:640).frame(maxHeight:260)
            Text(label).font(.caption)
        }.frame(maxWidth:.infinity)
    }
}

// Only the negative profile crosses the document boundary. The picker makes
// a local copy, so a bounded read never follows up with a provider download.
private struct NegativeDocument:FileDocument {
    static var readableContentTypes:[UTType] { [.json] }
    let data:Data
    init(_ profile:NegativeProfile)throws {
        try NegativeEngine.validate(profile)
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
        data=try encoder.encode(profile)
    }
    init(configuration:ReadConfiguration)throws {
        guard let value=configuration.file.regularFileContents else { throw StudioError("无法读取负面词文件") }
        data=value
    }
    func fileWrapper(configuration:WriteConfiguration)throws->FileWrapper { FileWrapper(regularFileWithContents:data) }
    static func read(_ url:URL)throws->NegativeProfile {
        let scope=url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let handle=try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        let limit=256*1024
        guard let data=try handle.read(upToCount:limit+1),!data.isEmpty,data.count<=limit else {
            throw StudioError("文件为空或超过 256 KB")
        }
        guard let result=try? JSONDecoder().decode(NegativeProfile.self,from:data) else {
            throw StudioError("请选择从「负面词管理」导出的 JSON 配置文件。")
        }
        try NegativeEngine.validate(result)
        return result
    }
    static func preservingLocks(_ old:NegativeProfile,in incoming:NegativeProfile)throws->NegativeProfile {
        let fixed=old.rules.filter(\.locked)
        guard !fixed.isEmpty,old != incoming else { return incoming }
        func key(_ row:NegativeRule)->String { row.tag.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator:" ") }
        var next=incoming
        next.rules.removeAll { row in fixed.contains { $0.id==row.id || key($0)==key(row) } }
        next.rules += fixed
        if old.enabled && fixed.contains(where: \.enabled) { next.enabled=true }
        try NegativeEngine.validate(next)
        return next
    }
}

private struct NegativeTransfer:View {
    @ObservedObject var store:StudioStore
    private struct Change:Identifiable {
        let id=UUID()
        let before,after:NegativeProfile
    }
    @State private var importing=false
    @State private var selected:URL?
    @State private var exporting=false
    @State private var document:NegativeDocument?
    @State private var pending:Change?
    @State private var last:Change?
    @State private var message=""
    private var profile:NegativeProfile { store.settings.ucProfile }
    var body:some View {
        Section {
            Button { importing=true } label: { Label("导入 JSON",systemImage:"square.and.arrow.down") }.disabled(store.busy)
            Button {
                do {
                    document=try NegativeDocument(profile)
                    exporting=true
                } catch { message=error.localizedDescription }
            } label: { Label("导出 JSON",systemImage:"square.and.arrow.up") }
            Button("恢复默认配置"){ prepare { .standard } }.disabled(store.busy)
            if let last,profile==last.after {
                Button("撤销上次替换") {
                    guard !store.busy,profile==last.after else { return }
                    store.settings.ucProfile=last.before
                    self.last=nil
                    message="已还原替换前的配置。"
                }.disabled(store.busy)
            }
            if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("配置文件")
        } footer: {
            Text("只导出负面词规则与开关。导入和恢复默认会保留本机锁定词，替换后可在本页撤销。")
        }
        .sheet(isPresented:$importing,onDismiss: {
            if let url=selected { prepare { try NegativeDocument.read(url) } }
            selected=nil
        }) {
            StudioDocumentPicker(multiple:false) { urls in
                selected=urls.first
                importing=false
            }
        }
        .fileExporter(isPresented:$exporting,document:document,contentType:.json,defaultFilename:"无间梦境_负面词") { result in
            switch result {
            case .success: message="配置已导出。"
            case .failure(let error): message=error.localizedDescription
            }
        }
        .alert(item:$pending) { change in
            let active=change.after.rules.filter(\.enabled).count
            let mode=change.after.enabled ? (change.after.autoTune ? "自动对照":"仅基础词"):"旧版默认"
            return Alert(title:Text("替换负面词配置？"),
                         message:Text("替换后共 \(change.after.rules.count) 条，启用 \(active) 条。模式为\(mode)，本机锁定词保留。"),
                         primaryButton:.default(Text("确认替换")){ apply(change) },secondaryButton:.cancel())
        }
    }
    private func prepare(_ load:()throws->NegativeProfile) {
        do {
            guard !store.busy else { return }
            let result=try NegativeDocument.preservingLocks(profile,in:load())
            if profile==result { message="配置与当前相同。"; return }
            pending=Change(before:profile,after:result)
        } catch { message="未改动当前配置。"+error.localizedDescription }
    }
    private func apply(_ change:Change) {
        guard !store.busy,profile==change.before else { message="任务或配置已变化，请重新操作。"; return }
        store.settings.ucProfile=change.after
        last=change
        message="配置已替换。"
    }
}

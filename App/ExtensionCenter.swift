import SwiftUI
import UniformTypeIdentifiers

struct ExtensionCenter: View {
    @ObservedObject var store: StudioStore
    private enum SelectionMode: Int, Identifiable {
        case single, multiple
        var id: Int { rawValue }
    }
    @State private var importMode: SelectionMode?
    @State private var working = false
    @State private var legacy=false
    @State private var status = ""
    @State private var selected: AnalysisExtension?
    @State private var sample: URL?
    @State private var pendingDeletion: [AnalysisExtension] = []
    var body: some View {
        List {
            Section {
                Button { importMode = .single } label: { Label("从文件导入",systemImage:"square.and.arrow.down") }.accessibilityIdentifier("extensionImport")
                Button("批量导入文件") { importMode = .multiple }
                Text("渐进反推已内置画皮资料、画法识别与画师配比。同一原版扩展只应用一次，自定义内容仍可导入。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(legacy ? "收起兼容扩展":"兼容旧配方的可选扩展"){legacy.toggle()}.accessibilityIdentifier("legacyModules")
                if legacy {
                Button(store.huaPiExtension == nil ? "安装画皮 · 画风蒸馏器" : "更新画皮 · 使用内置版本") {
                    installBundled("HuaPiDistiller", ext: "zip")
                }
                Button("安装或更新画风识别 2.0 · 组装阶段") { installBundled("ArtStyleRecognition") }
                    .accessibilityIdentifier("installStyleSkill")
                Button("安装 NAI 画师串制作教程") { installBundled("NAIArtistMix") }
                    .accessibilityIdentifier("installArtistMix")
                }
                Text("预设支持 JSON、TXT，Skill 支持 SKILL.md 和 .skill 包，插件支持 JS 和带 manifest.json 的 ZIP。")
                    .font(.footnote).foregroundStyle(.secondary)
                if working { ProgressView("正在解析扩展…") }
                if !status.isEmpty { Text(status).font(.footnote).textSelection(.enabled) }
            }
            Section("已安装 · \(store.extensions.count)") {
                ForEach(store.extensions) { item in
                    HStack {
                        Button {
                            selected = item
                        } label: {
                            VStack(alignment:.leading,spacing:4) {
                                Text(item.name)
                                Text(item.kind.label + " · " + item.hooks.map(\.label).joined(separator:" / "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.borderless)
                        Spacer()
                        Toggle(item.name,isOn:Binding(get:{ item.enabled },set:{ enabled in
                            var items = store.extensions
                            if let i = items.firstIndex(where:{ $0.id == item.id }) {
                                items[i].enabled = enabled
                                save(items)
                            }
                        })).labelsHidden().fixedSize()
                        Button(role: .destructive) { pendingDeletion = [item] } label: {
                            Image(systemName: "trash").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("删除" + item.name)
                    }
                }.onDelete { offsets in
                    pendingDeletion = offsets.map { store.extensions[$0] }
                }.onMove { from,to in
                    var items = store.extensions
                    items.move(fromOffsets:from,toOffset:to)
                    save(items)
                }
            }
            StylePluginControls(store:store)
            Section("插件接口 v1") {
                Text("analyze(input)").font(.body.monospaced())
                Text("输入含 phase、goal、draft 和 reference。参考图含缩略图 dataURL 与 8 × 8 RGB 采样。返回文字或 JSON，供模型在指定阶段使用。")
                    .font(.footnote)
                Button("加载示例插件") {
                    do { let item = try ExtensionImport.parse(Data(Self.demo.utf8), filename:"构图观察.js")
                        save(store.extensions + [item]); status = "已加载构图观察示例" }
                    catch { status = error.localizedDescription }
                }
                if let sample { ShareLink("导出 JS 示例",item:sample) }
            }
        }.navigationTitle("反推扩展").toolbar { EditButton() }
        .disabled(working || store.busy)
        .alert("删除扩展？", isPresented: Binding(
            get: { !pendingDeletion.isEmpty },
            set: { if !$0 { pendingDeletion = [] } }
        ), presenting: pendingDeletion) { items in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                do {
                    try store.deleteExtensions(ids: Set(items.map(\.id)))
                    status = "已删除 · " + items.map(\.name).joined(separator: "、")
                } catch { status = error.localizedDescription }
            }
        } message: { items in
            Text(items.map { "「" + $0.name + "」" }.joined(separator: "、") + "将从已安装列表移除。")
        }
        .task {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("构图观察.js")
            do { try Self.demo.write(to:url,atomically:true,encoding:.utf8); sample = url }
            catch { status = error.localizedDescription }
        }
        .sheet(item:$selected) { item in
            NavigationStack {
                ScrollView { Text(item.source).font(.footnote.monospaced()).textSelection(.enabled).padding() }
                    .navigationTitle(item.name).toolbar { Button("完成") { selected = nil } }
            }
        }
        .sheet(item: $importMode) { mode in
            StudioDocumentPicker(multiple: mode == .multiple) { urls in
                importMode = nil
                if !urls.isEmpty { Task { await accept(urls) } }
            }
        }
    }
    private func installBundled(_ name: String, ext: String = "skill") {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext) else {
            status = "安装包中找不到这个 Skill"
            return
        }
        Task { await accept([url]) }
    }
    private func save(_ items: [AnalysisExtension]) {
        do { try store.updateExtensions(items) }
        catch { status = error.localizedDescription }
    }
    @MainActor private func accept(_ urls: [URL]) async {
        working = true
        defer { working = false }
        status = await store.importDocuments(urls, allowBackup: false)
    }
    static let demo = """
    function analyze(input) {
      const ref = input.reference;
      if (!ref) return { guidance: "结合文字需求判断构图与色调" };
      const pixels = ref.rgb8x8 || [];
      const light = pixels.reduce((sum,p) => sum + (p[0]*0.213 + p[1]*0.715 + p[2]*0.072), 0) / Math.max(1,pixels.length);
      return { orientation: ref.width > ref.height ? "landscape" : ref.width < ref.height ? "portrait" : "square",
               meanLuminance: Math.round(light), guidance: "结合主体和背景分别判断明暗，复核配方的光照词" };
    }
    """
}

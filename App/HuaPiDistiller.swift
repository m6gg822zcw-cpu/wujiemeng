import SwiftUI

struct HuaPiLibrary: Decodable {
    static let identifier = "huapi.style-distiller"
    struct Artist: Decodable, Identifiable {
        let id, tag, note, group: String
    }
    struct Preset: Decodable, Identifiable {
        let id, name, group, engine, artistStr, posStr, negStr, paramsText: String
        func fit(_ model: String) -> Int {
            let v5 = model == Settings.full5, v45 = model == "nai-diffusion-4-5-full"
            if (v5 && engine == "nai5") || (v45 && engine == "nai4.5") { return 2 }
            if ((v5 || v45) && engine == "universal") || (v45 && paramsText.contains("V4.5通用")) { return 1 }
            return 0
        }
        func matchLabel(_ model: String) -> String {
            ["当前版本待测","上游标注通用","上游首选"][fit(model)]
        }
    }
    let recipes: [Preset]
    let artists: [Artist]
    let directions: [String:String]
    let negative, source, credit: String
    static let bundled = Result<HuaPiLibrary, Error> {
        guard let url = Bundle.main.url(forResource: "HuaPiDistiller", withExtension: "zip") else {
            throw StudioError("安装包内缺少画皮蒸馏器")
        }
        let files = try ZipContents.read(Data(contentsOf: url), limit: ExtensionImport.byteLimit) { $0 == "library.json" }
        guard let data = files.first?.data else { throw StudioError("蒸馏资料缺失") }
        return try JSONDecoder().decode(HuaPiLibrary.self, from: data)
    }

    func evidence(for tag: String) -> String? {
        let key = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard key.hasPrefix("artist:") else { return nil }
        if let row = artists.first(where: { $0.tag.lowercased() == key }) { return row.tag + " · " + row.group + " · " + row.note }
        for recipe in recipes {
            for token in recipe.artistStr.components(separatedBy: ",") {
                let parts = token.components(separatedBy: "::").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                if parts.contains(key) { return recipe.name + " · " + token }
            }
        }
        return nil
    }
}

@MainActor extension StudioStore {
    var huaPiExtension: AnalysisExtension? {
        extensions.first { $0.kind == .plugin && $0.identifier == HuaPiLibrary.identifier }
    }
    func enableHuaPi() async throws {
        if huaPiExtension == nil {
            guard let url = Bundle.main.url(forResource: "HuaPiDistiller", withExtension: "zip") else { throw StudioError("缺少蒸馏器安装包") }
            let result = await importDocuments([url], allowBackup: false)
            guard huaPiExtension != nil else { throw StudioError(result) }
        }
        if let module = huaPiExtension, !module.enabled, let i = extensions.firstIndex(where: { $0.id == module.id }) {
            var next = extensions
            next[i].enabled = true
            try updateExtensions(next)
        }
    }
}

struct HuaPiBrowser: View {
    @ObservedObject var store: StudioStore
    @ObservedObject var agent: AgentEngine
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var search = ""
    @State private var status = ""
    @State private var blend = "自动"
    @State private var direction = ""
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("目标生图模型 · " + store.settings.naiLabel).font(.headline)
                    Text("工坊会自动检索画皮。选取资料可带回工坊，首张基准不使用画师、风格或作品预设。").font(.footnote).foregroundStyle(.secondary)
                    if !status.isEmpty { Text(status).font(.caption) }
                    Picker("画师配比", selection:$blend) {
                        ForEach(["自动","原作还原","均衡混搭","复合混搭"], id:\.self) { Text($0) }
                    }
                    if case .success(let library) = HuaPiLibrary.bundled {
                        Picker("画风方向", selection:$direction) {
                            Text("按参考图或描述判断").tag("")
                            ForEach(library.directions.keys.sorted(), id:\.self) { key in
                                let title = library.directions[key]?.components(separatedBy:"】").first?.replacingOccurrences(of:"【",with:"")
                                Text(title ?? key).tag(key)
                            }
                        }
                    }
                    Button("带入工坊") { use("") }.disabled(store.busy)
                    Picker("资料", selection: $page) {
                        Text("作品配方").tag(0); Text("分类画师").tag(1); Text("负面预设").tag(2)
                    }.pickerStyle(.segmented)
                }
                switch HuaPiLibrary.bundled {
                case .failure(let error): Text(error.localizedDescription)
                case .success(let data):
                    if page == 0 {
                        ForEach(data.recipes.filter { matches([$0.name,$0.id,$0.group,$0.artistStr]) }
                            .sorted { a,b in
                                let m = store.settings.naiModel
                                return a.fit(m) == b.fit(m) ? a.id < b.id : a.fit(m) > b.fit(m)
                            }) { row in
                            NavigationLink {
                                List {
                                    Section("画师与风格串") { Text(row.artistStr) }
                                    Section("正面画法词") { Text(row.posStr) }
                                    Section("作品负面词") { Text(row.negStr) }
                                    Section("上游推荐参数") { Text(row.paramsText) }
                                    Button("将这套画师候选带入工坊") { use(row.name + "（" + row.id + "）") }
                                    if !status.isEmpty { Text(status).font(.caption) }
                                }.textSelection(.enabled).navigationTitle(row.name)
                            } label: {
                                VStack(alignment:.leading) { Text(row.name); Text(row.matchLabel(store.settings.naiModel)).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    } else if page == 1 {
                        ForEach(data.artists.filter { matches([$0.tag,$0.note,$0.group]) }) { row in
                            Button { use(row.tag) } label: {
                                VStack(alignment:.leading) { Text(row.tag); Text(row.group + " · " + row.note).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    } else {
                        Section("独立负面预设") { Text(data.negative).textSelection(.enabled) }
                        Button("带入这套负面预设") { use("使用独立负面预设") }
                    }
                    Section { Text(data.credit).font(.caption) }
                }
            }.disabled(store.busy).navigationTitle("画皮资料").searchable(text:$search, prompt:"作品、画师或画法")
            .toolbar { Button("完成") { dismiss() } }
        }
    }
    private func matches(_ fields: [String]) -> Bool {
        search.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(search) }
    }
    private func use(_ selection:String) {
        let note=store.goal.components(separatedBy:"\n").filter{ !$0.hasPrefix("画皮候选：") && !$0.isEmpty }
        let choices=[selection,blend=="自动" ? "":blend,direction].filter{!$0.isEmpty}
        store.goal=(note+(choices.isEmpty ? []:["画皮候选："+choices.joined(separator:" · ")])).joined(separator:"\n")
        if let library=try? HuaPiLibrary.bundled.get(),
           let row=library.recipes.first(where:{selection.contains("（"+$0.id+"）")}) {
            store.preferredFormula=StyleFormula.hp(row,library:library,model:store.settings.naiModel)
        }
        store.tab=0
        dismiss()
    }
}

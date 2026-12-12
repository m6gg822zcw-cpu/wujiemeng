import SwiftUI

struct NAIEntry: Identifiable {
    let kind, tag, alias, evidence: String
    let v45, v5: Int
    let key: String
    var id: String { kind + "/" + tag }
    var isArtist: Bool { kind == "artist" }
    var category: String {
        switch kind {
        case "artist": return "画师"
        case "character": return "角色"
        case "recipe": return "配方"
        case "style": return "画风"
        default: return "通用"
        }
    }
    init(_ kind: String, _ tag: String, alias: String = "", evidence: String = "", v45: Int = 0, v5: Int = 0) {
        self.kind=kind; self.tag=tag; self.alias=alias; self.evidence=evidence
        self.v45=v45; self.v5=v5
        key = PromptBuilder.artistKey(tag)
    }
    func hits(_ model: String) -> Int {
        if model == Settings.full5 { return v5 }
        return model.hasPrefix("nai-diffusion-4-5-") ? v45 : 0
    }
    func basis(_ model: String) -> String {
        let n=hits(model)
        let series = model == Settings.full5 ? "V5" : "V4.5"
        let stats = n > 0 ? "\(series) 样本出现 \(n) 次" : "当前版本待实测"
        return evidence.isEmpty ? stats : evidence + " · " + stats
    }
    var source: String {
        if evidence.hasPrefix("画皮"), let library = try? HuaPiLibrary.bundled.get() { return library.source }
        return "https://huggingface.co/DraconicDragon/Kaloscope-onnx/blob/85212110cdf009f73916336ba1817c78badfff18/v2.0/class_mapping.csv"
    }
}

struct NAICatalog {
    static let shared = NAICatalog()
    let entries: [NAIEntry]
    let counts: [String:Int]
    static let aliases = ["watercolor (medium)":"水彩","oil painting (medium)":"油画 厚涂","lineart":"线稿 线条",
                          "backlighting":"逆光","sunlight":"阳光","rim lighting":"轮廓光","soft lighting":"柔光",
                          "high contrast":"高对比","monochrome":"单色 黑白","sketch":"草稿 素描","gradient background":"渐变背景",
                          "blue eyes":"蓝眼 蓝瞳","long hair":"长发","short hair":"短发","black hair":"黑发",
                          "white dress":"白色连衣裙 白裙","sky":"天空","night":"夜晚","rain":"雨天","snow":"雪景",
                          "portrait":"肖像","close-up":"特写","upper body":"上半身","full body":"全身","from side":"侧面",
                          "looking at viewer":"看向观众","depth of field":"景深","blurry background":"背景虚化","solo":"单人"]
    init() {
        var rows = [NAIEntry]()
        let lib = try? HuaPiLibrary.bundled.get()
        var notes = [String:String]()
        for row in lib?.artists ?? [] where row.tag.lowercased().hasPrefix("artist:") {
            notes[PromptBuilder.artistKey(row.tag)] = row.group + " " + row.note
        }
        if let path=Bundle.main.url(forResource:"NAICatalog",withExtension:"tsv"),
           let data=try? String(contentsOf:path,encoding:.utf8) {
            for line in data.split(separator:"\n") {
                let parts=line.split(separator:"\t",omittingEmptySubsequences:false)
                guard parts.count==4, let n=Int(parts[2]), let m=Int(parts[3]) else { continue }
                let kind=String(parts[0]), tag=String(parts[1])
                let k=PromptBuilder.artistKey(tag)
                let alias = kind=="artist" ? notes.removeValue(forKey:k) : Self.aliases[k]
                rows.append(NAIEntry(kind,tag,alias:alias ?? "",evidence:kind=="artist" ? "Kaloscope 2.0" : "WD14 v2",v45:n,v5:m))
            }
        }
        for (key,note) in notes { rows.append(NAIEntry("artist","artist:"+key,alias:note,evidence:"画皮资料")) }
        for row in lib?.artists ?? [] where !row.tag.lowercased().hasPrefix("artist:") {
            rows.append(NAIEntry("style",row.tag,alias:row.note,evidence:"画皮资料"))
        }
        for row in lib?.recipes ?? [] {
            rows.append(NAIEntry("recipe",row.name,alias:row.group+" "+row.artistStr,evidence:"画皮配方 · "+row.engine))
        }
        entries = rows
        counts=rows.reduce(into: [:]) { $0[$1.kind, default:0]+=1 }
    }

    func find(_ raw:String, model:String, type:String = "", limit:Int = 10) -> [NAIEntry] {
        let q=PromptBuilder.artistKey(String(raw.prefix(100)))
        let filter = raw.lowercased().hasPrefix("artist:") ? "artist" : type
        var matches = [(Int,Int,NAIEntry)]()
        for e in entries where filter.isEmpty || filter==e.kind {
            let rank: Int
            if q.isEmpty { rank=4 }
            else if q==e.key { rank=0 }
            else if e.key.hasPrefix(q) { rank=1 }
            else if e.key.contains(q) { rank=2 }
            else if !e.alias.isEmpty && e.alias.lowercased().contains(q) { rank=3 }
            else { continue }
            matches.append((rank,e.hits(model),e))
        }
        matches.sort {
            if $0.0 != $1.0 { return $0.0 < $1.0 }
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.2.tag < $1.2.tag
        }
        return matches.prefix(max(0,min(limit,60))).map { $0.2 }
    }
}

struct NAICatalogView: View {
    @ObservedObject var store: StudioStore
    @State private var query=""
    @State private var kind=""
    @State private var rows=[NAIEntry]()
    @State private var counts=[String:Int]()
    @State private var message=""
    var body: some View {
        List {
            Section {
                Text("画师 \(counts["artist"] ?? 0) · 通用 \(counts["tag"] ?? 0) · 角色 \(counts["character"] ?? 0) · 配方 \(counts["recipe"] ?? 0)")
                    .font(.subheadline.weight(.medium))
                Text("仅查手机内资料。模型可直接检索。公开样本按 V4.5、V5 分开统计，同系列不区分 Full 和 Curated。出现次数仅供参考，权重仍需测图。")
                    .font(.footnote).foregroundStyle(.secondary)
                Picker("分类",selection:$kind) {
                    Text("全部").tag("")
                    Text("画师").tag("artist")
                    Text("通用").tag("tag")
                    Text("角色").tag("character")
                    Text("配方").tag("recipe")
                }.pickerStyle(.segmented)
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text(store.settings.naiLabel+" · 社区资料") }
            Section {
                if rows.isEmpty { Text("暂无匹配条目").foregroundStyle(.secondary) }
                ForEach(rows) { item in
                    HStack {
                        VStack(alignment:.leading,spacing:4) {
                            Text(item.tag).font(.headline).textSelection(.enabled)
                            Text(item.category+" · "+item.basis(store.settings.naiModel)).font(.caption).foregroundStyle(.secondary)
                            if !item.alias.isEmpty { Text(item.alias).font(.footnote).textSelection(.enabled) }
                        }
                        Spacer()
                        if item.isArtist {
                            Button("收藏") {
                                do {
                                    _ = try store.addArtist(tag:item.tag,source:item.source,evidence:item.basis(store.settings.naiModel),note:item.alias)
                                    message="已加入画师库 · "+item.tag
                                } catch { message=error.localizedDescription }
                            }.buttonStyle(.borderless).disabled(store.busy)
                        }
                    }
                }
            } header: { Text("最多显示 60 条 · 支持英文标签和部分中文别名") }
            NavigationLink("来源与授权") {
                ScrollView {
                    Text(Bundle.main.url(forResource:"CatalogNotices",withExtension:"txt").flatMap { try? String(contentsOf:$0,encoding:.utf8) } ?? "资料说明不可用")
                        .font(.footnote).textSelection(.enabled).padding()
                }.navigationTitle("来源与授权")
            }
        }.navigationTitle("NAI 本地资料库")
        .searchable(text:$query,prompt:"例如 水彩、blue eyes、画师名")
        .task(id:[query,kind,store.settings.naiModel]) {
            let term=query, type=kind, target=store.settings.naiModel
            if !term.isEmpty { try? await Task.sleep(nanoseconds:180_000_000) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority:.userInitiated) {
                let db=NAICatalog.shared
                return (db.counts,db.find(term,model:target,type:type,limit:60))
            }.value
            if !Task.isCancelled { counts=result.0; rows=result.1 }
        }
    }
}

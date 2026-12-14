import SwiftUI
import UIKit

// Counts from different snapshots have different coverage. Never sum or rank by them.
struct StyleDatabase {
    struct Entry {
        let name:String
        let inList:Bool
        let theta,mz:Int
        var source:String {
            if theta>0 { return StyleDatabase.explorer+"app/data.js" }
            if mz>0 { return StyleDatabase.illust }
            return StyleDatabase.explorer+"Illustrious-NoobAI-33k-Compatible-Artists.txt"
        }
        var counts:[String:Int] {
            var result=[String:Int]()
            if theta>0 { result["ThetaCursed"]=theta }
            if mz>0 { result["MzMaXaM"]=mz }
            return result
        }
        var catalogues:[String] {
            var result=[String]()
            if theta>0 || inList { result.append("ThetaCursed") }
            if mz>0 { result.append("MzMaXaM") }
            return result
        }
    }
    static let explorer="https://github.com/ThetaCursed/Illustrious-NoobAI-Style-Explorer/blob/ef220b46f2b67f5e7f82291e92a6a8ebac9fb781/"
    static let illust="https://github.com/MzMaXaM/Illustruous-Artists/blob/a64960bf03f01538f77d852f0527ba8e7bea6583/noobai-artists.csv"
    static let shared=StyleDatabase()
    let artists:[String:Entry]
    let profiles:[String:[String]]
    let dictionary:Set<String>
    init() {
        var rows=[String:Entry]()
        if let url=Bundle.main.url(forResource:"StyleArtists",withExtension:"tsv"),
           let tsv=try? String(contentsOf:url,encoding:.utf8) {
            rows.reserveCapacity(34000)
            for line in tsv.split(separator:"\n") {
                let bits=line.split(separator:"\t")
                guard bits.count==4,let a=Int(bits[2]),let b=Int(bits[3]) else { continue }
                let key=String(bits[0])
                rows[key]=Entry(name:key,inList:bits[1]=="1",theta:a,mz:b)
            }
        }
        artists=rows
        let features=Bundle.main.url(forResource:"StyleFeatures",withExtension:"json").flatMap { try? Data(contentsOf:$0) }
        profiles=features.flatMap { try? JSONDecoder().decode([String:[String]].self,from:$0) } ?? [:]
        dictionary=Set(NAICatalog.shared.entries.filter { $0.kind=="tag" || $0.kind=="style" }
            .map { $0.key.replacingOccurrences(of:" ",with:"_") })
    }
    struct Hit {
        let entry:Entry
        let matched:[String]
        let part:String
        var lead:ArtistLead? {
            let traits=matched.isEmpty ? "精确名录匹配":matched.joined(separator:"、")
            return ArtistLead(entry.name,channel:.local,source:entry.source,focus:part+" · "+traits,
                              evidence:entry.catalogues.joined(separator:" / ")+" · 名录线索，需核对样图")
        }
    }
    struct Query {
        var names=[String]()
        var terms=[PaintTerm]()
        var explicitArtists=Set<String>()
        static func parse(_ raw:[String]) throws -> Self {
            guard (1...12).contains(raw.count) else { throw StudioError("请给出 1–12 个独立风格词或画师名") }
            var q=Self(),seen=Set<String>()
            for input in raw {
                let val=input.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
                guard !val.isEmpty,val.utf8.count<=96,
                      val.range(of:#"(?:https?[:/]|www\.|(?<![a-z0-9])sk[-_]|bearer|token|password|api[ _-]?key|密钥|口令|密码|[\r\n@?=/\\,，])"#,options:.regularExpression)==nil
                    else { throw StudioError("只允许独立的公开标签，不要提交网址、原文或凭据") }
                let word=try DanAPI.word(val)
                guard seen.insert(word).inserted else { continue }
                let eq=val.replacingOccurrences(of:"_",with:" ")
                if let term=PaintTerm.all.first(where:{ t in
                    t.word==word || ([t.label,t.search]+t.aliases).contains { $0.lowercased()==eq }
                }) { q.terms.append(term) }
                else { q.names.append(word); if val.hasPrefix("artist:") { q.explicitArtists.insert(word) } }
            }
            return q
        }
    }
    func rank(terms:[PaintTerm],part:String,excluding:Set<String>=[])->[Hit] {
        let requested=Set(terms.map(\.label))
        guard !requested.isEmpty else { return [] }
        // Broader and adjacent search terms aid discovery only. Never carry
        // expansion terms into image observations, verified tags or weights.
        let expansions:[String:[String]]=[
            "光影":["逆光","轮廓光","明暗对照","侧光","顶光","漫射光","体积光","柔光","斑驳光"],
            "暗调":["明暗对照","低饱和"],"刮刀笔触":["油画","可见笔触","厚重纹理"],
            "透光散射":["半透明","逆光"],"锐利高光":["高光","金属质感"],
            "90年代":["复古","赛璐璐"],"色差":["颗粒","复古"],
            "厚涂":["细腻厚涂","块面厚涂","可见笔触"],"线稿":["细线","粗线","排线","彩色线稿"],
            "半写实":["日系半写实","写实插画"]]
        let related=Set(requested.flatMap { expansions[$0] ?? [] }).subtracting(requested)
        var scores=[(Int,Hit)]()
        for (key,traits) in profiles {
            guard !excluding.contains(key),let entry=artists[key] else { continue }
            let matched=traits.filter { requested.contains($0) }
            let near=traits.filter { related.contains($0) }
            guard !matched.isEmpty || !near.isEmpty else { continue }
            let axes=Set(matched.map(StyleRecognitionPlugin.axis))
            let score=matched.reduce(0) { $0+(StyleRecognitionPlugin.broad.contains($1) ? 1:4) }+axes.count*2
            let terms=matched.isEmpty ? near.map { "初筛·"+$0 }:matched
            scores.append((score*4+min(3,near.count),Hit(entry:entry,matched:terms,part:part)))
        }
        return scores.sorted { $0.0 == $1.0 ? $0.1.entry.name<$1.1.entry.name : $0.0>$1.0 }.map { $0.1 }
    }
    func search(_ q:Query,secondary:[PaintTerm]=[],excluding:Set<String>=[])->[Hit] {
        var seen=excluding,hits=[Hit]()
        for name in q.names {
            guard let row=artists[name],seen.insert(name).inserted else { continue }
            hits.append(Hit(entry:row,matched:[],part:"点名查询"))
        }
        let base=rank(terms:q.terms,part:secondary.isEmpty ? "画法":"主风格",excluding:seen)
        let aux=rank(terms:secondary,part:"辅风格",excluding:seen)
        for h in DiscoveryOrder.interleave([base,aux]) where seen.insert(h.entry.name).inserted { hits.append(h) }
        return Array(hits.prefix(5))
    }
}

// This is an exact, category-aware metadata check. A prefix hit or a tombstone is not evidence.
extension DanAPI {
    func styleTag(_ raw:String,artist:Bool) async throws -> DanTag? {
        let word=try Self.word(raw)
        var parts=URLComponents()
        parts.scheme="https"; parts.host=Self.host; parts.path="/tags.json"
        parts.queryItems=[URLQueryItem(name:"search[name_matches]",value:word),
                          URLQueryItem(name:"search[category]",value:artist ? "1":"0"),
                          URLQueryItem(name:"limit",value:"5")]
        parts.percentEncodedQuery=parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let url=parts.url,Self.validEndpoint(url) else { throw StudioError("D 站标签地址无效") }
        let data=try await transport.get(url,image:false)
        try Task.checkCancellation()
        let rows=try JSONDecoder().decode([DanTag].self,from:data)
        return rows.first { $0.name==word && $0.category==(artist ? 1:0) && !$0.is_deprecated &&
            $0.post_count>0 && !DanPost.noAuthor.contains($0.name) }
    }
}

struct StyleLayers:Codable {
    struct Part:Codable {
        var labels:[String]
        var areas:[String]
        var terms:[PaintTerm] { labels.compactMap { key in PaintTerm.all.first { $0.label==key } } }
        var description:String {
            guard !labels.isEmpty else { return "未发现独立辅画法" }
            return (areas.isEmpty ? "整体":areas.joined(separator:"、"))+" · "+labels.joined(separator:"、")
        }
    }
    var base,secondary:Part
    var percent:Int
    var fused:Bool { !secondary.labels.isEmpty }
    static let areas=["整体","脸部","五官","轮廓","皮肤","头发","衣物","金属","背景","光效","环境","线条","上色","材质"]
    static func decode(_ raw:String,cues:[StyleRecognitionPlugin.Cue])->Self {
        let strong=cues.filter { $0.confidence>=75 }
        var main=Part(labels:strong.map(\.term.label),areas:[])
        var aux=Part(labels:[],areas:[])
        let mono=Self(base:main,secondary:aux,percent:100)
        let text=String(raw.prefix(12000))
        guard let a=text.firstIndex(of:"{"),let b=text.lastIndex(of:"}"),a<b,
              let root=try? JSONSerialization.jsonObject(with:Data(text[a...b].utf8)) as? [String:Any],
              let fused=root["is_fused_style"] as? NSNumber,CFGetTypeID(fused)==CFBooleanGetTypeID(),fused.boolValue,
              let items=root["features"] as? [[String:Any]] else { return mono }
        main.labels=[]
        for cue in strong {
            let key=cue.term.label
            guard let item=items.prefix(32).first(where: { ($0["term"] as? String)==key && ScoreInput.integer($0["confidence"])==cue.confidence }) else { continue }
            let area=item["region"] as? String ?? ""
            if item["layer"] as? String=="secondary" {
                guard areas.contains(area),area != "整体" else { return mono }
                aux.labels.append(key)
                if !aux.areas.contains(area) { aux.areas.append(area) }
            } else {
                main.labels.append(key)
                if areas.contains(area),!main.areas.contains(area) { main.areas.append(area) }
            }
        }
        let basis=Set(["笔触","边线","造型","上色"])
        let anchors=main.labels.contains { basis.contains(StyleRecognitionPlugin.axis($0)) }
        let extra=Set(aux.labels.map(StyleRecognitionPlugin.axis))
        guard anchors,main.labels.count>=2,aux.labels.count>=2,
              !extra.isDisjoint(with:["笔触","上色","边线","质感","光影"]),
              extra.count>=2 || !extra.isDisjoint(with:basis),
              main.areas.isEmpty || Set(main.areas) != Set(aux.areas) else { return mono }
        let p=ScoreInput.integer(root["base_percent"]) ?? 65
        return Self(base:main,secondary:aux,percent:(60...70).contains(p) ? p:65)
    }
    var macro:String {
        let terms=Set(base.labels)
        let painted = !terms.isDisjoint(with:["厚涂","块面厚涂","细腻厚涂","油画","刮刀笔触"])
        if painted && !terms.isDisjoint(with:["线稿","彩色线稿","细线","粗线"]) { return "伪厚涂" }
        if painted { return "厚涂" }
        for t in ["赛璐璐","平涂","水墨","水彩","素描","像素","漫画","Q版","日系半写实","写实插画","半写实","写实","线稿","排线"] where terms.contains(t) {
            return t=="排线" ? "线稿":t
        }
        return "大类待确认"
    }
    var granular:String {
        let terms=Set(base.labels)
        var details=[String]()
        for axis in ["光影","边线","笔触","上色","造型","质感","配色","空间"] {
            let words=base.labels.filter { $0 != macro && StyleRecognitionPlugin.axis($0)==axis && !StyleRecognitionPlugin.broad.contains($0) }
            if !words.isEmpty { details.append(words.joined(separator:"＋")) }
        }
        if terms.contains("复古") && (macro=="赛璐璐" || macro=="平涂") { details.insert("复古赛璐璐",at:0) }
        let name=details.prefix(5).joined(separator:" · ")
        return [macro,name,details.count<2 ? "细分依据不足":""].filter { !$0.isEmpty }.joined(separator:" / ")
    }
    var mechanism:String {
        if base.labels.isEmpty { return "缺少可靠画面依据，尚不能判断融合" }
        return fused ? base.description+"；"+secondary.description+"。":"未确认独立的局部画法，按单一风格处理"
    }
    var summary:String {
        var lines=[granular,"主风格 \(percent)% · "+base.description]
        if fused { lines.append("辅风格 \(100-percent)% · "+secondary.description) }
        else { lines.append(mechanism) }
        return lines.joined(separator:"\n")
    }
}

// Store the observed layers and the checked IDs. Rebuild the public JSON from current
// weights every time so edits, swaps and rollback never inherit a stale prompt.
struct StyleEvidence:Codable {
    var layers:StyleLayers
    var verified:[String:String]  // UUID to normalized artist label
    var techniqueTags:[String]
    func report(_ recipe:Recipe,library:[ArtistRecord])->StyleReport {
        var anchors=[StyleReport.Anchor](),parts=[String]()
        let main=recipe.artists.filter { $0.role=="核心" }
        let rest=recipe.artists.filter { $0.role != "核心" }
        for item in main+rest where anchors.count<3 {
            guard let raw=library.first(where:{$0.id==item.id})?.tag,
                  let name=try? DanAPI.word(item.outputTag ?? raw),verified[item.id.uuidString]==name,
                  !anchors.contains(where:{ $0.tag==name }) else { continue }
            var single=recipe
            single.artists=[item]
            guard let token=try? PromptBuilder.artistString(single,library:library) else { continue }
            let role=item.role ?? "辅助"
            let useBase=role=="核心" || !layers.fused
            let region=useBase ? layers.base:layers.secondary
            anchors.append(.init(tag:name,role:role+" · "+region.description))
            parts.append(token)
        }
        func layer(_ part:StyleLayers.Part,_ ratio:Int)->StyleReport.Layer {
            let tags=part.terms.filter { techniqueTags.contains($0.word) }.map { $0.word.replacingOccurrences(of:"_",with:" ") }
            return .init(description:part.description,tags:tags.joined(separator:", "),
                         weight_ratio:String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),Double(ratio)/100))
        }
        let base=layer(layers.base,layers.percent),aux=layer(layers.secondary,100-layers.percent)
        let terms=Set(techniqueTags)
        let current=StyleFilter.style(recipe.style,allowed:terms)
        if !current.isEmpty { parts.append(current) }
        return StyleReport(macro_category:layers.macro,granular_substyle:layers.granular,is_fused_style:layers.fused,
            fusion_breakdown:.init(base_style:base,secondary_style:aux,fusion_mechanism:layers.mechanism),
            verified_artist_anchors:anchors,final_nai_prompt_snippet:parts.joined(separator:", "))
    }
}

struct StyleReport:Codable {
    struct Layer:Codable { let description,tags,weight_ratio:String }
    struct Split:Codable { let base_style,secondary_style:Layer;let fusion_mechanism:String }
    struct Anchor:Codable { let tag,role:String }
    let macro_category,granular_substyle:String
    let is_fused_style:Bool
    let fusion_breakdown:Split
    let verified_artist_anchors:[Anchor]
    let final_nai_prompt_snippet:String
    var json:String {
        let encoder=JSONEncoder()
        encoder.outputFormatting=[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        guard let data=try? encoder.encode(self) else { return "" }
        return String(decoding:data,as:UTF8.self)
    }
}

enum StyleFilter {
    static let quality:Set<String>=["best_quality","masterpiece","expert_shading","high_quality","amazing_quality",
        "very_aesthetic","absurdres","highres","ultra_detailed","highest_quality","great_quality","very_high_quality",
        "4k","8k","top_quality","excellent_quality","aesthetic","extremely_detailed","incredible_absurdres"]
    static func core(_ raw:String)->String {
        var tag=raw.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        tag=tag.replacingOccurrences(of:#"^\s*[+-]?(?:[0-9.]+)\s*::\s*|\s*::\s*$"#,with:"",options:.regularExpression)
        tag=tag.trimmingCharacters(in:CharacterSet(charactersIn:"{}[] \t"))
        if tag.hasPrefix("("),tag.hasSuffix(")") {
            tag=String(tag.dropFirst().dropLast()).replacingOccurrences(of:#":\s*[0-9.]+$"#,with:"",options:.regularExpression)
        }
        return tag.split(whereSeparator:{ $0.isWhitespace || $0=="_" }).joined(separator:"_")
    }
    static func style(_ raw:String,allowed:Set<String>?=nil)->String {
        var seen=Set<String>(),result=[String]()
        let words=String(raw.prefix(12000)).components(separatedBy:CharacterSet(charactersIn:",，\n"))
        // Preserve a numeric group around its surviving words, even if the
        // quality tag was its first or last member.
        var group=[String](),weight=""
        func flush() {
            if !group.isEmpty {
                let value=group.joined(separator:", ")
                result.append(weight.isEmpty ? value : weight+"::"+value+"::")
            }
            group=[];weight=""
        }
        for rawPiece in words {
            var piece=rawPiece.trimmingCharacters(in:.whitespacesAndNewlines)
            if let marker=piece.range(of:#"^[+-]?[0-9.]+\s*::"#,options:.regularExpression) {
                flush()
                let prefix=String(piece[marker].dropLast(2)).trimmingCharacters(in:.whitespaces)
                if let number=Double(prefix),number.isFinite,abs(number)<=5 { weight=prefix }
                piece=String(piece[marker.upperBound...]).trimmingCharacters(in:.whitespaces)
            }
            let end=piece.hasSuffix("::")
            if end { piece=String(piece.dropLast(2)).trimmingCharacters(in:.whitespaces) }
            let key=core(piece)
            if !key.isEmpty,!quality.contains(key),!key.hasPrefix("artist:"),!key.hasPrefix("artist_"),
               allowed?.contains(key) ?? true,seen.insert(key).inserted {
                group.append(piece)
            }
            if end || weight.isEmpty { flush() }
        }
        flush()
        return result.joined(separator:", ")
    }
}

struct StyleReportView:View {
    let evidence:StyleEvidence
    let recipe:Recipe
    let library:[ArtistRecord]
    var body:some View {
        let report=evidence.report(recipe,library:library)
        DisclosureGroup("主辅画风与核验结果") {
            VStack(alignment:.leading,spacing:10) {
                Text(evidence.layers.summary).textSelection(.enabled)
                if report.verified_artist_anchors.isEmpty {
                    Text("暂无同时通过标签和样图核验的画师。试配画师保留在完整配方中。").foregroundStyle(.secondary)
                }
                ForEach(report.verified_artist_anchors,id:\.tag) { anchor in
                    Text(anchor.tag+" · "+anchor.role).foregroundStyle(Theme.cyan)
                }
                let snippet=report.final_nai_prompt_snippet
                if !snippet.isEmpty {
                    Text(snippet).font(.footnote.monospaced()).textSelection(.enabled)
                    Button("复制核验风格串") { UIPasteboard.general.string=snippet }
                }
                Button("复制画风 JSON") { UIPasteboard.general.string=report.json }
            }.font(.footnote).padding(.top,8).frame(maxWidth:.infinity,alignment:.leading)
        }.font(.subheadline)
    }
}

struct StyleLookupView:View {
    @State private var query=""
    @State private var message="正在读取名录…"
    @State private var hits=[StyleDatabase.Hit]()
    var body:some View {
        List {
            Section {
                Text(message).font(.subheadline)
                Text("可输入精确画师名或多个技法，用逗号分开。特征关联用于初选。计数按来源分列，不参与排序或权重计算。").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(hits,id:\.entry.name) { hit in
                VStack(alignment:.leading,spacing:6) {
                    Text("artist:"+hit.entry.name).font(.headline).textSelection(.enabled)
                    Text(hit.matched.isEmpty ? "名录命中":hit.matched.joined(separator:" · ")).foregroundStyle(Theme.cyan)
                    ForEach(hit.entry.catalogues,id:\.self) { name in
                        Text(name+" · "+(hit.entry.counts[name].map { "作品计数 "+String($0) } ?? "未提供计数"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(.vertical,4)
            }
        }.navigationTitle("跨模型画风库")
        .searchable(text:$query,prompt:"无描边，逆光，半写实 或 wlop")
        .task(id:query) {
            let raw=query
            if !raw.isEmpty { try? await Task.sleep(for:.milliseconds(240)) }
            guard !Task.isCancelled else { return }
            let result=await Task.detached(priority:.userInitiated) { () -> (String,[StyleDatabase.Hit]) in
                let db=StyleDatabase.shared
                let terms=raw.components(separatedBy:CharacterSet(charactersIn:",，、")).filter { !$0.isEmpty }
                if terms.isEmpty { return ("画师名 \(db.artists.count) · 特征档案 \(db.profiles.count)",[]) }
                guard let q=try? StyleDatabase.Query.parse(terms) else { return ("请使用单个画师名或独立风格词",[]) }
                let rows=db.search(q)
                return (rows.isEmpty ? "未命中，试试拆分技法或核对拼写":"本机初选 \(rows.count) 位",rows)
            }.value
            guard !Task.isCancelled else { return }
            message=result.0;hits=result.1
        }
    }
}

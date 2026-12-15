import Foundation

// Only these fixed terms can leave the app during automatic searches.
struct PaintTerm {
    let label,word:String
    let aliases:[String]
    init(_ label:String,_ word:String,_ aliases:[String]=[]) {
        self.label=label; self.word=word; self.aliases=aliases
    }
    var search:String { word.replacingOccurrences(of:"_",with:" ").replacingOccurrences(of:" (medium)",with:"") }
    static let all:[PaintTerm]=[
        .init("厚涂","painting_(medium)",["厚塗","厚塗り","painterly"]),
        .init("赛璐璐","cel_shading",["赛璐","セル塗り","cel shaded"]),
        .init("半写实","semi-realistic",["semi realistic"]),
        .init("水彩","watercolor_(medium)",["水彩画"]),
        .init("油画","oil_painting_(medium)"),.init("水墨","ink_(medium)",["水墨画"]),
        .init("线稿","lineart",["线条","line art"]),.init("细线","thin_lineart",["细腻线","细描"]),
        .init("粗线","thick_lineart"),.init("平涂","flat_color",["平塗"]),
        .init("写实","realistic",["写实风"]),.init("柔光","soft_lighting",["柔和光"]),
        .init("光影","dramatic_lighting",["戏剧光"]),.init("逆光","backlighting",["backlit"]),.init("高对比","high_contrast"),
        .init("低饱和","muted_color",["低彩度","desaturated"]),.init("鲜艳","vibrant_colors",["高饱和"]),
        .init("粉彩","pastel_colors",["马卡龙"]),.init("黑白","monochrome"),
        .init("素描","sketch",["草稿"]),.init("像素","pixel_art"),
        .init("漫画","comic",["manga"]),.init("复古","retro_artstyle"),
        .init("Q版","chibi"),.init("光晕","bloom"),
        .init("轮廓光","rim_lighting",["rim light","边缘光","勾边光"]),
        .init("侧光","side_lighting",["sidelighting"]),.init("顶光","top_lighting",["光从上方"]),
        .init("漫射光","diffuse_lighting",["散射光","漫反射光"]),
        .init("体积光","volumetric_lighting",["god rays","丁达尔"]),
        .init("斑驳光","dappled_sunlight",["树影光斑","斑驳光影"]),
        .init("明暗对照","chiaroscuro",["明暗法","强明暗"]),
        .init("可见笔触","brush_strokes",["笔触明显","笔触感","visible brushstrokes"]),
        .init("块面厚涂","impasto",["块面感","色块厚涂"]),
        .init("细腻厚涂","smooth_shading",["细腻叠色","柔滑厚涂"]),
        .init("日系半写实","semi_realistic",["二次元半写实"]),
        .init("写实插画","realistic_illustration",["写实系插画"]),
        .init("弱线稿","faint_lineart",["弱描线"]),.init("无描线","lineless",["无线稿","没骨","无描边"]),
        .init("彩色线稿","colored_lineart",["彩色描线"]),
        .init("硬边阴影","hard_shadows",["硬边","硬阴影","硬光"]),
        .init("柔边阴影","soft_shadows",["软边","柔边","柔和阴影"]),
        .init("渐变上色","gradient_shading",["渐变色","渐层上色"]),
        .init("环境遮蔽","ambient_occlusion",["环境光遮蔽"]),
        .init("哑光","matte",["磨砂"]),.init("高光","specular_highlights",["镜面反射"]),
        .init("颗粒","film_grain",["颗粒感"]),.init("水润","glossy",["湿润感"]),
        .init("金属质感","metallic",["金属感"]),.init("厚重纹理","textured",["粗糙质感"]),
        .init("纸张纹理","paper_texture",["纸纹"]),.init("半透明","translucent"),
        .init("低对比","low_contrast"),.init("冷暖对比","color_contrast",["冷暖反差"]),
        .init("冷色调","cool_colors",["冷调"]),.init("暖色调","warm_colors",["暖调"]),
        .init("浅景深","depth_of_field"),.init("空气透视","atmospheric_perspective",["大气透视"]),
        .init("排线","crosshatching",["交叉排线"]),.init("晕染","bleeding",["水彩渗色"]),
        .init("刮刀笔触","palette_knife"),.init("透光散射","subsurface_scattering",["次表面散射"]),
        .init("色差","chromatic_aberration"),.init("90年代","1990s_(style)"),
        .init("暗调","low_key",["低调光"]),.init("锐利高光","sharp_highlights"),
        .init("背景虚化","blurry_background",["虚化背景"])
    ]
    var atlasKeywords:[String] {
        if AtlasQueryBook.descriptive(label) || AtlasQueryBook.descriptive(search) {return []}
        var seen=Set<String>()
        var phrases=[label,search]
        switch label {
        case "块面厚涂","细腻厚涂","可见笔触":phrases.append("厚涂")
        case "日系半写实","写实插画":phrases.append("半写实")
        case "轮廓光","侧光","顶光","体积光","柔光","漫射光","斑驳光","明暗对照":phrases.append("光影")
        case "弱线稿","彩色线稿","粗线","细线":phrases.append("线稿")
        case "硬边阴影","柔边阴影":phrases.append("阴影")
        default:break
        }
        return phrases.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    func matches(_ raw:String)->Bool {
        let clean=raw.lowercased().replacingOccurrences(of:"_",with:" ")
        return ([label,search]+aliases).contains { v in
            let term=v.lowercased()
            if term.unicodeScalars.contains(where:{ !$0.isASCII }) { return clean.contains(term) }
            return clean.range(of:"(?<![a-z-])"+NSRegularExpression.escapedPattern(for:term)+"(?![a-z])",options:.regularExpression) != nil
        }
    }
    static func terms(_ fields:[String])->[Self] {
        var items=[Self]()
        for raw in fields {
            let name=LearningRules.label(raw)
            for term in all where !items.contains(where:{$0.word==term.word}) {
                if term.label=="写实" && (raw.contains("半写实") || name=="半写实") { continue }
                if term.matches(raw) || term.label==name { items.append(term) }
                if items.count==4 { return items }
            }
        }
        return items
    }
    static func plan(_ raw:String)->[Self] {
        guard let labels=try? JSONDecoder().decode([String].self,from:Data(raw.utf8)) else { return [] }
        return terms(labels.filter { x in all.contains(where:{$0.label==x}) })
    }
}

struct ArtistLead {
    enum Channel:String,CaseIterable {
        case atlas="法典",community="社区",web="全网",local="本机",dan="D 站近期作品",trace="同图线索",server="识图候选"
    }
    let tag,source,focus,evidence:String
    let channel:Channel
    var key:String { PromptBuilder.artistKey(tag) }
    init?(_ raw:String,channel:Channel,source:String,focus:String,evidence:String) {
        guard let name=try? DanAPI.word(raw), !DanPost.noAuthor.contains(name),
              let valid=try? PromptBuilder.validTag("artist:"+name), !source.isEmpty else { return nil }
        self.tag=valid; self.channel=channel; self.source=source
        self.focus=String(focus.prefix(60)); self.evidence=String(evidence.prefix(180))
    }
    static func positive(_ raw:String)->[String] {
        FusionNames.parse(raw).filter { $0.weight>0 }.map(\.tag)
    }
}

struct ArtistPool {
    typealias Channel=ArtistLead.Channel
    var aliases=[String:String]()
    var lanes=[Channel:[ArtistLead]]()
    var size:Int { lanes.values.reduce(0) { $0+$1.count } }
    var serverNames:Set<String> { Set((lanes[.server] ?? []).map(\.key)) }
    mutating func add(_ lead:ArtistLead?) {
        guard let lead,let canonical=FusionNames.resolve(lead.tag,aliases),
              let v=ArtistLead(canonical,channel:lead.channel,source:lead.source,focus:lead.focus,evidence:lead.evidence),
              lanes[v.channel]?.contains(where:{$0.key==v.key}) != true else { return }
        lanes[v.channel,default:[]].append(v)
    }
    func shortlist(_ count:Int,allowDan:Bool)->[ArtistLead] {
        let known=serverNames
        let channels:[Channel]=allowDan ? [.atlas,.web,.dan,.community,.local]:[.atlas,.web,.community,.local]
        var external=[ArtistLead](),seen=Set<String>(),out=[ArtistLead]()
        if allowDan,let matched=lanes[.trace]?.first { out.append(matched); seen.insert(matched.key) }
        let lists=channels.map { c in (lanes[c] ?? []).filter { !known.contains($0.key) } }
        for i in 0..<(lists.map(\.count).max() ?? 0) {
            for lane in lists where lane.indices.contains(i) {
                if seen.insert(lane[i].key).inserted { external.append(lane[i]) }
            }
        }
        var candidates=(lanes[.server] ?? []).filter { seen.insert($0.key).inserted }
        while out.count<count && (!external.isEmpty || !candidates.isEmpty) {
            if !external.isEmpty { out.append(external.removeFirst()) }
            if !candidates.isEmpty { out.append(candidates.removeFirst()) }
            if !external.isEmpty { out.append(external.removeFirst()) }
        }
        return Array(out.prefix(count))
    }
    static func preferredBook(_ books:[String],model:String)->String? {
        let version=model==Settings.full5 ? "5" : model.contains("-4-5-") ? "4.5" : model.contains("-4-") ? "4" : ""
        guard !version.isEmpty else { return nil }
        let compatible=books.filter { raw in
            let label=raw.lowercased()
            let pattern="(?<![0-9.])"+NSRegularExpression.escapedPattern(for:version)+"(?![0-9.])"
            return label.range(of:pattern,options:.regularExpression) != nil &&
                !label.contains(model.contains("curated") ? "full":"curated")
        }
        return compatible.first(where:{$0.contains("画师")}) ?? compatible.first
    }
    static func local(_ terms:[PaintTerm],model:String)->[ArtistLead] {
        var result=[ArtistLead]()
        let library=try? HuaPiLibrary.bundled.get()
        for t in terms {
            let records=NAICatalog.shared.find(t.label,model:model,type:"artist",limit:6)
            result += records.filter{ t.matches($0.alias) }.compactMap {
                ArtistLead($0.tag,channel:.local,source:$0.source,focus:t.label,evidence:$0.alias+" · "+$0.basis(model))
            }
            if let lib=library {
                result += lib.artists.filter { $0.tag.lowercased().hasPrefix("artist:") && t.matches($0.group+$0.note) }.prefix(5).compactMap {
                    ArtistLead($0.tag,channel:.local,source:lib.source,focus:t.label,evidence:$0.group+" · "+$0.note)
                }
            }
        }
        return result
    }

    static func community(_ raw:String,source:ArtistSource,terms:[PaintTerm],model:String)->[ArtistLead] {
        let v5=model==Settings.full5
        guard (v5 && source.id=="mix-v5") || (model.hasPrefix("nai-diffusion-4-5-") && source.id=="mix-v45") else { return [] }
        let fence=String(repeating:"\u{60}",count:3)
        var out=[ArtistLead]()
        for group in raw.components(separatedBy:"\n## ").dropFirst() {
            let title=String(group.prefix(while:{$0 != "\n"}))
            if !v5 && !title.lowercased().contains(model.contains("curated") ? "curated":"full") { continue }
            if !v5 && title.contains("单画师") {
                for line in group.components(separatedBy:"\n") where line.hasPrefix("|") {
                    let cells=line.components(separatedBy:"|")
                    guard cells.count>=4,let t=terms.first(where:{$0.matches(cells[2])}) else { continue }
                    let raw=cells[1].replacingOccurrences(of:"\u{60}",with:"")
                    out += ArtistLead.positive(raw).compactMap {
                        ArtistLead($0,channel:.community,source:source.url,focus:t.label,evidence:cells[2])
                    }
                }
            }
            let pieces=v5 ? [group]:Array(group.components(separatedBy:"\n### ").dropFirst())
            for piece in pieces {
                let blocks=piece.components(separatedBy:fence)
                guard blocks.count>=3,!blocks[0].lowercased().contains("negative"),!blocks[0].contains("负面") else { continue }
                let lines=piece.components(separatedBy:"\n")
                let info=([lines.first ?? ""]+lines.filter{$0.contains("风格倾向") || $0.contains("特点")}).joined(separator:" ")
                guard let term=terms.first(where:{$0.matches(info)}) else { continue }
                out += ArtistLead.positive(blocks[1]).prefix(4).compactMap {
                    ArtistLead($0,channel:.community,source:source.url,focus:term.label,evidence:info)
                }
                if out.count>=32 { break }
            }
        }
        return out
    }
    static func fetchCommunity(_ source:ArtistSource,terms:[PaintTerm],model:String) async throws -> (all:[ArtistLead],singles:[ArtistLead],formulas:[StyleFormula]) {
        let file=source.id=="mix-v5" ? "v5-confirmed-artist-strings.md":"artist-strings.md"
        let url=URL(string:"https://raw.githubusercontent.com/2332239652/novelai-assistant/master/"+file)!
        let cfg=URLSessionConfiguration.ephemeral
        let route = await ResearchNode.shared.route
        cfg.timeoutIntervalForResource = route == nil ? 8 : 25
        if let route { cfg.proxyConfigurations = [route.configuration] }
        let session=URLSession(configuration:cfg,delegate:DanRedirectPolicy(),delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }
        let (data,response)=try await session.data(from:url)
        guard (response as? HTTPURLResponse)?.statusCode==200,data.count<1_000_000,
              let raw=String(data:data,encoding:.utf8) else { throw StudioError("社区配方暂不可读") }
        let all=community(raw,source:source,terms:terms,model:model)
        let formulas=StyleFormula.parseCommunity(raw,source:source,terms:terms,model:model)
        let composite=Set(formulas.filter{$0.kind != .solo}.flatMap(\.names).map(PromptBuilder.artistKey))
        return (all,all.filter{!composite.contains($0.key)},formulas)
    }
}

struct StyleTrials {
    var last:TestImage?
    var submitted=Set<String>()
    var repeatIssue=0
    var swapRequired=false
    var requiresReplacement:Bool { repeatIssue>=2 || swapRequired }
    var needsReview:Bool {
        guard let last else { return false }
        return last.visualLesson==nil && last.review.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }
    func signature(_ recipe:Recipe)->String {
        recipe.artists.map { $0.id.uuidString+"="+String(format:"%.2f",$0.weight) }.sorted().joined(separator:",")
    }
    func validate(_ recipe:Recipe) throws {
        guard !submitted.contains(signature(recipe)) else { throw StudioError("画师和权重已经测过，已拦截重复请求") }
        guard let base=last?.recipe else { return }
        guard !needsReview else { throw StudioError("上张图尚未完成复盘") }
        let old=base.artists,new=recipe.artists
        if old.map(\.id)==new.map(\.id) {
            guard !requiresReplacement else { throw StudioError("连续两次出现相同偏差，需要换一位画师或暂停") }
            try AgentEngine.verifyStep(base,artists:new)
        } else {
            guard old.count==new.count,Set(new.map(\.id)).count==new.count else { throw StudioError("对比时请保持画师人数") }
            var swaps=0
            for (a,b) in zip(old,new) {
                if a.id != b.id && a.locked != true { swaps+=1 }
                else if a.id != b.id { throw StudioError("不能替换已锁定画师") }
                guard abs(a.weight-b.weight)<0.005 else { throw StudioError("替换画师时请保持原权重") }
            }
            guard swaps==1 else { throw StudioError("每次只能原位替换一名画师") }
        }
    }
    mutating func record(_ image:TestImage)->String? {
        submitted.insert(signature(image.recipe))
        let previous=last?.visualLesson?.issue
        last=image
        guard let issue=image.visualLesson?.issue else { repeatIssue=0; return nil }
        repeatIssue=previous==issue ? repeatIssue+1 : 1
        return nil
    }
}

// Scope the cache and result IDs to one task. Never reuse the user's leisure-browser session.
@MainActor final class ResearchSession {
    private let loader:ResearchLoading
    private var queryImages=[String:AtlasFrame]()
    private(set) var searchFrame:AtlasFrame?
    private var queries=[String:[ResearchHit]]()
    private var sources=[String:ResearchHit]()
    private var documents=[String:ResearchPage]()
    private var failures=[ResearchProvider:Int]()
    private(set) var lastEngine=""
    private(set) var cacheHit=false
    private(set) var allProvidersUnavailable=false
    init(loader:ResearchLoading) { self.loader=loader }

    func search(_ text:String,provider:ResearchProvider,page:Int=1) async throws -> [ResearchHit] {
        guard (1...100).contains(page) else { throw StudioError("搜索页码无效") }
        guard let query=PublicDiscovery.query(text) else { throw StudioError("请输入简短的公开画风或画师关键词，不含网址、密钥、个人信息或整段提示词") }
        let prefix=provider.rawValue+"|"+query.lowercased()+"|"
        let key=prefix+String(page)
        try Task.checkCancellation()
        allProvidersUnavailable=false
        searchFrame=queryImages[key]
        if let known=queries[key] { cacheHit=true;lastEngine=known.first?.engine ?? "";return known }
        cacheHit=false
        lastEngine=""
        let prior=Set(queries.filter { $0.key.hasPrefix(prefix) && $0.key != key }.values.flatMap { $0.map(\.id) })
        let firstEngine=queries[prefix+"1"]?.first?.engine
        let engines=provider.order.sorted { a,b in a.rawValue==firstEngine && b.rawValue != firstEngine }
        var incomplete = false
        var completed = false
        var issues = [String]()
        var timedOut = false
        for engine in engines {
            if provider == .automatic && (failures[engine] ?? 0)>=2 { incomplete=true; continue }
            do {
                let raw=try await loader.results(query,engine:engine,page:page)
                completed = true
                failures[engine]=0
                let found=raw.filter { !prior.contains($0.id) }
                try Task.checkCancellation()
                guard !found.isEmpty else { continue }
                lastEngine=engine.rawValue
                searchFrame=loader.lastFrame
                if let frame=searchFrame {
                    if queryImages.count>=6,let old=queryImages.keys.first { queryImages[old]=nil;queries[old]=nil }
                    queryImages[key]=frame
                }
                queries[key]=found
                for hit in found { sources[hit.id]=hit }
                return found
            } catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                incomplete=true
                failures[engine,default:0]+=1
                if error is PageReadTimeout || (error as NSError).code == NSURLErrorTimedOut { timedOut=true }
                issues.append(engine.rawValue+" · "+error.localizedDescription)
            }
        }
        // A network outage must not permanently lock out both providers for later model queries.
        if provider.order.allSatisfy({ (failures[$0] ?? 0)>=2 }) { failures.removeAll() }
        if incomplete {
            allProvidersUnavailable = !completed
            let reason=issues.joined(separator:" / ")
            if timedOut { throw PageReadTimeout(stage:"读取第 "+String(page)+" 页搜索结果",detail:reason) }
            throw StudioError(reason.isEmpty ? "搜索来源暂不可用" : reason)
        }
        queries[key]=[]
        return []
    }
    func isCached(_ id:String)->Bool { documents[id] != nil }
    func article(_ id:String) async throws -> ResearchPage {
        try Task.checkCancellation()
        guard let item=sources[id] else { throw StudioError("请使用本轮可读取的搜索结果编号") }
        if let page=documents[id] { return page }
        do {
            guard PublicDiscovery.allowed(item.url) else { throw StudioError("搜索结果网址不可用") }
            await loader.focusResult(item)
            try Task.checkCancellation()
            let page=try await loader.read(item.url)
            try Task.checkCancellation()
            guard PublicDiscovery.allowed(page.url) else { throw StudioError("无法核对来源") }
            guard !page.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw StudioError("网页无可核对的正文") }
            if documents.count>=12,let key=documents.keys.first { documents[key]=nil }
            documents[id]=page
            return page
        } catch is CancellationError { throw CancellationError() }
        catch let timeout as PageReadTimeout { throw timeout }
        catch let issue as StudioError { try Task.checkCancellation();throw issue }
        catch {
            try Task.checkCancellation()
            throw StudioError("该网页暂时无法读取，可重试或查看其他结果")
        }
    }
}

enum DiscoveryOrder {
    static func interleave<T>(_ lists:[[T]])->[T] {
        var result=[T]()
        for i in 0..<(lists.map(\.count).max() ?? 0) {
            for lane in lists where lane.indices.contains(i) { result.append(lane[i]) }
        }
        return result
    }
    static func spread<T>(_ list:[T])->[T] {
        guard list.count>2 else { return list }
        var indexes=[Int](),seen=Set<Int>()
        for index in [0,list.count/2,list.count-1,list.count/4,3*list.count/4]+Array(list.indices) {
            if seen.insert(index).inserted { indexes.append(index) }
        }
        return indexes.map { list[$0] }
    }
}

// Expand lists before any transport sees them. A person's full name and an established
// multiword style such as "thin lineart" must survive the split.
enum SearchSubjects {
    static func split(_ input:String,known:Set<String> = [])->[String] {
        var raw=String(input.prefix(1600))
        func replace(_ pattern:String,_ replacement:String) {
            raw=raw.replacingOccurrences(of:pattern,with:replacement,options:.regularExpression)
        }
        replace(#"(?i)(?:[+-]?\d*\.?\d+\s*::\s*)?artist\s*[:：]\s*"#,",")
        replace(#"(?i)\s+(?:and|or|vs\.?|x)\s+|[、,，;；|／/\n&＆×＋]+|\s*\+\s*(?=[\p{L}\p{N}_])"#,",")
        replace(#"(?<=[\p{Han}])(?:以及|和|与|及|或)(?=[\p{Han}])"#,",")
        replace(#"(?<=\s)(?:和|与|以及|或)(?=\s)"#,",")
        replace(#"(^|[ ,])[-+]?\d*\.?\d+::"#,"$1")
        replace(#"::|[{}\[\]]"#,"")
        var output=[String](),seen=Set<String>()
        func append(_ s:String) {
            let key=PromptBuilder.artistKey(s)
            if !key.isEmpty,seen.insert(key).inserted { output.append(s) }
        }
        for field in raw.split(separator:",") {
            let value=field.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
            guard !value.isEmpty else { continue }
            let key=PromptBuilder.artistKey(value)
            if known.contains(key) || FusionNames.known.contains(key) { append(value);continue }
            let styles=PaintTerm.terms([value])
            let unique=styles.filter { term in
                !styles.contains(where:{ other in
                    other.label != term.label && (other.search.contains(term.search) || other.label.contains(term.label))
                })
            }
            let pieces=value.split(separator:" ").map(String.init)
            var names=[String]()
            var i=0
            while i<pieces.count {
                var end=min(pieces.count,i+5)
                var matched=false
                while end>i {
                    let word=pieces[i..<end].joined(separator:" ")
                    let norm=PromptBuilder.artistKey(word)
                    if known.contains(norm) || (norm.count>=3 && FusionNames.known.contains(norm)) {
                        names.append(word);i=end;matched=true;break
                    }
                    end-=1
                }
                if !matched { i+=1 }
            }
            if names.count>=2 || (!names.isEmpty && !unique.isEmpty && !names.contains(where:{PaintTerm.terms([$0]).count>0})) {
                for name in names { append(name) }
                for t in unique { append(t.search) }
            } else if unique.count>=2 {
                for t in unique { append(value.contains(t.label) ? t.label:t.search) }
            } else { append(value) }
        }
        return output
    }
}

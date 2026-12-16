import Foundation
import UIKit

enum Reproduction:String,Codable,CaseIterable {
    case exact="原方复现",progressive="渐进复现",fusion="深度融合"
}
enum FormulaAccess:String,Codable,CaseIterable {
    case locked="原始锁定",partial="局部解锁",full="完全解锁"
}
enum FormulaKind:String,Codable {
    case solo="纯单画师",enhanced="单画师增强",mix="多画师组合",full="完整画风",technique="纯技法",uncertain="原文保护"
    var standalone:Bool { self == .solo || self == .enhanced }
}

// Keep the source intact even if a nested or unfamiliar syntax cannot be
// interpreted. The parser is used for routing and edits, never reconstruction.
struct FormulaSyntax {
    let artists:[String]
    let terms:[String]
    let parts:[String]
    let balanced:Bool
    static let namePattern=try! NSRegularExpression(pattern:#"(?i)(?:^|[\s,\[{}，:])artist:\s*([^,\n，:{}\[\]]+)"#)
    // Close unfinished emphasis in the outgoing copy before appending a plain subject.
    // Original wording, checksum and saved artist weights stay untouched.
    private static let markers=try! NSRegularExpression(pattern:#"(?<![\p{L}\p{N}_.])[-+]?(?:\d+(?:\.\d*)?|\.\d+)::|::|[\[\]{}]"#)
    static func boundary(_ value:String)->String {
        var closers=[String]()
        let raw=value as NSString
        for match in markers.matches(in:value,range:NSRange(location:0,length:raw.length)) {
            let mark=raw.substring(with:match.range)
            switch mark {
            case "[":closers.append("]")
            case "{":closers.append("}")
            case "]","}","::":if closers.last==mark {closers.removeLast()}
            default:closers.append("::")
            }
        }
        let suffix=closers.reversed().joined()
        // A trailing date (e.g. year 2026) must not become another numeric opener.
        if suffix.hasPrefix("::"),let end=value.last,end.isNumber || end=="." {return " "+suffix}
        return suffix
    }
    static func names(_ value:String)->[String] {
        let raw=value as NSString
        var result=[String](),seen=Set<String>()
        func add(_ name:String) {
            guard let tag=FusionNames.clean(name),seen.insert(tag).inserted else { return }
            result.append(tag)
        }
        for match in namePattern.matches(in:value,range:NSRange(location:0,length:raw.length)) {
            add(raw.substring(with:match.range(at:1)))
        }
        for part in LabCompiler.split(value) {
            let bare=StyleFilter.core(part).trimmingCharacters(in:CharacterSet(charactersIn:"{}[]"))
            if !bare.contains(":") && FusionNames.known.contains(PromptBuilder.artistKey(bare)) { add(bare) }
        }
        return result
    }
    init(_ value:String) {
        artists=Self.names(value)
        var slices=[String](),stack=[Character](),field="",ok=true
        var index=value.startIndex
        while index<value.endIndex {
            let c=value[index]
            let next=value.index(after:index)
            if c==":",next<value.endIndex,value[next]==":" {
                let suffix=field.reversed().prefix { $0.isNumber || $0=="." || $0=="-" || $0=="+" }
                let number=String(suffix.reversed())
                let previous=field.dropLast(number.count).last
                if Double(number) != nil && (previous==nil || previous?.isWhitespace==true || "{[,".contains(previous ?? " ")) {
                    stack.append(":")
                } else if stack.last==":" { stack.removeLast() }
                else { ok=false }
                field+="::"
                index=value.index(after:next)
                continue
            }
            if c=="[" || c=="{" { stack.append(c) }
            if c=="]" || c=="}" {
                let expected:Character=c=="]" ? "[":"{"
                if stack.last==expected { stack.removeLast() } else { ok=false }
            }
            if (c=="," || c=="，") && stack.isEmpty {
                slices.append(field)
                field=""
                if c=="，" {ok=false}
            } else { field.append(c) }
            index=next
        }
        slices.append(field)
        parts=slices
        balanced=stack.isEmpty && ok
        terms=LabCompiler.split(value).filter {
            !$0.lowercased().contains("artist:") && Self.names($0).isEmpty
        }
    }
    func classify(path:String,declared:Int?)->FormulaKind {
        let group=path.contains("画风组") || path.contains("画风合集")
        let count=artists.count
        if !balanced || (declared != nil && declared != count) || (group && count<2) { return .uncertain }
        if count==0 { return path.contains("单画师") ? .uncertain:.technique }
        if count==1 { return terms.isEmpty ? .solo:.enhanced }
        return terms.isEmpty ? .mix:.full
    }
}

struct StyleFormula:Codable,Identifiable {
    let title,source,model,positive,negative:String
    let path,parameters:String
    let kind:FormulaKind
    let names:[String]
    let declared:Int?
    let preview:String?
    let rank:Int?
    let id:String
    let checksum:String
    static func hash(_ fields:[String])->String {
        ModelCache.digest((try? JSONEncoder().encode(fields)) ?? Data())
    }
    init(title:String,source:String,model:String,positive:String,negative:String="",path:String="",
         parameters:String="",declared:Int?=nil,preview:String?=nil,rank:Int?=nil) throws {
        guard Self.readable(positive),negative.isEmpty || Self.readable(negative) else {
            throw StudioError("配方原文不完整，已跳过该项")
        }
        let parsed=FormulaSyntax(positive)
        self.title=title
        self.source=source
        self.model=model
        self.positive=positive
        self.negative=negative
        self.path=path
        self.parameters=parameters
        self.declared=declared
        self.preview=preview
        self.rank=rank
        names=parsed.artists
        kind=parsed.classify(path:path,declared:declared)
        id=Self.hash([model,positive,negative])
        checksum=Self.hash([title,source,model,positive,negative,path,parameters])
    }
    static func readable(_ value:String)->Bool {
        let clean=value.trimmingCharacters(in:.whitespacesAndNewlines)
        return !clean.isEmpty && !clean.contains("…") && !clean.contains("...") &&
            !clean.contains("\u{fffd}") && !clean.hasPrefix("暂无站内可复制") &&
            !clean.hasSuffix("展开更多") && !clean.hasSuffix("加载中")
    }
    var intact:Bool {
        id==Self.hash([model,positive,negative]) && checksum==Self.hash([title,source,model,positive,negative,path,parameters])
    }
    func approval(_ draft:Recipe,added:String)->String {
        Self.hash([checksum,draft.style,draft.negative,added])
    }
    func validate(_ draft:Recipe,added:String)throws {
        guard intact,draft.targetImageModel==model else { throw StudioError("来源原文或底模已变化，已阻止发送") }
        if draft.style==positive && draft.negative==negative && added.isEmpty { return }
        guard draft.access != .locked,draft.access != nil,draft.approval==approval(draft,added:added) else {
            throw StudioError("配方与已确认的版本不符，已阻止发送。请恢复原方或解锁副本")
        }
    }
    func original(_ run:LabRun,_ s:Settings)->Recipe {
        var draft=LabCompiler.base(run,settings:s)
        draft.formula=self
        draft.access = .locked
        draft.style=positive
        draft.negative=negative
        draft.originalPage=source
        draft.name=title
        draft.analysis=kind.rawValue+" · 完整原文"
        return draft
    }
    func step(_ run:LabRun,_ s:Settings)throws->LabStep {
        guard model==s.naiModel else { throw StudioError("配方与底模不匹配") }
        return try LabStep.make(original(run,s),kind.rawValue+" · "+title,"formula",[])
    }
    func styleOnly(_ s:Settings)->Recipe {
        let run=LabRun(reference:"",goal:"",controls:"",scene:"")
        return original(run,s)
    }
    static func hp(_ row:HuaPiLibrary.Preset,library:HuaPiLibrary,model:String)->Self? {
        let positive=[row.artistStr,row.posStr].filter{!$0.isEmpty}.joined(separator:", ")
        return try? Self(title:row.name,source:library.source,model:model,positive:positive,negative:row.negStr,
                         path:"画皮 · "+row.group,parameters:row.paramsText)
    }
    static func saved(_ recipe:Recipe,library:[ArtistRecord],model:String)->Self? {
        guard recipe.targetImageModel==nil || recipe.targetImageModel==model else { return nil }
        var copy=recipe
        if copy.formula != nil || !copy.artists.isEmpty || !copy.style.isEmpty { copy.scene="" }
        else if copy.originalPage==nil { return nil }
        guard let text=try? PromptBuilder.build(copy,library:library),!text.isEmpty else { return nil }
        return try? Self(title:recipe.name,source:recipe.originalPage ?? "本机配方",model:model,positive:text,
                         negative:recipe.negative,path:"配方库",parameters:recipe.parameters?.summary ?? "")
    }
}

extension Recipe {
    var originalSlots:[Int] {
        guard let source=formula else {return []}
        let current=FormulaSyntax(style).parts
        let original=FormulaSyntax(source.positive).parts
        let unknown=Array(repeating:-1,count:current.count)
        if let slots=formulaSlots {
            guard slots.count==current.count else {return unknown}
            return slots
        }
        // A legacy, already adjusted recipe has no edit history for its slots.
        // Recover only unambiguous positions, never transfer an unlock by name.
        guard current.count==original.count else {return unknown}
        func identity(_ text:String)->String {
            let label=text.trimmingCharacters(in:.whitespacesAndNewlines)
            return label.replacingOccurrences(of:#"^[+-]?(?:\d+(?:\.\d+)?|\.\d+)::(.+)::$"#,
                                              with:"$1",options:.regularExpression)
        }
        return current.indices.map {identity(current[$0])==identity(original[$0]) ? $0:-1}
    }
    mutating func authorize(_ library:[ArtistRecord]) throws {
        if let formula { approval=formula.approval(self,added:try PromptBuilder.artistString(self,library:library)) }
    }
    mutating func restoreSource() {
        guard let formula else { return }
        artists=[]
        style=formula.positive
        formulaSlots=nil
        negative=formula.negative
        access = .locked
        approval=nil
    }
}

extension LabRun {
    func allowedSlots(_ source:StyleFormula)->Set<Int>? {
        if let slots=openSlots?[source.id] {return slots}
        guard let labels=openParts?[source.id] else {return nil}
        let fields=FormulaSyntax(source.positive).parts
        return Set(fields.indices.filter {labels.contains(fields[$0].trimmingCharacters(in:.whitespacesAndNewlines))})
    }
    mutating func toggleSlot(_ index:Int,for source:StyleFormula) {
        guard FormulaSyntax(source.positive).parts.indices.contains(index) else {return}
        var chosen=allowedSlots(source) ?? []
        if !chosen.insert(index).inserted {chosen.remove(index)}
        if openSlots==nil {openSlots=[:]}
        openSlots?[source.id]=chosen.isEmpty ? nil:chosen
        openParts?[source.id]=nil
    }
    var sources:[StyleFormula] { formulas ?? [] }
    var strategy:Reproduction { method ?? .progressive }
    func mode(for draft:Recipe)->FormulaAccess {
        guard let formula=draft.formula else { return .full }
        if strategy == .exact { return .locked }
        return protections?[formula.id] ?? .partial
    }
    mutating func collect(_ items:[StyleFormula]) {
        var known=Set(sources.map(\.id))
        var pool=sources
        for item in items where item.intact && known.insert(item.id).inserted { pool.append(item) }
        formulas=pool
    }
    func queued(_ s:Settings)->[LabStep] {
        var eligible=sources.filter { $0.model==s.naiModel && (pinned==nil || $0.id==pinned) }
        // Preserve user pinning and the historical list. Promote the current
        // comparison's finalists before applying each lane's trial budget.
        if pinned==nil,let atlas,atlas.runID==id,!atlas.picks.isEmpty {
            let nominated=Set(atlas.currentIDs)
            let live=eligible.filter{nominated.contains($0.id)}
            var ranks=[String:Int]()
            for (index,key) in atlas.currentIDs.enumerated() {ranks[key]=index}
            let sorted=live.sorted{(ranks[$0.id] ?? Int.max)<(ranks[$1.id] ?? Int.max)}
            eligible=sorted+eligible.filter{!nominated.contains($0.id)}
        }
        let results=(s.benchPolicy.limit>0 && pinned==nil && strategy != .exact) ? bench:nil
        if let results {
            eligible=eligible.filter{!results.eliminated($0.id)}.sorted {results.rank($0.id)>results.rank($1.id)}
        }
        let singles=eligible.filter { $0.kind == .solo }
        let enhanced=eligible.filter { $0.kind == .enhanced }
        let mixes=eligible.filter { !$0.kind.standalone }
        let rounds=s.evo.mode == .eco ? 1:s.evo.mode == .standard ? 2:4
        let pool=DiscoveryOrder.interleave([Array(singles.prefix(rounds)),Array(mixes.prefix(rounds)),Array(enhanced.prefix(rounds))])
        let ordered=pool.sorted { (results?.rank($0.id) ?? 0) > (results?.rank($1.id) ?? 0) }
        return ordered.compactMap { item in
            guard let step=try? item.step(self,s),!keys.contains(step.key) else { return nil }
            return step
        }
    }
}


extension StyleFormula {
    // Candidate patches always operate on one top-level span. Brackets and
    // subgroups inside the span remain byte-identical unless that span is edited.
    static func adjustments(_ run:LabRun,_ best:Recipe,precision:Exploration)->[(Recipe,String,String)] {
        guard let source=best.formula,run.mode(for:best) != .locked else { return [] }
        let layout=FormulaSyntax(best.style)
        // For a dangling bracket, only a separately closed leading field
        // may be reweighted. Never repair or reinterpret the unknown tail.
        if !layout.balanced && layout.parts.count<2 {return []}
        var results=[(Recipe,String,String)]()
        let allowed=run.allowedSlots(source)
        let slots=best.originalSlots
        let pattern=try? NSRegularExpression(pattern:#"^([+-]?(?:\d+(?:\.\d+)?|\.\d+))::"#)
        for (i,field) in layout.parts.enumerated() {
            if !layout.balanced && (i>0 || !FormulaSyntax(field).balanced || field.contains("，") || best.style.contains("，")) {continue}
            let label=field.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !label.isEmpty,label.count<1800 else { continue }
            if let allowed,run.mode(for:best) == .partial,!allowed.contains(slots[i]) { continue }
            let names=FormulaSyntax.names(label)
            guard names.count<=1 else { continue }
            let name=names.first ?? String(label.prefix(58))
            let raw=label as NSString
            let match=pattern?.firstMatch(in:label,range:NSRange(location:0,length:raw.length))
            let weight=match.flatMap {Double(raw.substring(with:$0.range(at:1)))} ?? 1
            let step=precision == .maximum ? 0.05:0.1
            for delta in [-step,step] {
                let next=weight+delta
                guard (0.05...5).contains(next) else { continue }
                let printed=String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),next)
                let replacement:String
                if let match { replacement=raw.replacingCharacters(in:match.range(at:1),with:printed) }
                else { replacement=printed+"::"+label+"::" }
                var changed=layout.parts
                changed[i]=field.replacingOccurrences(of:label,with:replacement,options:.literal)
                var draft=best
                draft.formulaSlots=slots
                draft.style=changed.joined(separator:",")
                results.append((draft,"调权 · "+name+" → "+printed,"weight"))
            }
            if !layout.balanced {continue}
            if layout.parts.count>1 {
                var changed=layout.parts
                changed.remove(at:i)
                var draft=best
                draft.formulaSlots=slots
                draft.formulaSlots?.remove(at:i)
                draft.style=changed.joined(separator:",")
                results.append((draft,"移除 · "+name,"prune"))
            }
            if let artist=names.first,let range=field.range(of:artist.replacingOccurrences(of:"_",with:" "),options:.caseInsensitive) ?? field.range(of:artist,options:.caseInsensitive) {
                let avoid=Set(layout.artists)
                let fresh=run.options.filter{!avoid.contains(FusionNames.clean($0.tag) ?? "")}
                for new in fresh.prefix(2) {
                    var changed=layout.parts
                    changed[i]=field.replacingCharacters(in:range,with:new.tag)
                    var draft=best
                    draft.formulaSlots=slots
                    draft.formulaSlots?[i] = -1
                    draft.style=changed.joined(separator:",")
                    results.append((draft,"替换 · "+artist+" → "+new.tag,"swap"))
                }
            }
        }
        return results
    }
}

struct FormulaEffect:Codable {
    var reference,model,formula,change:String
    var styleDelta,contentDelta:Int
    var kept:Bool
    static func hints(_ saved:[Self],run:LabRun,model:String)->[String] {
        let items=Set(run.sources.map(\.id))
        let rows=saved.filter { $0.reference != run.reference && $0.model==model && items.contains($0.formula) }
        var output=[String]()
        for (_,matches) in Dictionary(grouping:rows,by:{ $0.formula+"|"+$0.change }) {
            var seen=Set<String>()
            let samples=matches.filter{seen.insert($0.reference).inserted}
            guard samples.count>=2,let first=samples.first,let source=run.sources.first(where:{$0.id==first.formula}) else { continue }
            let gain=samples.reduce(0){$0+$1.styleDelta}/samples.count
            output.append(source.title+" · "+first.change+" · "+String(samples.count)+" 张 · 画风平均变化 "+String(gain))
        }
        return output.sorted()
    }
}


enum FormulaPreview {
    static func save(_ image:UIImage) async throws ->String {
        try await Task.detached(priority:.utility) {
            let ratio=min(1,360/max(image.size.width,image.size.height))
            let size=CGSize(width:image.size.width*ratio,height:image.size.height*ratio)
            let format=UIGraphicsImageRendererFormat()
            format.scale=1
            let thumbnail=UIGraphicsImageRenderer(size:size,format:format).image { _ in
                image.draw(in:CGRect(origin:.zero,size:size))
            }
            guard let data=thumbnail.jpegData(compressionQuality:0.82) else { throw StudioError("样图编码失败") }
            let name="formula-"+ModelCache.digest(data)+".jpg"
            try Disk.prepare()
            let url=Disk.imageURL(name)
            if !FileManager.default.fileExists(atPath:url.path) { try data.write(to:url,options:[.atomic,.completeFileProtection]) }
            return name
        }.value
    }
}

extension StyleFormula {
    static func parseCommunity(_ raw:String,source:ArtistSource,terms:[PaintTerm],model:String)->[Self] {
        let fence=String(repeating:"\u{60}",count:3)
        var results=[Self]()
        for group in raw.components(separatedBy:"\n## ").dropFirst() {
            let section=String(group.prefix(while:{$0 != "\n"}))
            if model != Settings.full5 && !section.lowercased().contains(model.contains("curated") ? "curated":"full") { continue }
            for piece in group.components(separatedBy:"\n### ") {
                let blocks=piece.components(separatedBy:fence)
                guard blocks.count>=3 else { continue }
                let label=String(blocks[0].prefix(while:{$0 != "\n"}))
                guard !blocks[0].lowercased().contains("negative"),!blocks[0].contains("负面"),
                      terms.contains(where:{$0.matches(piece)}) else {continue}
                func cleaned(_ value:String)->String {
                    var lines=value.components(separatedBy:"\n")
                    if let language=lines.first,["text","txt","plain","plaintext","nai"].contains(language.lowercased()) { lines.removeFirst() }
                    return lines.joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
                }
                let negative=blocks.count>=5 && (blocks[2].lowercased().contains("negative") || blocks[2].contains("负面")) ? cleaned(blocks[3]):""
                if let item=try? Self(title:label,source:source.url,model:model,positive:cleaned(blocks[1]),
                                      negative:negative,path:"社区 · "+section) {results.append(item)}
            }
        }
        return results
    }
}


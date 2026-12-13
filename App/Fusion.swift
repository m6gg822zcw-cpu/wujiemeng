import Foundation
import UIKit

struct FusionCapability:Decodable {
    let contract:String
    let memory:Bool
    let max_depth:Int
}
struct RegionalReport:Codable {
    struct Region:Codable {
        let region:String
        let artists:[String]
        let metrics:[String:Double]
    }
    let contract:String
    let aliases:[String:String]
    let regions:[Region]
}

enum BlendMode:String,Codable,CaseIterable {
    case compact,standard,deep,free
    var limit:Int {
        switch self { case .compact:return 4; case .standard:return 7; case .deep:return 12; case .free:return 16 }
    }
    var title:String {
        switch self {
        case .compact:return "精简 · 2–4 位"
        case .standard:return "标准 · 4–7 位"
        case .deep:return "深度 · 6–12 位"
        case .free:return "自由 · 1–16 位"
        }
    }
}
enum NameFormat:String,Codable,CaseIterable {
    case standard="下划线",spaces="空格",source="原始拼写"
}
enum FusionNames {
    static let roles=["核心","辅助","细节","氛围","修正"]
    static let known:Set<String> = Set(NAICatalog.shared.entries.filter(\.isArtist).map { $0.key })
    static func clean(_ input:String)->String? {
        let tag=PromptBuilder.artistKey(input).replacingOccurrences(of:" ",with:"_")
        guard DanAPI.validWord(tag), !DanPost.noAuthor.contains(tag), tag.rangeOfCharacter(from:.alphanumerics) != nil else { return nil }
        return "artist:"+tag
    }
    static func resolve(_ name:String,_ aliases:[String:String])->String? {
        guard var value=clean(name) else { return nil }
        var seen=Set<String>()
        while let next=aliases[value],let normalized=clean(next),normalized != value {
            guard seen.insert(value).inserted,seen.count<=12 else { return nil }
            value=normalized
        }
        return value
    }
    struct Pick:Identifiable {
        let tag:String
        let weight:Double
        var id:String { tag }
        var rendered:String { String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),abs(weight))+"::"+tag+"::" }
    }
    // Bare unknown names are allowed only on the dedicated, user-confirmed artist paste screen.
    static func parse(_ raw:String,aliases:[String:String]=[:],userList:Bool=false)->[Pick] {
        var result=[Pick]()
        let regex=try? NSRegularExpression(pattern:#"^\s*([+-]?(?:\d+(?:\.\d+)?|\.\d+))\s*::\s*([^:]+|(?i:artist):[^:]+?)\s*::\s*$"#)
        let pieces=String(raw.prefix(20000)).components(separatedBy:CharacterSet(charactersIn:",，\n"))
        for part in pieces.prefix(256) {
            var field=part.trimmingCharacters(in:.whitespacesAndNewlines)
            var weight=1.0
            let ns=field as NSString
            if let match=regex?.firstMatch(in:field,range:NSRange(location:0,length:ns.length)) {
                guard let n=Double(ns.substring(with:match.range(at:1))), (0.05...5).contains(abs(n)) else { continue }
                field=ns.substring(with:match.range(at:2))
                weight=n
            }
            guard !field.contains("::"), let normalized=clean(field) else { continue }
            let explicit=field.lowercased().hasPrefix("artist:")
            if !userList && !explicit && !(part.contains("::") && (known.contains(PromptBuilder.artistKey(normalized)) || aliases[normalized] != nil)) { continue }
            guard let tag=resolve(normalized,aliases) else { continue }
            result.append(Pick(tag:tag,weight:weight))
        }
        return result
    }
    static func output(_ tag:String,format:NameFormat?)->String? {
        switch format ?? .standard {
        case .standard:return clean(tag)
        case .source:return nil
        case .spaces:return "artist:"+PromptBuilder.artistKey(tag)
        }
    }
    static func issues(_ artists:[ArtistWeight])->[String] {
        var warnings=[String]()
        if artists.filter({$0.role=="核心"}).count>2 { warnings.append("核心画师超过两位，建议核对主体画法冲突") }
        if artists.filter({$0.weight>=1.3}).count>2 { warnings.append("三位以上高权重画师可能相互覆盖") }
        if artists.contains(where:{$0.weight>2.5}) { warnings.append("存在超过 2.5 的权重，请先检查单项是否过强") }
        return warnings
    }
}

struct FusionReview:Codable,Equatable {
    let scores:[Int]
    let previous:[Int]?
    let bestID:UUID?
    var valid:Bool { Self.checked(scores) && (previous.map(Self.checked) ?? true) && (previous==nil)==(bestID==nil) }
    static func checked(_ values:[Int])->Bool { values.count==12 && values.allSatisfy{ (0...100).contains($0) } }
    static func total(_ values:[Int])->Double {
        let weights=values.count==6 ? [20,20,20,15,15,10]:StyleMatch.weights
        return Double(zip(values,weights).reduce(0) { $0+$1.0*$1.1 })/100
    }
    var change:String {
        guard let prior=previous else { return "first" }
        let delta=Self.total(scores)-Self.total(prior)
        if delta < -1 { return "worse" }
        // Avoid accepting a global gain that sacrifices an established key feature.
        if zip(scores.prefix(10),prior).contains(where:{ $0.1>=80 && $0.1-$0.0>=15 }) { return "worse" }
        return delta>1 ? "better":"tie"
    }
    var label:String { ["first":"首张基准","better":"更新最佳","worse":"回退最佳","tie":"保留最佳"][change] ?? "" }
    var summary:String {
        var text=label+" · "+String(format:"%.1f",Self.total(scores))
        if let prior=previous { text+=" / 上轮最佳 "+String(format:"%.1f",Self.total(prior)) }
        return text
    }
    var detail:String {
        zip(StyleMatch.axes,scores).map { "\($0.0) \($0.1)" }.joined(separator:" · ")
    }
    var weakAxis:String { StyleMatch.axes[scores.enumerated().min(by:{$0.element<$1.element})?.offset ?? 0] }
    static func key(_ test:TestImage,reference:String)->String? {
        guard !reference.isEmpty,let params=try? NAIRequest.payload(prompt:"fusion",negative:test.negative,settings:test.settings),
              let bytes=try? JSONSerialization.data(withJSONObject:params,options:[.sortedKeys]) else { return nil }
        let controls=[reference,test.settings.naiModel,test.settings.naiBase,test.recipe.scene,test.recipe.style,
                      String(test.seed),ModelCache.digest(bytes)]
        return ModelCache.digest((try? JSONEncoder().encode(controls)) ?? Data())
    }
    static func best(in images:[TestImage],key:String?,excluding:UUID?=nil)->TestImage? {
        guard let key else { return nil }
        let history=images.filter { $0.id != excluding && $0.comparisonKey==key && $0.usableForAnalysis &&
            $0.origin?.optedOut != true && $0.fusionReview?.valid==true }
        if let current=history.first,let r=current.fusionReview {
            if ["first","better"].contains(r.change) { return current }
            if let winner=history.first(where:{$0.id==r.bestID}) { return winner }
        }
        return history.first(where:{ ["first","better"].contains($0.fusionReview?.change ?? "") })
    }
}

struct FusionTrial:Codable,Identifiable {
    let id:UUID
    let artists:[LearnedArtist]
    let scores:[Int]
    let styles:[String]
    let change:String
    var valid:Bool {
        FusionReview.checked(scores) && ["first","better","worse","tie"].contains(change) &&
        (1...16).contains(artists.count) && Set(artists.map(\.tag)).count==artists.count &&
        artists.allSatisfy { FusionNames.clean($0.tag)==$0.tag && (0.05...5).contains($0.weight) } &&
        styles.count<=14 && Set(styles).isSubset(of:LearningRules.styles)
    }
    init?(_ test:TestImage,library:[ArtistRecord]) {
        guard test.usableForAnalysis, test.origin?.optedOut != true,let rating=test.fusionReview,rating.valid else { return nil }
        id=test.id
        artists=LearnedArtist.resolve(test.recipe.artists,library:library)
        scores=rating.scores
        styles=LearningRules.normalize(test.styleTags ?? [])
        change=rating.change
        guard valid else { return nil }
    }
    var note:String {
        let list=artists.map { $0.tag+" × "+String(format:"%.2f",$0.weight) }.joined(separator:"，")
        let verdict=["better":"改善","worse":"退步","tie":"持平","first":"基准"][change] ?? ""
        return verdict+" · "+String(format:"%.1f",FusionReview.total(scores))+" · "+list
    }
    static func patterns(_ list:[Self],names:Set<String>,styles:[String])->[String] {
        let eligible=list.filter { $0.valid && !Set($0.styles).isDisjoint(with:styles) }
        var rows=[String](),seen=Set<UUID>()
        let unique=eligible.filter { seen.insert($0.id).inserted }
        for name in names.sorted() {
            let cases=unique.filter { $0.artists.contains(where:{$0.tag==name}) }
            let good=cases.filter{$0.change=="better"}
            let bad=cases.filter{$0.change=="worse"}
            guard good.count+bad.count>=2 else { continue }
            let values=good.compactMap{$0.artists.first(where:{$0.tag==name})?.weight}
            func partners(_ cases:[Self])->String {
                let all=cases.flatMap{$0.artists.map(\.tag)}.filter{$0 != name}
                let groups=Dictionary(grouping:all,by:{$0}).filter{$0.value.count>=2}
                return groups.keys.sorted().prefix(3).joined(separator:"、")
            }
            var item=name+" 同组改善 \(good.count) 次，退步 \(bad.count) 次"
            if let lo=values.min(),let hi=values.max() { item+=String(format:"，改善组权重 %.2f–%.2f",lo,hi) }
            if !partners(good).isEmpty { item+="，常同组改善 "+partners(good) }
            if !partners(bad).isEmpty { item+="，常同组退步 "+partners(bad) }
            rows.append(item)
            if rows.count>=8 { break }
        }
        return rows
    }
    static func related(_ trials:[Self],names:Set<String>,styles:[String])->[Self] {
        var ids=Set<UUID>()
        let combinations=trials.filter { item in
            guard item.valid,ids.insert(item.id).inserted,!Set(item.artists.map(\.tag)).isDisjoint(with:names) else { return false }
            return !Set(item.styles).isDisjoint(with:styles)
        }
        return [combinations.first{$0.change=="better"},combinations.first{$0.change=="worse"},
                combinations.first{$0.change=="first"}].compactMap{$0}
    }
}
struct FusionExchange:Codable {
    let op:String
    let store_id:UUID
    let model:String
    var trial:FusionTrial?=nil
    var id:UUID?=nil
    struct Reply:Decodable { let contract:String;let trials:[FusionTrial] }
    func send(_ cfg:InferenceConnection) async throws -> [FusionTrial] {
        let result=try await InferenceClient.request(cfg,.load(cfg),path:"api/evolution/fusion",query:[],
                          body:JSONEncoder().encode(self),contentType:"application/json")
        let reply=try JSONDecoder().decode(Reply.self,from:result)
        guard reply.contract=="fusion-v1",reply.trials.count<=24,reply.trials.allSatisfy(\.valid) else { throw StudioError("融合经验不兼容") }
        return reply.trials
    }
}

struct FusionRun {
    var failures=0
    var stagnant=0
    var last:UUID?
    var winner:TestImage?
    var stop:String?
    mutating func record(_ test:TestImage,prior:TestImage?) {
        guard let review=test.fusionReview, review.valid,test.usableForAnalysis,last != test.id else { return }
        last=test.id
        failures=review.change=="worse" ? failures+1:0
        stagnant=["tie","worse"].contains(review.change) ? stagnant+1:0
        winner=stagnant>0 ? prior:test
        if failures>=3 { stop="连续三次退步，已停止自动测图并保留最佳配方" }
        if FusionReview.total(review.scores)>=90 && (review.scores.min() ?? 0)>=75 { stop="十二维复盘已达标，停止自动测图" }
    }
}

extension FusionReview {
    static func decode(_ text:String,bestID:UUID?) throws -> (VisualLesson,FusionReview?) {
        let fence=String(repeating:"\u{60}",count:3)
        var raw=text.trimmingCharacters(in:.whitespacesAndNewlines)
        if raw.hasPrefix(fence),raw.hasSuffix(fence),let start=raw.firstIndex(of:"\n") {
            raw=String(raw[raw.index(after:start)...].dropLast(3))
        }
        guard raw.utf8.count<=8000,var dict=try JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any] else {
            throw StudioError("复盘格式有误")
        }
        let scores=dict.removeValue(forKey:"scores")
        let previous=dict.removeValue(forKey:"best_scores")
        let clean=String(decoding:try JSONSerialization.data(withJSONObject:dict),as:UTF8.self)
        let lesson=try VisualLesson.screened(clean)
        func vector(_ value:Any?)->[Int]? {
            guard let value,JSONSerialization.isValidJSONObject(value),let bytes=try? JSONSerialization.data(withJSONObject:value) else { return nil }
            return try? JSONDecoder().decode([Int].self,from:bytes)
        }
        guard let values=vector(scores) else { return (lesson,nil) }
        let rating=Self(scores:values,previous:bestID==nil ? nil:vector(previous),bestID:bestID)
        return (lesson,rating.valid ? rating:nil)
    }
}

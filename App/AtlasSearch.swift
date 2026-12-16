import Foundation

// Lanes are independent even if two sources contain the same recipe.
// Keep one review call free and protect the first batch of every later lane.
enum AtlasRoute:String,CaseIterable,Codable,Identifiable {
    case pageSolo,pageMix,indexSolo,indexMix
    var id:String {rawValue}
    var page:Bool {self == .pageSolo || self == .pageMix}
    var solo:Bool {self == .pageSolo || self == .indexSolo}
    var label:String {(page ? "网页":"原生")+" · "+(solo ? "单画师":"画风组")}
    var lane:Int {solo ? 1:2}
    static func plan(available:Bool)->[Self] {available ? allCases:[.pageSolo,.pageMix]}
    static func reserve(remaining:Int,later:Int)->Int {
        max(1,min(max(0,remaining-1),later+1))
    }
    static func allowed(_ s:Settings)->Bool {s.evo.visualFirst || (s.evo.webDiscovery ?? true)}
}

struct AtlasTrail:Codable {
    var route:AtlasRoute
    var state="等待"
    var queries=[String]()
    var compared=0
    var batches=0
    var details=0
    var valid=0
    var failures=0
    // Optional fields keep 5.2 reports readable.
    var duplicates:Int?
    var unreadable:Int?
    var finished=false
}
struct AtlasNomination:Identifiable,Codable {
    let id,title,kind:String
    let preview:String?
    let artists:Int
    var routes:[AtlasRoute]
    var selected=false
}
struct AtlasSearch:Codable {
    let runID:UUID
    var pass=0
    var active=false
    var headline="等待分析原图"
    var routes=[AtlasTrail]()
    var groups=[String]()
    var picks=[AtlasNomination]()
    var events=[String]()
    var repeated=0
    var usedKeywords=[String]()
    var reviewedByBook:[String:Set<String>]?
    private func scope(_ model:String)->String {
        model+"|"+(VisionSource.book(model) ?? "web")
    }
    func reviewed(_ model:String)->Set<String> {
        reviewedByBook?[scope(model)] ?? []
    }
    // A successful zero-pick vote is still a comparison. Network, decoding
    // and response format failures stay retryable on the next pass.
    mutating func remember(_ ids:[String],model:String) {
        guard !ids.isEmpty else {return}
        let key=scope(model)
        if reviewedByBook==nil {reviewedByBook=[:]}
        reviewedByBook?[key,default:[]].formUnion(ids)
    }
    mutating func retryDetail(_ id:String,model:String) {
        let key=scope(model)
        reviewedByBook?[key]?.remove(id)
    }
    mutating func skipped(_ route:AtlasRoute,duplicates:Int=0,unreadable:Int=0) {
        guard let i=routes.firstIndex(where:{$0.route==route}) else {return}
        let old=routes[i]
        routes[i].duplicates=(old.duplicates ?? 0)+duplicates
        routes[i].unreadable=(old.unreadable ?? 0)+unreadable
    }
    var compared:Int {routes.reduce(0){$0+$1.compared}}
    var completed:Int {routes.filter(\.finished).count}
    var primary:String {picks.first(where:{$0.selected})?.title ?? picks.first?.title ?? ""}
    var currentIDs:[String] {
        picks.filter(\.selected).map(\.id)+picks.filter{!$0.selected}.map(\.id)
    }
    mutating func begin(_ targets:[AtlasRoute],groups names:[String],refill:Bool) {
        pass+=1
        active=true
        groups=names
        routes=targets.map{AtlasTrail(route:$0)}
        picks=[]
        repeated=0
        events=[]
        headline=refill ? "按薄弱项补搜，保留当前配方":"正在打开法典"
        note(headline)
    }
    mutating func note(_ raw:String) {
        let message=String(raw.prefix(200))
        if events.first != message {events.insert(message,at:0)}
        if events.count>80 {events.removeLast(events.count-80)}
    }
    mutating func report(_ route:AtlasRoute,_ message:String,log:Bool=false) {
        guard let i=routes.firstIndex(where:{$0.route==route}) else {return}
        routes[i].state=String(message.prefix(90))
        headline=route.label+" · "+routes[i].state
        if log {note(headline)}
    }
    mutating func keyword(_ route:AtlasRoute,_ query:String) {
        guard let i=routes.firstIndex(where:{$0.route==route}) else {return}
        if !query.isEmpty && !routes[i].queries.contains(query) {routes[i].queries.append(query)}
        report(route,query.isEmpty ? "浏览分册":"搜索 "+query,log:true)
    }
    mutating func batch(_ route:AtlasRoute,read:Int,chosen:Int,why:String) {
        guard let i=routes.firstIndex(where:{$0.route==route}) else {return}
        routes[i].batches+=1
        routes[i].compared+=read
        let rejected=max(0,read-chosen)
        let detail=why.isEmpty ? "":(" · "+String(why.prefix(110)))
        report(route,"选中 \(chosen) 张，未入选 \(rejected) 张"+detail,log:true)
    }
    mutating func issue(_ route:AtlasRoute,_ reason:String) {
        guard let i=routes.firstIndex(where:{$0.route==route}) else {return}
        routes[i].failures+=1
        report(route,reason,log:true)
    }
    mutating func record(_ source:StyleFormula,route:AtlasRoute,prior:Bool) {
        guard source.intact,let i=routes.firstIndex(where:{$0.route==route}) else {return}
        routes[i].details+=1
        let found=picks.firstIndex(where:{$0.id==source.id})
        if let j=found {
            if !picks[j].routes.contains(route) {
                picks[j].routes.append(route)
                routes[i].valid+=1
            }
        } else {
            picks.append(AtlasNomination(id:source.id,title:String(source.title.prefix(96)),kind:source.kind.rawValue,
                  preview:source.preview,artists:source.names.count,routes:[route]))
            routes[i].valid+=1
        }
        if found != nil || prior {repeated+=1}
        report(route,(found != nil || prior ? "原方重复，合并来源 · ":"已核对原方 · ")+source.title,log:true)
    }
    mutating func finish(_ route:AtlasRoute,reason:String?=nil) {
        guard let i=routes.firstIndex(where:{$0.route==route}) else {return}
        let row=routes[i]
        let empty=(row.duplicates ?? 0)>0 && row.failures==0 ? "本次范围内没有新样图":"未取得可比较样图"
        let fallback=row.compared==0 ? empty:row.valid==0 ? "未找到可用原方":"已核对 \(row.valid) 套"
        report(route,reason ?? (row.failures>0 && row.valid==0 ? "部分读取失败 · "+fallback:fallback),log:true)
        routes[i].finished=true
    }
    mutating func promote(_ ordered:[String]) {
        var winners=[AtlasNomination]()
        for id in ordered {
            guard let index=picks.firstIndex(where:{$0.id==id}) else {continue}
            var row=picks.remove(at:index)
            row.selected=true
            winners.append(row)
        }
        picks=winners+picks
    }
    mutating func settle(interrupted:Bool=false) {
        active=false
        if interrupted {
            for i in routes.indices where !routes[i].finished {routes[i].state="中断"}
            headline="检索中断 · 已记录 \(compared) 张对照"
        } else {
            headline="已比较 \(compared) 张 · 去重后 \(picks.count) 套"
        }
        note(headline)
    }
}

// Never promote a rejection list, an array inside an explanation or a
// truncated reply. The legacy protocol is a complete top-level JSON array.
struct AtlasDecision {
    let indexes:[Int]
    let reason:String
    let valid:Bool
    static func decode(_ text:String,count:Int,limit:Int=2)->Self {
        let bad=Self(indexes:[],reason:"选图格式异常，未确认匹配结果",valid:false)
        guard count>0,let root=try? JSONSerialization.jsonObject(with:Data(text.utf8)) else {return bad}
        let items:[Any]
        var reason=""
        if let object=root as? [String:Any] {
            guard let picks=object["picks"] as? [Any] else {return bad}
            items=picks
            reason=String((object["reason"] as? String ?? "").prefix(110))
        } else if let array=root as? [Any] {
            items=array
        } else {return bad}
        var seen=Set<Int>(),indexes=[Int]()
        let maxPicks=max(0,min(count,limit))
        var valid=items.count<=maxPicks
        for item in items {
            guard let number=item as? NSNumber,let n=ScoreInput.integer(number),
                  n>0,n<=count,seen.insert(n).inserted else {valid=false;continue}
            if indexes.count<maxPicks {indexes.append(n-1)}
        }
        if reason.isEmpty {reason=valid ? (items.isEmpty ? "确认无匹配":"模型未提供具体理由"):"样图编号异常"}
        return Self(indexes:indexes,reason:reason,valid:valid)
    }
}

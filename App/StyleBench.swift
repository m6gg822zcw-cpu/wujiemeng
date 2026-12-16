import Foundation

enum BenchMode:String,Codable,CaseIterable {
    case adaptive="跟随精度",short="快速 1 张",standard="标准 4 张",deep="精细 10 张",off="关闭"
    func policy(_ mode:Exploration)->BenchPolicy {
        switch self {
        case .adaptive:return (mode == .eco ? BenchMode.short:mode == .standard ? .standard:.deep).policy(mode)
        case .short:return BenchPolicy(candidates:1,subjects:1)
        case .standard:return BenchPolicy(candidates:2,subjects:2)
        case .deep:return BenchPolicy(candidates:2,subjects:5)
        case .off:return BenchPolicy(candidates:0,subjects:0)
        }
    }
}
struct BenchPolicy {
    let candidates,subjects:Int
    var limit:Int {candidates*subjects}
}
extension Settings {
    var benchPolicy:BenchPolicy {(benchMode ?? .adaptive).policy(evo.mode)}
    var sharedImageCap:Int {
        min(LabRun.batch(self),maxImages<0 ? Int.max:maxImages,maxRounds>0 ? maxRounds:Int.max)
    }
}

enum BenchScene:String,CaseIterable,Codable {
    case face="面部特写",light="逆光人物",bust="人物半身",body="全身站姿",objects="窗边静物"
    var tags:String {
        switch self {
        case .face:return "one adult woman, short brown hair, open eyes, looking at viewer, neutral expression, close-up, three quarter view, plain wall"
        case .light:return "one adult woman, long dark hair, profile, standing in a doorway, sun behind the person, distant trees, waist up"
        case .bust:return "one adult man, short black hair, denim jacket, white cotton shirt, holding a ceramic mug, waist up, train station"
        case .body:return "one adult woman, green coat, trousers, leather boots, full body, two feet apart, holding a folded umbrella, standing on a stone path"
        case .objects:return "no humans, two pears on a white plate, blue ceramic cup to the right, folded linen napkin, wooden table, window, garden in the distance"
        }
    }
    var scope:String {
        switch self {
        case .face:return "眼睑与下颌线的收束、肤色塑形、发丝和瞳孔"
        case .light:return "轮廓光连续性、暗部塑形与边缘厚度。太阳位置是主体条件，不能单凭逆光存在给高分"
        case .bust:return "头发、衣料、手部与陶瓷的质感差异"
        case .body:return "造型比例、线条轻重、肢体分离和落地关系"
        case .objects:return "器物材质、背景用笔、色温和遮挡关系"
        }
    }
    static func order(evidence:String)->[Self] {
        let text=evidence.lowercased()
        let none=["no humans","no people","无人风景","纯风景","静物为主"].contains {text.contains($0)}
        let backlit=["逆光","轮廓光","backlight","rim light","背光"].contains {text.contains($0)}
        if none {return [.objects,.light,.bust,.body,.face]}
        return backlit ? [.light,.face,.bust,.body,.objects] : [.face,.bust,.light,.body,.objects]
    }
}

// Parse observations independently of the model's proposed class. Never infer
// positive evidence for a missing or obscured region.
struct PaintEvidence:Codable {
    static let axes=["线条","塑形","光影","材质","笔触","色彩","背景"]
    let axis,region,observation,alternative:String
    static func parse(_ data:Data)->[Self] {
        guard let object=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let rows=object["evidence"] as? [[String:Any]] else {return []}
        var seen=Set<String>(),out=[Self]()
        for row in rows.prefix(14) {
            guard let key=row["axis"] as? String,axes.contains(key),
                  let loc=row["region"] as? String,!loc.isEmpty,
                  let fact=row["observation"] as? String,fact.trimmingCharacters(in:.whitespacesAndNewlines).count>=4,
                  let other=row["alternative"] as? String,other.count>=3,seen.insert(key).inserted else {continue}
            out.append(Self(axis:key,region:String(loc.prefix(30)),observation:String(fact.prefix(140)),alternative:String(other.prefix(100))))
        }
        return out
    }
    var line:String {axis+" · "+region+" · "+observation+" · 需排除 "+alternative}
}

struct BenchGrade:Codable {
    enum Verdict:String,Codable { case match,conflict,uncertain,broken }
    let axes:[Int]
    let verdict:Verdict
    let region,evidence,contrast:String
    var mean:Int {
        let values=axes.filter{$0>=0}
        return values.reduce(0,+)/max(1,values.count)
    }
    var rejected:Bool { verdict == .conflict && mean<60 && axes.filter{$0>=0 && $0<60}.count>=2 }
    var supported:Bool {
        verdict == .match && mean>=78 && (axes.filter{$0>=0}.min() ?? 0)>=60
    }
    var summary:String {
        switch verdict {
        case .broken:return "结构异常 · 暂缓"
        case .uncertain:return "证据不足"
        default:return (rejected ? "不匹配":supported ? "支持":"待复核")+" · \(mean)"
        }
    }
    static func decode(_ data:Data)->Self? {
        guard let object=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let rows=object["axes"] as? [Any],rows.count==PaintEvidence.axes.count,
              let state=object["verdict"] as? String,let verdict=Verdict(rawValue:state),
              let area=object["region"] as? String,!area.isEmpty,
              let why=object["evidence"] as? String,why.trimmingCharacters(in:.whitespacesAndNewlines).count>=4,
              let against=object["contrast"] as? String,against.trimmingCharacters(in:.whitespacesAndNewlines).count>=3 else {return nil}
        let points=rows.compactMap {ScoreInput.integer($0)}
        guard points.count==rows.count,points.allSatisfy({(-1...100).contains($0)}) else {return nil}
        if verdict == .match || verdict == .conflict {
            guard points.filter({$0>=0}).count>=4,points[1]>=0,points[2]>=0 else {return nil}
        }
        return Self(axes:points,verdict:verdict,region:String(area.prefix(50)),evidence:String(why.prefix(230)),contrast:String(against.prefix(150)))
    }
}

struct BenchTicket:Codable {
    var id=UUID()
    let source:String
    let scene:BenchScene
    var sent=false
    var image:UUID?
    var key:String {source+"|"+scene.rawValue}
}
struct BenchResult:Codable,Identifiable {
    let ticket:BenchTicket
    let grade:BenchGrade?
    let note:String
    var id:UUID {ticket.id}
}
struct StyleBench:Codable {
    var order=[BenchScene]()
    var shortlist=[String]()
    var results=[BenchResult]()
    var pending:BenchTicket?
    var paused=false
    var note="等待法典样图初筛"
    var blocked:Bool { pending?.sent==true && pending?.image==nil }
    var spent:Int {results.filter{$0.ticket.sent}.count + (pending?.sent==true ? 1:0)}
    func votes(_ source:String)->[BenchGrade] {
        results.filter{$0.ticket.source==source}.compactMap(\.grade)
    }
    func eliminated(_ source:String)->Bool {
        let scores=votes(source)
        return scores.contains(where:\.rejected) && !scores.contains(where:\.supported)
    }
    func rank(_ source:String)->Int {
        let scores=votes(source)
        guard !scores.isEmpty else {return 0}
        if eliminated(source) {return -500}
        if scores.contains(where:{ $0.verdict == .broken || $0.rejected }) {return -100}
        let good=scores.filter(\.supported)
        guard !good.isEmpty else {return 0}
        return 100*good.count+good.reduce(0){$0+$1.mean}/good.count
    }
    mutating func finish(_ ticket:BenchTicket,_ grade:BenchGrade?,_ message:String) {
        guard pending?.id==ticket.id else {return}
        results.append(BenchResult(ticket:ticket,grade:grade,note:String(message.prefix(180))))
        pending=nil
        note=message
    }
    // Use one common scene before spending on a second one. Keep the next
    // finalist slot open until both sources have had a chance to nominate.
    mutating func choose(_ available:[StyleFormula],report:AtlasSearch,policy:BenchPolicy,evidence:String)->BenchTicket? {
        if let pending,pending.image != nil {return pending}
        guard !paused,policy.limit>0,spent<policy.limit else {return nil}
        if let pending {return pending}
        if order.isEmpty {order=BenchScene.order(evidence:evidence)}
        let pool=report.currentIDs.compactMap { id in available.first{$0.id==id && $0.intact} }
        if shortlist.isEmpty,let first=pool.first {shortlist.append(first.id)}
        if !report.active,shortlist.count<policy.candidates {
            let first=available.first{$0.id==shortlist.first}
            let others=pool.filter{!shortlist.contains($0.id)}
            let next=others.first { $0.kind.standalone != first?.kind.standalone } ?? others.first
            if let next {shortlist.append(next.id)}
        }
        for scene in order.prefix(report.active ? 1:policy.subjects) {
            for source in shortlist.prefix(policy.candidates) {
                guard available.contains(where:{$0.id==source}),!eliminated(source),
                      !results.contains(where:{$0.ticket.source==source && $0.ticket.scene==scene}) else {continue}
                if let first=results.first(where:{$0.ticket.source==source}),first.grade?.supported != true {continue}
                return BenchTicket(source:source,scene:scene)
            }
        }
        return nil
    }
}
extension LabRun {
    var canScreen:Bool {
        !usesDirector && !usesStyleFirst && strategy != .exact && refining != true && priority==nil && pinned==nil && workingID==nil &&
        (branches ?? [:]).isEmpty && !finished
    }
    func benchRecipe(_ ticket:BenchTicket,_ s:Settings)throws->Recipe {
        guard let source=sources.first(where:{$0.id==ticket.source}),source.intact,source.model==s.naiModel,
              try Self.controls(s)==controls else {throw StudioError("独立试验的配方、底模或参数已变化")}
        var fixed=self
        fixed.scene=ticket.scene.tags
        fixed.activeSeed=s.seed
        var recipe=source.original(fixed,s)
        recipe.id=ticket.id
        recipe.parentID=id
        recipe.name="画法验证 · "+ticket.scene.rawValue+" · "+source.title
        let parts=try PromptBuilder.parts(recipe,library:[])
        guard parts.subject==ticket.scene.tags,parts.positive==source.positive+FormulaSyntax.boundary(source.positive),
              parts.negative==source.negative else {throw StudioError("画法验证原方校验失败")}
        return recipe
    }
}


import Foundation
import UIKit

// A proposal belongs to one observed image. A coordinated repair may change
// up to three related facts. Each candidate results in at most one trial.
struct ContentChange:Codable {
    var remove:[String]
    var fix:[String]
    var focus:String
    init(remove:[String]=[],fix:[String]=[],focus:String="") {
        self.remove=remove
        self.fix=fix
        self.focus=focus
    }
    init(_ row:[String:Any]) {
        func fields(_ key:String)->[String] {
            if let list=row[key] as? [String] {return list}
            if let text=row[key] as? String {return text.isEmpty ? []:[text]}
            return row[key] == nil ? []:["?"]
        }
        remove=fields("remove")
        fix=fields("fix")
        focus=String((row["focus"] as? String ?? "").prefix(52))
    }
    static func read(_ value:Any?)->[ContentChange] {
        guard let rows=value as? [[String:Any]] else {return []}
        return rows.prefix(3).map { ContentChange($0) }
    }
    var label:String {
        let gone=remove.joined(separator:", ")
        let new=fix.joined(separator:", ")
        return [focus,gone.isEmpty ? "":"− "+gone,new.isEmpty ? "":"+ "+new].filter{!$0.isEmpty}.joined(separator:" · ")
    }
    func apply(to scene:String,artists:Set<String>) throws ->String {
        let old=LabCompiler.split(scene)
        guard !remove.isEmpty || !fix.isEmpty else { throw StudioError("未提供有效修改") }
        guard remove.count<=3,fix.count<=3 else { throw StudioError("单次修改范围过大") }
        let fields=remove+fix
        guard fields.allSatisfy({!$0.isEmpty && LabCompiler.split($0).count==1 && !$0.contains(",") && !$0.contains("，") && !$0.contains("\n")}) else {
            throw StudioError("每个字段只允许一项内容词")
        }
        var parts=old
        for tag in remove {
            guard let index=parts.firstIndex(where:{StyleFilter.core($0)==StyleFilter.core(tag)}) else {
                throw StudioError("原词不在该图的内容词表")
            }
            parts.remove(at:index)
        }
        for tag in fix {
            guard let value=LabCompiler.facts(tag,artists:artists).first else {
                throw StudioError("只接受英文内容词，已排除画师、画风与无效格式")
            }
            if !parts.contains(where:{StyleFilter.core($0)==StyleFilter.core(value)}) {parts.append(value)}
        }
        guard !parts.isEmpty,Set(old.map(StyleFilter.core)) != Set(parts.map(StyleFilter.core)) else {
            throw StudioError("新方案与原内容相同或为空")
        }
        return parts.joined(separator:", ")
    }
}

extension LabGrade {
    static func decodeReview(_ data:Data) throws ->Self {
        guard var object=try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
            throw StudioError("请返回结构化评分")
        }
        let raw=object.removeValue(forKey:"defects") as? [Any]
        let defects=NegativeEngine.decode(raw)
        let primary=ContentChange(object)
        var edits=ContentChange.read(object.removeValue(forKey:"alternatives"))
        if !primary.fix.isEmpty || !primary.remove.isEmpty {edits.insert(primary,at:0)}
        object["fix"]=(primary.fix.count==1 ? primary.fix.first:nil) ?? ""
        object["remove"]=(primary.remove.count==1 ? primary.remove.first:nil) ?? ""
        let bytes=try JSONSerialization.data(withJSONObject:object)
        var grade=try JSONDecoder().decode(Self.self,from:bytes)
        grade.alternatives=edits
        // Only an explicit empty list certifies the absence of issues.
        // A missing or partially malformed list leaves ordinary scoring valid.
        grade.defects=raw?.count==defects.count ? defects:nil
        return grade
    }
    var repairs:[ContentChange] {
        if let alternatives,!alternatives.isEmpty {return alternatives}
        let fallback:[String:Any]=["fix":fix,"remove":remove]
        return [ContentChange(fallback)]
    }
}

struct RepairState:Codable {
    var anchor:UUID?
    var fingerprint:String?
    var edits=[ContentChange]()
    var requests=0
    var probes=0
    var trace=[String]()
    var waiting=false
    mutating func note(_ value:String) {
        trace=Array((trace+[String(value.prefix(280))]).suffix(24))
    }
    mutating func bind(_ test:TestImage,proposals:[ContentChange]) {
        guard anchor != test.id || fingerprint != test.trial?.key else {return}
        anchor=test.id
        fingerprint=test.trial?.key
        edits=proposals
        requests=0
        waiting=false
    }
    mutating func take(_ test:TestImage,used:Set<String>,artists:Set<String>,library:[ArtistRecord])->LabStep? {
        guard anchor==test.id,let proof=fingerprint,proof==test.trial?.key else {return nil}
        while !edits.isEmpty {
            let edit=edits.removeFirst()
            do {
                var draft=test.recipe
                draft.scene=try edit.apply(to:draft.scene,artists:artists)
                guard !NegativeExperiment.newConflict(negative:draft.negative,from:test.prompt,to:draft.scene) else {
                    throw StudioError("新内容与已测负面词冲突")
                }
                var step=try LabStep.make(draft,"内容修正 · "+edit.label,"content",library)
                guard !used.contains(step.key) else {throw StudioError("相同内容、负向和种子已提交")}
                step.sourceTrial=test.id
                step.sourceKey=proof
                note("采用 · "+edit.label)
                return step
            } catch {note("跳过 · "+error.localizedDescription+" · "+edit.label)}
        }
        return nil
    }
}

extension LabRun {
    mutating func mergeStyle(_ found:LabRun) {
        guard found.id==id,found.reference==reference,found.controls==controls else { return }
        // Do not replace the current checkpoint with a pre-render snapshot.
        collect(found.sources)
        atlas=found.atlas ?? atlas
        finding=found.finding ?? finding
        features=found.features
        layers=found.layers
        options=found.options
        words=found.words
        verified=found.verified
        notes=found.notes
        reviewNotes=found.reviewNotes
        styleProgress=sourceSummary
    }
    var sourceSummary:String {
        let n=sources.filter{$0.kind.standalone}.count
        return "单画师 \(n) · 画风组与技法 \(sources.count-n) · 备选画师 \(options.count)"
    }
    var repair:RepairState {
        get {recovery ?? RepairState()}
        set {recovery=newValue}
    }
    mutating func prepareReplan() {
        guard !frozen,!blocked,pending==nil,repair.waiting else {return}
        repair.waiting=false
        repair.requests=0
        repair.probes=0
        repair.edits=[]
        repair.note("用户请求重新分析，保留已提交记录")
        status="准备重新规划"
    }
}

extension Settings {
    var followsReference:Bool { fixedOutputSize != true && (followAspect ?? true) }
    mutating func matchAspect(_ size:CGSize) {
        guard followsReference,size.width>0,size.height>0 else {return}
        let ratio=Double(size.width/size.height)
        guard ratio.isFinite else {return}
        let bounded=min(3,max(1.0/3,ratio))
        let area=min(1536*1024,max(512*512,min(max(64,width),2048)*min(max(64,height),2048)))
        var best=Double.infinity,winner=(1024,1536)
        for w in stride(from:448,through:2048,by:64) {
            for h in stride(from:448,through:2048,by:64) where w*h<=1536*1024 {
                let aspect=abs(log(Double(w)/Double(h)/bounded))
                let change=abs(log(Double(w*h)/Double(area)))
                let loss=aspect*6+change
                if loss<best {best=loss;winner=(w,h)}
            }
        }
        width=winner.0
        height=winner.1
    }
    func aspectMismatch(_ size:CGSize)->Bool {
        guard size.width>0,size.height>0,width>0,height>0 else {return false}
        return abs(log(Double(size.width/size.height)*Double(height)/Double(width)))>0.15
    }
}


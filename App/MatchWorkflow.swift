import Foundation
import UIKit

// Recover only unambiguous representations. Never pair grades and posts by position.
enum ScoreInput {
    static func integer(_ x:Any?) -> Int? {
        if let text=x as? String, !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return Int(text)
        }
        guard let n=x as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly:n.doubleValue)
    }
    static func vector(_ input:Any?)->[Int]? {
        if let a=input as? [Any] {
            let values=a.compactMap { integer($0) }
            return values.count==a.count ? values:nil
        }
        guard var named=input as? [String:Any] else { return nil }
        if let ratio=named.removeValue(forKey:"人体比例") {
            guard named["比例"]==nil else { return nil }
            named["比例"]=ratio
        }
        guard named.count==12 else { return nil }
        let values=StyleMatch.axes.compactMap { integer(named[$0]) }
        return values.count==12 ? values:nil
    }
    static func grades(_ raw:String)->[StyleMatch.Grade]? {
        guard let value=try? JSONSerialization.jsonObject(with:Data(raw.utf8)) else { return nil }
        var node:Any=value
        if let dict=value as? [String:Any] {
            if dict["post_id"] != nil { node=[dict] }
            else if dict.count==1,let rows=dict["results"] ?? dict["data"] ?? dict["grades"] { node=rows }
        }
        guard let rows=node as? [[String:Any]] else { return nil }
        var output=[StyleMatch.Grade]()
        for row in rows {
            guard let id=integer(row["post_id"]),let q=integer(row["quality"]),
                  let defect=row["severe_defect"] as? NSNumber,CFGetTypeID(defect)==CFBooleanGetTypeID(),
                  let scores=vector(row["scores"]) else { return nil }
            output.append(.init(post_id:id,quality:q,severe_defect:defect.boolValue,scores:scores))
        }
        return output
    }
}
extension FusionReview {
    var passes:Bool {
        valid && ["first","better"].contains(change) && Self.total(scores)>=90 && (scores.min() ?? 0)>=75
    }
}

extension TestImage {
    func proves(_ draft:Recipe,prompt expected:String,using current:Settings,reference:String?) -> Bool {
        guard usableForAnalysis, fusionReview?.passes==true, let proofReference, !proofReference.isEmpty,
              reference==nil || reference==proofReference, recipe.id==draft.id, prompt==expected, negative==draft.negative,
              let key=comparisonKey, key==FusionReview.key(self,reference:proofReference),
              settings.naiModel==current.naiModel,settings.naiBase==current.naiBase,
              let data=try? NAIRequest.payload(prompt:expected,negative:negative,settings:current),
              let original=try? NAIRequest.payload(prompt:prompt,negative:negative,settings:settings),
              let a=try? JSONSerialization.data(withJSONObject:data,options:[.sortedKeys]),
              let b=try? JSONSerialization.data(withJSONObject:original,options:[.sortedKeys]) else { return false }
        return a==b && !file.isEmpty && FileManager.default.fileExists(atPath:Disk.imageURL(file).path)
    }
}

extension StudioStore {
    // An optional confirmation can use a different rubric. Report that another
    // seed was tested without treating the two grades as comparable scores.
    private func hasDirectorRepeat(_ winner:TestImage,run:LabRun)->Bool {
        guard let id=winner.trial?.confirmation,id != winner.id,
              let other=try? directorTrial(id,run:run,settings:settings,inspectOnly:true),
              other.trial?.kind=="confirm",other.seed != winner.seed,
              other.prompt==winner.prompt,other.negative==winner.negative,
              other.recipe.scene==winner.recipe.scene,
              var setup=other.recipe.parameters else {return false}
        setup.seed=winner.seed
        return setup==winner.recipe.parameters
    }

    func proofLabel(_ draft:Recipe)->String {
        guard let text=try? PromptBuilder.build(draft,library:state.artists) else { return "配方待补全" }
        let tests=state.images.filter { $0.recipe.id==draft.id && $0.prompt==text && $0.negative==draft.negative }
        guard !tests.isEmpty else { return "草案 · 未测图" }
        let active:Settings
        if settings.automaticParameters ?? true,let params=draft.parameters {
            guard let selected=try? params.applying(to:settings) else { return "草案 · 参数待检查" }
            active=selected
        } else { active=settings }
        // A second seed is evidence, not authorization to finish a director run.
        // Recheck the selected trial against the active recipe, even when other
        // history entries sharing this prompt were independently verified.
        if let run=state.progress(for:draft.id),run.usesDirector {
            guard run.finished else {
                if run.hasSavedReview {return "已存图 · 待复盘"}
                if run.blocked {return "已暂停 · 待核对请求"}
                return "已有实测 · 待模型决策"
            }
            guard let id=run.best,let winner=tests.first(where:{$0.id==id}) else {
                return "已有实测 · 当前条件未验证"
            }
            let verifiedPair=labProof(winner,draft:draft,prompt:text,active:active)
            if run.director?.finalChoice != nil {
                guard directorFinalProof(draft,run:run) else {return "已有实测 · 当前条件未验证"}
                if verifiedPair {return "双种子实测通过 · 模型定稿 · 最终配方"}
                if hasDirectorRepeat(winner,run:run) {return "已换种子复测 · 模型定稿 · 最终配方"}
                return "原图实测 · 模型定稿 · 最终配方"
            }
            // 6.0 checkpoints predate explicit model decisions.
            return verifiedPair ? "双种子实测通过 · 最终配方":"保留实测配方 · 已结束"
        }
        if tests.contains(where:{labProof($0,draft:draft,prompt:text,active:active)}) {
            return "双种子实测通过 · 最终配方"
        }
        if (reference==nil || proofDigest != nil),tests.contains(where:{ $0.proves(draft,prompt:text,using:active,reference:proofDigest) }) {
            if state.progress(for:draft.id) != nil || state.images.contains(where:{$0.trial?.run==draft.id}) {
                return "单图通过 · 尚未通过双种子验证"
            }
            return reference==nil ? "原参考图实测通过 · 最终配方":"实测通过 · 最终配方"
        }
        if tests.contains(where:{$0.trial != nil && $0.usableForAnalysis}) { return "已逐项实测 · 尚未通过双种子验证" }
        if tests.contains(where:{$0.fusionReview?.valid==true && $0.usableForAnalysis}) {
            return "已有对比记录 · 当前条件未定稿"
        }
        return tests.contains(where:\.usableForAnalysis) ? "已生图 · 待有效对比":"测图已隔离 · 未定稿"
    }
}

enum Substitute {
    static func terms(axis:String,hint:String,excluding tried:Set<String>)->[PaintTerm] {
        var labels=[String]()
        switch axis {
        case "面部","比例","皮肤":labels=["半写实","写实","漫画"]
        case "眼睛","线条","头发":labels=["细线","线稿","粗线","素描"]
        case "光影","背景","后期":labels=["柔光","逆光","轮廓光","体积光","漫射光"]
        case "配色":labels=["平涂","彩色线稿","渐变上色","水彩"]
        case "材质","上色":labels=["厚涂","水彩","赛璐璐","油画","平涂"]
        default:labels=["细线","半写实","柔光","上色"]
        }
        var seen=tried
        let priority=PaintTerm.terms([hint])+labels.compactMap { label in PaintTerm.all.first { $0.label==label } }
        return Array(AtlasQueryBook.focused(priority).filter { seen.insert($0.word).inserted }.prefix(2))
    }

    static func role(_ axis:String)->String {
        switch axis {
        case "面部","比例","线条":return "核心"
        case "眼睛","头发","皮肤","材质":return "细节"
        case "背景","光影","后期":return "氛围"
        default:return "辅助"
        }
    }
    static func position(_ artists:[ArtistWeight],axis:String,stale:Int)->Int? {
        let role=Self.role(axis)
        let eligible=artists.indices.filter { artists[$0].locked != true }
        let slots=eligible.filter{artists[$0].role==role}+eligible.filter{artists[$0].role != role}
        return slots.isEmpty ? nil:slots[(stale/2)%slots.count]
    }
}

// Decide against the standing winner. A bad challenger must not erase a good baseline.
struct ArtistRevision {
    let positions:[Int]
    let axes:[String]
    let reason:String
    static func plan(_ artists:[ArtistWeight],scores:[Int]?,fallback:String,stale:Int,adaptive:Bool)->Self {
        let open=artists.indices.filter { artists[$0].locked != true }
        guard let first=Substitute.position(artists,axis:fallback,stale:stale) else {
            return Self(positions:[],axes:[],reason:"全部锁定")
        }
        guard adaptive,let values=scores,FusionReview.checked(values),open.count>1 else {
            return Self(positions:[first],axes:[fallback],reason:"单项调整")
        }
        let total=FusionReview.total(values)
        let weak=values.filter { $0<75 }.count
        let rebuild=total<60 || (stale>=4 && total<85)
        let group=total<78 || weak>=3 || stale>=2
        let count=rebuild ? open.count : (group ? max(2,(open.count+1)/2) : 1)
        let ranked=values.indices.sorted { a,b in values[a]==values[b] ? a<b : values[a]<values[b] }
        var slots=[Int](),axes=[String]()
        var seen=Set<String>()
        for k in ranked {
            let axis=StyleMatch.axes[k]
            let role=Substitute.role(axis)
            guard seen.insert(role).inserted else { continue }
            let matching=open.filter { artists[$0].role==role && !slots.contains($0) }
            if !matching.isEmpty {
                slots.append(matching[(stale/2)%matching.count])
                axes.append(axis)
            } else if slots.isEmpty {
                slots.append(first)
                axes.append(axis)
            }
            if slots.count>=count { break }
        }
        let rest=open.filter { !slots.contains($0) }
        for p in rest where slots.count<count {
            let k=ranked.first { Substitute.role(StyleMatch.axes[$0])==artists[p].role } ?? ranked[slots.count % ranked.count]
            slots.append(p)
            axes.append(StyleMatch.axes[k])
        }
        let strategy=rebuild ? "整组重选":(group ? "分组替换":"单项调整")
        let why=String(format:"%.1f 分",total)+" · "+String(weak)+" 项偏低 · 连续 "+String(stale)+" 次未改善"
        return Self(positions:slots,axes:axes,reason:strategy+" · "+why)
    }
}

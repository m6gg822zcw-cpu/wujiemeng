import Foundation

// Local evidence can reorder or suppress proposed single-term tests. It never
// supplies a tag or promotes a recipe without a fresh controlled comparison.
enum NegativeLearning {
    private struct Term:Hashable {
        let code,tag:String
        let weight:Double
        init(_ rule:NegativeRule) {
            code=rule.issue ?? ""
            tag=rule.tag.lowercased().replacingOccurrences(of:"_",with:" ")
            weight=rule.weight
        }
    }

    private static func scope(_ run:LabRun,_ recipe:Recipe,_ library:[ArtistRecord])
        ->(style:String,key:String,known:Bool)? {
        guard let parts=try? PromptBuilder.parts(recipe,library:library) else {return nil}
        let layers=run.layers ?? recipe.styleEvidence?.layers
        let axes:Set<String>=["笔触","上色","边线","造型"]
        let base=(layers?.base.labels ?? []).filter {axes.contains(StyleRecognitionPlugin.axis($0))}.sorted()
        let secondary=(layers?.secondary.labels ?? []).sorted()
        let style=base.isEmpty ? (parts.positive.isEmpty ? "未归类":"配方画法"):base.joined(separator:"、")
        // The assembled positive includes inline formulas and ordered, weighted
        // artist aliases but excludes the subject. Keep interactions with the
        // previous negative prompt isolated, without copying prompt text.
        let key=StyleFormula.hash([parts.positive,parts.negative,secondary.joined(separator:"、")])
        return (style,key,!parts.positive.isEmpty || !base.isEmpty)
    }

    static func record(_ edit:NegativeEdit,image:TestImage,prior:LabGrade,run:LabRun,
                       library:[ArtistRecord],state:inout SavedState) {
        func eligible(_ shot:TestImage)->Bool {
            shot.usableForAnalysis && shot.trial?.run==run.id && shot.proofReference==run.reference &&
            shot.excludeFromLearning != true && shot.origin?.optedOut != true && shot.settings.evo.track &&
            shot.seed==shot.settings.seed && shot.negative==shot.recipe.negative
        }
        guard !run.skipLearning,!run.reference.isEmpty,eligible(image),let result=image.trial,
              result.kind=="negative",result.negativeEdit==edit,edit.rule.issue==edit.issue.code,
              state.images.contains(where:{$0.id==image.id}),
              let anchor=state.images.first(where:{$0.id==edit.anchor}),eligible(anchor),
              let old=anchor.trial?.grade,old.content==prior.content,old.style==prior.style,
              old.defects?.contains(edit.issue)==true,result.grade.aligned(old),
              anchor.prompt==image.prompt,anchor.negative != image.negative,
              NegativeEngine.appending(rule:edit.rule,to:anchor.negative)==image.negative,
              let controls=try? LabRun.controls(image.settings),
              (try? LabRun.controls(anchor.settings))==controls,
              let context=scope(run,anchor.recipe,library) else {return}
        let row=NegativeEffect(id:image.id,reference:run.reference,model:image.settings.naiModel,
            style:context.style,artistKey:context.key,edit:edit,kept:result.kept,
            styleDelta:result.grade.match-old.match,contentDelta:result.grade.structure-old.structure)
        var rows=state.negativeEffects ?? []
        rows.removeAll { $0.id==image.id }
        state.negativeEffects=[row]+Array(rows.prefix(1499))
    }

    static func ranked(_ candidates:[NegativeRule],history:[NegativeEffect],run:LabRun,
                       recipe:Recipe,settings:Settings,library:[ArtistRecord])->[NegativeRule] {
        guard !candidates.isEmpty,!history.isEmpty,!run.skipLearning,settings.evo.track,
              !run.reference.isEmpty,let context=scope(run,recipe,library),context.known else {return candidates}
        // Rows are newest first. Each distinct reference gets at most one
        // vote per issue, term and strength. Never train on this task's image.
        var votes=[Term:[String:Int]]()
        for row in history.prefix(1500) where row.model==settings.naiModel && row.style==context.style &&
            row.artistKey==context.key && !row.reference.isEmpty && row.reference != run.reference {
            let key=Term(row.edit.rule)
            guard !key.code.isEmpty,key.code==row.edit.issue.code,votes[key]?[row.reference]==nil else {continue}
            let down=row.styleDelta<0 || row.contentDelta<0
            let up=row.styleDelta>0 || row.contentDelta>0
            votes[key,default:[:]][row.reference]=row.kept ? (up && !down ? 1:0):(down ? -1:0)
        }
        var first=[NegativeRule](),normal=[NegativeRule](),last=[NegativeRule]()
        for rule in candidates {
            guard let samples=votes[Term(rule)]?.values,samples.count>=2 else {normal.append(rule);continue}
            let balance=samples.reduce(0,+)
            if samples.count>=3 && balance == -samples.count {continue}
            if balance>=2 {first.append(rule)}
            else if balance <= -2 {last.append(rule)}
            else {normal.append(rule)}
        }
        return first+normal+last
    }
}

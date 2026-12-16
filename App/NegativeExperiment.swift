import Foundation

// An experiment is bound to one saved image, not to whichever recipe happens
// to be selected when the next batch starts.
enum NegativeExperiment {
    // Do not add positive tags that contradict a previously tested negative.
    // Existing conflicts inside a literal formula never trigger a rewrite.
    static func newConflict(negative:String,from old:String,to new:String)->Bool {
        guard !negative.isEmpty,old != new else {return false}
        let prior=NegativeEngine.Terms(old),next=NegativeEngine.Terms(new)
        return LabCompiler.split(negative).contains { raw in
            let key=StyleFilter.core(raw)
            return !key.isEmpty && !key.hasPrefix("artist:") && next.excludes(key) && !prior.excludes(key)
        }
    }

    static func eligible(_ run:LabRun,_ image:TestImage,_ s:Settings)->Bool {
        let profile=s.ucProfile
        guard profile.enabled,profile.autoTune,(run.negativeAttempts ?? 0)<min(3,profile.maxTests),
              run.strategy != .exact,run.mode(for:image.recipe) != .locked,
              let trial=image.trial,trial.run==run.id,trial.grade.valid,!trial.grade.passed,
              trial.kind != "confirm",trial.kind != "negative" || trial.kept,
              image.recipe.id==run.id,image.usableForAnalysis,run.history.contains(image.id),
              image.proofReference==run.reference,image.seed==(run.activeSeed ?? s.seed),
              image.settings.seed==image.seed,image.recipe.parameters?.seed==image.seed,
              image.recipe.targetImageModel==s.naiModel,image.recipe.scene==run.scene,
              image.recipe.negative==image.negative,image.comparisonKey != nil,
              image.comparisonKey==FusionReview.key(image,reference:run.reference),
              !((trial.grade.defects ?? []).isEmpty) else {return false}
        var original=image.settings
        original.seed=s.seed
        guard (try? LabRun.controls(original))==run.controls else {return false}
        if let formula=image.recipe.formula {
            if run.mode(for:image.recipe) == .partial && run.allowedSlots(formula) != nil {return false}
            if let pin=run.pinned,pin != formula.id {return false}
            let active=run.refining != true && (run.pinned ?? run.workingID)==formula.id
            let branch=active ? run.branches?[formula.id]?.anchor:nil
            return image.id==(branch ?? run.best)
        }
        return image.id==(run.best ?? run.current)
    }

    static func plan(_ run:LabRun,anchor:TestImage,settings s:Settings,library:[ArtistRecord],
                     learning:[NegativeEffect])->LabStep? {
        guard eligible(run,anchor,s),let issues=anchor.trial?.grade.defects,
              let prompt=try? PromptBuilder.build(anchor.recipe,library:library),prompt==anchor.prompt,
              (try? LabStep.make(anchor.recipe,"","",library))?.key==anchor.trial?.key else {return nil}
        let rules=NegativeEngine.candidates(for:issues,profile:s.ucProfile,positive:prompt,existing:anchor.negative)
        let ranked=NegativeLearning.ranked(rules,history:learning,run:run,recipe:anchor.recipe,settings:s,library:library)
        for rule in ranked {
            guard let issue=issues.first(where:{$0.code==rule.issue}) else {continue}
            var draft=anchor.recipe
            draft.negative=NegativeEngine.appending(rule:rule,to:anchor.negative)
            guard draft.negative != anchor.negative else {continue}
            if draft.formula != nil {
                draft.access=run.mode(for:draft)
                do { try draft.authorize(library) } catch {continue}
            }
            let label="负面词对照 · "+NegativeEngine.formatted(rule)
            guard var step=try? LabStep.make(draft,label,"negative",library),!run.keys.contains(step.key),
                  (try? PromptBuilder.build(draft,library:library))==prompt else {continue}
            step.negativeEdit=NegativeEdit(anchor:anchor.id,rule:rule,issue:issue)
            return step
        }
        return nil
    }

    // Require an actual gain against the control. Guard both aggregate scores
    // and the old well-matched regions. A tie or an unresolved defect rolls back.
    static func improves(_ grade:LabGrade,over before:LabGrade,issue:NegativeIssue,frozen:Bool)->Bool {
        guard grade.aligned(before),grade.closer,!grade.severe,
              let defects=grade.defects,!defects.contains(where:{$0.code==issue.code}),
              grade.structure>=before.structure,grade.match>=before.match,
              zip(grade.content,before.content).allSatisfy({$0.0 >= $0.1-5}),
              zip(grade.style,before.style).allSatisfy({$0.0 >= $0.1-5}) else {return false}
        if frozen && !grade.ready {return false}
        return grade.match>before.match || grade.structure>before.structure || before.severe
    }
}

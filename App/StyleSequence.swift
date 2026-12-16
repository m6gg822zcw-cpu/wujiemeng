import Foundation

extension LabRun {
    var usesStyleFirst:Bool {
        !usesDirector && styleFirst==true && strategy == .progressive && priority==nil && pinned==nil && workingID==nil
    }
}

extension StudioStore {
    var newStyleFirst:Bool {
        !newDirector && (settings.styleFirst ?? true) && (settings.reproduction ?? .progressive) == .progressive && preferredFormula==nil
    }

    // The first image of a sequence is pure technique. An artist trial can
    // only descend from an actual reviewed technique control in this run.
    func reviewedStyleImage(_ id:UUID?,run:LabRun)->TestImage? {
        guard let image=labImage(id),let t=image.trial,t.run==run.id,run.history.contains(image.id),
              image.usableForAnalysis,t.grade.ready,image.proofReference==run.reference,
              image.recipe.id==run.id,image.recipe.formula==nil,image.recipe.scene==run.scene,
              image.recipe.parameters?.seed==image.seed,image.settings.seed==image.seed,
              image.seed==(run.activeSeed ?? settings.seed),image.negative==image.recipe.negative,
              image.comparisonKey != nil,image.comparisonKey==FusionReview.key(image,reference:run.reference),
              (try? PromptBuilder.build(image.recipe,library:state.artists))==image.prompt,
              (try? LabStep.make(image.recipe,"","",state.artists))?.key==t.key,
              FileManager.default.fileExists(atPath:Disk.imageURL(image.file).path) else {return nil}
        var normalized=image.settings
        normalized.seed=settings.seed
        guard (try? LabRun.controls(normalized))==run.controls else {return nil}
        return image
    }

    func styleAlternatives(_ run:LabRun)->[LabStep] {
        guard run.frozen,run.usesStyleFirst,let winner=reviewedStyleImage(run.best,run:run) else {return []}
        let library=state.artists
        var choices=[LabStep]()
        var keys=run.keys
        func append(_ recipe:Recipe,from parent:TestImage,label:String,kind:String,using rows:[ArtistRecord]) {
            var draft=recipe
            draft.analysis=label
            if let layers=run.layers {
                let ids=Set(draft.artists.map{$0.id.uuidString})
                draft.styleEvidence=StyleEvidence(layers:layers,verified:run.verified.filter{ids.contains($0.key)},
                    techniqueTags:LabCompiler.split(draft.style).map(StyleFilter.core))
            }
            guard var step=try? LabStep.make(draft,label,kind,rows),keys.insert(step.key).inserted else {return}
            step.styleParent=parent.id
            choices.append(step)
        }
        if winner.recipe.style.isEmpty && winner.recipe.artists.isEmpty {
            for package in StyleVocabulary.packages(run,negative:winner.negative) {
                var draft=winner.recipe
                draft.style=package
                append(draft,from:winner,label:"纯画风词 · "+package,kind:"styleBase",using:library)
            }
            if !choices.isEmpty {return choices}
        }
        guard let root=reviewedStyleImage(run.styleAnchor,run:run),root.trial?.kind=="styleBase",
              root.recipe.artists.isEmpty,!root.recipe.style.isEmpty else {return []}
        // Even when no style-only variant wins globally, a structurally sound
        // control can support a comparison. It never replaces the saved winner.
        let base=winner.recipe.style.isEmpty ? root:winner
        guard base.recipe.style==root.recipe.style,base.recipe.parameters==root.recipe.parameters else {return []}
        let pool=StyleVocabulary.artistPool(run,library:library)
        let all=library+pool
        var excluded=Set(FormulaSyntax.names(base.negative).map(PromptBuilder.artistKey))
        for item in base.recipe.artists {
            guard let record=library.first(where:{$0.id==item.id}) else {return []}
            excluded.insert(PromptBuilder.artistKey(item.outputTag ?? record.tag))
        }
        let first=base.recipe.artists.isEmpty
        for row in pool where !excluded.contains(PromptBuilder.artistKey(row.tag)) {
            var draft=base.recipe
            draft.artists.append(ArtistWeight(id:row.id,weight:first ? 1.0:0.55,source:row.source,role:first ? "核心":"辅助"))
            let n=draft.artists.count
            append(draft,from:base,label:"加入第 \(n) 位画师 · "+row.tag,kind:"artist",using:all)
            if choices.count>=12 {break}
        }
        if !first {
            // Keep refinements single-variable too. They must not silently
            // remove the technique control or import a complete formula.
            var refinement=run
            refinement.words=[]
            refinement.options=[]
            let tweaks=LabCompiler.choices(refinement,best:base.recipe,library:library,precision:settings.evo.mode)
            for var step in tweaks where step.kind=="weight" && keys.insert(step.key).inserted {
                step.styleParent=base.id
                choices.append(step)
            }
        }
        return choices
    }
}

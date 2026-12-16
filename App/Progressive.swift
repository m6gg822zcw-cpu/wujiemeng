import Foundation

// A checkpoint stores value types and image IDs only. Never persist a connection token.
struct LabRun:Codable {
    var id=UUID()
    var reference,goal,controls:String
    var scene:String
    var recovery:RepairState?
    var originalParameters:GenerationParameters?
    var originalModel:String?
    var refining:Bool?
    var activeSeed:UInt32?
    var styleProgress:String?
    var contentProgress:String?
    var atlas:AtlasSearch?
    var bench:StyleBench?
    var finding:VisionFinding?
    var branches:[String:RecipeBranch]?
    var workingID:String?
    var features=""
    var layers:StyleLayers?
    var formulas:[StyleFormula]?
    var method:Reproduction?
    // A nil flag means a legacy checkpoint and preserves its original order.
    var director:DirectorState?
    var styleFirst:Bool?
    var styleAnchor:UUID?
    var protections:[String:FormulaAccess]?
    var openParts:[String:Set<String>]? // Legacy labels, read on first edit.
    var openSlots:[String:Set<Int>]?
    var pinned:String?
    var priority:StyleFormula?
    var oversized:String?
    var options=[ArtistRecord]()
    var words=[String]()
    var verified=[String:String]()
    var best:UUID?
    var highestSingle:UUID?
    var current:UUID?
    var baseline:UUID?
    var locked=Set<UUID>()
    var pending:LabStep?
    var needsRollback:Bool?
    // Optional so checkpoints created before 6.1 can be resumed in place.
    var interruptedStage:String?
    var interruption:String?
    var needsScene:Bool?
    var analysisDraft:DirectorReviewDraft?
    var skippedBaseline:Bool?
    var retryBenchID:UUID?
    var keys=Set<String>()
    var history=[UUID]()
    var tries=0
    var misses=0
    var expanded=0
    var finished=false
    var frozen=false
    var status="等待内容基准"
    var next=""
    var detail=""
    var extraFiles=[String]()
    var notes=""
    var reviewNotes=""
    var testedSeed=Set<String>()
    var skipLearning=false
    var negativeAttempts:Int?

    static func controls(_ s:Settings)throws->String {
        let request=try NAIRequest.payload(prompt:"test",negative:"",settings:s)
        return ModelCache.digest(try JSONSerialization.data(withJSONObject:[request,["endpoint":s.naiBase]],options:[.sortedKeys]))
    }
    func compatible(_ s:Settings,reference digest:String?,goal currentGoal:String)->Bool {
        reference==digest && goal==currentGoal && (try? Self.controls(s))==controls
    }
    static func batch(_ s:Settings)->Int {
        let natural=s.evo.mode == .eco ? 6 : s.evo.mode == .standard ? 16:32
        let selected=s.labLimit ?? natural
        return selected<0 ? Int.max:max(1,selected)
    }
    var blocked:Bool { (pending?.sent == true && pending?.image == nil) || bench?.blocked==true }
}

struct LabStep:Codable {
    var recipe:Recipe
    var label:String
    var kind:String
    var key:String
    // Bind a confirmation to the actual first sample, even if a different
    // candidate still holds the highest individual score.
    var confirmationTarget:UUID?
    var directorParent:UUID?
    var styleParent:UUID?
    var sourceTrial:UUID?
    var sourceKey:String?
    var negativeEdit:NegativeEdit?
    var explicitRetry:Bool?
    var sent=false
    var image:UUID?
    static func make(_ recipe:Recipe,_ label:String,_ kind:String,_ library:[ArtistRecord])throws->LabStep {
        let text=try PromptBuilder.build(recipe,library:library)
        let key=ModelCache.digest(Data((text+"|"+recipe.negative+"|"+String(recipe.parameters?.seed ?? 0)).utf8))
        return LabStep(recipe:recipe,label:label,kind:kind,key:key)
    }
}

/// The visual model chooses dimensions appropriate for the original. Weights
/// are for display and comparison; they never authorize a paid image or finish.
struct DirectorMeasure:Codable {
    var title:String
    var score:Double
    var weight:Double
}

struct DirectorReviewDraft:Codable {
    var image:UUID
    var key:String
    var grade:LabGrade
    var decision:DirectorDecision?
    var feedback:String
}

extension LabGrade {
    var directorValid:Bool {
        guard let focus else {return valid}
        guard !reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              (1...32).contains(focus.count) else {return false}
        let titles=focus.map{$0.title.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()}
        return Set(titles).count==titles.count && titles.allSatisfy{(1...64).contains($0.count)}
            && focus.allSatisfy{(0...100).contains($0.score) && $0.weight.isFinite && $0.weight>0 && $0.weight<=10000}
    }

    var focusMean:Double? {
        guard let focus,directorValid else {return nil}
        let total=focus.reduce(0.0){$0+$1.weight}
        return focus.reduce(0.0){$0+$1.score*($1.weight/total)}
    }
    var directorScore:String {
        if let mean=focusMean {return String(format:"模型评分 %.2f",mean)}
        func score(_ values:[Int],_ weights:[Int])->Double {
            let included=zip(values,weights).filter{$0.0>=0}
            return included.reduce(0.0){$0+Double($1.0)*Double($1.1)}/max(1.0,included.reduce(0.0){$0+Double($1.1)})
        }
        return String(format:"内容 %.2f · 画风 %.2f",score(content,[20,15,15,10,10,10,20]),score(style,Self.weights))
    }

    static func decodeDirector(_ data:Data)throws->LabGrade {
        struct DynamicReview:Decodable {
            let focus:[DirectorMeasure]
            let severe,closer:Bool
            let reason:String
        }
        let value:LabGrade
        if let review=try? JSONDecoder().decode(DynamicReview.self,from:data) {
            value=LabGrade(content:[],style:[],severe:review.severe,reason:String(review.reason.prefix(2400)),
                           fix:"",remove:"",closer:review.closer,focus:review.focus)
        } else {
            value=try decodeReview(data)
        }
        guard value.directorValid else {throw StudioError("复盘维度或权重无效，保留图片供重试")}
        return value
    }
}

struct LabGrade:Codable {
    static let contentAxes=["主体数量","位置","动作","服饰","镜头","场景","构图"]
    static let axes=["面部","比例","线条","笔触","上色","光影","配色","皮肤","头发","服饰材质","背景","后期"]
    static let weights=[15,10,10,10,12,12,10,7,5,4,3,2]
    let content,style:[Int]
    let severe:Bool
    let reason:String
    let fix:String
    let remove:String
    let closer:Bool
    var alternatives:[ContentChange]? = nil
    var defects:[NegativeIssue]?
    var focus:[DirectorMeasure]?

    // -1 means that the original has no such feature. A missing generated
    // subject must score zero, never opt a dimension out of the average.
    var valid:Bool {
        content.count==7 && style.count==12 && (content+style).allSatisfy { (-1...100).contains($0) } &&
        content[0]>=0 && content[6]>=0 && content.filter{$0>=0}.count>=4 &&
        style.filter{$0>=0}.count>=4 && style[4]>=0 && style[5]>=0 && style[6]>=0 && !reason.isEmpty
    }
    private static func mean(_ vector:[Int],_ weights:[Int])->Int {
        let rows=zip(vector,weights).filter { $0.0>=0 }
        let total=rows.reduce(0){$0+$1.1}
        return rows.reduce(0){$0+$1.0*$1.1}/max(1,total)
    }
    var structure:Int { Self.mean(content,[20,15,15,10,10,10,20]) }
    var match:Int { Self.mean(style,Self.weights) }
    var ready:Bool { valid && !severe && structure>=85 && content[0]>=90 && (content.filter{$0>=0}.min() ?? 0) >= 70 }
    var passed:Bool { ready && match>=90 && (style.filter{$0>=0}.min() ?? 0)>=75 }
    var weak:String {
        let rows=Array(zip(Self.axes,style)).filter { $0.1>=0 }
        return rows.min { $0.1<$1.1 }?.0 ?? "上色"
    }
    func aligned(_ other:Self)->Bool {
        valid && other.valid && (content+style).map{$0<0} == (other.content+other.style).map{$0<0}
    }
    func improves(_ previous:Self?,frozen:Bool,simplifying:Bool=false,compareLocally:Bool=false)->Bool {
        guard valid,!severe else { return false }
        guard let old=previous else { return true }
        guard aligned(old) else { return false }
        if !frozen { return ready || (closer && structure>old.structure) }
        guard ready,structure>=old.structure-3,zip(content,old.content).allSatisfy({$0.0 >= $0.1-8}) else { return false }
        guard zip(style,old.style).allSatisfy({ $0.1<90 || $0.0 >= $0.1-8 }) else {return false}
        if simplifying && match==old.match { return structure>=old.structure && (!old.passed || passed) }
        return (closer || compareLocally) && match>old.match && (!old.passed || passed)
    }
}

struct TrialResult:Codable {
    var run:UUID
    var label,kind:String
    var grade:LabGrade
    var kept:Bool
    var confirmation:UUID?
    var key:String
    var negativeEdit:NegativeEdit?
}

// Learning is scoped by model, feature and source image. A rerun of the
// same reference cannot inflate the independent sample count.
struct TrialMemory:Codable {
    var reference,model,feature,artist,change:String
    var delta:Int
    var accepted:Bool
    static func hints(_ rows:[Self],model:String,feature:String,excluding:String)->[String] {
        let matches=rows.filter { $0.model==model && $0.feature==feature && $0.reference != excluding }
        let groups=Dictionary(grouping:matches,by:\.artist)
        return groups.keys.sorted().compactMap { key in
            guard let values=groups[key] else { return nil }
            var seen=Set<String>()
            let unique=values.filter { seen.insert($0.reference).inserted }
            guard unique.count>=2 else { return nil }
            let gain=unique.reduce(0){$0+$1.delta}/unique.count
            let kept=unique.filter(\.accepted).count
            return "\(key) · \(unique.count) 张独立原图 · 保留 \(kept) 次 · 平均变化 \(gain) 分"
        }
    }
}

enum LabCompiler {
    static let negative=NegativeEngine.baseline(profile:.standard,positive:"")
    static let banned:Set<String>=Set(PaintTerm.all.map { StyleFilter.core($0.word) })
        .union(StyleFilter.quality).union(["anime","manga","3d","cg","game_cg","digital_art","illustration","realism","photorealistic","realistic","rendered","painterly","sketch","monochrome","solo_artist","highly_detailed","detailed","cinematic","ultra_detailed","sharp_focus","film_grain","flat_color","high_contrast","shading","hdr","4k","8k","line_art","backlit","glow","depth_of_field","bokeh","gradient","artwork"])
    static func split(_ input:String)->[String] {
        input.components(separatedBy:CharacterSet(charactersIn:",，\n")).map {
            $0.trimmingCharacters(in:.whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }
    static func facts(_ input:String,artists:Set<String> = [])->[String] {
        var seen=Set<String>()
        let db=StyleDatabase.shared
        return split(SubjectTags.plain(input)).compactMap { raw -> String? in
            let key=StyleFilter.core(raw)
            guard raw.range(of:#"^[a-zA-Z0-9 _'\-]{1,56}$"#,options:.regularExpression) != nil,
                  !banned.contains(key),!artists.contains(key),db.artists[key]==nil,!FusionNames.known.contains(PromptBuilder.artistKey(key)),
                  key.range(of:#"(^|_)(artist|by|artstyle|style|quality|aesthetic|painting|brushstrokes?|lineart|shading|light(ing)?|backlighting|shadows?|illustration|render|rendering|anime|watercolou?r|sketch|linework|impasto|realistic|palette|pastel|masterpiece|cinematic|photorealism|rimlight|glossy|matte|texture|vibrant|saturation|contrast|bloom|res|highres|absurdres)(_|$)"#,options:.regularExpression)==nil,
                  seen.insert(key).inserted else { return nil }
            return key.replacingOccurrences(of:"_",with:" ")
        }
    }
    static func corrected(scene:String,remove:String,add:String,artists:Set<String> = [])->String? {
        var parts=split(scene)
        guard !add.contains(","),!remove.contains(",") else { return nil }
        let replacement=facts(add,artists:artists).first
        if !add.isEmpty && replacement==nil { return nil }
        if !remove.isEmpty {
            guard let i=parts.firstIndex(where:{StyleFilter.core($0)==StyleFilter.core(remove)}) else { return nil }
            parts.remove(at:i)
        }
        if let value=replacement,!parts.contains(value) { parts.append(value) }
        guard !parts.isEmpty,Set(parts) != Set(split(scene)) else { return nil }
        return parts.joined(separator:", ")
    }
    static func base(_ run:LabRun,settings s:Settings)->Recipe {
        let params=GenerationParameters(width:s.width,height:s.height,steps:s.steps,scale:s.scale,
                                        sampler:s.sampler,seed:run.activeSeed ?? s.seed,rescale:s.cfgRescale,noiseSchedule:s.noiseSchedule)
        return Recipe(id:run.id,name:"渐进复现 · "+String(run.scene.prefix(22)),artists:[],scene:run.scene,
                      style:"",negative:NegativeEngine.baseline(profile:s.ucProfile,positive:run.scene),analysis:"内容基准",parameters:params,targetImageModel:s.naiModel)
    }
    static func choices(_ run:LabRun,best:Recipe,library:[ArtistRecord],precision:Exploration)->[LabStep] {
        if run.strategy == .exact || run.mode(for:best) == .locked { return [] }
        let protectedTail=best.formula != nil && !FormulaSyntax(best.style).balanced
        var result=[LabStep](),seen=run.keys
        func include(_ value:Recipe,_ name:String,_ kind:String) {
            var draft=value
            draft.analysis=name
            guard !NegativeExperiment.newConflict(negative:best.negative,from:best.style,to:draft.style) else {return}
            if draft.formula != nil {
                draft.access=run.mode(for:best)
                do { try draft.authorize(library) } catch { return }
            }
            if let layers=run.layers,draft.formula==nil {
                let ids=Set(draft.artists.map{$0.id.uuidString})
                draft.styleEvidence=StyleEvidence(layers:layers,verified:run.verified.filter { ids.contains($0.key) },
                    techniqueTags:split(draft.style).map(StyleFilter.core))
            }
            guard let step=try? LabStep.make(draft,name,kind,library),seen.insert(step.key).inserted else { return }
            result.append(step)
        }
        for (copy,label,kind) in StyleFormula.adjustments(run,best,precision:precision) {
            include(copy,label,kind)
        }
        if let source=best.formula,run.mode(for:best) == .partial,run.allowedSlots(source) != nil { return result }
        let styles=split(best.style)
        let originalSlots=best.formula == nil ? []:best.originalSlots
        if protectedTail {
            // Keep the ambiguous source byte-for-byte. Add only independent
            // prefixes on the authorized copy, never inside an open bracket.
            for term in run.words where !styles.contains(term) && FormulaSyntax(term).balanced {
                var draft=best
                draft.formulaSlots=[-1]+originalSlots
                draft.style=term+", "+best.style
                include(draft,"前置技法 · "+term,"technique")
            }
            let existing=Set(FormulaSyntax.names(best.style).map(PromptBuilder.artistKey))
            for item in run.options.prefix(12) where !existing.contains(PromptBuilder.artistKey(item.tag)) {
                guard let tag=try? PromptBuilder.validTag(item.tag),tag.hasPrefix("artist:"),FormulaSyntax(tag).balanced else {continue}
                var draft=best
                draft.formulaSlots=[-1]+originalSlots
                draft.style="0.25::"+tag+"::, "+best.style
                include(draft,"前置辅助 · "+tag,"artist")
            }
            return result
        }
        for term in run.words where !styles.contains(term) {
            var draft=best
            if best.formula != nil { draft.formulaSlots=originalSlots+[-1] }
            draft.style=best.style.isEmpty ? term:best.style+", "+term
            include(draft,"加入技法 · "+term,"technique")
        }
        let selected=Set(best.artists.map(\.id))
        let inSource=Set(best.formula==nil ? []:FormulaSyntax.names(best.style))
        let fresh=run.options.filter { !selected.contains($0.id) && !inSource.contains(FusionNames.clean($0.tag) ?? "") }
        let firstArtist=selected.isEmpty && inSource.isEmpty
        if !fresh.isEmpty {
            for row in fresh.prefix(24) {
                var draft=best
                draft.artists.append(ArtistWeight(id:row.id,weight:firstArtist ? 1.0:(best.formula == nil ? 0.55:0.25),source:row.source,role:firstArtist ? "核心":"辅助"))
                include(draft,(firstArtist ? "主画师 · ":"辅画师 · ")+row.tag,"artist")
            }
        }
        for (i,item) in best.artists.enumerated() where !run.locked.contains(item.id) {
            guard let record=library.first(where:{$0.id==item.id}) else { continue }
            for shift in (precision == .maximum ? [0.05,-0.05,0.1,-0.1]:[0.1,-0.1]) {
                var draft=best
                let weight=((item.weight+shift)*100).rounded()/100
                guard (0.15...1.8).contains(weight) else { continue }
                draft.artists[i].weight=weight
                include(draft,"调权 · \(record.tag) → \(weight)","weight")
            }
            for row in fresh.prefix(5) {
                var draft=best
                draft.artists[i]=ArtistWeight(id:row.id,weight:item.weight,source:row.source,role:item.role)
                include(draft,"替换 · \(record.tag) → \(row.tag)","swap")
            }
            var draft=best
            draft.artists.remove(at:i)
            if !draft.artists.isEmpty { draft.artists[0].role="核心" }
            include(draft,"去掉画师 · "+record.tag,"prune")
        }
        for term in styles where best.formula==nil {
            var draft=best
            draft.style=styles.filter { $0 != term }.joined(separator:", ")
            include(draft,"去掉技法 · "+term,"prune")
        }
        return result
    }
}


extension HuaPiLibrary {
    // The full preset remains inspectable. Only a shortlist and the original
    // mix ratios go to the planner, never a quality preset or generative defaults.
    func shortlist(goal:String,terms:[PaintTerm],model:String)->[Preset] {
        var paired=[(Preset,Int)]()
        for row in recipes {
            let explicit=goal.contains(row.id) || goal.contains(row.name)
            let text=row.name+" "+row.group+" "+row.posStr
            let n=terms.filter{$0.matches(text)}.count
            if explicit || (n>=2 && row.fit(model)>0) {
                paired.append((row,n*4+row.fit(model)+(explicit ? 100:0)))
            }
        }
        return paired.sorted { a,b in a.1==b.1 ? a.0.id<b.0.id:a.1>b.1 }.prefix(3).map{$0.0}
    }
    func anchors(_ row:Preset)->[ArtistRecord] {
        LabCompiler.split(row.artistStr).compactMap { token in
            let parts=token.components(separatedBy:"::").map { $0.trimmingCharacters(in:.whitespaces) }
            guard let raw=parts.first(where:{$0.lowercased().hasPrefix("artist:")}),
                  let name=try? PromptBuilder.validTag(raw),evidence(for:name) != nil else { return nil }
            return ArtistRecord(tag:name,source:source,evidence:row.name+" · "+token,note:row.group)
        }
    }
}

extension StudioStore {
    func labImage(_ id:UUID?)->TestImage? {
        guard let id else { return nil }
        return state.images.first { $0.id==id }
    }
    var selectedLab:LabRun? {
        if let id=currentRecipeID { return state.progress(for:id) }
        return state.lab
    }
    var matchingLab:LabRun? {
        guard reference != nil,let run=selectedLab,run.compatible(settings,reference:proofDigest,goal:goal) else { return nil }
        return run
    }
    func labProof(_ image:TestImage,draft:Recipe,prompt:String,active:Settings)->Bool {
        guard let report=image.trial,report.kept,report.grade.passed,let second=labImage(report.confirmation),
              let repeatResult=second.trial,repeatResult.run==report.run,repeatResult.kind=="confirm",
              repeatResult.grade.passed,report.grade.aligned(repeatResult.grade),image.seed != second.seed,
              let digest=image.proofReference,!digest.isEmpty,reference==nil || digest==proofDigest,
              let key=try? LabRun.controls(active) else { return false }
        for item in [image,second] {
            var settings=item.settings
            settings.seed=active.seed
            guard item.usableForAnalysis,item.recipe.id==draft.id,item.prompt==prompt,item.negative==draft.negative,
                  item.proofReference==digest,item.seed==item.settings.seed,
                  item.comparisonKey==FusionReview.key(item,reference:digest),
                  (try? LabRun.controls(settings))==key,
                  FileManager.default.fileExists(atPath:Disk.imageURL(item.file).path) else { return false }
        }
        return active.seed==image.seed
    }
    func checkpoint(_ run:LabRun) {
        state.activate(run)
        save()
    }
    func saveWinner(_ run:LabRun)throws {
        guard let winner=labImage(run.best),let evaluation=winner.trial else { return }
        var draft=winner.recipe
        draft.artists=draft.artists.map { item in
            var changed=item
            changed.locked=run.locked.contains(item.id)
            return changed
        }
        let scores=run.usesDirector ? evaluation.grade.directorScore:"内容 \(evaluation.grade.structure) · 画风 \(evaluation.grade.match)"
        draft.analysis=scores+" · "+evaluation.label+"\n"+evaluation.grade.reason
        if let layers=run.layers { draft.analysis+="\n"+layers.summary }
        if state.recipes.contains(where:{$0.id==run.id}) { try updateRecipe(draft) }
        else { try addRecipe(draft) }
        currentRecipeID=run.id
    }
}


// Keep the foreground slot for pending receipts and older saves. A checkpoint
// belongs to exactly one recipe, even when two jobs share the same photograph.
extension SavedState {
    func progress(for id:UUID)->LabRun? {
        if let lab,lab.id==id {return lab}
        guard let saved=parkedLabs?[id.uuidString],saved.id==id else {return nil}
        return saved
    }
    mutating func activate(_ next:LabRun) {
        if let old=lab,old.id != next.id {
            if parkedLabs==nil {parkedLabs=[:]}
            parkedLabs?[old.id.uuidString]=old
        }
        if parkedLabs?[next.id.uuidString] != nil {parkedLabs?[next.id.uuidString]=nil}
        lab=next
    }
    mutating func forgetLabs(_ ids:Set<UUID>) {
        if let current=lab,ids.contains(current.id) {lab=nil}
        for id in ids {parkedLabs?[id.uuidString]=nil}
    }
    var labReferences:Set<String> {
        var values=Set(parkedLabs?.values.map(\.reference) ?? [])
        if let lab {values.insert(lab.reference)}
        return values
    }
}

extension LabRun {
    mutating func rememberInputs(_ s:Settings) {
        originalModel=s.naiModel
        originalParameters=GenerationParameters.snapshot(s)
    }
    func restoring(_ active:Settings,baseline image:TestImage?)throws->Settings {
        var copy=active
        if let originalModel,let originalParameters {
            copy.naiModel=originalModel
            copy.noiseSchedule=originalParameters.noiseSchedule
            copy=try originalParameters.applying(to:copy)
        } else if let image,image.trial?.run==id,image.trial?.kind=="baseline" {
            copy.naiModel=image.settings.naiModel
            copy.cfgRescale=image.settings.cfgRescale
            copy.noiseSchedule=image.settings.noiseSchedule
            if let p=image.recipe.parameters {copy=try p.applying(to:copy)}
        }
        guard try Self.controls(copy)==controls else {
            throw StudioError("请核对原任务的生图地址和参数。没有更换连接或新建任务。")
        }
        return copy
    }
}

extension StudioStore {
    // Older releases retained just one LabRun. Rebuild only from measured
    // trials on this exact source, recipe, provider and generation setup.
    func recoverTrials(for draft:Recipe)throws->LabRun {
        let unavailable=StudioError("找不到这份配方对应的实测进度。请核对原图和参数，或明确选择重新建立基准。")
        guard let digest=proofDigest else {throw unavailable}
        let rows=state.images.filter { $0.recipe.id==draft.id && $0.proofReference==digest }
            .sorted { $0.createdAt<$1.createdAt }
        let controls=try LabRun.controls(settings)
        let prompt=try PromptBuilder.build(draft,library:state.artists)
        guard !rows.isEmpty,rows.allSatisfy({ photo in
            var normalized=photo.settings
            normalized.seed=settings.seed
            return photo.trial?.run==draft.id && photo.trial?.key.hasPrefix("v6-") != true && photo.trial?.grade.valid==true &&
                photo.seed==photo.settings.seed && photo.usableForAnalysis &&
                (try? LabRun.controls(normalized))==controls &&
                photo.comparisonKey==FusionReview.key(photo,reference:digest)
        }),let best=rows.last(where:{$0.trial?.kept==true && $0.prompt==prompt &&
                    $0.negative==draft.negative && $0.seed==draft.parameters?.seed}),
            let trial=best.trial else {throw unavailable}
        var run=LabRun(id:draft.id,reference:digest,goal:goal,controls:controls,scene:best.recipe.scene)
        run.rememberInputs(settings)
        run.method=settings.reproduction ?? .progressive
        if let base=rows.last(where:{$0.trial?.kind=="styleBase" && $0.recipe.style==best.recipe.style}),
           best.recipe.formula==nil {
            run.method = .progressive
            run.styleFirst=true
            run.styleAnchor=base.id
        }
        run.workingID=nil
        run.best=best.id
        run.current=best.id
        run.baseline=rows.first(where:{$0.trial?.kind=="baseline"})?.id
        run.activeSeed=best.seed
        run.history=rows.map(\.id)
        run.tries=rows.count
        run.negativeAttempts=rows.filter{$0.trial?.kind=="negative"}.count
        run.keys=Set(rows.compactMap{$0.trial?.key})
        run.testedSeed=Set(rows.compactMap{$0.trial?.confirmation==nil ? nil:$0.trial?.key})
        run.frozen=trial.grade.ready
        run.layers=best.recipe.styleEvidence?.layers
        run.features=run.layers?.summary ?? ""
        run.verified=best.recipe.styleEvidence?.verified ?? [:]
        run.words=best.recipe.styleEvidence?.techniqueTags ?? []
        let ids=Set(rows.flatMap{$0.recipe.artists.map(\.id)})
        run.options=state.artists.filter{ids.contains($0.id)}
        run.collect(rows.compactMap{$0.recipe.formula})
        run.locked=Set(draft.artists.filter{$0.locked==true}.map(\.id))
        run.skipLearning=rows.contains{$0.excludeFromLearning==true}
        run.detail=trial.grade.reason
        run.status="从本机实测记录恢复 · \(rows.count) 轮"
        return run
    }

    func checkedContinuation(optimizing:Bool,allowAdjustment:Bool=false)throws->LabRun {
        let saved:LabRun
        if let selectedLab {saved=selectedLab}
        else if optimizing,let recipe {saved=try recoverTrials(for:recipe)}
        else {throw StudioError("没有可继续的任务，未提交生图")}
        guard saved.compatible(settings,reference:proofDigest,goal:goal) else {
            throw StudioError("原图、目标或生图参数已变化。请先恢复这份配方的原任务设置。")
        }
        guard saved.skippedBaseline != true else {throw StudioError("首轮已跳过，重新生成基准图需要手动确认。")}
        guard saved.needsRollback != true else {throw StudioError("关键图已主动删除，请先回到保留的轮次或新建试验。")}
        guard !saved.blocked else {throw StudioError("上次请求结果未知，请在试验面板核对，未重复提交。")}
        guard !saved.finished || optimizing else {throw StudioError("本次实测已结束，请选择继续优化")}
        guard !optimizing || saved.pending != nil || (saved.tries>0 && !saved.history.isEmpty) else {
            throw StudioError("没有可恢复的实测轮次，未重新建立基准。")
        }
        var next=saved
        if let pending=next.pending {
            guard pending.recipe.id==next.id else {throw StudioError("待处理任务与配方不一致")}
            if let id=pending.image {
                guard let image=labImage(id),image.recipe.id==next.id,image.proofReference==next.reference,
                      image.usableForAnalysis,image.trial==nil,
                      next.usesDirector ? DirectorRequest.valid(image,run:next,key:pending.key,library:state.artists,settings:settings) :
                        (try? LabStep.make(image.recipe,"","",state.artists))?.key==pending.key,
                      FileManager.default.fileExists(atPath:Disk.imageURL(image.file).path) else {
                    throw StudioError("待复盘图片缺失或不匹配，请在历史中回退。")
                }
            }
        }
        if next.usesDirector,let step=next.pending,!step.sent,step.image==nil,
           (try? auditDirector(step,run:next,settings:settings,library:state.artists+next.options))==nil {
            guard step.explicitRetry != true else {
                throw StudioError("原请求与当前锁定项或调参设置不符。请恢复原设置，或选择跳过本次并重新规划。")
            }
            next.pending=nil
            next.analysisDraft=nil
            if step.kind=="baseline" {
                next.director?.initial=nil
                next.needsScene=true
            }
            next.director?.decision=nil
            next.director?.feedback="已取消尚未提交的方案，请按新设置重选。"
        }
        if let id=next.best {
            guard let best=labImage(id),best.recipe.id==next.id,best.trial?.run==next.id,
                  (next.usesDirector ? best.trial?.grade.directorValid==true:best.trial?.grade.valid==true),best.proofReference==next.reference,
                  best.usableForAnalysis,next.history.contains(id),
                  FileManager.default.fileExists(atPath:Disk.imageURL(best.file).path) else {
                throw StudioError("历史最佳图缺失或不匹配，请从试验历史回退到有效轮次。")
            }
            if let draft=recipe,draft.id==next.id {
                guard try PromptBuilder.build(draft,library:state.artists)==best.prompt,
                      draft.negative==best.negative,draft.targetImageModel==best.recipe.targetImageModel,
                      draft.parameters==best.recipe.parameters else {
                    throw StudioError("配方已有手动修改，未覆盖。请保留修改或从试验历史恢复原配方。")
                }
            }
            if optimizing && next.pending==nil {
                let styled=best.recipe.formula != nil || !best.recipe.style.isEmpty || !best.recipe.artists.isEmpty
                if next.strategy == .exact && styled {
                    guard allowAdjustment else {throw StudioError("原方复现已锁定，请确认允许局部微调。")}
                    next.method = .progressive
                }
                if next.frozen && styled && next.mode(for:best.recipe) == .locked {
                    throw StudioError("原方已锁定，请先在配方保护级别选择局部解锁。")
                }
                next.refining=next.frozen && styled && next.priority==nil && (next.workingID==nil || next.workingID==best.recipe.formula?.id) && (next.pinned==nil || next.pinned==best.recipe.formula?.id)
                next.current=best.id
                next.scene=best.recipe.scene
                next.activeSeed=best.seed
                next.detail=best.trial?.grade.reason ?? next.detail
                if saved.finished {
                    next.misses=0
                    next.director?.finalChoice=nil
                    next.director?.decision=nil
                    next.director?.cursor=best.id
                    next.director?.feedback="用户希望在当前通过的方案上进一步优化，请依据差异提出改进"
                }
            }
        } else if next.frozen || next.finished {
            throw StudioError("没有可用的历史最佳图，请选择仍保留的轮次。")
        }
        next.prepareReplan()
        next.finished=false
        next.rememberInputs(settings)
        return next
    }
}

// An unsuccessful original still gets its own controlled trials. Its anchor
// never replaces the global winner unless the normal comparison passes.
struct RecipeBranch:Codable {
    var anchor:UUID
    var editsTried=[String]()
    var stalled=0
    var refills:Int?
    func keepExploring(_ mode:Exploration)->Bool {
        let window=mode == .eco ? 3:mode == .standard ? 6:12
        return stalled<window && editsTried.count<window*3
    }
    func edits(_ choices:[LabStep],weak:String)->[LabStep] {
        let sequence=["weight","technique","artist"]
        for kind in sequence where !editsTried.contains(kind) {
            let matches=choices.filter{$0.kind==kind}
            if !matches.isEmpty {return matches}
        }
        let safe=choices.filter{sequence.contains($0.kind)}
        if stalled<3 {return safe}
        let broader=choices.filter{$0.kind=="swap" || $0.kind=="prune"}
        if !broader.isEmpty && stalled%3==0 {return broader}
        return safe.isEmpty ? broader:safe
    }
}


// The launch slot and the parked tasks share one identity space. A receipt
// may predate the first accepted recipe, so never enumerate by recipe IDs.
extension LabRun {
    var hasSavedReview:Bool { pending?.image != nil || bench?.pending?.image != nil }
    // An old explicit retry may have been interrupted before submission. A launch
    // or another tap on a generic Continue button cannot renew consent to charge.
    var retryingBench:Bool {
        guard let ticket=bench?.pending,ticket.image==nil else {return false}
        return ticket.sent || ticket.id==retryBenchID
    }
    var requiresRetryConfirmation:Bool {
        blocked || retryingBench || (pending?.explicitRetry==true && pending?.image==nil)
    }
    var canDiscardStep:Bool { pending != nil || bench?.pending != nil }
    var skipTitle:String {
        if retryingBench || (bench?.pending != nil && !requiresRetryConfirmation) {return "跳过独立样图，保留主任务"}
        if requiresRetryConfirmation {return "跳过本次，保留记录"}
        if hasSavedReview {return "跳过待评图，保留图片"}
        return "放弃待发方案，重新规划"
    }
    var recoveryFailure:String? {
        guard let interruption,!interruption.isEmpty else {return nil}
        return (interruptedStage ?? "任务中断")+" · "+interruption
    }
    func inputDifferences(_ active:Settings,reference digest:String?,goal text:String)->String {
        var fields=[String]()
        if reference != digest {fields.append("原图")}
        if goal != text {fields.append("目标")}
        if let originalModel,originalModel != active.naiModel {fields.append("底模")}
        if let originalParameters,originalParameters != GenerationParameters.snapshot(active) {fields.append("生图参数")}
        if (try? Self.controls(active)) != controls && (try? restoring(active,baseline:nil))==nil {
            fields.append("生图地址或原参数")
        }
        return fields.joined(separator:"、")
    }
    // Keep every submission and all images. Skipping a request never triggers
    // rendering, and no ungraded image can become a new comparison anchor.
    mutating func discardStep() {
        guard canDiscardStep else {return}
        if let ticket=bench?.pending,retryingBench || !requiresRetryConfirmation {
            bench?.finish(ticket,nil,"用户跳过独立样图，保留提交记录")
            retryBenchID=nil
            status="已跳过独立样图 · 等待手动继续"
        } else if let step=pending {
            let chargedOrUnknown=step.sent || step.image != nil || step.explicitRetry==true
            if chargedOrUnknown {keys.insert(step.key)}
            pending=nil
            analysisDraft=nil
            current=best ?? history.last
            if let index=directorIndex(current) {
                director?.cursor=current
                director?.add(DirectorEvent(round:index,action:"跳过本次",difference:"",
                    reason:"用户保留历史记录并取消当前步骤",change:step.label))
            }
            director?.decision=nil
            director?.feedback="上个步骤已由用户跳过，未验证其效果。根据现有实测重新规划，避免重复提交。"
            if step.kind=="baseline" && usesDirector {
                director?.initial=nil
                if !chargedOrUnknown {needsScene=true}
            }
            if chargedOrUnknown && history.isEmpty && best==nil {
                // A new baseline requires a separate, explicit confirmation.
                // Dropping the lock must not silently regenerate the same image.
                skippedBaseline=true
                needsRollback=true
            }
            status=chargedOrUnknown ? "已跳过本次 · 保留提交记录":"已放弃待发方案 · 未提交生图"
        }
        interruptedStage=nil
        interruption=nil
        next=skippedBaseline==true ? "尚无可用基准，重新生图需要单独确认":"进度已保存，等待手动继续"
    }
    var shortTaskName:String {
        let label=goal.isEmpty ? scene:goal
        return String(id.uuidString.prefix(8))+" · "+String(label.prefix(22))
    }
    var recoveryLabel:String {
        if requiresRetryConfirmation {return "待核对请求 · 可能已扣费"}
        if skippedBaseline==true {return "首轮已跳过 · 待确认重新生图"}
        if needsScene==true {return "参考图已保存 · 待识图"}
        if needsRollback==true {return "关键图已删除 · 需回退"}
        if hasSavedReview {return analysisDraft==nil ? "已保存图片 · 待复盘":"已保存首评 · 待复核"}
        return "已暂停 · 可继续"
    }
    func protectedImages() -> [UUID:String] {
        var reasons=[UUID:String]()
        func mark(_ image:UUID?,_ reason:String) {
            if let image {reasons[image]=reason}
        }
        for branch in (branches ?? [:]).values {mark(branch.anchor,"微调基底")}
        mark(recovery?.anchor,"校准依据")
        mark(current,"当前轮次")
        mark(baseline,"基准图")
        mark(styleAnchor,"纯画风词基准")
        mark(pending?.directorParent,"自主调整依据")
        mark(director?.cursor,"自主复盘依据")
        mark(pending?.styleParent,"画师对照依据")
        mark(pending?.sourceTrial,"调整依据")
        mark(pending?.negativeEdit?.anchor,"负面词对照原图")
        mark(highestSingle,"单图最高分")
        mark(pending?.confirmationTarget,"复测首图")
        mark(best,"历史最佳")
        mark(pending?.image,"待复盘图")
        mark(bench?.pending?.image,"独立待评图")
        return reasons
    }
}

extension StudioStore {
    // A confirmation dialog can outlive the view snapshot that opened it.
    // Resolve the latest checkpoint and refuse to act on a replacement request.
    func currentRecovery(_ shown:LabRun)throws->LabRun {
        guard !busy,let actual=state.progress(for:shown.id),actual.tries==shown.tries,
              actual.history==shown.history,actual.best==shown.best,actual.locked==shown.locked,
              actual.finished==shown.finished,actual.skippedBaseline==shown.skippedBaseline,
              actual.pending?.key==shown.pending?.key,actual.pending?.sent==shown.pending?.sent,
              actual.pending?.image==shown.pending?.image,actual.pending?.explicitRetry==shown.pending?.explicitRetry,
              actual.bench?.pending?.id==shown.bench?.pending?.id,actual.bench?.pending?.sent==shown.bench?.pending?.sent,
              actual.bench?.pending?.image==shown.bench?.pending?.image else {
            throw StudioError("此步骤已变化，请重新选择任务。")
        }
        return actual
    }
    func skipPausedStep(_ shown:LabRun)throws {
        var fresh=try currentRecovery(shown)
        guard fresh.canDiscardStep else {throw StudioError("没有待处理步骤。")}
        fresh.discardStep()
        if state.lab?.id==fresh.id {state.lab=fresh}
        else {state.parkedLabs?[fresh.id.uuidString]=fresh}
        log("保留断点",fresh.shortTaskName+" · "+fresh.status)
    }
    func authorizeRetry(_ shown:LabRun)throws {
        var fresh=try currentRecovery(shown)
        guard matchingLab?.id==fresh.id,!fresh.finished,fresh.requiresRetryConfirmation || fresh.skippedBaseline==true else {
            throw StudioError("请先恢复原图和任务设置，再选择重试。")
        }
        if fresh.retryingBench {
            fresh.retryBenchID=fresh.bench?.pending?.id
            fresh.bench?.pending?.sent=false
        } else {
            let library=state.artists+fresh.options
            var step:LabStep
            if fresh.skippedBaseline==true && fresh.history.isEmpty && fresh.pending==nil && fresh.best==nil {
                guard !fresh.scene.isEmpty,fresh.needsScene != true else {throw StudioError("请先完成原图识别。")}
                if fresh.usesDirector { step=try DirectorRequest.baseline(fresh,settings:settings) }
                else { step=try LabStep.make(LabCompiler.base(fresh,settings:settings),"纯内容基准","baseline",library) }
                fresh.skippedBaseline=nil
                fresh.needsRollback=nil
            } else {
                guard let original=fresh.pending,original.image==nil,original.recipe.id==fresh.id else {
                    throw StudioError("原请求已变化，未重新提交。")
                }
                step=original
            }
            if fresh.usesDirector {
                do { try auditDirector(step,run:fresh,settings:settings,library:library) }
                catch { throw StudioError(error.localizedDescription+"。已保留请求。请恢复原设置或跳过本次。") }
            }
            fresh.keys.remove(step.key)
            step.sent=false
            step.explicitRetry=true
            fresh.pending=step
            fresh.analysisDraft=nil
        }
        checkpoint(fresh)
    }
}

struct LabDeletionImpact {
    var protected=Set<UUID>()
    var affected=[String]()
    var warning:String {
        guard !protected.isEmpty else {return ""}
        return affected.joined(separator:"\n")+"\n已保护 \(protected.count) 张关键图。强制删除会取消相关复盘或使任务需要手动回退。无保留轮次时只能新建试验。提交记录仍会保留。"
    }
}

extension SavedState {
    var allLabRuns:[LabRun] {
        let parked=(parkedLabs ?? [:]).compactMap { key,run -> LabRun? in
            guard run.id.uuidString==key,lab?.id != run.id else {return nil}
            return run
        }.sorted{$0.id.uuidString<$1.id.uuidString}
        return [lab].compactMap{$0}+parked
    }
    var unfinishedLabs:[LabRun] {
        let runs=allLabRuns.filter{!$0.finished || $0.blocked || $0.hasSavedReview}
        return runs.filter{$0.requiresRetryConfirmation || $0.hasSavedReview}+runs.filter{!$0.requiresRetryConfirmation && !$0.hasSavedReview}
    }
    func deletionImpact(_ ids:Set<UUID>) -> LabDeletionImpact {
        var impact=LabDeletionImpact()
        guard !ids.isEmpty else {return impact}
        var proofs=[UUID:Set<UUID>]()
        for image in images {
            if let trial=image.trial,let second=trial.confirmation {
                proofs[trial.run,default:[]].formUnion([image.id,second])
            }
        }
        for task in allLabRuns {
            var reasons=task.protectedImages()
            for id in proofs[task.id] ?? [] where reasons[id]==nil {reasons[id]="双种子凭据"}
            let selected=Set(reasons.keys).intersection(ids)
            guard !selected.isEmpty else {continue}
            impact.protected.formUnion(selected)
            let labels=Set(selected.compactMap{reasons[$0]}).sorted().joined(separator:"、")
            impact.affected.append(task.shortTaskName+" · "+labels)
        }
        return impact
    }

    // Compute on the candidate snapshot only. StateWriter commits it and the
    // file removals together. Never reset tries, testedSeed or the dedup keys.
    mutating func detachLabImages(_ ids:Set<UUID>) throws {
        guard !ids.isEmpty else {return}
        func removed(_ image:UUID?) -> Bool {image.map(ids.contains) ?? false}
        var invalidated=Set<UUID>()
        for index in images.indices where removed(images[index].trial?.confirmation) {
            if let trial=images[index].trial {invalidated.insert(trial.run)}
            images[index].trial?.confirmation=nil
        }
        for var task in allLabRuns {
            let affected=task.protectedImages().keys.contains(where:ids.contains)
            if task.blocked && affected {throw StudioError(task.shortTaskName+" 有结果未知的请求，请先核对。")}
            let lostBest=removed(task.best)
            let lostStyle=removed(task.styleAnchor)
            let lostTarget=lostStyle || removed(task.pending?.directorParent) || removed(task.pending?.styleParent) || removed(task.pending?.confirmationTarget) || removed(task.pending?.negativeEdit?.anchor)
            let lostPending=removed(task.pending?.image)
            let lostBench=removed(task.bench?.pending?.image)
            if (lostBest || lostTarget) && ((task.pending?.image != nil && !lostPending) || (task.bench?.pending?.image != nil && !lostBench)) {
                throw StudioError(task.shortTaskName+" 仍有待评图，请先完成复盘或一并选择。")
            }
            if task.usesDirector,task.history.contains(where:ids.contains) {
                task.director?.decision=nil
                if removed(task.director?.cursor) {task.director?.cursor=nil}
                task.director?.events.removeAll {removed($0.image)}
            }
            task.history.removeAll(where:ids.contains)
            if removed(task.baseline) {task.baseline=nil}
            if lostStyle { task.styleAnchor=nil }
            if removed(task.recovery?.anchor) {task.recovery=nil}
            if let branches=task.branches {
                task.branches=branches.filter{!ids.contains($0.value.anchor)}
                if let key=task.workingID,task.branches?[key]==nil {task.workingID=nil}
            }
            if lostBench,var ticket=task.bench?.pending {
                ticket.image=nil
                task.bench?.finish(ticket,nil,"用户删除了验证图，保留提交记录")
            }
            if var board=task.bench {
                for i in board.results.indices where removed(board.results[i].ticket.image) {
                    var ticket=board.results[i].ticket
                    ticket.image=nil
                    board.results[i]=BenchResult(ticket:ticket,grade:board.results[i].grade,note:"图片已删除")
                }
                task.bench=board
            }
            if lostPending || ((lostBest || lostTarget || removed(task.pending?.sourceTrial)) && task.pending?.sent != true) {
                if let step=task.pending,step.sent || step.explicitRetry==true {task.keys.insert(step.key)}
                task.pending=nil
                task.analysisDraft=nil
                task.next=""
                task.status="已取消本轮 · 保留提交记录"
            }
            if lostBest {task.best=nil;task.director?.finalChoice=nil}
            if removed(task.highestSingle) {task.highestSingle=nil}
            if removed(task.current) {task.current=task.best ?? task.history.last}
            if lostBest || (lostStyle && task.usesStyleFirst && !task.finished) || ((lostPending || affected) && task.best==nil && task.current==nil && !task.hasSavedReview && task.tries>0) {
                task.needsRollback=true
                task.finished=false
                task.frozen=false
                task.refining=nil
                task.status="关键图已删除，原配方和提交记录已保留"
                task.next="可在历史中回到保留的轮次。没有可用轮次时请新建试验。"
            } else if invalidated.contains(task.id) && task.finished && task.director?.finalChoice==nil {
                task.finished=false
                task.status="复测图已删除 · 双种子凭据不完整"
                task.next=""
            }
            if lab?.id==task.id {lab=task}
            else {parkedLabs?[task.id.uuidString]=task}
        }
        negativeEffects?.removeAll {ids.contains($0.id) || ids.contains($0.edit.anchor)}
    }
}

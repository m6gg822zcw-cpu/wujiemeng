import Foundation

// A checkpoint stores value types and image IDs only. Never persist a connection token.
struct LabRun:Codable {
    var id=UUID()
    var reference,goal,controls:String
    var scene:String
    var features=""
    var layers:StyleLayers?
    var formulas:[StyleFormula]?
    var method:Reproduction?
    var protections:[String:FormulaAccess]?
    var openParts:[String:Set<String>]?
    var pinned:String?
    var priority:StyleFormula?
    var oversized:String?
    var options=[ArtistRecord]()
    var words=[String]()
    var verified=[String:String]()
    var best:UUID?
    var current:UUID?
    var baseline:UUID?
    var locked=Set<UUID>()
    var pending:LabStep?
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
    var blocked:Bool { pending?.sent == true && pending?.image == nil }
}

struct LabStep:Codable {
    var recipe:Recipe
    var label:String
    var kind:String
    var key:String
    var sent=false
    var image:UUID?
    static func make(_ recipe:Recipe,_ label:String,_ kind:String,_ library:[ArtistRecord])throws->LabStep {
        let text=try PromptBuilder.build(recipe,library:library)
        let key=ModelCache.digest(Data((text+"|"+recipe.negative+"|"+String(recipe.parameters?.seed ?? 0)).utf8))
        return LabStep(recipe:recipe,label:label,kind:kind,key:key)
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
    func improves(_ previous:Self?,frozen:Bool,simplifying:Bool=false)->Bool {
        guard valid,!severe else { return false }
        guard let old=previous else { return true }
        guard aligned(old) else { return false }
        if !frozen { return ready || (closer && structure>old.structure) }
        guard ready,structure>=old.structure-3,zip(content,old.content).allSatisfy({$0.0 >= $0.1-8}) else { return false }
        if simplifying && match==old.match { return structure>=old.structure && (!old.passed || passed) }
        return closer && match>old.match && (!old.passed || passed)
    }
}

struct TrialResult:Codable {
    var run:UUID
    var label,kind:String
    var grade:LabGrade
    var kept:Bool
    var confirmation:UUID?
    var key:String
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
    static let negative="watermark, signature, jpeg artifacts"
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
        return split(input).compactMap { raw -> String? in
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
                                        sampler:s.sampler,seed:s.seed,rescale:s.cfgRescale)
        return Recipe(id:run.id,name:"渐进复现 · "+String(run.scene.prefix(22)),artists:[],scene:run.scene,
                      style:"",negative:negative,analysis:"内容基准",parameters:params,targetImageModel:s.naiModel)
    }
    static func choices(_ run:LabRun,best:Recipe,library:[ArtistRecord],precision:Exploration)->[LabStep] {
        if run.strategy == .exact || run.mode(for:best) == .locked { return [] }
        var result=[LabStep](),seen=run.keys
        func include(_ value:Recipe,_ name:String,_ kind:String) {
            var draft=value
            draft.analysis=name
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
        if let source=best.formula,run.mode(for:best) == .partial,run.openParts?[source.id] != nil { return result }
        let styles=split(best.style)
        for term in run.words where !styles.contains(term) {
            var draft=best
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
                draft.artists.append(ArtistWeight(id:row.id,weight:firstArtist ? 1.0:0.55,source:row.source,role:firstArtist ? "核心":"辅助"))
                include(draft,(firstArtist ? "主画师 · ":"辅画师 · ")+row.tag,"artist")
            }
        }
        for (i,item) in best.artists.enumerated() where !run.locked.contains(item.id) {
            guard let record=library.first(where:{$0.id==item.id}) else { continue }
            for shift in (precision == .maximum ? [0.1,-0.1,0.05,-0.05]:[0.15,-0.15]) {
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


enum NativeModules {
    static let packages:[AnalysisExtension]=[("HuaPiDistiller","zip"),("ArtStyleRecognition","skill"),("NAIArtistMix","skill")].compactMap { pair in
        guard let url=Bundle.main.url(forResource:pair.0,withExtension:pair.1),
              let data=try? Data(contentsOf:url) else { return nil }
        return try? ExtensionImport.parse(data,filename:url.lastPathComponent)
    }
    static func includes(_ item:AnalysisExtension)->Bool {
        packages.contains { $0.kind==item.kind && $0.source==item.source && $0.hooks==item.hooks && $0.identifier==item.identifier }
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
    var matchingLab:LabRun? {
        guard let run=state.lab,run.compatible(settings,reference:proofDigest,goal:goal) else { return nil }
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
        state.lab=run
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
        draft.analysis="内容 \(evaluation.grade.structure) · 画风 \(evaluation.grade.match) · \(evaluation.label)\n"+evaluation.grade.reason
        if let layers=run.layers { draft.analysis+="\n"+layers.summary }
        if state.recipes.contains(where:{$0.id==run.id}) { try updateRecipe(draft) }
        else { try addRecipe(draft) }
        currentRecipeID=run.id
    }
}


import Foundation

// The model only sees trial numbers. A sent or reviewed request is always
// bound to immutable image IDs and the complete serialized provider payload.
struct DirectorEvent:Codable,Identifiable {
    var id=UUID()
    var round:Int
    var action:String
    var difference:String
    var reason:String
    var change:String
    var result=""
    var image:UUID?
}

struct DirectorDecision:Codable {
    var action:String
    var reason:String
    var base:Int?=nil
    var query:String?=nil
    var scene:String?=nil
    var style:String?=nil
    var negative:String?=nil
    var artists:[DirectorArtist]?=nil
    var parameters:DirectorParameters?=nil
    // base is a branch to explore. The best measured result is a separate
    // choice, so a temporary experiment need not replace the saved recipe.
    var winner:Int?=nil
    var route:String?=nil
    var page:Int?=nil

    static func decode(_ data:Data)throws->Self {
        let invalid=StudioError("请给出有效 decision，包含 action 和简短的 reason")
        guard data.count<=120000,let body=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let raw=body["decision"] as? [String:Any] else {throw invalid}
        let names:Set<String>=["action","reason","base","query","scene","style","negative","artists","parameters","winner","route","page"]
        guard Set(raw.keys).isSubset(of:names) else {throw StudioError("decision 含有不支持的字段，请按约定返回")}
        if let p=raw["parameters"] as? [String:Any] {
            let keys:Set<String>=["width","height","steps","scale","rescale","sampler","noiseSchedule","seed"]
            guard Set(p.keys).isSubset(of:keys) else {throw StudioError("参数名不支持，请检查 parameters 字段")}
        }
        let bytes=try JSONSerialization.data(withJSONObject:raw)
        guard var decision=try? JSONDecoder().decode(Self.self,from:bytes),
              ["edit","confirm","search","pause","inspect","finish"].contains(decision.action),
              (decision.base ?? 1)>0,(decision.winner ?? 1)>0,
              !decision.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              decision.reason.count<=600 else {throw invalid}
        if decision.action=="inspect",decision.base==nil {throw StudioError("查看历史图须指定 base 轮次")}
        if decision.action=="finish" {
            guard let selected=decision.winner ?? decision.base,decision.base==nil || decision.base==selected else {
                throw StudioError("定稿须指定同一实测轮次的 winner 或 base")
            }
        }
        if decision.action != "edit" {
            guard decision.style==nil,decision.scene==nil,decision.negative==nil,decision.artists==nil else {
                throw StudioError("本次动作不能同时改配方。请单独提交 edit")
            }
            if let p=decision.parameters {
                guard decision.action=="confirm",p==DirectorParameters(seed:p.seed) else {
                    throw StudioError("复测只允许更换种子，其他非生图动作不能调参")
                }
            }
        }
        if decision.action=="search" {
            let q=(decision.query ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
            guard (1...100).contains(q.count),!q.contains("://"),q.rangeOfCharacter(from:.controlCharacters)==nil else {
                throw StudioError("请提交单个画师名或绘画技法")
            }
            guard ["both","native","web"].contains(decision.route ?? "both"),(1...100).contains(decision.page ?? 1) else {
                throw StudioError("检索 route 可选 both、native、web，page 为 1 到 100 的整数")
            }
            decision.query=q
        } else if decision.query != nil || decision.route != nil || decision.page != nil {
            throw StudioError("只在 search 时提供 query、route 和 page")
        }
        return decision
    }
}

struct DirectorState:Codable {
    var events=[DirectorEvent]()
    var decision:DirectorDecision?
    var cursor:UUID?
    var feedback=""
    var searches=[String]()
    var findings=[String]()
    var inspected:[Int]?
    var initial:DirectorDecision?
    // Older dual-seed auto-completions have no explicit model selection.
    var finalChoice:UUID?
    mutating func add(_ event:DirectorEvent) {
        events.append(event)
        if events.count>150 {events.removeFirst(events.count-150)}
    }
}

extension LabRun {
    var usesDirector:Bool { director != nil && strategy == .progressive && priority==nil && pinned==nil && workingID==nil }
    func directorIndex(_ id:UUID?)->Int? {
        guard let id,let index=history.firstIndex(of:id) else {return nil}
        return index+1
    }
    func directorOrigin(_ decision:DirectorDecision)throws->UUID {
        if let base=decision.base ?? decision.winner {
            guard base>0,base<=history.count else {throw StudioError("base 必须是本任务实际存在的轮次号")}
            return history[base-1]
        }
        guard let id=best ?? director?.cursor ?? history.last else {throw StudioError("缺少已测基准")}
        return id
    }
    func directorBudget(_ settings:Settings,used:Int)->Int {
        let cap=Self.batch(settings)
        let images=settings.maxImages<0 ? Int.max:settings.maxImages
        let rounds=settings.maxRounds>0 ? settings.maxRounds:Int.max
        let limit=min(cap,images,rounds)
        return limit==Int.max ? Int.max:max(0,limit-used)
    }
}

enum DirectorRequest {
    static func key(_ recipe:Recipe,library:[ArtistRecord],settings s:Settings)throws->String {
        guard let parameters=recipe.parameters,recipe.targetImageModel==s.naiModel else { throw StudioError("缺少实测参数或底模不符") }
        let active=try parameters.applying(to:s)
        let prompt=try PromptBuilder.build(recipe,library:library)
        let request=try NAIRequest.payload(prompt:prompt,negative:recipe.negative,settings:active)
        let raw=try JSONSerialization.data(withJSONObject:request,options:[.sortedKeys])
        return "v6-"+ModelCache.digest(Data(s.naiBase.utf8)+raw)
    }
    static func valid(_ image:TestImage,run:LabRun,key:String,library:[ArtistRecord],settings s:Settings)->Bool {
        guard image.usableForAnalysis,image.recipe.formula==nil,image.recipe.id==run.id,
              image.proofReference==run.reference,image.recipe.negative==image.negative,
              image.comparisonKey != nil,image.comparisonKey==FusionReview.key(image,reference:run.reference),
              image.seed==image.settings.seed,image.settings.naiModel==s.naiModel,image.settings.naiBase==s.naiBase,
              image.recipe.parameters==GenerationParameters.snapshot(image.settings),
              (try? PromptBuilder.build(image.recipe,library:library))==image.prompt,
              (try? Self.key(image.recipe,library:library,settings:s))==key,
              FileManager.default.fileExists(atPath:Disk.imageURL(image.file).path) else {return false}
        return true
    }
    static func baseline(_ run:LabRun,settings s:Settings)throws->LabStep {
        var draft=LabCompiler.base(run,settings:s)
        draft.name="自主复现 · "+String(run.scene.prefix(22))
        draft.negative=DirectorRecipe.baseNegative(s)
        draft.parameters=GenerationParameters.snapshot(s)
        if let first=run.director?.initial {
            guard first.action=="edit",first.artists?.isEmpty != false,first.scene==nil,
                  first.base==nil,first.winner==nil else {throw StudioError("首次画风试验不能引用未测试的历史或画师")}
            draft=try DirectorRecipe.apply(draft,style:first.style,negative:first.negative,artists:nil,
                library:[],locked:[],settings:s).recipe
            draft.parameters=try (first.parameters ?? DirectorParameters()).resolve(GenerationParameters.snapshot(s),settings:s)
            draft.analysis=first.reason
        }
        let digest=try key(draft,library:[],settings:s)
        let label=draft.style.isEmpty ? "主体基准":"画风基准 · "+String(draft.style.prefix(65))
        return LabStep(recipe:draft,label:label,kind:"baseline",key:digest)
    }

    static func change(_ before:Recipe,_ after:Recipe,library:[ArtistRecord])->String {
        var items=[String]()
        if before.scene != after.scene {items.append("主体 "+after.scene)}
        if before.style != after.style {items.append("画风 "+(after.style.isEmpty ? "已清空":after.style))}
        if before.negative != after.negative {items.append("负面 "+(after.negative.isEmpty ? "已清空":after.negative))}
        if let a=try? PromptBuilder.artistString(before,library:library),let b=try? PromptBuilder.artistString(after,library:library),a != b {
            items.append("画师 "+(b.isEmpty ? "已清空":b))
        }
        if let a=before.parameters,let b=after.parameters,a != b {
            if a.width != b.width || a.height != b.height {items.append("尺寸 \(a.width)×\(a.height) → \(b.width)×\(b.height)")}
            if a.steps != b.steps {items.append("步数 \(a.steps) → \(b.steps)")}
            if a.scale != b.scale {items.append("CFG \(a.scale) → \(b.scale)")}
            if a.rescale != b.rescale {items.append("Rescale \(a.rescale ?? 0) → \(b.rescale ?? 0)")}
            if a.sampler != b.sampler {items.append(a.sampler+" → "+b.sampler)}
            if a.noiseSchedule != b.noiseSchedule {items.append("噪声 "+(a.noiseSchedule ?? "karras")+" → "+(b.noiseSchedule ?? "karras"))}
            if a.seed != b.seed {items.append("种子 \(a.seed) → \(b.seed)")}
        }
        return items.map {String($0.prefix(340))}.joined(separator:"\n")
    }
}

extension StudioStore {
    var newDirector:Bool {
        settings.autonomous != false && (settings.reproduction ?? .progressive) == .progressive && preferredFormula==nil
    }
    func directorTrial(_ id:UUID,run:LabRun,settings s:Settings,inspectOnly:Bool=false)throws->TestImage {
        guard let image=labImage(id),run.history.contains(id),let trial=image.trial,trial.run==run.id,
              trial.grade.directorValid,run.keys.contains(trial.key),
              DirectorRequest.valid(image,run:run,key:trial.key,library:state.artists,settings:s) else {
            throw StudioError("该轮实测记录已变化，请选择本任务仍可用的轮次")
        }
        if !inspectOnly && !run.locked.isEmpty {
            guard let best=labImage(run.best) else {throw StudioError("缺少锁定画师的依据")}
            for key in run.locked {
                guard let index=best.recipe.artists.firstIndex(where:{$0.id==key}),image.recipe.artists.indices.contains(index),
                      image.recipe.artists[index].id==key,image.recipe.artists[index].weight==best.recipe.artists[index].weight,
                      image.recipe.artists[index].outputTag==best.recipe.artists[index].outputTag else {
                    throw StudioError("所选历史分支与当前锁定画师不同")
                }
            }
        }
        return image
    }

    // Selection is a reference to an immutable measured image. Even after
    // reconnecting, it cannot smuggle a new recipe into the saved winner.
    private func directorCandidate(_ id:UUID,run:LabRun,settings s:Settings)throws->TestImage {
        let image=try directorTrial(id,run:run,settings:s)
        guard image.trial?.grade.severe==false,let params=image.recipe.parameters else {
            throw StudioError("已标记为严重失真的图不能选优或定稿，请改用其他实测图")
        }
        _=try DirectorParameters().resolve(params,settings:s)
        let checked=try DirectorRecipe.apply(image.recipe,style:nil,negative:nil,artists:nil,
            library:state.artists,locked:run.locked,settings:s)
        guard checked.recipe.negative==image.negative else {
            throw StudioError("该轮与当前锁定的负面词不符，请重新调整并实测")
        }
        if s.evo.atlasOnly {
            let allowed=AgentEngine.directorPermitted(run,model:s.naiModel)
            for pick in image.recipe.artists {
                guard let artist=state.artists.first(where:{$0.id==pick.id}),
                      allowed.contains(PromptBuilder.artistKey(pick.outputTag ?? artist.tag)) else {
                    throw StudioError("该轮含当前法典来源设置不允许的画师")
                }
            }
        }
        return image
    }

    func applyDirectorSelection(_ choice:DirectorDecision,run:inout LabRun,settings s:Settings)throws {
        let finish=choice.action=="finish"
        guard finish || choice.winner != nil else {return}
        guard run.usesDirector,!run.finished,!run.blocked,run.pending==nil,run.needsRollback != true,
              let number=choice.winner ?? choice.base,number>0,number<=run.history.count,
              !finish || choice.base==nil || choice.base==number else {
            throw StudioError("只能选择本任务已复盘的实测轮次，定稿须指向唯一轮次")
        }
        let image=try directorCandidate(run.history[number-1],run:run,settings:s)
        guard let trial=image.trial,let index=state.images.firstIndex(where:{$0.id==image.id}) else {
            throw StudioError("所选轮次未完成复盘")
        }
        if !finish && image.id==run.best && trial.kept {return}
        var next=run
        next.best=image.id
        next.scene=image.recipe.scene
        next.activeSeed=image.seed
        next.misses=0
        let action=finish ? "模型定稿":"模型选优"
        let message=action+" · 第 \(number) 轮"
        next.director?.finalChoice=finish ? image.id:nil
        if finish {
            next.finished=true
            next.current=image.id
            next.director?.cursor=image.id
            next.director?.decision=nil
            next.status=message
            next.detail=trial.grade.reason
            next.next="已保存最终配方"
        }
        next.director?.add(DirectorEvent(round:run.history.count,action:action,difference:trial.grade.reason,
            reason:choice.reason,change:message,result:image.recipe.parameters?.summary ?? "",image:image.id))
        // saveWinner queues a snapshot. Include both the new checkpoint and
        // the reviewed trial in that same write, never an intermediate state.
        let prior=state
        state.images[index].trial?.kept=true
        state.activate(next)
        do {try saveWinner(next)}
        catch {state=prior;throw error}
        run=next
    }

    func directorFinalProof(_ draft:Recipe,run:LabRun)->Bool {
        guard run.usesDirector,run.finished,run.pending==nil,run.needsRollback != true,
              let id=run.director?.finalChoice,id==run.best,run.id==draft.id,
              reference==nil || proofDigest==run.reference,
              let image=try? directorCandidate(id,run:run,settings:settings),image.trial?.kept==true,
              image.recipe.parameters==draft.parameters,image.recipe.targetImageModel==draft.targetImageModel,
              image.negative==draft.negative,let key=image.trial?.key,
              (try? DirectorRequest.key(draft,library:state.artists,settings:settings))==key else {return false}
        return true
    }

    func directorProposal(_ decision:DirectorDecision,run:inout LabRun,settings s:Settings)throws->LabStep {
        guard run.usesDirector,decision.action=="confirm" || decision.action=="edit" else {throw StudioError("未选择测图动作")}
        let parent=try directorTrial(run.directorOrigin(decision),run:run,settings:s)
        guard let count=run.directorIndex(parent.id),let previous=parent.recipe.parameters,let grade=parent.trial?.grade else {
            throw StudioError("找不到所选轮次的参数")
        }
        let library=state.artists+run.options
        var draft=parent.recipe
        var additions=[ArtistRecord]()
        let confirm=decision.action=="confirm"
        if confirm {
            guard !grade.severe else {throw StudioError("该轮有严重失真，请先修正再复测")}
            var next=previous
            if let selected=decision.parameters?.seed {
                guard s.automaticParameters != false,selected != previous.seed else {throw StudioError("请省略复测种子，或使用新种子")}
                next.seed=selected
            } else {
                repeat {
                    next.seed &+= 104729
                    draft.parameters=next
                } while run.keys.contains(try DirectorRequest.key(draft,library:library,settings:s))
            }
            draft.parameters=next
        } else {
            if let scene=decision.scene {
                let known=Set(library.map{StyleFilter.core(PromptBuilder.artistKey($0.tag))})
                let facts=LabCompiler.facts(scene,artists:known)
                guard !facts.isEmpty,facts.count<=72 else {throw StudioError("主体仅可填写英文可见事实，不加权重、技法及画师")}
                draft.scene=facts.joined(separator:", ")
            }
            let product=try DirectorRecipe.apply(draft,style:decision.style,negative:decision.negative,artists:decision.artists,
                library:library,locked:run.locked,settings:s)
            draft=product.recipe
            additions=product.additions
            draft.parameters=try (decision.parameters ?? DirectorParameters()).resolve(previous,settings:s)
        }
        draft.analysis=decision.reason
        let all=library+additions
        let key=try DirectorRequest.key(draft,library:all,settings:s)
        guard !run.keys.contains(key) else {throw StudioError("该配方、种子和完整参数已实测，请换方案或复测其他种子")}
        let change=DirectorRequest.change(parent.recipe,draft,library:all)
        let label=confirm ? "独立种子复测":"自主调整"
        var step=LabStep(recipe:draft,label:"\(label) · 从第 \(count) 轮出发",kind:confirm ? "confirm":"director",key:key)
        step.directorParent=parent.id
        if confirm {step.confirmationTarget=parent.id}
        try auditDirector(step,run:run,settings:s,library:all)
        run.options.append(contentsOf:additions)
        run.director?.add(DirectorEvent(round:run.history.count+1,action:label,difference:run.detail,
            reason:decision.reason,change:step.label+"\n"+change))
        return step
    }
}

extension StudioStore {
    // Revalidate after a pause as well as at planning time. A plan cannot
    // relax a lock, change the provider or overwrite a protected source.
    func auditDirector(_ step:LabStep,run:LabRun,settings s:Settings,library:[ArtistRecord])throws {
        let draft=step.recipe
        guard run.usesDirector,draft.formula==nil,draft.id==run.id,
              step.negativeEdit==nil,step.sourceTrial==nil,step.styleParent==nil,
              let params=draft.parameters,
              try DirectorRequest.key(draft,library:library,settings:s)==step.key else {
            throw StudioError("自主方案的配方或参数已改变")
        }
        if step.kind=="baseline" {
            guard run.history.isEmpty,step.directorParent==nil,step.confirmationTarget==nil,
                  step.key == (try DirectorRequest.baseline(run,settings:s)).key else {
                throw StudioError("主体基准已改变，请重新建立")
            }
            return
        }
        guard let parentID=step.directorParent else {throw StudioError("未找到调整依据")}
        let parent=try directorTrial(parentID,run:run,settings:s)
        guard let before=parent.recipe.parameters else {throw StudioError("缺少调整前的生图参数")}
        let picks=try draft.artists.map { item -> DirectorArtist in
            guard let artist=library.first(where:{$0.id==item.id}) else {throw StudioError("所选画师已移除")}
            return DirectorArtist(tag:item.outputTag ?? artist.tag,weight:item.weight,role:item.role)
        }
        if s.evo.atlasOnly {
            let allowed=AgentEngine.directorPermitted(run,model:s.naiModel)
            guard picks.allSatisfy({allowed.contains(PromptBuilder.artistKey($0.tag))}) else {
                throw StudioError("当前只允许法典已选画师，可先按需检索或不加画师")
            }
        }
        var seed=parent.recipe
        seed.scene=draft.scene
        let checked=try DirectorRecipe.apply(seed,style:draft.style,negative:draft.negative,artists:picks,
            library:library,locked:run.locked,settings:s)
        guard checked.additions.isEmpty,checked.recipe.negative==draft.negative,
              try PromptBuilder.build(checked.recipe,library:library)==PromptBuilder.build(draft,library:library) else {
            throw StudioError("锁定词或画师发生变化，请重新规划")
        }
        if step.kind=="confirm" {
            var other=params
            other.seed=before.seed
            guard step.confirmationTarget==parent.id,parent.trial?.grade.severe==false,
                  other==before,params.seed != before.seed,parent.negative==draft.negative,parent.recipe.scene==draft.scene,
                  try PromptBuilder.build(draft,library:library)==parent.prompt else {
                throw StudioError("复测须保持实测配方、参数与主体，只更换种子")
            }
            _=try DirectorParameters().resolve(before,settings:s)
        } else {
            guard step.kind=="director",step.confirmationTarget==nil,!draft.scene.isEmpty,
                  try DirectorParameters().resolve(params,settings:s)==params else {
                throw StudioError("实测方案不符合当前参数设置")
            }
        }
    }
}

// Compact trial summaries are generated from actual images, not from the
// model's prior proposals. Learning remains optional and local to this device.
extension StudioStore {
    func directorMemory(_ run:LabRun,draft:Recipe,settings s:Settings)->[String] {
        guard s.evo.track,!learning.skip,!run.skipLearning,!s.evo.atlasOnly else {return []}
        let artists=Set(draft.artists.map(\.id))
        let terms=Set(LabCompiler.split(draft.style).map(StyleFilter.core))
        guard !artists.isEmpty || !terms.isEmpty else {return []}
        var rows=[String](),seen=Set<String>()
        for image in state.images.prefix(500) {
            guard let record=image.trial,record.kind=="director",image.usableForAnalysis,
                  image.settings.naiModel==s.naiModel,image.excludeFromLearning != true,
                  image.origin?.optedOut != true,let ref=image.proofReference,ref != run.reference,
                  !seen.contains(ref),let task=state.progress(for:record.run),!task.skipLearning,
                  let parameters=image.recipe.parameters else {continue}
            let overlap=Set(image.recipe.artists.map(\.id)).intersection(artists)
            let common=Set(LabCompiler.split(image.recipe.style).map(StyleFilter.core)).intersection(terms)
            guard !overlap.isEmpty || !common.isEmpty else {continue}
            let names=state.artists.filter{overlap.contains($0.id)}.map(\.tag)
            let focus=String((names+common.sorted()).prefix(5).joined(separator:", ").prefix(150))
            let outcome=record.kept ? "保留":"未保留"
            let measures=record.grade.focus?.prefix(4).map(\.title).joined(separator:"、") ?? ""
            let labels=measures.isEmpty ? "":" · "+measures
            rows.append("\(focus) · \(parameters.summary) · \(outcome) · \(record.grade.directorScore)"+labels)
            seen.insert(ref)
            if rows.count>=4 {break}
        }
        return rows
    }
}

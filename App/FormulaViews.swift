import SwiftUI

struct OutputLimit:View {
    @Binding var value:Int
    var previous:Int?=nil
    @State private var input=""
    private var enabled:Binding<Bool> {
        Binding(get:{value<=0},set:{ flag in
            if flag { input=String(value);value=0 }
            else { value=Int(input).flatMap{$0>0 ? $0:nil} ?? previous ?? 65536;input=String(value) }
        })
    }
    var body:some View {
        Toggle("最大输出 Token · 不限",isOn:enabled)
        if value>0 {
            HStack {
                Text("自定义")
                TextField("输入正整数",text:$input).multilineTextAlignment(.trailing).keyboardType(.numberPad)
                    .onAppear {input=String(value)}
                    .onChange(of:input) { _,next in
                        if let count=Int(next),count>0 {value=count}
                    }.accessibilityIdentifier("tokenLimit41")
            }
            if Int(input) != value { Text("请填写正整数，目前仍为 \(value)").foregroundStyle(.orange) }
        } else {
            Text("不发送最大输出参数，实际长度由模型服务决定。截断时仅续写分析，仍计入调用预算。").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct FormulaOverview:View {
    let item:StyleFormula
    private var names:String { item.names.isEmpty ? "无已识别画师":item.names.joined(separator:"、") }
    private var traits:String {
        let parsed=FormulaSyntax(item.positive)
        return parsed.terms.isEmpty ? "未拆出独立技法":parsed.terms.joined(separator:", ")
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            if let preview=item.preview,preview.hasPrefix("formula-"),!preview.contains("/") {
                GalleryImage(name:preview,limit:560).frame(maxHeight:210)
            }
            Text(item.kind.rawValue+" · "+item.model).font(.caption).foregroundStyle(Theme.cyan)
            Text(item.path+" · "+item.source).font(.caption).textSelection(.enabled)
            if let rank=item.rank { Text("同批视觉排名 · 第 \(rank) 位").font(.caption) }
            Text(item.intact ? "来源校验通过 · 原文保留":"来源校验失败").foregroundStyle(item.intact ? Theme.cyan:Color.orange)
            if item.kind == .uncertain { Text("画师标记、栏目或括号结构存在歧义。按整套原文核对，不自动拆作单画师。").foregroundStyle(.orange) }
            if let count=item.declared { Text("页面标注 \(count) 位 · 解析 \(item.names.count) 位") }
            DisclosureGroup("原始正向 · \(item.positive.count) 字符"){raw(item.positive)}
            DisclosureGroup("原始负向 · \(item.negative.count) 字符"){raw(item.negative.isEmpty ? "来源未提供":item.negative)}
            DisclosureGroup("画师与技法拆解 · \(item.names.count) 位") {
                raw(names)
                raw(traits)
            }
            if !item.parameters.isEmpty { DisclosureGroup("来源参数 · 仅供核对"){raw(item.parameters)} }
        }.font(.footnote)
    }
    private func raw(_ text:String)->some View {
        Text(text).font(.footnote.monospaced()).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
    }
}

struct RequestDetails:View {
    let recipe:Recipe
    let prompt:String
    let negative:String
    var sent=true
    private var delta:String {
        guard let item=recipe.formula else { return recipe.analysis }
        let prior=FormulaSyntax(item.positive).parts
        let current=FormulaSyntax(recipe.style).parts
        var changes=[String]()
        for value in prior where !current.contains(value) { changes.append("− "+value) }
        for value in current where !prior.contains(value) { changes.append("+ "+value) }
        if !recipe.artists.isEmpty && prompt.hasPrefix(recipe.style) {
            var suffix=String(prompt.dropFirst(recipe.style.count))
            if !recipe.scene.isEmpty && suffix.hasSuffix(", "+recipe.scene) {suffix=String(suffix.dropLast(recipe.scene.count+2))}
            changes.append("新增画师 "+suffix)
        }
        if negative != item.negative {changes.append("负向调整为 "+negative)}
        if changes.isEmpty {changes.append("原始画风与负向未改动")}
        if !recipe.scene.isEmpty { changes.append("附加内容词 "+recipe.scene) }
        return changes.joined(separator:"\n")
    }
    var body:some View {
        DisclosureGroup(sent ? "实际发送提示词与本轮差异":"待发送提示词与本轮差异") {
            VStack(alignment:.leading,spacing:9) {
                if let source=recipe.formula { FormulaOverview(item:source) }
                Text("正向").bold()
                Text(prompt).font(.footnote.monospaced())
                Text("负向").bold()
                Text(negative.isEmpty ? "空":negative).font(.footnote.monospaced())
                if let parameters=recipe.parameters {
                    Text("生图参数").bold()
                    Text(parameters.summary).font(.footnote.monospaced())
                }
                Divider()
                Text(delta).font(.footnote).foregroundStyle(Theme.cyan)
            }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
        }.font(.subheadline)
    }
}

struct FormulaPoolView:View {
    @ObservedObject var store:StudioStore
    let run:LabRun
    private var singles:[StyleFormula] { run.sources.filter{$0.kind.standalone} }
    private var groups:[StyleFormula] { run.sources.filter{!$0.kind.standalone} }
    var body:some View {
        DisclosureGroup("候选配方 · 单画师 \(singles.count) · 整套 \(groups.count)") {
            VStack(alignment:.leading,spacing:10) {
                if run.usesDirector {
                    Text("检索结果供模型参考，实际使用内容见每轮发送记录。").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(run.usesStyleFirst ? "画风词优先 · 整套配方只提供候选。指定基底后切换为原方首测。":run.strategy.rawValue+" · 先实测完整原文，再按成绩调整").font(.caption).foregroundStyle(.secondary)
                }
                if run.pinned != nil {
                    Button("取消指定基底") {
                        var next=run
                        next.refining=nil
                        next.pinned=nil
                        next.finished=false
                        next.pending=nil
                        store.checkpoint(next)
                    }.disabled(store.busy || run.pending?.sent==true)
                }
                ForEach(DiscoveryOrder.interleave([singles,groups])) { source in
                    FormulaCandidateView(store:store,run:run,item:source)
                }
                DisclosureGroup("独立技法 · \(run.words.count)") {
                    Text(run.words.joined(separator:", ")).font(.footnote).textSelection(.enabled)
                }
            }.padding(.vertical,8)
        }
    }
}

private struct FormulaCandidateView:View {
    @ObservedObject var store:StudioStore
    let run:LabRun
    let item:StyleFormula
    @State private var show=false
    private var shot:TestImage? {
        store.state.images.first { $0.trial?.run==run.id && $0.trial?.kind=="formula" && $0.recipe.formula?.id==item.id }
    }
    private var mutable:Bool { !store.busy && run.pending?.sent != true }
    private var access:FormulaAccess {
        if shot==nil || run.strategy == .exact { return .locked }
        return run.protections?[item.id] ?? .partial
    }
    private var label:String {
        if let grade=shot?.trial?.grade {return "内容 \(grade.structure) · 画风 \(grade.match)"}
        return "待实测"
    }
    var body:some View {
        DisclosureGroup(isExpanded:$show) {
            if show {
                FormulaOverview(item:item)
                if let shot {
                    RequestDetails(recipe:shot.recipe,prompt:shot.prompt,negative:shot.negative)
                }
                if mutable {
                    if run.usesDirector {
                        Button("设为新任务基底"){store.preferredFormula=item}
                    } else {actions}
                }
            }
        } label: {
            VStack(alignment:.leading,spacing:3) {
                Text(item.title).lineLimit(2)
                Text(item.kind.rawValue+" · "+label).font(.caption).foregroundStyle(.secondary)
                Text(access.rawValue+(run.pinned==item.id ? " · 已指定":"")).font(.caption).foregroundStyle(Theme.violet)
            }
        }
    }
    private var actions:some View {
        VStack(alignment:.leading,spacing:10) {
            if shot != nil,run.strategy != .exact {
                Picker("保护级别",selection:Binding(get:{access},set:{ mode in
                    var next=run
                    var flags=next.protections ?? [:]
                    flags[item.id]=mode
                    next.protections=flags
                    next.pending=nil
                    store.checkpoint(next)
                })) {
                    ForEach(FormulaAccess.allCases,id:\.self){ Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                if access == .partial { parts }
            }
            if let trial=shot?.trial,!trial.grade.ready {
                Text("原方的内容校验未通过，不能锁作基底。").foregroundStyle(.orange)
            } else {
                Button(shot==nil ? "指定基底 · 下轮整套实测":"恢复原始配方并设为基底") { pin() }
            }
            Button("另存原始配方") {
                do {try store.addRecipe(item.styleOnly(store.settings));store.notice="已保存完整原方"}
                catch { store.notice=error.localizedDescription }
            }
        }.font(.footnote).padding(.vertical,6)
    }
    private var parts:some View {
        let rows=FormulaSyntax(item.positive).parts.map{$0.trimmingCharacters(in:.whitespacesAndNewlines)}
        let allowed=run.allowedSlots(item) ?? []
        return DisclosureGroup("指定可调项") {
            Text("默认允许逐项试验。勾选后只调整选中的原方位置，可连续调权。删除或替换后，授权不会转给其他项目。").font(.caption)
            ForEach(Array(rows.indices),id:\.self) { index in
                let key=rows[index]
                Button {
                    var next=run
                    next.toggleSlot(index,for:item)
                    next.pending=nil
                    store.checkpoint(next)
                } label: {
                    Label("\(index+1) · "+key,systemImage:allowed.contains(index) ? "checkmark.circle.fill":"circle")
                }
            }
        }
    }
    private func pin() {
        var next=run
        next.finished=false
        next.pending=nil
        next.refining=nil
        next.styleFirst=false
        next.pinned=item.id
        next.misses=0
        next.next=item.title
        if let shot {
            next.workingID=nil
            next.branches=nil
            next.best=shot.id
            next.current=shot.id
            next.activeSeed=shot.seed
            next.scene=shot.recipe.scene
            next.status="已恢复原方 · "+item.title
            next.detail=shot.trial?.grade.reason ?? ""
            do { try store.saveWinner(next) } catch { store.notice=error.localizedDescription;return }
        } else { next.status="已指定原方 · 继续实测后验证" }
        store.checkpoint(next)
    }
}

struct FormulaEditorFields:View {
    @Binding var draft:Recipe
    let item:StyleFormula
    let tested:Bool
    var body:some View {
        Section("原始配方保护") {
            FormulaOverview(item:item)
            if tested {
                Toggle("完全解锁编辑副本",isOn:Binding(get:{draft.access == .full},set:{on in
                    if on {draft.access = .full} else {draft.restoreSource()}
                }))
            } else { Text("首次测试前保持原文。可在工坊指定基底，完成测试后再调整。").font(.caption) }
            Button("恢复原始配方"){draft.restoreSource()}
        }
    }
}


struct FormulaStrategyBar:View {
    @ObservedObject var store:StudioStore
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            Picker("复现策略",selection:Binding(get:{store.settings.reproduction ?? .progressive},set:{
                store.settings.reproduction=$0
            })) {
                ForEach(Reproduction.allCases,id:\.self) { method in Text(method.rawValue).tag(method) }
            }.pickerStyle(.segmented)
            if (store.settings.reproduction ?? .progressive) == .progressive && store.preferredFormula==nil {
                DirectorSwitch(store:store)
            }
            if let planned=store.preferredFormula {
                HStack {
                    Text("新任务基底 · "+planned.title).lineLimit(1)
                    Spacer()
                    Button("取消指定"){store.preferredFormula=nil}
                }.font(.footnote)
            }
        }.disabled(store.busy)
    }
}

struct FormulaSourceLink:View {
    @ObservedObject var store:StudioStore
    let recipe:Recipe
    var body:some View {
        if let item=StyleFormula.saved(recipe,library:store.state.artists,model:store.settings.naiModel) {
            if let original=recipe.formula {
                DisclosureGroup("查看受保护的来源原文") { FormulaOverview(item:original) }
            }
            Button("设为新反推任务的基底") {
                store.preferredFormula=item
                store.tab=0
            }.disabled(store.busy)
        }
    }
}

struct FormulaTrialSummary:View {
    @ObservedObject var store:StudioStore
    let run:LabRun
    var body:some View {
        if let pending=run.pending,pending.image==nil,
           let preview=try? PromptBuilder.build(pending.recipe,library:store.state.artists+run.options) {
            RequestDetails(recipe:pending.recipe,prompt:preview,negative:pending.recipe.negative,sent:false)
        }
        if let current=store.labImage(run.current) {
            RequestDetails(recipe:current.recipe,prompt:current.prompt,negative:current.negative)
        }
        if !run.usesDirector,let tooLong=run.oversized,let original=run.sources.first(where:{$0.id==tooLong}) {
            ShortFormulaCopy(store:store,run:run,item:original)
        }
        if !run.sources.isEmpty {FormulaPoolView(store:store,run:run)}
    }
}

struct FormulaHistory:View {
    let rows:[FormulaEffect]
    var body:some View {
        DisclosureGroup("整套配方与调整记录 · \(rows.count)") {
            ForEach(0..<min(30,rows.count),id:\.self) { i in
                let item=rows[i]
                VStack(alignment:.leading) {
                    Text(item.change)
                    Text("画风 \(item.styleDelta) · 内容 \(item.contentDelta) · \(item.kept ? "保留":"回退")")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }
    }
}


private struct ShortFormulaCopy:View {
    @ObservedObject var store:StudioStore
    let run:LabRun
    let item:StyleFormula
    @State private var positive=""
    @State private var negative=""
    @State private var issue=""
    var body:some View {
        DisclosureGroup("接口长度超限 · 创建精简副本") {
            Text("已保留原方。下方仅建议移除独立质量词，请核对后指定副本。").font(.footnote)
            TextEditor(text:$positive).frame(minHeight:120)
            TextEditor(text:$negative).frame(minHeight:70)
            if !issue.isEmpty {Text(issue).foregroundStyle(.orange)}
            Button("确认副本并设为下一轮基底"){save()}.disabled(store.busy)
        }.onAppear {
            let layout=FormulaSyntax(item.positive)
            positive=layout.balanced ? layout.parts.filter{!StyleFilter.quality.contains(StyleFilter.core($0))}.joined(separator:","):item.positive
            negative=item.negative
        }
    }
    private func save() {
        do {
            let copy=try StyleFormula(title:item.title+" · 精简副本",source:item.source,model:item.model,
                positive:positive,negative:negative,path:item.path+" · 手动精简")
            guard copy.id != item.id,FormulaSyntax(positive).balanced else {
                throw StudioError("请先修改副本并检查括号和权重是否成对")
            }
            var next=run
            next.collect([copy])
            next.oversized=nil
            next.refining=nil
            next.styleFirst=false
            next.pinned=copy.id
            next.finished=false
            next.pending=nil
            next.status="精简副本已就绪 · 继续实测"
            store.checkpoint(next)
        } catch {issue=error.localizedDescription}
    }
}


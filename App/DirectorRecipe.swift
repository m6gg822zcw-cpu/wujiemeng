import Foundation

struct DirectorArtist:Codable,Equatable {
    var tag:String
    var weight:Double
    var role:String?=nil
}

// The model supplies complete replacements for the fields it wants to edit.
// Unspecified fields stay on the selected trial, including its artist order.
enum DirectorRecipe {
    private static func locks(_ settings:Settings)->[NegativeRule] {
        let profile=settings.ucProfile
        return profile.enabled ? profile.rules.filter { $0.enabled && $0.locked }:[]
    }

    static func baseNegative(_ settings:Settings)->String {
        locks(settings).map(NegativeEngine.formatted).filter { !$0.isEmpty }.joined(separator:", ")
    }

    static func instruction(_ settings:Settings)->String {
        let profile=settings.ucProfile
        let fixed=baseNegative(settings)
        let negative=profile.enabled && profile.autoTune
            ? "每轮对比原图中的刻意画法和实测多出的特征，自主增删、替换负面词、调权或清空，可用词库外的词。锁定负面词由本机保留，勿改权重。锁定项为 "+(fixed.isEmpty ? "空":fixed)
            : "用户已关闭负面词调整，保持原值，省略 negative。"
        return """
        style、negative 各为完整英文标签串，artists 为完整有序数组。省略或 null 表示沿用，"" 或 [] 清空可编辑项。
        style 仅写画法，按实际差异选词或融合技法，无需照抄资料库。主体保持独立且不加权。用英文逗号分隔，可用 1.20::tag, tag::，确保分组闭合。正负避免同词。
        正面画师另填 artists，如 [{"tag":"artist:name","weight":0.8,"role":"笔触"}]。可无画师、独立提议新画师、组合同组或跨组画师、替换或重排。权重 0.05 至 5，最多两位小数。保持锁定画师位置和权重。
        \(negative)
        """
    }

    // Syntax is checked independently of any dictionary. Keep valid grouping
    // and emphasis intact. Only a read-only copy is flattened for comparisons.
    private static func checked(_ input:String,negative:Bool)throws->String {
        let text=input.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"，",with:",")
        if text.isEmpty {return ""}
        let field=negative ? "负面词":"画风词"
        guard text.utf8.count<=16384,text.rangeOfCharacter(from:.controlCharacters)==nil,
              text.rangeOfCharacter(from:CharacterSet(charactersIn:"<>|；;：`"))==nil,
              text.range(of:#"::\s*::|://|(?i:\b(?:lora|embedding|negative|positive|subject|uc)\s*:)"#,options:.regularExpression)==nil,
              FormulaSyntax(text).balanced,FormulaSyntax.boundary(text).isEmpty else {
            throw StudioError(field+"含有无效分组、网址或控制符")
        }
        for token in tokens(text) {
            guard token.rangeOfCharacter(from:.alphanumerics) != nil else {throw StudioError(field+"含有空标签")}
            if !negative,FusionNames.known.contains(PromptBuilder.artistKey(token)),
               !PaintTerm.all.contains(where:{StyleFilter.core($0.word)==StyleFilter.core(token)}) {
                throw StudioError("已识别出画师名，请改用 artists 字段")
            }
            if token.contains(":") {
                guard negative,token.lowercased().hasPrefix("artist:"),FusionNames.clean(token) != nil else {
                    throw StudioError(field+"只能使用 NAI 权重，正面画师请放入画师列表")
                }
            }
        }
        return text
    }

    private static func tokens(_ text:String)->[String] {
        if text.isEmpty {return []}
        let clean=text.replacingOccurrences(of:#"(?<![\p{L}\p{N}_.])[-+]?(?:\d+(?:\.\d*)?|\.\d+)::|::|[\[\]{}]"#,
                                             with:"",options:.regularExpression)
        return clean.components(separatedBy:",").map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
    }

    private static func keys(_ text:String)->Set<String> {
        Set(tokens(text).map { tag in
            if tag.lowercased().hasPrefix("artist:"),let canonical=FusionNames.clean(tag) {return canonical}
            return StyleFilter.core(tag)
        })
    }

    private static func protectedNegative(_ value:String,_ settings:Settings)throws->String {
        let required=locks(settings)
        if required.isEmpty {return value}
        // A model can leave all locked terms to the app or repeat them as
        // independent fields. It cannot hide a second copy inside a group.
        var byKey=[String:[String]]()
        for part in FormulaSyntax(value).parts {
            for key in keys(part) {byKey[key,default:[]].append(part)}
        }
        var missing=[String]()
        for rule in required {
            let original=NegativeEngine.formatted(rule)
            guard !original.isEmpty else {throw StudioError("锁定负面词无效，请检查负面词设置")}
            let key=StyleFilter.core(rule.tag)
            let fields=byKey[key] ?? []
            guard let first=fields.first else {missing.append(original);continue}
            let plain=first.trimmingCharacters(in:.whitespacesAndNewlines)
            let pieces=plain.components(separatedBy:"::")
            let single=pieces.count==1 && StyleFilter.core(plain)==key
            let weighted=pieces.count==3 && pieces[2].isEmpty && StyleFilter.core(pieces[1])==key && !pieces[1].contains(",")
            let target=Double(original.components(separatedBy:"::").first ?? "") ?? 1
            let same=single ? target==1:weighted && Double(pieces[0])==target
            guard fields.count==1,same,plain.rangeOfCharacter(from:CharacterSet(charactersIn:"{}[]()"))==nil else {
                throw StudioError("不能重复或调整已锁定的负面词 · "+original)
            }
        }
        if missing.isEmpty {return value}
        return (missing+[value]).filter { !$0.isEmpty }.joined(separator:", ")
    }

    static func apply(_ prior:Recipe,style:String?,negative:String?,artists:[DirectorArtist]?,
                      library:[ArtistRecord],locked:Set<UUID>,settings:Settings)throws->(recipe:Recipe,additions:[ArtistRecord]) {
        guard prior.formula==nil else {throw StudioError("自主复现不能改写受保护原方")}
        guard locked.isSubset(of:Set(prior.artists.map(\.id))) else {throw StudioError("所选分支缺少已锁定画师")}
        var draft=prior
        draft.style=try checked(style ?? prior.style,negative:false)
        let requested=try checked(negative ?? prior.negative,negative:true)
        if !settings.ucProfile.enabled || !settings.ucProfile.autoTune {
            guard requested==prior.negative else {throw StudioError("负面词自动调整已关闭")}
        }
        draft.negative=try protectedNegative(requested,settings)
        var additions=[ArtistRecord]()
        if let artists {
            guard artists.count<=128 else {throw StudioError("画师列表过长")}
            var rows=[String:ArtistRecord]()
            for row in library {
                let key=PromptBuilder.artistKey(row.tag)
                if rows[key]==nil {rows[key]=row}
            }
            var seen=Set<String>()
            draft.artists=[]
            for (index,pick) in artists.enumerated() {
                guard let tag=FusionNames.clean(try PromptBuilder.validTag(pick.tag)),
                      pick.tag.rangeOfCharacter(from:.controlCharacters)==nil,
                      pick.weight.isFinite,(0.05...5).contains(pick.weight) else {throw StudioError("画师名称或权重无效")}
                let key=PromptBuilder.artistKey(tag)
                guard seen.insert(key).inserted else {throw StudioError("重复画师 · "+tag)}
                let role=(pick.role ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                guard role.count<=60,role.rangeOfCharacter(from:.controlCharacters)==nil else {throw StudioError("画师用途请填写简短说明")}
                if prior.artists.indices.contains(index) {
                    let old=prior.artists[index]
                    if locked.contains(old.id) || old.locked==true {
                        guard let record=library.first(where:{$0.id==old.id}),
                              PromptBuilder.artistKey(old.outputTag ?? record.tag)==key,
                              pick.weight==old.weight else {throw StudioError("不可替换、移动或调权已锁定的画师")}
                        draft.artists.append(old)
                        continue
                    }
                }
                let record:ArtistRecord
                if let row=rows[key] {record=row}
                else {
                    record=ArtistRecord(tag:tag,source:"模型提议 · 未核实",evidence:"待独立实测",note:role)
                    additions.append(record)
                }
                let weight=Double(String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),pick.weight)) ?? pick.weight
                draft.artists.append(ArtistWeight(id:record.id,weight:weight,source:record.source,
                    role:role.isEmpty ? nil:role,outputTag:tag))
            }
            for (index,item) in prior.artists.enumerated() where item.locked==true || locked.contains(item.id) {
                guard draft.artists.indices.contains(index),draft.artists[index].id==item.id else {throw StudioError("不可移除已锁定画师")}
            }
        }
        if artists != nil || draft.style != prior.style {draft.styleEvidence=nil}
        let parts=try PromptBuilder.parts(draft,library:library+additions)
        if let clash=keys(parts.prompt).intersection(keys(draft.negative)).sorted().first {
            throw StudioError("正负面存在重复标签 · "+clash)
        }
        return (draft,additions)
    }
}

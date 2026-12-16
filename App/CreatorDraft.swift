import Foundation

// Editing identities belong to the draft. A library record is resolved by its
// normalized name only when compiling; turning a row off never deletes it.
struct CreatorArtist:Codable,Identifiable,Equatable {
    var id=UUID()
    var tag:String
    var weight:Double=1
    var enabled=true
    var locked=false
    var source:String=""
}

struct CreatorProduct {
    var recipe:Recipe
    var additions:[ArtistRecord]
    var parts:PromptBuilder.Parts
    var warnings:[String]
}

struct CreatorDraft:Codable,Equatable {
    var name=""
    var artists=[CreatorArtist]()
    var style=""
    var scene=""
    var negative=""

    private static func normalized(_ input:String)throws->String {
        guard let tag=FusionNames.clean(try PromptBuilder.validTag(input)) else {
            throw StudioError("画师名无效，请填写名字或 artist:名字")
        }
        return tag
    }
    private static func strength(_ value:Double)throws->Double {
        guard value.isFinite,(0.05...5).contains(value) else {
            throw StudioError("画师权重应在 0.05 至 5.00 之间")
        }
        // Convert from the entered decimal text before rounding so 1.005
        // rounds to 1.01 even on binary floating-point sliders.
        guard var decimal=Decimal(string:String(value),locale:Locale(identifier:"en_US_POSIX")) else {
            throw StudioError("画师权重无效")
        }
        var rounded=Decimal()
        NSDecimalRound(&rounded,&decimal,2,.plain)
        // Decimal.doubleValue may land on the adjacent binary value.
        // Normalize via exact integral hundredths for saved controls and comparisons.
        let ticks=NSDecimalNumber(decimal:rounded).multiplying(byPowerOf10:2).intValue
        return Double(ticks)/100
    }

    mutating func add(_ tag:String,weight:Double=1,source:String="")throws {
        let canonical=try Self.normalized(tag)
        let key=PromptBuilder.artistKey(canonical)
        guard !artists.contains(where:{PromptBuilder.artistKey($0.tag)==key}) else {
            throw StudioError("画师已在列表中 · "+canonical)
        }
        artists.append(CreatorArtist(tag:canonical,weight:try Self.strength(weight),source:source))
    }

    // Use a strict parser here. The search parser may skip an unreadable field,
    // but a pasted recipe must never silently lose a name or part of a group.
    mutating func pasteArtists(_ text:String)throws {
        guard text.utf8.count<=65536 else {throw StudioError("粘贴内容过长，请分批加入")}
        let raw=text.components(separatedBy:.newlines).joined(separator:",")
            .replacingOccurrences(of:"，",with:",")
        let syntax=FormulaSyntax(raw)
        guard syntax.balanced else {throw StudioError("画师串中的权重或括号没有闭合")}
        var seen=Set(artists.map{PromptBuilder.artistKey($0.tag)})
        var pending=[CreatorArtist]()
        for part in syntax.parts {
            let field=part.trimmingCharacters(in:.whitespacesAndNewlines)
            if field.isEmpty {continue}
            let pieces=field.components(separatedBy:"::")
            let strength:Double
            let names:String
            if pieces.count==1 {
                strength=1
                names=field
            } else {
                guard pieces.count==3,pieces[2].isEmpty,
                      let weight=Double(pieces[0].trimmingCharacters(in:.whitespaces)) else {
                    throw StudioError("请使用 1.20::artist:名字:: 格式，每组只设一个权重")
                }
                strength=try Self.strength(weight)
                names=pieces[1]
            }
            for item in names.components(separatedBy:",") {
                let tag=try Self.normalized(item)
                guard seen.insert(PromptBuilder.artistKey(tag)).inserted else {
                    throw StudioError("存在重复画师，未更改列表 · "+tag)
                }
                pending.append(CreatorArtist(tag:tag,weight:strength,source:"手动粘贴"))
            }
        }
        guard !pending.isEmpty else {throw StudioError("请先粘贴画师串")}
        artists.append(contentsOf:pending)
    }

    private static func checkSyntax(_ text:String,_ field:String)throws {
        if text.isEmpty {return}
        let parsed=text.replacingOccurrences(of:"，",with:",")
        guard FormulaSyntax(parsed).balanced,FormulaSyntax.boundary(parsed).isEmpty,
              parsed.range(of:#"::\s*::"#,options:.regularExpression)==nil else {
            throw StudioError(field+"的权重或括号有误，请检查分组")
        }
    }

    func compile(settings:Settings,library:[ArtistRecord])throws->CreatorProduct {
        let paint=style.trimmingCharacters(in:.whitespacesAndNewlines)
        let active=artists.filter(\.enabled)
        guard !active.isEmpty || paint.rangeOfCharacter(from:.alphanumerics) != nil else {
            throw StudioError("请填写画风词，或启用至少一位画师")
        }
        guard paint.range(of:#"(?i)\bartist\s*[:：]"#,options:.regularExpression)==nil else {
            throw StudioError("请把画师标签加入画师列表，画风栏只填写技法和风格词")
        }
        try Self.checkSyntax(paint,"画风词")
        try Self.checkSyntax(negative,"负面词")
        let raw=scene.trimmingCharacters(in:.whitespacesAndNewlines)
        let subject=raw.isEmpty ? "":try SubjectTags.required(raw)
        var records=[String:ArtistRecord]()
        var missing=Set(active.map{PromptBuilder.artistKey($0.tag)})
        for row in library {
            if missing.isEmpty {break}
            let key=PromptBuilder.artistKey(row.tag)
            if missing.remove(key) != nil {records[key]=row}
        }
        var additions=[ArtistRecord](),selected=[ArtistRecord](),weights=[ArtistWeight]()
        var used=Set<String>()
        for item in active {
            let tag=try Self.normalized(item.tag)
            let key=PromptBuilder.artistKey(tag)
            guard used.insert(key).inserted else {throw StudioError("重复画师 · "+tag)}
            let source=item.source.trimmingCharacters(in:.whitespacesAndNewlines)
            let artist:ArtistRecord
            if let existing=records[key] {
                artist=existing
            } else {
                artist=ArtistRecord(tag:tag,source:source.isEmpty ? "手动创作":source,evidence:"画师串创作",note:"")
                additions.append(artist)
            }
            selected.append(artist)
            weights.append(ArtistWeight(id:artist.id,weight:try Self.strength(item.weight),
                source:source.isEmpty ? artist.source:source,locked:item.locked,
                role:weights.isEmpty ? "核心":"辅助",outputTag:tag))
        }
        let title=name.trimmingCharacters(in:.whitespacesAndNewlines)
        let fallback=String((weights.first?.outputTag ?? paint).prefix(36))
        let recipe=Recipe(name:title.isEmpty ? "创作 · "+fallback:title,artists:weights,scene:subject,
            style:paint,negative:negative,analysis:"手动创作",targetImageModel:settings.naiModel)
        let parts=try PromptBuilder.parts(recipe,library:selected)
        var warnings=FusionNames.issues(weights)
        if subject != raw {warnings.append("已清理绘画主体的权重和分隔符，以预览为准")}
        let terms=NegativeEngine.Terms(parts.prompt)
        let conflicts=LabCompiler.split(negative).filter { token in
            let key=StyleFilter.core(token)
            if used.contains(PromptBuilder.artistKey(key)) {return true}
            return !key.isEmpty && terms.excludes(key)
        }
        if !conflicts.isEmpty {
            warnings.append("正负词可能冲突，已保留原文 · "+conflicts.prefix(5).joined(separator:", "))
        }
        return CreatorProduct(recipe:recipe,additions:additions,parts:parts,warnings:warnings)
    }
}

@MainActor
extension StudioStore {
    @discardableResult func saveCreator(_ draft:CreatorDraft)throws->Recipe {
        guard creatorWritable,!busy else {throw StudioError("请等待当前任务结束或资料库可写后再保存配方")}
        let product=try draft.compile(settings:settings,library:state.artists)
        // Publish only the fully validated copy. The active reverse-engineering
        // job and the recipe it owns remain selected.
        var next=state
        next.artists.append(contentsOf:product.additions)
        next.recipes.insert(product.recipe,at:0)
        state=next
        save()
        return product.recipe
    }
}

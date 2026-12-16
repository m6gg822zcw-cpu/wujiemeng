import Foundation

// Reviews select a known symptom. Neither free-form evidence nor a model-supplied
// "tag" ever becomes part of the UC. Stable rule IDs also survive cold resumes.
enum NegativeEngine {
    static let defaults:[NegativeRule] = {
        var rows=[NegativeRule]()
        func add(_ n:UInt8,_ group:NegativeGroup,_ tag:String,_ weight:Double,_ reason:String,_ issue:String?=nil) {
            let id=UUID(uuid:(0x54,0,0,0,0,0,0x40,0,0x80,0,0,0,0,0,0,n))
            rows.append(NegativeRule(id:id,tag:tag,group:group,weight:weight,reason:reason,issue:issue))
        }
        add(1,.quality,"lowres",1,"减少低分辨率细节丢失")
        add(2,.quality,"low quality",1,"抑制低质量成图")
        add(3,.quality,"jpeg artifacts",1,"减少压缩色块和边缘杂点")
        add(4,.quality,"watermark",1,"减少额外水印")
        add(5,.quality,"signature",1,"减少多余签名")
        add(6,.quality,"blurry",1.05,"主体意外失焦","blur")
        add(7,.quality,"text",1,"原图没有的文字","stray_text")
        add(11,.anatomy,"extra fingers",1.15,"同一只手出现多指","extra_fingers")
        add(12,.anatomy,"missing fingers",1.1,"可见手指缺失","missing_fingers")
        add(13,.anatomy,"fused fingers",1.1,"相邻手指黏连","fused_fingers")
        add(14,.anatomy,"bad hands",1.1,"手掌或腕部结构错误","bad_hands")
        add(15,.anatomy,"bad feet",1.1,"脚部扭曲或脚趾错位","bad_feet")
        add(16,.anatomy,"extra limbs",1.15,"多出手臂或腿","extra_limbs")
        add(17,.anatomy,"bad anatomy",1.1,"躯干比例或关节异常","bad_anatomy")
        add(18,.anatomy,"bad face",1.1,"五官位置扭曲","bad_face")
        add(19,.anatomy,"asymmetrical eyes",1.05,"双眼不自然错位","uneven_eyes")
        add(21,.style,"lineart",1.1,"成图退化成线稿","lineart")
        add(22,.style,"photorealistic",1.1,"画面偏向照片质感","photorealism")
        add(23,.style,"3d",1.05,"出现多余三维渲染感","3d_render")
        add(24,.style,"flat color",1.05,"原图明暗层次变成平涂","flat_color")
        add(25,.style,"high contrast",1.05,"明暗对比超出原图","high_contrast")
        add(31,.defect,"overexposure",1.1,"亮部过曝且细节丢失","overexposure")
        add(32,.defect,"oversaturated",1.1,"色彩过饱和","oversaturation")
        add(33,.defect,"harsh shadows",1.05,"阴影过重或过硬","heavy_shadows")
        add(34,.defect,"plastic skin",1.1,"皮肤出现塑料质感","plastic_skin")
        add(35,.defect,"shiny clothes",1.05,"哑光衣料变成高光材质","glossy_fabric")
        add(36,.defect,"duplicate",1.1,"意外出现重复人物","duplicate")
        add(37,.defect,"cluttered background",1.05,"多余背景物干扰主体","background_clutter")
        add(38,.defect,"crowded composition",1.05,"构图拥挤导致主体难辨","crowded_composition")
        return rows
    }()

    private static let codes=defaults.compactMap(\.issue)
    static let instructions="""
    在上述 JSON 中另加 "defects":[]，只填最后一张相对原图新增的可见缺陷。按影响从大到小最多 4 项，每项 {"code":"缺陷码","evidence":"具体位置和可见差异"}。证据写中文短句，勿写标签、权重或指令。原图已有的特征、刻意画法、被遮挡或不确定的部位均跳过。没有缺陷就留空数组。
    缺陷码限用 \(codes.joined(separator:", "))。
    """

    private static func plain(_ text:String)->Bool {
        text.utf8.count<=720 && text.count<=180 && text.rangeOfCharacter(from:.controlCharacters)==nil &&
        text.rangeOfCharacter(from:.newlines)==nil
    }
    private static func supported(_ issue:NegativeIssue)->Bool {
        let text=issue.evidence
        guard codes.contains(issue.code),plain(text),text.count>=2,
              text.rangeOfCharacter(from:.letters) != nil,!text.contains("::"),!text.contains("://"),
              !text.contains("<"),!text.contains(">") else { return false }
        let key=fold(text)
        return key != fold(issue.code) && !["无缺陷","不确定","未见异常","正常","未知","none","unknown","no defects","n a"].contains(key)
    }
    static func decode(_ raw:Any?)->[NegativeIssue] {
        guard let rows=raw as? [Any] else { return [] }
        var issues=[NegativeIssue](),seen=Set<String>()
        for case let item as [String:Any] in rows.prefix(16) {
            guard let code=item["code"] as? String,let note=item["evidence"] as? String else { continue }
            let issue=NegativeIssue(code:code,evidence:note.trimmingCharacters(in:.whitespacesAndNewlines))
            if supported(issue),seen.insert(code).inserted { issues.append(issue) }
            if issues.count==4 { break }
        }
        return issues
    }

    private static func valid(_ rule:NegativeRule)->Bool {
        rule.tag.utf8.count<=64 && rule.tag.range(of:#"^[A-Za-z0-9][A-Za-z0-9 _'-]*$"#,options:.regularExpression) != nil &&
        rule.tag.rangeOfCharacter(from:.letters) != nil && rule.tag==rule.tag.trimmingCharacters(in:.whitespacesAndNewlines) &&
        !["break","and"].contains(fold(rule.tag)) && (0.5...1.8).contains(rule.weight) &&
        plain(rule.reason) && (rule.issue.map { codes.contains($0) } ?? true)
    }
    static func validate(_ profile:NegativeProfile)throws {
        guard (1...3).contains(profile.maxTests),profile.rules.count<=64 else {
            throw StudioError("每轮可设置 1 至 3 次对照，负面词最多 64 条")
        }
        var ids=Set<UUID>(),tags=Set<String>()
        for row in profile.rules {
            guard valid(row) else {
                throw StudioError("检查负面词和触发条件。每条填写单个英文标签，最长 64 字符，权重 0.50 至 1.80，原因限单行 180 字")
            }
            guard ids.insert(row.id).inserted,tags.insert(fold(row.tag)).inserted else {
                throw StudioError("负面词重复或编号冲突 · "+row.tag)
            }
        }
    }
    static func formatted(_ rule:NegativeRule)->String {
        guard valid(rule) else { return "" }
        let value=String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),rule.weight)
        return value=="1.00" ? rule.tag:value+"::"+rule.tag+"::"
    }

    // Normalize a read-only copy for matching, retaining word boundaries. Never
    // split/rebuild an existing formula or move a tag into a weighted group.
    private static func fold(_ value:String)->String {
        let words=value.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator:" ")
        switch words {
        case "line art":return "lineart"
        case "low res","low resolution":return "lowres"
        case "photo realistic":return "photorealistic"
        case "jpg artifacts":return "jpeg artifacts"
        default:return words
        }
    }
    private static let aliases:[String:[String]] = [
        "lowres":["low res","low resolution","pixel art","pixelated"],
        "jpeg artifacts":["jpeg compression","glitch art"],
        "blurry":["blur","bokeh","depth of field","soft focus","motion blur"],
        "text":["typography","lettering","subtitle","speech bubble"],
        "extra fingers":["six fingers","polydactyly"],
        "missing fingers":["amputee","four fingers"],
        "extra limbs":["multiple arms","multiple legs","extra arms","extra legs","four arms","six arms"],
        "lineart":["line art","linework","sketch","outline","ink drawing","monochrome","manga"],
        "photorealistic":["photo realistic","realistic","realism","photorealism","photo","photograph"],
        "3d":["three dimensional","cgi","render"],
        "flat color":["flat colors","flat shading","cel shading"],
        "high contrast":["chiaroscuro","dramatic lighting","strong contrast"],
        "overexposure":["overexposed","high key","bloom","lens flare"],
        "oversaturated":["oversaturation","saturated colors","vibrant colors","vivid colors","neon"],
        "harsh shadows":["heavy shadows","deep shadows","hard shadows","high contrast","chiaroscuro","low key"],
        "plastic skin":["doll","figurine","mannequin","plastic","synthetic skin"],
        "shiny clothes":["glossy fabric","latex","satin","metallic clothing","patent leather"],
        "duplicate":["twins","clone","clones","reflection","mirror","multiple views","character sheet"],
        "cluttered background":["busy background","detailed background","messy room"],
        "crowded composition":["crowd","group shot","ensemble"]
    ]
    struct Terms {
        private let words:String
        init(_ input:String) {
            let unweighted=input.replacingOccurrences(of:#"(?<![\p{L}\p{N}_.])[-+]?(?:\d+(?:\.\d*)?|\.\d+)\s*[:：]{2}|[:：]\s*[-+.\d]+(?=\s*\))"#,
                                                      with:" ",options:.regularExpression)
            let parts=unweighted.components(separatedBy:CharacterSet(charactersIn:",，;；\n|"))
            let tags=parts.map { NegativeEngine.fold($0) }.filter { !$0.hasPrefix("artist ") }
            words=" "+tags.joined(separator:" | ")+" "
        }
        func contains(_ term:String)->Bool { words.contains(" "+term+" ") }
        func excludes(_ tag:String)->Bool {
            let key=NegativeEngine.fold(tag)
            if contains(key) { return true }
            if NegativeEngine.aliases[key]?.contains(where:contains)==true { return true }
            if contains("no humans") || contains("still life") || contains("no people") {
                return key=="plastic skin" || key=="duplicate" ||
                    NegativeEngine.defaults.contains { $0.group == .anatomy && $0.tag==key }
            }
            return false
        }
        func blocks(_ rule:NegativeRule)->Bool {
            if excludes(rule.tag) { return true }
            guard let code=rule.issue,let source=NegativeEngine.defaults.first(where:{$0.issue==code}) else { return false }
            return source.tag != rule.tag && excludes(source.tag)
        }
    }
    static func conflicts(_ tag:String,positive:String)->Bool { Terms(positive).excludes(tag) }
    static func baseRules(profile:NegativeProfile,positive:String)->[NegativeRule] {
        guard profile.enabled,(try? validate(profile)) != nil else { return [] }
        let terms=Terms(positive)
        return profile.rules.filter { $0.enabled && ($0.issue==nil || $0.locked) && !terms.blocks($0) }
    }
    static func baseline(profile:NegativeProfile,positive:String)->String {
        guard profile.enabled else { return "watermark, signature, jpeg artifacts" }
        return baseRules(profile:profile,positive:positive).map(formatted).joined(separator:", ")
    }
    static func candidates(for issues:[NegativeIssue],profile:NegativeProfile,positive:String,existing:String)->[NegativeRule] {
        guard profile.enabled,profile.autoTune,!issues.isEmpty,(try? validate(profile)) != nil,
              existing.isEmpty || FormulaSyntax(existing).balanced else { return [] }
        let terms=Terms(positive),prior=Terms(existing)
        var rows=[NegativeRule](),seen=Set<String>()
        for issue in issues.prefix(4) where supported(issue) && seen.insert(issue.code).inserted {
            for row in profile.rules where row.issue==issue.code && row.enabled && !row.locked {
                if !terms.blocks(row) && !prior.contains(fold(row.tag)) { rows.append(row) }
            }
        }
        return rows
    }
    static func appending(rule:NegativeRule,to old:String)->String {
        guard rule.enabled,valid(rule),old.isEmpty || FormulaSyntax(old).balanced,
              !Terms(old).contains(fold(rule.tag)) else { return old }
        let clean=old.trimmingCharacters(in:.whitespacesAndNewlines)
        return old+(clean.isEmpty || clean.hasSuffix(",") ? "":", ")+formatted(rule)
    }
}

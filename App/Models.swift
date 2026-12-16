import Foundation

struct StudioError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Settings: Codable, Equatable {
    var apiBase = "https://api.openai.com/v1"
    var model = ""
    var naiBase = "https://image.novelai.net"
    static let full5 = "nai-diffusion-5-full"
    static let atlas = "https://novelai.quicktagcloud.com/"
    var naiLabel: String {
        switch naiModel {
        case Settings.full5: return "V5 Full"
        case "nai-diffusion-4-5-full": return "V4.5 Full"
        case "nai-diffusion-4-5-curated": return "V4.5 Curated"
        case "nai-diffusion-4-full": return "V4 Full"
        case "nai-diffusion-4-curated-preview": return "V4 Curated Preview"
        default: return naiModel
        }
    }
    var reviewers: [ReviewProfile]?
    var inference: InferenceConnection?
    var inferenceTop: Int?
    var inferenceThreshold: Double?
    var useModelCache: Bool?
    var parallelAnalysis: Bool?
    var visualAPI: ReviewProfile?
    var danbooru: DanPreferences?
    var visualChoice: VisualChoice?
    var automaticParameters: Bool?
    var naiModel = Settings.full5
    var codexURL = Settings.atlas
    mutating func migrateFromV1() {
        if URL(string: codexURL)?.host?.lowercased() == "tags.gallery" { codexURL = Self.atlas }
        if naiModel == "nai-diffusion-4-5-full" { naiModel = Self.full5 }
    }
    var evolution: EvolutionOptions?
    var labLimit:Int?
    var negativeProfile:NegativeProfile?
    var benchMode:BenchMode?
    var maxRounds = 0
    var maxImages = -1
    var maxTokens = 0
    var useHuaPi:Bool?
    var outputPolicy41:Bool?
    var previousTokenLimit:Int?
    var reproduction:Reproduction?
    var styleFirst:Bool?
    var autonomous:Bool?
    var directorAtlas:Bool?
    var directorCanSearch:Bool { AtlasRoute.allowed(self) && directorAtlas != false }
    var tokenField = "max_tokens"
    var sendParallelToolParameter = false
    var fixedOutputSize: Bool?
    var followAspect:Bool?
    var width = 1024
    var height = 1536
    var steps = 23
    var cfgRescale: Double?
    var scale = 7.0
    var sampler = "k_euler_ancestral"
    var noiseSchedule: String?
    var seed: UInt32 = 42
    var systemAddition = ""
    // With the official service each generation is manually initiated.
    // An automation-capable third-party gateway can enable automatic tests.
    var automatedTests = false
}

struct ArtistRecord: Codable, Identifiable {
    var id = UUID()
    var tag: String
    var source: String
    var evidence: String
    var note: String
    var createdAt = Date()
}

struct ArtistWeight: Codable, Identifiable {
    var id: UUID
    var weight: Double
    var source: String? = nil
    var locked: Bool? = nil
    var role:String? = nil
    var outputTag:String? = nil
}

struct Recipe: Codable, Identifiable {
    var id = UUID()
    var name: String
    var artists: [ArtistWeight]
    var scene: String
    var style: String
    var negative: String
    var analysis: String
    var parameters: GenerationParameters?
    var targetImageModel: String?
    var styleEvidence: StyleEvidence?
    var originalPage: String? = nil
    var formula:StyleFormula?
    // Parallel to the current top-level fields. A negative value denotes an
    // insertion or replacement that is not part of the original permission.
    var formulaSlots:[Int]?
    var approval:String?
    var access:FormulaAccess?
    var parentID: UUID? = nil
    var createdAt = Date()
}

extension Recipe {
    func withSceneTags(_ tags: String) -> Recipe {
        var copy = separatingLegacyStyle
        copy.scene = SubjectTags.plain(tags)
        return copy
    }
}

struct GenerationParameters: Codable, Equatable {
    var width: Int
    var height: Int
    var steps: Int
    var scale: Double
    var sampler: String
    var seed: UInt32
    var rescale: Double? = nil
    var noiseSchedule: String? = nil
    static let samplers = ["k_euler_ancestral", "k_euler", "k_dpmpp_2m", "k_dpmpp_sde", "k_dpmpp_2m_sde", "k_dpmpp_2s_ancestral"]
    static let defaultNoise = "karras"
    static let noiseSchedules = ["karras", "native", "exponential", "polyexponential"]

    // Store effective defaults so a later change in the settings pane cannot
    // change the saved trial, including on a second-seed confirmation.
    static func snapshot(_ s: Settings) -> Self {
        Self(width:s.width,height:s.height,steps:s.steps,scale:s.scale,sampler:s.sampler,
             seed:s.seed,rescale:s.cfgRescale ?? 0,noiseSchedule:s.noiseSchedule ?? defaultNoise)
    }

    func applying(to base: Settings) throws -> Settings {
        guard Self.samplers.contains(sampler) else { throw StudioError("采样器不支持") }
        var value = base
        value.width = width
        value.height = height
        value.steps = steps
        value.scale = scale
        value.cfgRescale = rescale ?? base.cfgRescale
        value.sampler = sampler
        value.noiseSchedule = noiseSchedule ?? base.noiseSchedule
        value.seed = seed
        _ = try NAIRequest.payload(prompt: "validation", negative: "", settings: value)
        return value
    }
    var summary: String {
        let adjustment = rescale.map { " · Rescale " + String($0) } ?? ""
        return "\(width) × \(height) · \(steps) 步 · CFG \(scale)\(adjustment) · \(sampler) · \(noiseSchedule ?? Self.defaultNoise) · seed \(seed)"
    }
}

struct TestImage: Codable, Identifiable {
    var id = UUID()
    var file: String
    var recipe: Recipe
    var prompt: String
    var negative: String
    var seed: UInt32
    var settings: Settings
    var trial:TrialResult?
    var review = ""
    var serverReview: String? = nil
    var visualLesson: VisualLesson?
    var fusionReview:FusionReview?
    var comparisonKey:String?
    var proofReference:String?
    var excludeFromLearning:Bool?
    var qualityHold: String?
    var qualityChecked: Bool?
    var usableForAnalysis: Bool { qualityChecked == true && qualityHold == nil }
    var visualStatus: String?
    var comparison: InferenceClient.Comparison?
    var origin: LearningOrigin?
    var snapshot: LearningShot?
    var styleTags: [String]?
    var learningIssue: String?
    var createdAt = Date()
}

struct RunLog: Codable, Identifiable {
    var id = UUID()
    var time = Date()
    var kind: String
    var text: String
}

// One receipt per submission attempt. Old awaitingResponse records remain
// unresolved after migration. Never infer delivery from age or connectivity.
struct GenerationReceipt: Codable, Identifiable {
    enum Status: String, Codable { case awaitingResponse, delivered, notSubmitted, rejected }
    var id=UUID()
    let job:UUID
    let digest:String
    var status:Status = .awaitingResponse
    var image:UUID?
    var failureCode:Int?
    var createdAt=Date()
}

struct SavedState: Codable {
    var artists: [ArtistRecord] = []
    var recipes: [Recipe] = []
    var images: [TestImage] = []
    var logs: [RunLog] = []
    var assessments: [StyleMatch]?
    var studies:[ArtistStudy]?
    var creatorDraft:CreatorDraft?
    var lab:LabRun?
    var parkedLabs:[String:LabRun]?
    var localTrials:[TrialMemory]?
    var formulaEffects:[FormulaEffect]?
    var negativeEffects:[NegativeEffect]?
    var generationReceipts:[GenerationReceipt]?
}

enum PromptBuilder {
    struct Parts {
        var positive:String
        var subject:String
        var negative:String
        var prompt:String { [positive,subject].filter { !$0.isEmpty }.joined(separator:", ") }
    }
    static func build(_ recipe: Recipe, library: [ArtistRecord]) throws -> String {
        try parts(recipe,library:library).prompt
    }
    static func parts(_ source:Recipe,library:[ArtistRecord])throws->Parts {
        let recipe=try source.forSending()
        let weighted=try artistString(recipe,library:library)
        var layers:[String]
        if let formula=recipe.formula {
            try formula.validate(recipe,added:weighted)
            layers=[recipe.style,weighted]
        } else {
            layers=[weighted,recipe.style.trimmingCharacters(in:.whitespacesAndNewlines)]
        }
        var positive=layers.filter { !$0.isEmpty }.joined(separator:", ")
        if !recipe.scene.isEmpty && !positive.isEmpty {
            positive += FormulaSyntax.boundary(positive)
        }
        return Parts(positive:positive,subject:recipe.scene,negative:recipe.negative)
    }
    static func artistString(_ recipe: Recipe, library: [ArtistRecord]) throws -> String {
        var ids = Set<UUID>()
        var keys=Set<String>()
        let weighted = try recipe.artists.map { item -> String in
            guard ids.insert(item.id).inserted else { throw StudioError("同一画师重复加入") }
            guard item.weight.isFinite, (0.05...5).contains(item.weight) else {
                throw StudioError("画师权重应在 0.05–5 之间")
            }
            guard let record = library.first(where: { $0.id == item.id }) else {
                throw StudioError("找不到画师来源，请先提取或导入")
            }
            let bare = record.tag.lowercased().hasPrefix("artist:") ? String(record.tag.dropFirst(7)) : record.tag
            let name:String
            if let tag=item.outputTag {
                guard let canonical=FusionNames.clean(tag) else { throw StudioError("画师输出标签无效") }
                name=tag.contains(" ") ? PromptBuilder.artistKey(canonical) : String(canonical.dropFirst(7))
            } else { name=bare.trimmingCharacters(in:.whitespacesAndNewlines) }
            guard keys.insert(artistKey(name)).inserted else { throw StudioError("同一画师或别名重复加入") }
            guard !name.isEmpty else { throw StudioError("画师名称为空") }
            return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), item.weight)
                + "::artist:" + name + "::"
        }
        return weighted.joined(separator: ", ")
    }

    static func artistKey(_ tag: String) -> String {
        let clean = tag.lowercased().replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = clean.hasPrefix("artist:") ? String(clean.dropFirst(7)) : clean
        return bare.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func validTag(_ input: String) throws -> String {
        let tag = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artistKey(tag).isEmpty, tag.count <= 120, !tag.contains("::"),
              tag.rangeOfCharacter(from: .newlines) == nil,
              !tag.contains(","), !tag.contains("{"), !tag.contains("}") else {
            throw StudioError("提取的画师标签格式无效")
        }
        return tag
    }
}

enum NAIRequest {
    static func payload(prompt: String, negative: String, settings s: Settings) throws -> [String: Any] {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StudioError("请先组装正面提示词")
        }
        guard s.width >= 64, s.height >= 64, s.width <= 2048, s.height <= 2048,
              s.width % 64 == 0, s.height % 64 == 0,
              (1...50).contains(s.steps), s.scale.isFinite, (0...10).contains(s.scale) else {
            throw StudioError("尺寸须为 64 的倍数且不超过 2048；步数 1–50；CFG 0–10")
        }
        guard (0.0...1.0).contains(s.cfgRescale ?? 0) else { throw StudioError("CFG Rescale 须在 0 至 1 之间") }
        let schedule = s.noiseSchedule ?? GenerationParameters.defaultNoise
        guard GenerationParameters.samplers.contains(s.sampler),
              GenerationParameters.noiseSchedules.contains(schedule) else {
            throw StudioError("采样器或噪声调度不支持")
        }
        let v5 = s.naiModel == Settings.full5
        guard v5 || s.naiModel.hasPrefix("nai-diffusion-4") else {
            throw StudioError("请选择 V5 Full、V4.5 或 V4")
        }
        let positive: [String: Any] = [
            "caption": ["base_caption": prompt, "char_captions": []] as [String: Any],
            "use_coords": false, "use_order": true
        ]
        let negativeV4: [String: Any] = [
            "caption": ["base_caption": negative, "char_captions": []] as [String: Any],
            "legacy_uc": false
        ]
        return [
            "input": prompt, "model": s.naiModel, "action": "generate",
            "parameters": [
                "params_version": v5 ? 4 : 3, "width": s.width, "height": s.height,
                "scale": s.scale, "sampler": s.sampler, "steps": s.steps,
                "seed": s.seed, "n_samples": 1, "negative_prompt": negative,
                "qualityToggle": false, "ucPreset": 0,
                "dynamic_thresholding": false, "noise_schedule": schedule,
                "legacy": false, "legacy_v3_extend": false, "cfg_rescale": s.cfgRescale ?? 0.0,
                "v4_prompt": positive, "v4_negative_prompt": negativeV4
            ] as [String: Any]
        ]
    }
}

enum APIURL {
    static func endpoint(_ base: String, path: String) throws -> URL {
        guard var u = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
              u.scheme == "https", u.host != nil, u.user == nil, u.password == nil,
              u.query == nil, u.fragment == nil else {
            throw StudioError("API 地址须为 HTTPS，且不含查询参数或账号密码")
        }
        let clean = u.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var suffix = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if suffix == "ai/generate-image" {
            if clean == suffix || clean.hasSuffix("/" + suffix) { suffix = "" }
            else if clean == "ai" || clean.hasSuffix("/ai") { suffix = "generate-image" }
        }
        u.path = "/" + [clean, suffix]
            .filter { !$0.isEmpty }.joined(separator: "/")
        guard let result = u.url else { throw StudioError("API 地址无效") }
        return result
    }
}

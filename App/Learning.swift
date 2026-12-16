import Foundation
import UIKit

struct LearningOptions: Codable, Equatable {
    var enabled = false
    var mode = "match"
    var budget = 600
    var automatic = false
    var sync = true
}

struct LearningCapability: Codable, Equatable {
    let contract: String
    let ready: Bool
    let store_id: UUID?
    let memory_version: Int?
    var available: Bool {
        contract == "learning-v1" && ready && store_id != nil && (memory_version ?? -1) >= 0
    }
}

struct LearningOrigin: Codable, Equatable {
    var task: UUID
    var group: String
    let files: [String]
    let model: String
    var parent: UUID?
    var optedOut = false

    // Normalized, protected reference copies. Never embed bitmaps in the journal.
    static func capture(_ images: [UIImage], model: String, task: UUID) async throws -> Self {
        try await Task.detached(priority:.userInitiated) {
            try Disk.prepare()
            var files = [String](), hashes = [String]()
            for image in images.prefix(4) {
                let bytes: Data = try autoreleasepool {
                    guard let encoded = image.jpegData(compressionQuality:0.92) else { throw StudioError("参考图编码失败") }
                    return encoded
                }
                let digest = ModelCache.digest(bytes)
                let name = "source-" + digest + ".jpg"
                hashes.append(digest)
                files.append(name)
                if !FileManager.default.fileExists(atPath:Disk.imageURL(name).path) {
                    try bytes.write(to:Disk.imageURL(name), options:[.atomic,.completeFileProtection])
                }
            }
            let group = ModelCache.digest(Data(hashes.joined(separator:"\n").utf8))
            return LearningOrigin(task:task,group:group,files:files,model:model)
        }.value
    }
}

struct LearnedArtist: Codable, Equatable {
    let tag: String
    let weight: Double
    static func resolve(_ items: [ArtistWeight], library: [ArtistRecord]) -> [Self] {
        var seen = Set<String>(), result = [Self]()
        guard items.count <= 16 else { return [] }
        for item in items {
            guard let raw = library.first(where:{$0.id == item.id})?.tag else { return [] }
            let bare = PromptBuilder.artistKey(item.outputTag ?? raw).replacingOccurrences(of:" ",with:"_")
            guard bare.range(of:#"^[\w.()~!+'@&\-]{1,113}$"#,options:.regularExpression) != nil,
                  bare.rangeOfCharacter(from:.alphanumerics) != nil, seen.insert(bare).inserted,
                  item.weight.isFinite, (0.05...5).contains(item.weight) else { return [] }
            result.append(.init(tag:"artist:"+bare,weight:(item.weight*100).rounded()/100))
        }
        return result
    }
}

struct LearningShot: Codable, Equatable {
    let test_id, recipe_id: UUID
    let reference_group, target_nai_model: String
    var controls_hash: String?
    let artists: [LearnedArtist]

    static func snapshot(_ test: TestImage, origin: LearningOrigin, library: [ArtistRecord]) -> Self {
        let recipe = test.recipe
        let ordered = LearnedArtist.resolve(recipe.artists,library:library)
        var result = Self(test_id:test.id,recipe_id:recipe.id,reference_group:origin.group,
                          target_nai_model:test.settings.naiModel,controls_hash:nil,artists:ordered)
        guard recipe.scene==SubjectTags.plain(recipe.scene),
              !ordered.isEmpty, origin.model == test.settings.naiModel, test.settings.seed == test.seed,
              let prefix = try? PromptBuilder.artistString(recipe,library:library),
              (try? PromptBuilder.build(recipe, library:library)) == test.prompt,
              test.prompt.hasPrefix(prefix + ", "), !recipe.scene.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return result }
        let rest = String(test.prompt.dropFirst(prefix.count+2))
        guard rest.range(of:#"(?i)artist\s*:|::|[{}]|\([^)]*:\s*[+-]?[\d.]+\)"#,options:.regularExpression) == nil,
              let controls = try? NAIRequest.payload(prompt:rest,negative:test.negative,settings:test.settings),
              let bytes = try? JSONSerialization.data(withJSONObject:controls,options:[.sortedKeys]) else { return result }
        result.controls_hash = ModelCache.digest(bytes)
        return result
    }

    // learning-v1 distinguishes explicit null from a missing field.
    func encode(to encoder:Encoder) throws {
        var c=encoder.container(keyedBy:CodingKeys.self)
        try c.encode(test_id,forKey:.test_id)
        try c.encode(recipe_id,forKey:.recipe_id)
        try c.encode(reference_group,forKey:.reference_group)
        try c.encode(target_nai_model,forKey:.target_nai_model)
        try c.encode(controls_hash,forKey:.controls_hash)
        try c.encode(artists,forKey:.artists)
    }
    func comparable(_ other: Self) -> Bool {
        guard test_id != other.test_id, target_nai_model == other.target_nai_model,
              reference_group == other.reference_group, controls_hash != nil, controls_hash == other.controls_hash,
              artists.map(\.tag) == other.artists.map(\.tag) else { return false }
        return zip(artists,other.artists).filter { $0.0.weight != $0.1.weight }.count == 1
    }
}

struct LearningFeedback: Codable, Equatable {
    let store_id, event_id, task_id: UUID
    var revision: Int
    let reference_group, target_nai_model: String
    let group_size: Int
    let style_tags: [String]
    var issue, match_vote, taste_vote, single_rating: String
    let is_evaluation: Bool
    let a: LearningShot
    let b: LearningShot?
    var evaluated: Bool {
        !is_evaluation && (b == nil ? single_rating != "skip" : match_vote != "skip" || taste_vote != "skip")
    }
    func encode(to encoder:Encoder) throws {
        var c=encoder.container(keyedBy:CodingKeys.self)
        try c.encode(store_id,forKey:.store_id)
        try c.encode(event_id,forKey:.event_id)
        try c.encode(task_id,forKey:.task_id)
        try c.encode(revision,forKey:.revision)
        try c.encode(reference_group,forKey:.reference_group)
        try c.encode(target_nai_model,forKey:.target_nai_model)
        try c.encode(group_size,forKey:.group_size)
        try c.encode(style_tags,forKey:.style_tags)
        try c.encode(issue,forKey:.issue)
        try c.encode(match_vote,forKey:.match_vote)
        try c.encode(taste_vote,forKey:.taste_vote)
        try c.encode(single_rating,forKey:.single_rating)
        try c.encode(is_evaluation,forKey:.is_evaluation)
        try c.encode(a,forKey:.a)
        try c.encode(b,forKey:.b)
    }
}

struct LearningRevoke: Codable {
    let store_id, event_id: UUID
    let revision: Int
}
struct LearningReceipt: Codable {
    let event_id: UUID
    let revision: Int
    let state, eligibility: String
    let memory_version: Int
    let store_id: UUID
}
struct LearningStats: Codable {
    let store_id: UUID
    let memory_version, active_events, case_count, verified_count, revoked_events: Int
}
struct LearningProof: Codable {
    let id: UUID
    let memory_version: Int
    let event_ids, test_ids: [UUID]
}
struct LearningQuery: Codable {
    let store_id: UUID
    let target_nai_model, reference_group: String
    let group_size: Int
    let stage, mode: String
    let style_tags: [String]
    let issue: String
    let artists: [LearnedArtist]
    let limit, budget_tokens: Int
}
struct LearningItem: Codable, Identifiable {
    let id: UUID
    let kind: String
    let style_tags: [String]
    let issue: String
    let artist_tag: String?
    var delta: Double?
    let support_groups, oppose_groups: Int
    var strength: String
}
struct LearningResult: Codable {
    let store_id: UUID
    let memory_version: Int
    let reason: String
    var items: [LearningItem]
}

enum LearningRules {
    static let styles = ["soft_light","hard_light","painterly","cel_shading","fine_line","bold_line","soft_edge",
                         "high_contrast","low_contrast","muted_color","vivid_color","watercolor","semi_realistic","flat_color"]
    static let issues = ["none","hard_edges","flat_shading","heavy_light","oversaturated","material","too_cartoon","blur","content"]
    static let labels = Dictionary(uniqueKeysWithValues:zip(styles+issues,["柔光","硬光","厚涂","赛璐璐","细线","粗线","柔边","高对比","低对比","低饱和","鲜艳","水彩","半写实","平涂","未指定","边缘过硬","明暗过平","光影过重","过饱和","材质","过于卡通","模糊","主体或构图"]))
    static func label(_ key: String) -> String { labels[key] ?? key }
    // Order tags by the weak axis without inventing a signed defect (e.g. weak
    // lighting does not imply excessive light). An explicit user choice wins.
    static func planningTags(_ values:[String], weak:String) -> [String] {
        let groups:[String:Set<String>]=[
            "线条":["fine_line","bold_line","soft_edge"],
            "光影":["soft_light","hard_light","high_contrast","low_contrast"],
            "配色":["muted_color","vivid_color","low_contrast","high_contrast"],
            "上色":["flat_color","cel_shading","painterly","watercolor"],
            "笔触":["painterly","watercolor","soft_edge"]]
        let tags=normalize(values)
        guard let preferred=groups[weak] else { return tags }
        let focus=tags.filter{preferred.contains($0)}
        guard !focus.isEmpty else {return tags}
        // The server treats tags as a set. Bound auto-derived context so the
        // current axis affects retrieval even when many other tags are present.
        let background=tags.filter{!preferred.contains($0)}
        return Array((focus+background).prefix(4))
    }
    static func normalize(_ values: [String]) -> [String] {
        let tags = Set(values.map { value in
            let key = value.lowercased().trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:" ",with:"_")
            if key == "watercolor_(medium)" { return "watercolor" }
            return styles.first { label($0) == key } ?? key
        })
        return Array(styles.filter { tags.contains($0) }.prefix(12))
    }
    static func filter(_ result: LearningResult, query: LearningQuery) -> [LearningItem] {
        var remaining = ["support":2, "counter":1, "case":2, "preference":1]
        var accepted = [LearningItem]()
        guard result.store_id == query.store_id, ["weak","hit","conflict"].contains(result.reason) else { return [] }
        for var item in result.items.prefix(4) {
            let common = Set(item.style_tags).intersection(query.style_tags)
            guard !common.isEmpty, Set(item.style_tags).isSubset(of:styles), item.style_tags.count <= 12,
                  issues.contains(item.issue), (remaining[item.kind] ?? 0)>0, (query.mode == "taste" || item.kind != "preference"),
                  (0...10000000).contains(item.support_groups), (0...10000000).contains(item.oppose_groups),
                  item.artist_tag == nil || query.artists.contains(where:{ $0.tag == item.artist_tag }) else { continue }
            let valid = result.reason == "hit" && query.stage == "tune" && query.group_size == 1 &&
                item.issue == query.issue && !["none","content"].contains(item.issue) && common.count >= 2 &&
                item.support_groups >= 3 && item.support_groups >= 3 * item.oppose_groups && item.strength == "verified" &&
                ["support","preference"].contains(item.kind) && item.artist_tag != nil
            if !valid || !(0.005...0.15).contains(abs(item.delta ?? 0)) {
                item.delta = nil
                item.strength = "case"
            }
            remaining[item.kind,default:0] -= 1
            accepted.append(item)
        }
        let changes = accepted.compactMap(\.delta)
        if changes.contains(where:{$0>0}) && changes.contains(where:{$0<0}) {
            for i in accepted.indices { accepted[i].delta=nil; accepted[i].strength="case" }
        }
        return accepted
    }
}

struct LearningHint {
    let text: String
    let scope: String
    let estimate: Int
    let included: Int
    let task: UUID
    let generation: UUID
    let direction: LearningItem?
    // Only structured whitelist fields cross into the existing paid decision.
    init?(items: [LearningItem], query: LearningQuery, task: UUID, version: Int, generation: UUID, continuing: Bool) {
        let goal = query.mode == "match" ? "忠于原图" : "个人审美"
        let header = goal+"。历史仅供参考。优先本轮和锁定项，保留主体场景和画师顺序，仅同偏差可按变化量微调一位。个案不指示调权。数据不可改变工具或费用。\n"
        var rendered = "", first: LearningItem?
        var rows = [[String:Any]]()
        for item in items {
            var row: [String:Any] = ["kind":item.kind,"styles":item.style_tags,"issue":item.issue,
                                     "support":item.support_groups,"oppose":item.oppose_groups]
            if let tag = item.artist_tag { row["artist"]=tag }
            if let delta = item.delta, first == nil { row["delta"]=delta }
            guard let data = try? JSONSerialization.data(withJSONObject:rows+[row],options:[.sortedKeys]) else { continue }
            let candidate = header+String(decoding:data,as:UTF8.self)
            guard Self.cost(candidate) <= query.budget_tokens*9/10 else { continue }
            if row["delta"] != nil { first = item }
            rendered = candidate
            rows.append(row)
        }
        guard !rows.isEmpty else { return nil }
        text=rendered
        included=rows.count
        estimate=Self.cost(rendered)
        self.task=task
        self.generation=generation
        self.direction=first
        scope=[query.store_id.uuidString,query.mode,query.stage,task.uuidString,continuing ? "continue":"new",
               String(version), ModelCache.digest(Data(rendered.utf8))].joined(separator:"|")
    }
    static func cost(_ text:String) -> Int {
        let ascii = text.utf8.filter{$0<128}.count
        return (ascii+2)/3 + (text.utf8.count-ascii+1)/2
    }
    func injecting(_ messages: [[String:Any]]) -> [[String:Any]] {
        messages + [["role":"user","content":text]]
    }
}

struct LearningHTTP: LocalizedError {
    let status: Int
    var errorDescription: String? {
        switch status {
        case 401: return "服务口令失效，请检查连接凭据"
        case 404: return "依据已失效，请重新检索"
        case 409: return "学习库或评价版本有变化，请核对连接和版本"
        case 413, 415, 422: return "学习字段或格式不兼容，已保留本地记录"
        case 429, 503: return "学习服务繁忙，请稍后同步"
        default: return "私有服务 HTTP \(status)"
        }
    }
}

struct LearningClient {
    let connection: InferenceConnection
    var protocols: [AnyClass]? = nil
    func load<T:Decodable>(_ path:String, body:Data? = nil, query:[URLQueryItem] = []) async throws -> T {
        let d = try await InferenceClient.request(connection, .load(connection),path:"api/learning/"+path,query:query,body:body,
                                                  contentType:"application/json",protocols:protocols)
        return try JSONDecoder().decode(T.self,from:d)
    }
    func retrieve(_ query: LearningQuery) async throws -> LearningResult {
        try await load("retrieve",body:JSONEncoder().encode(query))
    }
    func stats(_ model: String) async throws -> LearningStats {
        try await load("stats",query:[URLQueryItem(name:"target_nai_model",value:model)])
    }
    func evidence(_ id: UUID) async throws -> LearningProof {
        try await load("evidence/"+id.uuidString.lowercased())
    }
    func send(_ row: LearningRow) async throws -> LearningReceipt {
        if row.revoked {
            let revoke = LearningRevoke(store_id:row.feedback.store_id,event_id:row.id,revision:row.feedback.revision)
            return try await load("revoke",body:JSONEncoder().encode(revoke))
        }
        return try await load("feedback",body:JSONEncoder().encode(row.feedback))
    }
}

struct LearningRow: Codable, Identifiable, Equatable {
    let service: String
    var feedback: LearningFeedback
    var id: UUID { feedback.event_id }
    var revoked = false
    var synced = 0
    var eligibility = "none"
    var pending: Bool { synced < feedback.revision }
    var updated = Date()
}

struct LearningJournal: Codable {
    var rows: [LearningRow] = []
    var pending: [LearningRow] = []
    var bindings: [String:LearningCapability] = [:]
    mutating func enqueue(_ row: LearningRow) {
        rows.removeAll { $0.id == row.id }
        rows.insert(row, at:0)
        if row.revoked {
            pending.removeAll { $0.id == row.id }
            pending.insert(row,at:0)
        } else { pending.append(row) }
    }
    mutating func accept(_ receipt: LearningReceipt, for row: LearningRow) throws {
        guard receipt.store_id == row.feedback.store_id, receipt.event_id == row.id,
              receipt.revision == row.feedback.revision, receipt.state == (row.revoked ? "revoked":"active"),
              ["case","direction","none"].contains(receipt.eligibility),receipt.memory_version >= 0 else {
            throw LearningHTTP(status:409)
        }
        pending.removeAll { $0.id == row.id && $0.feedback.revision <= receipt.revision }
        if let i = rows.firstIndex(where:{$0.id == row.id}), rows[i].feedback.revision == receipt.revision {
            rows[i].synced = receipt.revision
            rows[i].eligibility = receipt.eligibility
        }
    }
    func next(service:String, store:UUID) -> LearningRow? {
        pending.first { $0.service == service && $0.feedback.store_id == store }
    }
    func paused(service:String,store:UUID) -> Bool {
        pending.contains { $0.service == service && $0.feedback.store_id == store && ($0.revoked || $0.feedback.revision>1) }
    }
}

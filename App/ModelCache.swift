import Foundation
import CryptoKit

enum ModelCacheUse: Equatable {
    case opinion, sceneTags, searchPlan
    case atlasSelection(Int)
    var rawValue:String {
        switch self {
        case .opinion:return "opinion"
        case .sceneTags:return "sceneTags"
        case .searchPlan:return "searchPlan"
        case .atlasSelection(let count):return "atlas-picks-v1-"+String(count)
        }
    }

    func reusablePart(of message: [String: Any]) -> [String: Any]? {
        guard message["refusal"] as? String == nil else { return nil }
        let calls = message["tool_calls"] as? [[String: Any]] ?? []
        if case .atlasSelection(let count)=self {
            guard calls.isEmpty,let text=message["content"] as? String,
                  AtlasDecision.decode(text,count:count).valid else {return nil}
            return ["role":"assistant","content":text]
        }
        if self == .opinion {
            guard calls.isEmpty, let text = message["content"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return ["role": "assistant", "content": text]
        }
        guard !calls.isEmpty else { return nil }
        var result: [[String: Any]] = []
        for call in calls {
            guard let id = call["id"] as? String, !id.isEmpty,
                  let function = call["function"] as? [String: Any], let name = function["name"] as? String,
                  let args = function["arguments"] as? String,
                  let object = (try? JSONSerialization.jsonObject(with: Data(args.utf8))) as? [String: Any] else { return nil }
            switch self {
            case .sceneTags:
                guard calls.count == 1, name == "apply_scene_tags", let tags = object["tags"] as? [String],
                      (try? Self.cleanTags(tags)) != nil else { return nil }
            case .searchPlan:
                switch name {
                case "open_url": guard let target = object["url"] as? String, !target.isEmpty else { return nil }
                case "read_page", "find_artists", "search_nai_catalog": break
                default: return nil
                }
            case .opinion,.atlasSelection(_): return nil
            }
            result.append(["id": id, "type": "function", "function": ["name": name, "arguments": args]])
        }
        return ["role": "assistant", "content": message["content"] ?? NSNull(), "tool_calls": result]
    }

    static func cleanTags(_ tags: [String]) throws -> String {
        let clean = tags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !clean.isEmpty, clean.allSatisfy({ !$0.lowercased().contains("artist:") }),
              clean.joined().count <= 8000 else { throw StudioError("模型返回的画面 TAG 无效") }
        return try SubjectTags.required(clean.joined(separator: ", "))
    }
}

actor ModelCache {
    static let shared = ModelCache(file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("WujieModelCache-v1.json"))
    struct Entry: Codable {
        let data: Data
        let created: Date
        var used: Date
    }
    struct Lookup { let data: Data?; let generation: Int }
    struct Stats { let hits: Int; let misses: Int; let entries: Int }
    private let file: URL
    private var items: [String: Entry] = [:]
    private var loaded = false
    private var generation = 0
    private var hits = 0
    private var misses = 0
    private let ttl: TimeInterval = 7 * 86400

    init(file: URL) { self.file = file }

    nonisolated static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: file), let values = try? JSONDecoder().decode([String: Entry].self, from: data) {
            items = values.filter { Date().timeIntervalSince($0.value.created) < ttl }
        }
    }
    func lookup(_ key: String) -> Lookup {
        load()
        let now = Date()
        if var item = items[key], now.timeIntervalSince(item.created) < ttl {
            hits += 1
            item.used = now
            items[key] = item
            return Lookup(data: item.data, generation: generation)
        }
        misses += 1
        items.removeValue(forKey: key)
        return Lookup(data: nil, generation: generation)
    }
    func save(_ data: Data, key: String, generation token: Int) {
        guard generation == token, data.count <= 65536 else { return }
        let now = Date()
        items = items.filter { now.timeIntervalSince($0.value.created) < ttl }
        items[key] = Entry(data: data, created: now, used: now)
        var size = items.values.reduce(0) { $0 + $1.data.count }
        for (oldKey, item) in items.sorted(by: { $0.value.used < $1.value.used }) {
            if items.count <= 128 && size <= 2 * 1024 * 1024 { break }
            items.removeValue(forKey: oldKey)
            size -= item.data.count
        }
        if let encoded = try? JSONEncoder().encode(items) {
            try? encoded.write(to: file, options: [.atomic, .completeFileProtection])
        }
    }
    func stats() -> Stats {
        load()
        return Stats(hits: hits, misses: misses, entries: items.count)
    }
    func clear() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        generation += 1
        loaded = true
        items = [:]
        hits = 0
        misses = 0
    }
}

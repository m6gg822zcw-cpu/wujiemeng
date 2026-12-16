import Foundation
import CryptoKit
import UIKit

struct InferenceConnection: Codable, Equatable {
    enum Route: String, Codable, CaseIterable { case ssh, https }
    var route: Route = .ssh
    var host = ""
    var port = 22
    var user = "wujie-tunnel"
    var fingerprint = ""
    var origin = ""
    var automatic = false
    var learning: LearningOptions?
    var preferences: LearningOptions { learning ?? LearningOptions() }
    var preferVLM: Bool? = nil
    var compareTests: Bool? = nil
    var tuneWeights: Bool? = nil
    var compares: Bool { compareTests ?? automatic }
    var tunes: Bool { tuneWeights ?? automatic }

    func checkedURL(_ path: String) throws -> URL {
        guard let c = URLComponents(string: origin.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme == "https", let host = c.host, !host.isEmpty, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil, ["", "/"].contains(c.path), let url = c.url else {
            throw StudioError("请输入 HTTPS 根地址，例如 https://tag.example.com")
        }
        return url.appendingPathComponent(path)
    }

    var credentialSlot: String {
        let address = route == .ssh ? "\(user)@\(host):\(port)/\(fingerprint)" : origin
        let hash = SHA256.hash(data: Data((route.rawValue + "|" + address).utf8))
        return "private-inference." + Data(hash).base64EncodedString()
    }
}

struct InferenceSecrets: Codable {
    var token = ""
    var clientID = ""
    var clientSecret = ""
    static func load(_ c: InferenceConnection) -> Self {
        (try? JSONDecoder().decode(Self.self, from: Data(Keychain.read(c.credentialSlot).utf8))) ?? Self()
    }
    func save(_ c: InferenceConnection) throws {
        try Keychain.write(c.credentialSlot, value: String(decoding: try JSONEncoder().encode(self), as: UTF8.self))
    }
}

struct ServerModel: Decodable, Identifiable {
    let name, source, state: String
    let revision: String?
    let bytes: Int64?
    var input_size: Int? = nil
    var label_count: Int? = nil
    var provider: String? = nil
    var id: String { [source, name, revision ?? ""].joined(separator: "\u{1f}") }

    var statusLabel: String {
        switch state {
        case "ready": return "反推使用中"
        case "loading": return "加载中"
        case "error": return "加载失败"
        case "incomplete": return "缺少标签表"
        default: return "已下载 · 未加载"
        }
    }
}

struct InferenceHealth: Decodable {
    // Treat a malformed optional capability as unavailable without breaking legacy health.
    private struct OptionalCapability: Decodable {
        let value: LearningCapability?
        init(from decoder: Decoder) throws { value = try? LearningCapability(from: decoder) }
    }
    private let capability: OptionalCapability?
    var learning: LearningCapability? { capability?.value }
    enum CodingKeys: String, CodingKey {
        case revision, profile_revision, fusion, models, notices, service, status, model, mirror, detail, api_version
        case capability = "learning"
    }
    let revision: String?
    let profile_revision: String?
    let fusion:FusionCapability?
    let models: [ServerModel]?
    let notices: [String]?
    var inventory: [ServerModel] {
        models ?? [ServerModel(name: model, source: "ONNX", state: status, revision: revision, bytes: nil)]
    }
    let service, status, model, mirror, detail: String
    let api_version: Int
}
// The requested extent, not the number of rows the service happened to
// return, determines cache coverage. This also works with a v1 server.
struct InferenceRequest: Codable, Equatable {
    let service, target, refiner: String
    let top, count, depth: Int
    let threshold: Double

    init(_ connection: InferenceConnection, model: String, top: Int = 10, threshold: Double = 0.35,
         candidateCount: Int, fusionDepth: Int) {
        service = connection.credentialSlot
        target = model
        refiner = connection.preferVLM == true ? "vlm" : "tipo"
        self.top = max(3, min(top, 15))
        self.threshold = min(1, max(0, threshold))
        count = max(3, min(candidateCount, 10))
        depth = max(0, min(fusionDepth, 3))
    }

    func covers(_ need: Self) -> Bool {
        service == need.service && target == need.target && refiner == need.refiner &&
        abs(threshold - need.threshold) < 1e-9 && top == need.top &&
        count >= need.count && depth >= need.depth
    }
}

extension Settings {
    func inferenceRequest(_ cfg: InferenceConnection, primary: Bool = true) -> InferenceRequest {
        InferenceRequest(cfg, model:naiModel, top:inferenceTop ?? 10, threshold:inferenceThreshold ?? 0.35,
                         candidateCount:primary ? candidateCount : 3, fusionDepth:primary ? evo.depth : 0)
    }
}

struct InferenceResult: Codable {
    struct Tag: Codable { let tag, category: String; let score: Double }
    struct Artist: Codable {
        let tag, evidence, source, model_fit: String
        var weight: Double? = nil
        var score: Double? = nil
    }
    struct Pipeline: Codable {
        let mode, scene, prompt, note: String
    }
    var fusion:RegionalReport? = nil
    var pipeline: Pipeline? = nil
    var artist_candidates: [Artist]? = nil
    let model, revision, target_nai_model, request_id: String
    let tags: [Tag]
    let artists: [Artist]
    let cache_hit: Bool
    var draft_eligible: Bool? = nil
    var profile_revision: String? = nil
    var requested: InferenceRequest? = nil

    func covers(_ need: InferenceRequest) -> Bool {
        target_nai_model == need.target && requested?.covers(need) == true
    }

    func matches(_ health: InferenceHealth) -> Bool {
        health.status == "ready" && health.model == model &&
        (health.revision == nil || health.revision == revision) &&
        profile_revision == health.profile_revision
    }

    // A rank is not a weight. Old Camie + Kaloscope servers supplied
    // starter weights even for a flat distribution.
    var weakRanking: Bool {
        if draft_eligible == false { return true }
        guard pipeline != nil else { return false }
        let ranked = artists + Array((artist_candidates ?? []).dropFirst(3).prefix(1))
        let scores = ranked.compactMap(\.score)
        if scores.isEmpty && !artists.contains(where: { $0.source == "Kaloscope 2.0" }) { return false }
        guard artists.count == 3, scores.count == ranked.count, scores[2] >= 0.10,
              scores.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return true }
        return zip(scores, scores.dropFirst()).contains { pair in pair.0 - pair.1 < 0.005 - 1e-9 }
    }

    var maySaveWeightedDraft: Bool {
        pipeline != nil && artists.count == 3 && artists.allSatisfy { $0.score != nil } && !weakRanking
    }

    var displayPipeline: Pipeline? {
        guard let plan = pipeline else { return nil }
        guard !maySaveWeightedDraft else { return plan }
        return Pipeline(mode: plan.mode, scene: plan.scene, prompt: plan.scene,
                        note: "画师分数不足、接近或缺失。只保留主体，请先对照样图。")
    }

    struct Evidence: Encodable {
        let model, revision, target_nai_model: String
        let tags: [Tag]
        let artists: [Artist]
        var pipeline: Pipeline? = nil
    }
    var evidence: Evidence {
        Evidence(model:model, revision:revision, target_nai_model:target_nai_model, tags:tags, artists:weakRanking ? [] : artists, pipeline:displayPipeline)
    }
}

private final class NoInferenceRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum InferenceClient {
    static func health(_ c: InferenceConnection, _ auth: InferenceSecrets, inventory: Bool = false) async throws -> InferenceHealth {
        let query = inventory ? [URLQueryItem(name: "inventory", value: "true")] : []
        let bytes = try await request(c, auth, path: "health", query: query, body: nil)
        let result = try JSONDecoder().decode(InferenceHealth.self, from: bytes)
        guard result.service == "wujiemeng", result.api_version == 1 else { throw StudioError("服务器协议不兼容") }
        return result
    }

    static func predict(_ image: UIImage, model: String, connection: InferenceConnection,
                        top: Int = 10, threshold: Double = 0.35, candidateCount: Int = 3, fusionDepth:Int=0) async throws -> InferenceResult {
        guard let bytes = image.jpegData(compressionQuality: 0.9), bytes.count <= 8 * 1024 * 1024 else {
            throw StudioError("参考图无法编码或超过 8 MB")
        }
        let requestScope = InferenceRequest(connection, model:model, top:top, threshold:threshold,
                                            candidateCount:candidateCount, fusionDepth:fusionDepth)
        var query = [URLQueryItem(name:"top_k",value:String(requestScope.top)), URLQueryItem(name:"threshold",value:String(requestScope.threshold)),
                     URLQueryItem(name:"target_nai_model",value:model),
                     URLQueryItem(name:"candidate_count",value:String(requestScope.count)),
                     URLQueryItem(name:"refiner",value:requestScope.refiner)]
        if requestScope.depth>0 { query.append(URLQueryItem(name:"fusion_depth",value:String(requestScope.depth))) }
        let data = try await request(connection, .load(connection), path: "api/predict", query: query, body: bytes)
        var result = try JSONDecoder().decode(InferenceResult.self, from: data)
        result.requested = requestScope
        guard result.target_nai_model == model else { throw StudioError("服务器响应的目标模型与本次任务不一致") }
        return result
    }

    struct Comparison: Codable {
        struct Score: Codable { let tag: String; let reference, generated: Double }
        struct Candidate: Codable { let tag: String; let score: Double? }
        var regional_delta:[String:[String:Double]]? = nil
        var summary: String
        let artists: [Score]?
        let generated_top3: [Candidate]?
        let missing, added: [String]?
        let visual_delta: [String:Double]?
        var regional_delta_points: [String:[String:Double]]? = nil

        // Existing servers report whole-image deltas on a 100-point
        // scale and crop deltas as fractions. Keep both raw fields intact.
        var normalizedSummary: String {
            func line(_ area: String, _ row: [String:Double]) -> String? {
                let values = ["亮度","对比度","饱和度","边缘强度"].compactMap { key -> String? in
                    guard let v = row[key], v.isFinite else { return nil }
                    return key + String(format:"%+.2f", locale:Locale(identifier:"en_US_POSIX"), abs(v) < 0.005 ? 0.0 : v)
                }
                return values.isEmpty ? nil : area + "变化（百分制差值） · " + values.joined(separator:" · ")
            }
            var rows = [String]()
            if let global = visual_delta, let text = line("全图", global) { rows.append(text) }
            for area in ["上部","中央","下部"] {
                let data = regional_delta_points?[area] ?? regional_delta?[area]?.mapValues { $0 * 100 }
                if let data, let text = line(area, data) { rows.append(text) }
            }
            let rest = summary.components(separatedBy:"\n").filter { entry in
                !rows.contains { row in row.prefix(4) == entry.prefix(4) }
            }
            return String((rows + rest).joined(separator:"\n").prefix(2400))
        }
    }

    static func compare(reference: UIImage, generated: UIImage, connection: InferenceConnection) async throws -> String {
        try await compareDetails(reference:reference,generated:generated,connection:connection).summary
    }

    static func compareDetails(reference: UIImage, generated: UIImage, connection: InferenceConnection, fusionDepth:Int=0) async throws -> Comparison {
        let boundary = "WJ-" + UUID().uuidString
        var body = Data()
        for (name, image) in [("reference", reference), ("generated", generated)] {
            guard let bytes = image.jpegData(compressionQuality: 0.9), bytes.count <= 8 * 1024 * 1024 else {
                throw StudioError("对比图片无法编码或超过 8 MB")
            }
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(name).jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            body.append(bytes)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        let query = fusionDepth>0 ? [URLQueryItem(name:"fusion_depth",value:String(min(3,fusionDepth)))] : []
        let data = try await request(connection, .load(connection), path:"api/compare", query:query, body:body,
                                     contentType:"multipart/form-data; boundary=" + boundary)
        var result = try JSONDecoder().decode(Comparison.self, from:data)
        guard !result.summary.isEmpty else { throw StudioError("服务器没有返回对比结果") }
        result.summary = result.normalizedSummary
        return result
    }

    static func request(_ c: InferenceConnection, _ auth: InferenceSecrets, path: String,
                                query: [URLQueryItem], body: Data?, contentType: String = "image/jpeg",
                                protocols: [AnyClass]? = nil) async throws -> Data {
        let learning = path.hasPrefix("api/learning/")
        let limit = learning ? 65536 : 256 * 1024
        if learning && (body?.count ?? 0) > limit { throw StudioError("学习数据过大") }
        try Task.checkCancellation()
        guard !auth.token.isEmpty, [auth.token, auth.clientID, auth.clientSecret].allSatisfy({
            $0.utf8.allSatisfy { (32...126).contains($0) }
        }) else { throw StudioError("请先保存有效的服务口令") }
        let base = c.route == .https ? try c.checkedURL(path) : URL(string:"http://127.0.0.1:8765/")!.appendingPathComponent(path)
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw StudioError("连接地址无效") }
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url else { throw StudioError("反推参数无效") }
        var req = URLRequest(url: url, cachePolicy:.reloadIgnoringLocalCacheData)
        req.httpMethod = body == nil ? "GET" : "POST"
        req.httpBody = body
        req.setValue("Bearer " + auth.token, forHTTPHeaderField:"Authorization")
        if body != nil { req.setValue(contentType,forHTTPHeaderField:"Content-Type") }
        let data: Data, status: Int
        if c.route == .ssh {
            (status, data) = try await InferenceSSH.request(c, req, limit:limit)
        } else {
            guard auth.clientID.isEmpty == auth.clientSecret.isEmpty else { throw StudioError("请同时填写两项 Access 设备凭据") }
            if !auth.clientID.isEmpty {
                req.setValue(auth.clientID, forHTTPHeaderField:"CF-Access-Client-Id")
                req.setValue(auth.clientSecret, forHTTPHeaderField:"CF-Access-Client-Secret")
            }
            let cfg = URLSessionConfiguration.ephemeral
            if let protocols { cfg.protocolClasses = protocols }
            cfg.timeoutIntervalForRequest = learning ? 12 : 90
            cfg.httpShouldSetCookies = false
            let session = URLSession(configuration:cfg, delegate:NoInferenceRedirect(), delegateQueue:nil)
            defer { session.invalidateAndCancel() }
            let (stream, resp) = try await session.bytes(for:req)
            guard let http = resp as? HTTPURLResponse else { throw StudioError("服务没有返回 HTTP 响应") }
            var bytes = Data()
            for try await byte in stream {
                guard bytes.count < limit else { throw StudioError("服务返回数据过大") }
                bytes.append(byte)
            }
            (status, data) = (http.statusCode, bytes)
        }
        try Task.checkCancellation()
        if status != 200 && (learning || path == "health") { throw LearningHTTP(status:status) }
        guard status == 200 else {
            let obj = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
            let message = (obj?["detail"] as? String).map { String($0.prefix(180)) } ?? "请检查服务地址和访问凭据"
            throw StudioError("反推服务器 HTTP \(status) · \(message)")
        }
        return data
    }
}

extension TestImage {
    // Re-render archived v1 reports without touching the user's review notes.
    mutating func normalizeComparisonUnits() {
        guard var report = comparison, report.regional_delta != nil else { return }
        let old = report.summary
        let corrected = report.normalizedSummary
        guard !old.isEmpty, corrected != old else { return }
        if let text = serverReview, text.hasPrefix(old) {
            serverReview = corrected + String(text.dropFirst(old.count))
        }
        report.summary = corrected
        comparison = report
    }
}

@MainActor extension StudioStore {
    var currentInference: InferenceResult? {
        guard let cfg = settings.inference, let result = inferenceReport,
              result.target_nai_model == settings.naiModel else { return nil }
        // Older in-memory reports have no request scope. Keep them available
        // as explicitly selected manual leads, never as automatic cache hits.
        if result.requested == nil && !cfg.automatic { return result }
        return result.covers(settings.inferenceRequest(cfg)) ? result : nil
    }
}

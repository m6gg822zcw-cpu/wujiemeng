import Foundation
import UIKit
import ImageIO

final class APIClient {
    let usage = UsageMeter()
    private let session: URLSession
    private let cache: ModelCache
    init(session: URLSession = .shared, cache: ModelCache = .shared) {
        self.session = session
        self.cache = cache
    }

    private func request(url: URL, key: String, body: [String: Any]?, estimate:Int = 0, auxiliary:Bool = false) async throws -> Data {
        var req = URLRequest(url: url)
        let generation = url.path.hasSuffix("/generate-image")
        if generation { req.setValue("application/zip", forHTTPHeaderField: "Accept") }
        req.timeoutInterval = 180
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.rangeOfCharacter(from: .controlCharacters) == nil else { throw StudioError("密钥中有换行或控制符，请重新粘贴") }
        req.setValue("Bearer \(key.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        if let body {
            guard JSONSerialization.isValidJSONObject(body) else { throw StudioError("请求包含无效参数") }
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        }
        try Task.checkCancellation()
        if body != nil { try usage.reserve(image:generation,auxiliary:auxiliary,estimate:estimate) }
        let (file, response) = try await session.download(for: req)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse else { throw StudioError("没有收到 HTTP 响应") }
        guard (200...299).contains(http.statusCode) else {
            if generation {
                var fields: [String: Any] = [:]
                if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 65536,
                   let body = try? Data(contentsOf: file),
                   let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    fields = object
                }
                throw StudioError("HTTP \(http.statusCode) · " + ZipImage.failure(fields, httpStatus: http.statusCode).message)
            }
            // Do not expose provider response bodies, which can echo keys or the full request.
            throw StudioError("API 返回 HTTP \(http.statusCode)。检查地址、密钥、模型、额度与参数。")
        }
        let limit = generation ? 48 : 8
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= limit * 1024 * 1024 else { throw StudioError("API 响应过大，请减小输出后重试") }
        return try Data(contentsOf: file, options: .mappedIfSafe)
    }
    func models(settings: Settings, key: String) async throws -> [String] {
        let url = try APIURL.endpoint(settings.apiBase, path: "models")
        let data = try await request(url: url, key: key, body: nil)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["data"] as? [[String: Any]] else { throw StudioError("模型列表格式不兼容") }
        return Set(list.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }).sorted()
    }
    func completion(messages: [[String: Any]], tools: [[String: Any]], settings: Settings, key: String,
                    reuse: ModelCacheUse? = nil, referenceScope: String = "", learningHint:LearningHint? = nil, auxiliary:Bool = false) async throws -> [String: Any] {
        guard !settings.model.isEmpty else { throw StudioError("请填写支持识图与工具调用的模型 ID") }
        var body: [String: Any] = [
            "model": settings.model, "messages": learningHint?.injecting(messages) ?? messages, "stream": false
        ]
        body[settings.tokenField == "max_completion_tokens" ? "max_completion_tokens" : "max_tokens"] = settings.maxTokens
        if !tools.isEmpty {
            body["tools"] = tools
            body["tool_choice"] = "auto"
            if settings.sendParallelToolParameter { body["parallel_tool_calls"] = false }
        }
        let url = try APIURL.endpoint(settings.apiBase, path: "chat/completions")
        var ticket: (key: String, generation: Int)?
        if let reuse, settings.useModelCache ?? true {
            let scope: [String: Any] = ["version": 1, "targetImageModel": settings.naiModel, "purpose": reuse.rawValue, "url": url.absoluteString,
                "account": ModelCache.digest(Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8)),
                "request": body, "reference": referenceScope + (learningHint?.scope ?? ""), "instructions": settings.systemAddition]
            let cacheKey = ModelCache.digest(try JSONSerialization.data(withJSONObject: scope, options: [.sortedKeys]))
            let lookup = await cache.lookup(cacheKey)
            if let bytes = lookup.data, let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
               let result = reuse.reusablePart(of: object) {
                try Task.checkCancellation()
                usage.hit()
                return result
            }
            ticket = (cacheKey, lookup.generation)
        }
        try Task.checkCancellation()
        let data = try await request(url: url, key: key, body: body, estimate:learningHint?.estimate ?? 0, auxiliary:auxiliary)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]], let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw StudioError("模型返回格式不兼容：需要 Chat Completions 的 message")
        }
        if !auxiliary { usage.record(object["usage"] as? [String:Any]) }
        if first["finish_reason"] as? String == "length" {
            throw StudioError("模型输出被截断，请在设置中提高最大输出 token 后重试")
        }
        try Task.checkCancellation()
        let reason = first["finish_reason"] as? String
        if let ticket, let reuse, reason == nil || reason == "stop" || reason == "tool_calls",
           let result = reuse.reusablePart(of: message),
           let encoded = try? JSONSerialization.data(withJSONObject: result) {
            await cache.save(encoded, key: ticket.key, generation: ticket.generation)
        }
        return message
    }
    func generate(prompt: String, negative: String, settings: Settings, key: String) async throws -> Data {
        guard !key.isEmpty else { throw StudioError("请先设置 NAI Persistent API Token") }
        let data = try await request(
            url: APIURL.endpoint(settings.naiBase, path: "ai/generate-image"),
            key: key, body: NAIRequest.payload(prompt: prompt, negative: negative, settings: settings))
        // Never retry a generation request automatically: timeouts can still have consumed credits.
        return try ZipImage.extract(data)
    }
}

extension UIImage {
    func modelDataURL(maxSide: CGFloat = 1536) throws -> String {
        let w=size.width*scale, h=size.height*scale
        let ratio=min(1,maxSide/max(w,h))
        let target=CGSize(width:max(1,w*ratio),height:max(1,h*ratio))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let resized = renderer.image { _ in draw(in: CGRect(origin: .zero, size: target)) }
        guard let data = resized.jpegData(compressionQuality: 0.87) else { throw StudioError("无法编码参考图") }
        return "data:image/jpeg;base64," + data.base64EncodedString()
    }
}

enum ImageLoader {
    static func saveGenerated(_ data: Data) throws -> (String, UIImage) {
        guard let image = load(data, limit: 1280) else { throw StudioError("图像解码失败") }
        let ext: String
        if data.starts(with: [137,80,78,71]) { ext = ".png" }
        else if data.starts(with: [255,216,255]) { ext = ".jpg" }
        else if data.starts(with: Data("RIFF".utf8)) { ext = ".webp" }
        else { throw StudioError("生图接口返回的图片格式不支持") }
        let name = UUID().uuidString + ext
        try Disk.prepare()
        try data.write(to: Disk.imageURL(name), options: [.atomic, .completeFileProtection])
        return (name,image)
    }
    static func pixelSize(_ url:URL)->CGSize? {
        guard let source=CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              let fields=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w=fields[kCGImagePropertyPixelWidth] as? Int,let h=fields[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation=fields[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation) ? CGSize(width:h,height:w) : CGSize(width:w,height:h)
    }
    static func load(_ url: URL, limit: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return decode(source, limit: limit)
    }
    static func load(_ data: Data, limit: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return decode(source, limit: limit)
    }
    private static func decode(_ source: CGImageSource, limit: Int) -> UIImage? {
        guard limit > 0, CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Aggregate actual transport submissions, not logical rounds or maximums.
final class UsageMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var primary=0, other=0, images=0, hits=0, estimate=0
    private var input=0, output=0, inputs=0, outputs=0
    private var budget=0
    var remaining:Int {
        lock.lock(); defer { lock.unlock() }
        return budget<=0 ? Int.max : max(0,budget-primary-other)
    }
    func reserve(image:Bool,auxiliary:Bool,estimate:Int) throws {
        lock.lock(); defer { lock.unlock() }
        guard image || budget<=0 || primary+other<budget else { throw StudioError("本次模型请求已达到自定义预算") }
        count(image,auxiliary,estimate)
    }
    private func count(_ image:Bool,_ auxiliary:Bool,_ estimate:Int) {
        if image { images+=1 } else if auxiliary { other+=1 } else { primary+=1; self.estimate+=estimate }
    }
    func submit(image:Bool,auxiliary:Bool,estimate:Int) {
        lock.lock(); defer { lock.unlock() }
        if image { images+=1 } else if auxiliary { other+=1 } else { primary+=1; self.estimate+=estimate }
    }
    func record(_ usage:[String:Any]?) {
        lock.lock(); defer { lock.unlock() }
        if let n=(usage?["prompt_tokens"] ?? usage?["input_tokens"]) as? Int, (0...1000000000).contains(n) { inputs+=1; input+=n }
        if let n=(usage?["completion_tokens"] ?? usage?["output_tokens"]) as? Int, (0...1000000000).contains(n) { outputs+=1; output+=n }
    }
    func hit() { lock.lock(); hits+=1; lock.unlock() }
    func reset(budget:Int=0) {
        lock.lock(); defer { lock.unlock() }
        self.budget=budget
        primary=0; other=0; images=0; hits=0; estimate=0
        input=0; output=0; inputs=0; outputs=0
    }
    var totals: [Int] {
        lock.lock(); defer { lock.unlock() }
        return [primary, images, hits, estimate]
    }
    var summary:String {
        lock.lock(); defer { lock.unlock() }
        func show(_ n:Int,_ count:Int) -> String {
            if count==0 { return "未返回" }
            return String(n) + (count<primary ? "（部分请求未返回）" : "")
        }
        return "主模型 \(primary) 次 · 协作 \(other) 次 · NAI 提交 \(images) 次 · 本地命中 \(hits) 次\n主模型输入 \(show(input,inputs)) · 输出 \(show(output,outputs)) · 学习文本约 \(estimate) token"
    }
}

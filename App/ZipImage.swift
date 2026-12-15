import Foundation
import UIKit

// ZIP central-directory reader. Uses the iOS system zlib, no package dependency.
// Central-directory sizes support data-descriptor ZIPs returned by generation APIs.
enum ZipImage {
    static func extract(_ data: Data) throws -> Data {
        guard !data.isEmpty else { throw StudioError("生图接口返回空内容，请检查接口状态") }
        if data.starts(with: [0x50, 0x4b]) { return try unzip(data) }
        if UIImage(data: data) != nil { return data }

        let preview = String(decoding: data.prefix(256), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
        if preview.hasPrefix("<") {
            throw StudioError("生图接口返回了网页，请检查 NAI API 地址、登录状态和网关拦截设置")
        }
        if preview.hasPrefix("{") || preview.hasPrefix("[") || preview.hasPrefix("\"") {
            guard let object = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else {
                throw StudioError("生图接口返回的 JSON 不完整或格式有误")
            }
            return try unpack(object, depth: 0)
        }
        if preview.hasPrefix("data: ") || preview.hasPrefix("event:") {
            throw StudioError("生图接口返回事件流，请将网关切换为非流式图片响应")
        }
        if let value = String(data: data, encoding: .utf8) {
            return try decodeText(value)
        }
        throw StudioError("无法识别生图响应（\(data.count) 字节），请检查接口的输出格式")
    }

    private static func unpack(_ object: Any, depth: Int) throws -> Data {
        guard depth <= 6 else { throw StudioError("生图 JSON 嵌套过深") }
        if let text = object as? String { return try decodeText(text) }
        if let items = object as? [Any] {
            var issue: Error?
            for item in items.prefix(8) {
                do { return try unpack(item, depth: depth + 1) }
                catch { if issue == nil { issue = error } }
            }
            if let issue { throw issue }
            throw StudioError("生图接口返回了空图片列表")
        }
        guard let fields = object as? [String: Any] else { throw StudioError("图片字段为空或格式有误") }
        let error = fields["error"]
        let hasError = error != nil && !(error is NSNull) && (error as? Bool) != false
            && (error as? String)?.isEmpty != true && (error as? [String: Any])?.isEmpty != true
        var firstIssue: Error?
        for key in ["b64_json", "base64", "image_base64", "imageBase64", "b64", "image", "images",
                    "data", "output", "result", "results", "artifacts", "files", "image_url", "url"] {
            guard let value = fields[key], !(value is NSNull) else { continue }
            do {
                return try unpack(value, depth: depth + 1)
            } catch {
                if firstIssue == nil { firstIssue = error }
            }
        }
        if hasError || fields["message"] != nil || fields["status"] != nil || fields["code"] != nil ||
            fields["task_id"] != nil || fields["job_id"] != nil || fields["statusCode"] != nil {
            throw failure(fields)
        }
        if let firstIssue { throw firstIssue }
        throw failure(fields)
    }

    static func failure(_ fields: [String: Any], httpStatus: Int? = nil) -> StudioError {
        let detail = fields["error"] as? [String: Any] ?? [:]
        let keys = ["statusCode", "status", "code", "type", "message", "error", "detail", "msg", "reason"]
        var parts: [String] = []
        var code: Int?
        for object in [detail, fields] {
            for key in keys {
                if let text = object[key] as? String {
                    let value = String(text.prefix(512)).lowercased()
                    parts.append(value)
                    if key == "statusCode" || key == "status" || key == "code" {
                        code = code ?? Int(value)
                    }
                } else if let number = object[key] as? Int, (400...599).contains(number) {
                    code = code ?? number
                }
            }
        }
        let message = parts.joined(separator: " ")
        func matches(_ terms: [String]) -> Bool { terms.contains { message.contains($0) } }
        let status = code ?? httpStatus ?? 0
        let suffix = (400...599).contains(status) ? "（\(status)）" : ""
        // Never put raw response bodies, arbitrary field names or signed links into the log.
        let reason: String
        if matches(["invalid model", "unsupported model", "unknown model", "model not found", "model_not_found", "模型不存在", "不支持该模型"]) {
            reason = "接口不支持所选底模，请核对网关模型列表"
        } else if status == 402 || matches(["insufficient", "anlas", "quota exceeded", "余额不足", "额度不足"]) {
            reason = "生图接口提示额度或余额不足"
        } else if status == 401 || matches(["unauthorized", "invalid token", "invalid api key", "invalid_api_key", "令牌无效"]) {
            reason = "生图鉴权失败，请核对 NAI 令牌和接口地址"
        } else if status == 403 || matches(["forbidden", "subscription required"]) {
            reason = "生图访问被拒绝，请检查订阅和模型权限"
        } else if status == 429 || matches(["rate limit", "too many requests"]) {
            reason = "生图请求受限，请稍后再试"
        } else if status == 404 || status == 405 || matches(["cannot post", "route not found"]) {
            reason = "未找到生图接口，请检查基础地址与 /ai/generate-image 路径"
        } else if status == 413 || matches(["prompt too long","prompt is too long","too many tokens","maximum prompt length","prompt length exceeds","提示词过长"]) {
            reason = "提示词超出接口长度，原文已保留，请另建精简副本"
        } else if status == 400 || status == 422 || matches(["validation error", "invalid parameter"]) {
            reason = "生图参数被拒绝，请核对尺寸、采样器与底模"
        } else if (500...599).contains(status) {
            reason = "生图服务或上游网关异常"
        } else if fields["task_id"] != nil || fields["job_id"] != nil || matches(["pending", "queued", "processing", "in_progress"]) {
            reason = "接口返回异步任务，请先在网关查看任务结果，避免重复扣费"
        } else {
            let known = (keys + ["id", "success", "data", "choices", "images", "result", "output", "url", "taskId", "request_id", "errors", "tags", "models", "version", "balance", "info", "response", "payload"]).filter { fields[$0] != nil }
            let shape = known.isEmpty ? "未知结构" : known.joined(separator: ", ")
            reason = "未识别到图片 · JSON 字段 \(shape)（共 \(fields.count) 项）"
        }
        return StudioError(reason + suffix)
    }

    private static func decodeText(_ text: String) throws -> Data {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = value.prefix(96).lowercased()
        if prefix.hasPrefix("https://") || prefix.hasPrefix("http://") {
            throw StudioError("网关仅返回图片链接，请将响应格式设为 b64_json、原图或 ZIP")
        }
        if prefix.hasPrefix("data:"), let comma = value.firstIndex(of: ","),
           value[..<comma].lowercased().hasSuffix(";base64") {
            value = String(value[value.index(after: comma)...])
        }
        if value.contains("\n") || value.contains("\r") {
            value = value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        }
        let padding = (4 - value.utf8.count % 4) % 4
        value += String(repeating: "=", count: padding)
        guard let bytes = Data(base64Encoded: value), !bytes.isEmpty, bytes.count <= 32 * 1024 * 1024 else {
            throw StudioError("生图接口返回文本或无效的 Base64 图片，请检查输出格式")
        }
        if bytes.starts(with: [0x50, 0x4b]) { return try unzip(bytes) }
        guard UIImage(data: bytes) != nil else { throw StudioError("Base64 解码后没有可用图片") }
        return bytes
    }

    private static func unzip(_ data: Data) throws -> Data {
        do {
            return try readImage(data)
        } catch {
            // Some gateways append a line break after the complete archive.
            var end = data.endIndex
            while end > data.startIndex, data.endIndex - end < 16, [10, 13, 32, 9].contains(data[end - 1]) {
                end -= 1
            }
            if end < data.endIndex, let image = try? readImage(Data(data[..<end])) { return image }
            throw error
        }
    }

    private static func readImage(_ data: Data) throws -> Data {
        let files = try ZipContents.read(data, limit: 32 * 1024 * 1024, firstOnly: true) { name in
            ["png", "jpg", "jpeg", "webp"].contains(URL(fileURLWithPath: name).pathExtension.lowercased())
        }
        guard let image = files.first?.data, UIImage(data: image) != nil else { throw StudioError("ZIP 中没有可用图像") }
        return image
    }
}

enum ZipContents {
    static func read(_ data: Data, limit: Int, firstOnly: Bool = false,
                     include: (String) -> Bool) throws -> [(name: String, data: Data)] {
        var result: [(name: String, data: Data)] = []
        var total = 0
        let b = [UInt8](data)
        func u16(_ i: Int) throws -> Int {
            guard i >= 0, i + 2 <= b.count else { throw StudioError("ZIP 数据不完整") }
            return Int(b[i]) | Int(b[i + 1]) << 8
        }
        func u32(_ i: Int) throws -> Int {
            guard i >= 0, i + 4 <= b.count else { throw StudioError("ZIP 数据不完整") }
            return Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24
        }
        guard b.count >= 22 else { throw StudioError("NAI 未返回图像或 ZIP") }
        var end: Int?
        for i in stride(from: b.count - 22, through: max(0, b.count - 65557), by: -1) {
            if try u32(i) == 0x06054b50, i + 22 + (try u16(i + 20)) == b.count { end = i; break }
        }
        guard let end else { throw StudioError("ZIP 数据不完整，缺少文件目录。请检查下载或网关响应是否截断") }
        guard try u16(end + 4) == 0, try u16(end + 6) == 0 else { throw StudioError("不支持分卷 ZIP") }
        let count = try u16(end + 10)
        guard count > 0, count <= (firstOnly ? 32 : 2048) else { throw StudioError("ZIP 条目数量异常") }
        var offset = try u32(end + 16)
        for _ in 0..<count {
            guard try u32(offset) == 0x02014b50 else { throw StudioError("ZIP 目录损坏") }
            let flags = try u16(offset + 8)
            let method = try u16(offset + 10)
            let checksum = try u32(offset + 16)
            let packedSize = try u32(offset + 20)
            let size = try u32(offset + 24)
            let nameLength = try u16(offset + 28)
            let extraLength = try u16(offset + 30)
            let commentLength = try u16(offset + 32)
            let local = try u32(offset + 42)
            guard offset + 46 + nameLength <= b.count else { throw StudioError("ZIP 文件名越界") }
            let name = String(bytes: b[(offset + 46)..<(offset + 46 + nameLength)], encoding: .utf8) ?? ""
            offset += 46 + nameLength + extraLength + commentLength
            guard include(name), size > 0 else { continue }
            total += size
            guard flags & 1 == 0, packedSize > 0, size > 0,
                  total <= limit, packedSize <= limit else {
                throw StudioError("ZIP 加密或内容超过大小上限")
            }
            guard try u32(local) == 0x04034b50 else { throw StudioError("ZIP 本地文件头损坏") }
            let start = try local + 30 + u16(local + 26) + u16(local + 28)
            guard start >= 0, start + packedSize <= b.count else { throw StudioError("ZIP 图像数据越界") }
            let compressed = Array(b[start..<(start + packedSize)])
            let output: Data
            if method == 0 {
                output = Data(compressed)
            } else if method == 8 {
                var stream = z_stream()
                guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                    throw StudioError("无法初始化 ZIP 解压")
                }
                defer { inflateEnd(&stream) }
                var buffer = [UInt8](repeating: 0, count: size)
                let status: Int32 = compressed.withUnsafeBytes { source in
                    buffer.withUnsafeMutableBytes { target in
                        stream.next_in = UnsafeMutablePointer<Bytef>(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                        stream.avail_in = uInt(packedSize)
                        stream.next_out = target.bindMemory(to: Bytef.self).baseAddress
                        stream.avail_out = uInt(size)
                        return inflate(&stream, Z_FINISH)
                    }
                }
                guard status == Z_STREAM_END, Int(stream.total_out) == size else { throw StudioError("ZIP 解压失败") }
                output = Data(buffer)
            } else { throw StudioError("不支持的 ZIP 压缩方法 \(method)") }
            let actualCRC: uLong = output.withUnsafeBytes {
                crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(output.count))
            }
            guard output.count == size, actualCRC == uLong(checksum) else {
                throw StudioError("返回图像校验失败")
            }
            result.append((name, output))
            if firstOnly { break }
        }
        return result
    }
}

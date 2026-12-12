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
        if let items = object as? [Any], let first = items.first {
            return try unpack(first, depth: depth + 1)
        }
        if let fields = object as? [String: Any] {
            // Only report known categories. Provider messages can echo prompts or credentials.
            if let error = fields["error"], !(error is NSNull), (error as? Bool) != false {
                throw failure(fields)
            }
            for key in ["b64_json", "base64", "image_base64", "image", "images", "data", "output", "result", "url"] {
                if let value = fields[key], !(value is NSNull) {
                    return try unpack(value, depth: depth + 1)
                }
            }
            throw failure(fields)
        }
        throw StudioError("生图接口返回 JSON，但图片列表为空或字段格式不受支持")
    }

    private static func failure(_ fields: [String: Any]) -> StudioError {
        let detail = fields["error"] as? [String: Any] ?? fields
        let code = (detail["statusCode"] ?? detail["status"] ?? detail["code"]) as? Int
        switch code {
        case 401, 403: return StudioError("生图接口拒绝鉴权，请检查 NAI 令牌和模型权限")
        case 402: return StudioError("生图接口提示付款或额度问题，请检查账户")
        case 429: return StudioError("生图接口限制请求频率或额度，请检查账户和调用频率")
        case 400, 422: return StudioError("生图接口拒绝请求参数，请检查底模、尺寸与采样设置")
        default: return StudioError("生图接口返回 JSON，未取得图片。请检查底模与网关的图片输出设置")
        }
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

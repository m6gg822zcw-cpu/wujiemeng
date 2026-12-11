import Foundation
import UIKit

// ZIP central-directory reader. Uses the iOS system zlib, no package dependency.
// Central-directory sizes support data-descriptor ZIPs returned by generation APIs.
enum ZipImage {
    static func extract(_ data: Data) throws -> Data {
        if UIImage(data: data) != nil { return data }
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
        guard let end else { throw StudioError("未找到 ZIP 目录") }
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

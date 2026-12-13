import UIKit
import ImageIO

// Measure a small luminance raster before any full-size data is sent to a model.
// This flags technical failures, not an artist's style or the correctness of the subject.
struct QualityCheck: Equatable {
    let detail: Int
    let fingerprint: UInt64
    let problem: String?
    var passed: Bool { problem == nil }

    static func scan(_ image:UIImage, minimum:Int = 320, strict:Bool = false) -> Self {
        func failed(_ message:String) -> Self { Self(detail:0,fingerprint:0,problem:message) }
        guard let src=image.cgImage else { return failed("图片解码不完整") }
        let short=min(src.width,src.height)
        guard short>=minimum else { return failed("短边只有 \(short) 像素，需要至少 \(minimum) 像素") }
        let side=192
        var pixels=[UInt8](repeating:255,count:side*side)
        let ok=pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx=CGContext(data:buf.baseAddress,width:side,height:side,bitsPerComponent:8,bytesPerRow:side,
                                    space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(src,in:CGRect(x:0,y:0,width:side,height:side))
            return true
        }
        guard ok else { return failed("无法检测图像细节") }
        var sum=0, squares=0, lap=0, edges=0, first=0
        for y in 1..<(side-1) {
            for x in 1..<(side-1) {
                let i=y*side+x
                let v=Int(pixels[i]), a=Int(pixels[i-1]), b=Int(pixels[i+1])
                let c=Int(pixels[i-side]), d=Int(pixels[i+side])
                sum+=v; squares+=v*v
                let second=4*v-a-b-c-d
                lap+=second*second
                let g=abs(b-a)+abs(d-c)
                if g>24 { edges+=1 }
                first+=g*g
            }
        }
        let n=Double((side-2)*(side-2))
        let mean=Double(sum)/n, variance=Double(squares)/n-mean*mean
        guard variance>=28, edges>=40 else { return failed("画面接近空白或缺少可辨认的边缘") }
        let sharpness=Double(lap)/n
        let relative=Double(lap)/Double(max(first,1))
        guard sharpness >= (strict ? 36 : 14), relative >= (strict ? 0.07 : 0.028) else {
            return failed("细节过于模糊，建议使用更清晰的版本")
        }
        // Difference hash on block means, used only within a search.
        var hash=UInt64(0)
        for row in 0..<8 {
            var previous=0
            for column in 0..<9 {
                var total=0
                for y in (row*24)..<(row*24+24) {
                    for x in (column*21)..<(column*21+21) { total+=Int(pixels[y*side+x]) }
                }
                if column>0 { hash=(hash << 1) | (total>previous ? 1 : 0) }
                previous=total
            }
        }
        return Self(detail:Int(sharpness.squareRoot().rounded()),fingerprint:hash,problem:nil)
    }

    static func validate(_ references:[UIImage]) async throws {
        for (index,image) in references.enumerated() {
            try Task.checkCancellation()
            let test=await Task.detached(priority:.userInitiated) { scan(image) }.value
            if let problem=test.problem {
                throw StudioError("参考图 \(index+1) 未通过质量检查。"+problem+"。请更换图片或移除参考图。")
            }
        }
    }

    static func sample(_ data:Data, strict:Bool) -> (UIImage,QualityCheck)? {
        guard data.count<=6*1024*1024,
              let source=CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              CGImageSourceGetCount(source)==1, CGImageSourceGetStatus(source) == .statusComplete,
              let info=CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width=info[kCGImagePropertyPixelWidth] as? Int, let height=info[kCGImagePropertyPixelHeight] as? Int,
              (320...12000).contains(width), (320...12000).contains(height), width*height<=48_000_000,
              let image=ImageLoader.load(data,limit:960) else { return nil }
        let result=scan(image,minimum:strict ? 420 : 320,strict:strict)
        return result.passed ? (image,result) : nil
    }
}

struct ReviewQualityError: LocalizedError {
    let reason: String
    var errorDescription:String? { reason }
}

extension VisualLesson {
    // Reviews created before the quality field are still viewable. All new calls must
    // explicitly confirm both images are reliable before any adjustment or retrieval.
    static func screened(_ text:String) throws -> VisualLesson {
        var raw=text.trimmingCharacters(in:.whitespacesAndNewlines)
        let fence=String(repeating:"\u{60}",count:3)
        if raw.hasPrefix(fence), raw.hasSuffix(fence), let start=raw.firstIndex(of:"\n") {
            raw=String(raw[raw.index(after:start)...].dropLast(3))
        }
        guard raw.utf8.count<=6500, var data=try? JSONDecoder().decode([String:String].self,from:Data(raw.utf8)),
              let verdict=data.removeValue(forKey:"quality"), verdict=="pass" else {
            throw ReviewQualityError(reason:"视觉模型未确认两图质量，已隔离此次复盘，保留测图和原配方。")
        }
        return try parse(String(decoding:JSONEncoder().encode(data),as:UTF8.self))
    }
}

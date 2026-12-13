import Foundation
import UIKit

// These credentials have a single destination. Never attach them to the public
// transport, the server connection, the prompt, or exportable Settings.
struct DanGrant:Codable {
    private static let slot = "danbooru.iqdb.v1"
    static let autoSlot = "studio.dan.automatic.account.v1"
    let id:UUID
    let username:String
    private let token:String

    init(username:String,token:String) throws {
        let name=username.trimmingCharacters(in:.whitespacesAndNewlines)
        let secret=token.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...128).contains(name.utf8.count),
              !name.contains(":"),!name.contains("@"),
              name.rangeOfCharacter(from:.controlCharacters)==nil else {
            throw StudioError("请填写 D 站用户名，不能用邮箱。")
        }
        guard secret.range(of:#"^(?:dbru_[0-9a-zA-Z]{38}|[0-9a-fA-F]{32})$"#,options:.regularExpression) != nil else {
            throw StudioError("请复制完整的 D 站 API Key，请勿输入密码或验证码。")
        }
        id=UUID()
        self.username=name
        self.token=secret
    }
    static func current() -> Self? {
        try? JSONDecoder().decode(Self.self,from:Data(Keychain.read(slot).utf8))
    }
    static func remove() throws {
        UserDefaults.standard.removeObject(forKey:autoSlot)
        try Keychain.write(slot,value:"")
    }
    func save() throws {
        try Keychain.write(Self.slot,value:String(decoding:try JSONEncoder().encode(self),as:UTF8.self))
        UserDefaults.standard.removeObject(forKey:Self.autoSlot)
    }
    var automatic:Bool {
        UserDefaults.standard.string(forKey:Self.autoSlot)==id.uuidString
    }
    static let endpoint=URL(string:"https://danbooru.donmai.us/iqdb_queries.json")!
    static let create=URL(string:"https://danbooru.donmai.us/api_keys/new?api_key%5Bname%5D=Wujiemeng-iPhone&api_key%5Bpermissions%5D%5B%5D=iqdb_queries%3Acreate")!
    static let login:URL = {
        var url=URLComponents(string:"https://danbooru.donmai.us/login")!
        url.queryItems=[URLQueryItem(name:"url",value:create.path+"?"+(create.query ?? ""))]
        return url.url!
    }()
    static let manage=URL(string:"https://danbooru.donmai.us/api_keys")!

    func request(thumbnail:Data?) -> URLRequest {
        var req=URLRequest(url:Self.endpoint,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        req.httpMethod="POST"
        req.httpShouldHandleCookies=false
        req.setValue("Basic "+Data((username+":"+token).utf8).base64EncodedString(),forHTTPHeaderField:"Authorization")
        req.setValue(DanAPI.userAgent,forHTTPHeaderField:"User-Agent")
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        req.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        if let thumbnail {
            let boundary="WJ-"+UUID().uuidString
            req.setValue("multipart/form-data; boundary="+boundary,forHTTPHeaderField:"Content-Type")
            var body=Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"search[limit]\"\r\n\r\n5\r\n".utf8)
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"search[file]\"; filename=\"preview.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            body.append(thumbnail)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            req.httpBody=body
        } else {
            // Empty search exercises authentication and the create permission without uploading any photo.
            req.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
            req.httpBody=Data("search%5Blimit%5D=1".utf8)
        }
        return req
    }
}

actor DanIQDB {
    static let shared=DanIQDB()
    private let session:URLSession
    private var next=ContinuousClock.now
    private var paused=ContinuousClock.now
    init(protocols:[AnyClass]?=nil) {
        let cfg=URLSessionConfiguration.ephemeral
        if let protocols { cfg.protocolClasses=protocols }
        cfg.httpCookieStorage=nil
        cfg.httpShouldSetCookies=false
        cfg.urlCredentialStorage=nil
        cfg.urlCache=nil
        cfg.timeoutIntervalForResource=22
        session=URLSession(configuration:cfg,delegate:DanRedirectPolicy(),delegateQueue:nil)
    }

    func query(_ account:DanGrant,thumbnail:Data?=nil) async throws -> [DanHit] {
        let rate=StudioError("D 站限流中，请稍后再试。")
        guard ContinuousClock.now>=paused else { throw rate }
        let turn=max(next,ContinuousClock.now)
        next=turn.advanced(by:.seconds(1))
        try await Task.sleep(until:turn,clock:.continuous)
        guard ContinuousClock.now>=paused else { throw rate }
        do {
            try Task.checkCancellation()
            let (stream,res)=try await session.bytes(for:account.request(thumbnail:thumbnail))
            guard let http=res as? HTTPURLResponse,http.url==DanGrant.endpoint else { throw StudioError("D 站响应无效。") }
            switch http.statusCode {
            case 200,201: break
            case 401: throw StudioError("D 站拒绝授权，请核对用户名和密钥是否有效。")
            case 403: throw StudioError("D 站拒绝访问，请检查 iqdb_queries:create 权限、IP 限制及官网验证。")
            case 429:
                let delay=Int(http.value(forHTTPHeaderField:"Retry-After") ?? "") ?? 60
                paused=ContinuousClock.now.advanced(by:.seconds(min(3600,max(60,delay))))
                throw rate
            case 300...399: throw StudioError("已阻止跳转，请在 D 站官网完成登录验证。")
            default: throw StudioError("D 站暂时无法查询（HTTP \(http.statusCode)）。")
            }
            let limit=2*1024*1024
            guard http.mimeType=="application/json",http.expectedContentLength<=Int64(limit) else {
                throw StudioError("D 站响应格式异常，请检查官网是否要求验证。")
            }
            var body=Data()
            for try await byte in stream {
                guard body.count<limit else { throw StudioError("D 站响应过大，已停止。") }
                body.append(byte)
            }
            try Task.checkCancellation()
            guard let hits=try? JSONDecoder().decode([DanHit].self,from:body),hits.count<=5,
                  thumbnail != nil || hits.isEmpty else { throw StudioError("D 站查询响应格式不符。") }
            return hits
        } catch is CancellationError { throw CancellationError() }
        catch let e as StudioError { throw e }
        catch {
            try Task.checkCancellation()
            throw StudioError("手机无法连接 D 站，请检查网络后重试。")
        }
    }
}

struct DanHit:Decodable {
    let post_id:Int
    let score:Double
    let post:DanPost?
    private enum Keys:String,CodingKey { case post_id,score,post }
    init(from decoder:Decoder) throws {
        let c=try decoder.container(keyedBy:Keys.self)
        post_id=try c.decode(Int.self,forKey:.post_id)
        if let n=try? c.decode(Double.self,forKey:.score) { score=n }
        else { score=Double(try c.decode(String.self,forKey:.score)) ?? .nan }
        guard post_id>0,score.isFinite,(0...100).contains(score) else { throw StudioError("无效的同图候选。") }
        let p=try? c.decode(DanPost.self,forKey:.post)
        guard p==nil || p?.id==post_id else { throw StudioError("同图候选编号不一致。") }
        post=p
    }
}

// Only hold validated public identifiers in memory, tied to the current image and account.
struct DanTrace {
    struct Match:Identifiable {
        let id:Int
        let artist:String
        let score:Double
        var link:String { "https://danbooru.donmai.us/posts/\(id)" }
    }
    let account:UUID
    let revision:UUID
    let options:DanPreferences
    let matches:[Match]
    let created=Date()
    var conflict:Bool { Set(matches.map(\.artist)).count>1 }
    var candidate:Match? {
        guard !conflict,let best=matches.first,best.score>=90 else { return nil }
        return best
    }
    var summary:String {
        if matches.isEmpty { return "没有通过同图和画质检查的作品。" }
        if conflict { return "多条线索署名不一致，未推荐画师。" }
        return candidate==nil ? "仅供手动核对，相似度未达推荐门槛。" : "找到同图线索，画师仍需独立样图核验。"
    }
    func usable(id:UUID,revision:UUID,options:DanPreferences) -> Bool {
        account==id && self.revision==revision && self.options==options && options.enabled &&
        (0...600).contains(Date().timeIntervalSince(created))
    }
    static func ranked(_ candidates:[String],first:String?,limit:Int) -> [String] {
        var seen=Set<String>()
        return Array(([first].compactMap { $0 } + candidates).compactMap { tag -> String? in
            guard let name=try? DanAPI.word(tag),seen.insert(name).inserted else { return nil }
            return "artist:"+name
        }.prefix(max(0,limit)))
    }
    static func thumbnail(_ image:UIImage) throws -> Data {
        let encoded=try image.modelDataURL(maxSide:512)
        guard let data=Data(base64Encoded:String(encoded.dropFirst("data:image/jpeg;base64,".count))),
              data.count<=1024*1024 else { throw StudioError("无法生成同图检索缩略图。") }
        return data
    }
    private static func raster(_ source:CGImage) -> [UInt8]? {
        var pixels=[UInt8](repeating:255,count:24*24*4)
        let ok=pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx=CGContext(data:buf.baseAddress,width:24,height:24,bitsPerComponent:8,bytesPerRow:96,
                                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(source,in:CGRect(x:0,y:0,width:24,height:24))
            return true
        }
        return ok ? pixels : nil
    }
    static func similar(_ original:UIImage,_ preview:UIImage) -> Bool {
        guard let a=original.cgImage,let b=preview.cgImage,
              abs(Double(a.width*b.height)/Double(a.height*b.width)-1)<0.06,
              let raw=raster(a),let other=raster(b) else { return false }
        var normal=0,mirrored=0
        for i in 0..<(24*24) {
            let flip=i/24*24+23-i%24
            for channel in 0..<3 {
                let n=Int(raw[4*i+channel])
                normal+=abs(n-Int(other[4*i+channel]))
                mirrored+=abs(n-Int(other[4*flip+channel]))
            }
        }
        return min(normal,mirrored)<=16*24*24*3
    }
    static func verify(_ hits:[DanHit],original:UIImage,options:DanPreferences,transport:DanTransport) async throws -> [Match] {
        guard options.enabled else { return [] }
        var result=[Match](),seen=Set<Int>()
        for hit in hits.sorted(by: { $0.score>$1.score }).prefix(3) where hit.score>=85 {
            try Task.checkCancellation()
            guard seen.insert(hit.post_id).inserted else { continue }
            var item=hit.post
            if item?.sampleURL==nil {
                // Fetch missing public metadata without Basic authorization or cookies.
                let url=URL(string:"https://danbooru.donmai.us/posts.json?tags=id%3A\(hit.post_id)%20rating%3Ag&limit=1")!
                let data=try await transport.get(url,image:false)
                item=try JSONDecoder().decode([DanPost].self,from:data).first
            }
            guard let post=item,post.id==hit.post_id,post.fits(options),let url=post.sampleURL else { continue }
            let bytes=try await transport.get(url,image:true)
            guard let (image,_)=QualityCheck.sample(bytes,strict:options.strict),similar(original,image) else { continue }
            result.append(Match(id:post.id,artist:post.artist,score:hit.score))
        }
        try Task.checkCancellation()
        return result
    }
}

extension StudioStore {
    func traceReference(_ photo:UIImage,account:DanGrant,options:DanPreferences,automatic:Bool) async throws -> DanTrace {
        let revision=referenceRevision
        func check() throws {
            try Task.checkCancellation()
            guard revision==referenceRevision,photo===reference,options.enabled,options==settings.dOptions,
                  DanGrant.current()?.id==account.id,!automatic || account.automatic else { throw CancellationError() }
        }
        try check()
        if automatic,let old=danTrace,old.usable(id:account.id,revision:revision,options:options) { return old }
        danTrace=nil
        try await QualityCheck.validate([photo])
        let jpeg=try DanTrace.thumbnail(photo)
        try check()
        let hits=try await DanIQDB.shared.query(account,thumbnail:jpeg)
        try check()
        guard let original=UIImage(data:jpeg) else { throw StudioError("缩略图无效。") }
        let rows=try await DanTrace.verify(hits,original:original,options:options,transport:PublicDanTransport.shared)
        try check()
        let result=DanTrace(account:account.id,revision:revision,options:options,matches:rows)
        danTrace=result
        return result
    }
}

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
              !name.contains(":"),!name.contains("@"),!name.lowercased().hasPrefix("dbru_"),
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
    static let profile=URL(string:"https://danbooru.donmai.us/profile")!
    static let webSearch=URL(string:"https://danbooru.donmai.us/iqdb_queries")!
    static let manage=URL(string:"https://danbooru.donmai.us/api_keys")!

    func request(thumbnail:Data?) -> URLRequest {
        var req=URLRequest(url:Self.endpoint,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        req.httpMethod="POST"
        req.httpShouldHandleCookies=false
        req.setValue("Basic "+Data((username+":"+token).utf8).base64EncodedString(),forHTTPHeaderField:"Authorization")
        req.setValue(DanAPI.userAgent,forHTTPHeaderField:"User-Agent")
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        req.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        // Match the multipart form used for real uploads. The normal probe
        // exercises the same API permission without attaching a user image.
        let boundary="WJ-"+UUID().uuidString
        req.setValue("multipart/form-data; boundary="+boundary,forHTTPHeaderField:"Content-Type")
        let limit=thumbnail==nil ? 1 : 5
        var body=Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"search[limit]\"\r\n\r\n\(limit)\r\n".utf8)
        if let thumbnail {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"search[file]\"; filename=\"preview.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            body.append(thumbnail)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        req.httpBody=body
        return req
    }
}

// Never display or persist a server-supplied error, body, header, IP or account name.
// The site's JSON exception names distinguish policy failures from rejected credentials.
enum DanAccessIssue:String,LocalizedError {
    case credentials="401-AUTH"
    case privilege="403-KEY"
    case account="403-ACCOUNT"
    case verification="WEB-CHECK"
    case html="WEB-HTML"
    case integrity="403-REQUEST"
    case denied="403-UNKNOWN"
    case publicDenied="PUBLIC-403"
    case username="NAME"
    case missing="NO-MATCH"
    case unavailable="NO-STATUS"

    var message:String {
        let help:String
        switch self {
        case .credentials:
            help="用户名或密钥未通过验证。请填写当前用户名并粘贴完整的专用 API Key。"
        case .privilege:
            help="D 站拒绝了接口权限。点“检查密钥权限”，核对该密钥有 iqdb_queries:create，且当前手机网络符合 IP 限制。只勾选 Show 或 Read-only 不支持上传查图。"
        case .account:
            help="D 站拒绝了账号的搜图操作。请先检查账号等级。如果显示 Restricted，请在官网按提示完成验证，再回来重试。"
        case .verification:
            help="D 站要求浏览器验证。可在官网完成验证并尝试网页搜图。网页验证不会自动授权 App。"
        case .html:
            help="接口返回了网页，无法核实密钥。请打开 D 站官网检查访问提示，暂时可使用网页搜图。"
        case .integrity:
            help="D 站未接受请求的验证信息。请检查官网是否正常，暂时使用网页搜图。"
        case .denied:
            help="D 站未说明拒绝原因。先检查账号等级，再核对密钥权限和 IP 限制。无需重建密钥。"
        case .publicDenied:
            help="公开账号查询也被拒绝。请直接查看官网账号状态。"
        case .username:
            help="请填写 D 站用户名，不要使用邮箱、密钥或网址。"
        case .missing:
            help="公开查询没有找到完全匹配的用户名，请到官网确认拼写。"
        case .unavailable:
            help="暂时无法读取公开账号状态。可在官网查看，这不会影响现有绑定。"
        }
        return "[\(rawValue)] "+help
    }
    var errorDescription:String? { message }

    static func classify(_ http:HTTPURLResponse,body:Data,publicCheck:Bool=false) -> Self? {
        if http.value(forHTTPHeaderField:"cf-mitigated")?.lowercased()=="challenge" { return .verification }
        if http.mimeType?.lowercased()=="text/html" { return .html }
        if publicCheck {
            return http.statusCode==403 ? .publicDenied : nil
        }
        if http.statusCode==401 { return .credentials }
        guard http.statusCode==403 else { return nil }
        struct Reason:Decodable { let error:String }
        let reason=try? JSONDecoder().decode(Reason.self,from:body)
        switch reason?.error {
        case "User::PrivilegeError": return .privilege
        case "Pundit::NotAuthorizedError": return .account
        case "ActionController::InvalidAuthenticityToken": return .integrity
        default: return .denied
        }
    }
}

// This optional check has no access to the grant. Only an exact public name match
// can supply a level. A public result never binds or enables IQDB.
enum DanPublicLevel:Equatable {
    case restricted,member,unavailable
    var message:String {
        switch self {
        case .restricted: return "账号等级为 Restricted。请在官网查看验证要求，账号达到 Member 后再验证同图权限。"
        case .member: return "账号已达到 Member 等级。仍需验证密钥的 Create 权限和 IP 限制。"
        case .unavailable: return "公开资料显示该账号当前不可用，请在官网查看账号状态。"
        }
    }
    static func normalized(_ name:String) -> String {
        name.trimmingCharacters(in:.whitespacesAndNewlines).lowercased().replacingOccurrences(of:" ",with:"_")
    }
    static func nameIsSafe(_ name:String) -> Bool {
        let word=normalized(name)
        return (1...128).contains(word.utf8.count) && !word.hasPrefix("dbru_") &&
            word.range(of:#"^[\p{L}\p{N}_.!()+~-]+$"#,options:.regularExpression) != nil &&
            word.range(of:#"^[a-f0-9]{32}$"#,options:.regularExpression)==nil
    }
    static func request(_ name:String) throws -> URLRequest {
        guard nameIsSafe(name) else { throw DanAccessIssue.username }
        var url=URLComponents(string:"https://danbooru.donmai.us/users.json")!
        url.queryItems=[URLQueryItem(name:"search[name_matches]",value:normalized(name)),
                        URLQueryItem(name:"only",value:"name,level,is_banned,is_deleted"),
                        URLQueryItem(name:"limit",value:"1")]
        url.percentEncodedQuery=url.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let target=url.url else { throw DanAccessIssue.username }
        var req=URLRequest(url:target,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:12)
        req.httpShouldHandleCookies=false
        req.setValue(DanAPI.userAgent,forHTTPHeaderField:"User-Agent")
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        req.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        return req
    }
    static func parse(_ data:Data,name:String) throws -> Self {
        struct Account:Decodable {
            let name:String
            let level:Int
            let is_banned,is_deleted:Bool
        }
        guard let users=try? JSONDecoder().decode([Account].self,from:data) else { throw DanAccessIssue.unavailable }
        guard users.count==1,let row=users.first,normalized(row.name)==normalized(name) else { throw DanAccessIssue.missing }
        if row.is_banned || row.is_deleted { return .unavailable }
        if row.level==10 { return .restricted }
        guard row.level>=20 else { throw DanAccessIssue.unavailable }
        return .member
    }
}

actor DanIQDB {
    static let shared=DanIQDB()
    private var pool: ResearchSessionPool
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
        pool = ResearchSessionPool(cfg)
    }

    func checkPublicName(_ name:String) async throws -> DanPublicLevel {
        let request=try DanPublicLevel.request(name)
        let body=try await fetch(request,publicCheck:true)
        return try DanPublicLevel.parse(body,name:name)
    }

    func query(_ account:DanGrant,thumbnail:Data?=nil) async throws -> [DanHit] {
        let body=try await fetch(account.request(thumbnail:thumbnail),publicCheck:false)
        guard let hits=try? JSONDecoder().decode([DanHit].self,from:body),hits.count<=5,
              thumbnail != nil || hits.isEmpty else { throw StudioError("D 站查询响应格式不符。") }
        return hits
    }

    private func fetch(_ request:URLRequest,publicCheck:Bool) async throws -> Data {
        let rate=StudioError("D 站限流中，请稍后再试。")
        guard ContinuousClock.now>=paused else { throw rate }
        let turn=max(next,ContinuousClock.now)
        next=turn.advanced(by:.seconds(1))
        try await Task.sleep(until:turn,clock:.continuous)
        guard ContinuousClock.now>=paused else { throw rate }
        do {
            try Task.checkCancellation()
            let route = await ResearchNode.shared.route
            let (stream,res)=try await pool.session(for:route).bytes(for:request)
            guard let http=res as? HTTPURLResponse,http.url==request.url else { throw StudioError("D 站响应无效。") }
            if http.statusCode==429 {
                let delay=Int(http.value(forHTTPHeaderField:"Retry-After") ?? "") ?? 60
                paused=ContinuousClock.now.advanced(by:.seconds(min(3600,max(60,delay))))
                throw rate
            }
            if (300...399).contains(http.statusCode) { throw StudioError("已阻止跳转，请在 D 站官网完成登录验证。") }
            if http.statusCode>=500 { throw StudioError("D 站暂时无法查询（HTTP \(http.statusCode)）。") }
            let denied=http.statusCode==403
            let limit=denied || publicCheck ? 32*1024 : 2*1024*1024
            if denied {
                var detail=Data()
                if !publicCheck,http.mimeType=="application/json" {
                    for try await byte in stream {
                        if detail.count>=limit { break }
                        detail.append(byte)
                    }
                }
                throw DanAccessIssue.classify(http,body:detail,publicCheck:publicCheck) ?? DanAccessIssue.denied
            }
            if let issue=DanAccessIssue.classify(http,body:Data(),publicCheck:publicCheck) { throw issue }
            guard http.statusCode==200 || (!publicCheck && http.statusCode==201) else {
                throw StudioError("D 站暂时无法查询（HTTP \(http.statusCode)）。")
            }
            guard http.mimeType=="application/json",http.expectedContentLength<=Int64(limit) else {
                throw StudioError("D 站响应格式异常，请检查官网是否要求验证。")
            }
            var body=Data()
            for try await byte in stream {
                guard body.count<limit else { throw StudioError("D 站响应过大，已停止。") }
                body.append(byte)
            }
            try Task.checkCancellation()
            return body
        } catch is CancellationError { throw CancellationError() }
        catch let e as DanAccessIssue { throw e }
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

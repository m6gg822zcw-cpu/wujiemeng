import UIKit

// The hand-curated reference groups and all sample positions refer to the
// same immutable snapshot. A partial download can never reassign an artist.
actor VisionSource {
    static let shared=VisionSource()
    struct Entry:Decodable {
        let id,title,tags:String
        let negative,image,assetCodexId,assetRev,rating:String?
        let path:[String]
        var visible:Bool { (rating==nil || rating=="safe") && image != nil && !tags.isEmpty }
        var mix:Bool {path.first=="画风组词典"}
    }
    struct Book:Decodable {let entries:[Entry]}
    struct Index {
        let cards:[String:Entry]
        let solo:[String:Entry]
        let mixes:[Entry]
    }
    private var books=[String:Index]()
    private let session:URLSession = {
        let c=URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest=12
        c.timeoutIntervalForResource=50
        c.httpCookieStorage=nil
        c.urlCredentialStorage=nil
        c.httpMaximumConnectionsPerHost=4
        return URLSession(configuration:c)
    }()
    static func book(_ model:String)->String? {
        if model==Settings.full5 {return "artist_nai5_personal"}
        return model.hasPrefix("nai-diffusion-4-5-") ? "artist_nai45_personal":nil
    }
    private static let domain="assets.quicktagcloud.com"
    private func fetch(_ path:String,digest:String?=nil,cap:Int) async throws ->Data {
        try Task.checkCancellation()
        let key=digest ?? ModelCache.digest(Data(path.utf8))
        let folder=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("VisionSource")
        let cache=folder.appendingPathComponent(key)
        if let data=try? Data(contentsOf:cache),data.count<=cap,digest==nil || ModelCache.digest(data)==key {return data}
        guard let url=URL(string:"https://"+Self.domain+"/"+path),url.host==Self.domain else {throw StudioError("样图地址无效")}
        let (data,response)=try await session.data(from:url)
        try Task.checkCancellation()
        guard response.url?.host==Self.domain,response.url?.scheme=="https",
              (response as? HTTPURLResponse)?.statusCode==200,!data.isEmpty,data.count<=cap,
              digest==nil || ModelCache.digest(data)==key else {throw StudioError("法典数据未通过版本或完整性检查")}
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try? data.write(to:cache,options:.atomic)
        return data
    }
    private func object(_ hash:String) async throws ->Data {
        try await fetch("data/objects/sha256/"+String(hash.prefix(2))+"/"+hash+".json",digest:hash,cap:24_000_000)
    }
    private func index(_ book:String) async throws ->Index {
        if let value=books[book] {return value}
        let isV5=book=="artist_nai5_personal"
        let hash=isV5 ? "71c4993dcc629eb409f35c178f06abe2223c412b5299a6e819709cbddab8a01f":"76b53dfdaf3b290c8e20b106df557a8b8379ee06d41827174b8d0924e29bf8fd"
        let data=try await object(hash)
        let entries=try JSONDecoder().decode(Book.self,from:data).entries
        guard entries.filter({$0.mix}).count==(isV5 ? 1178:1134) else {throw StudioError("分册与画法档案不一致")}
        var cards=[String:Entry](),singles=[String:Entry](),mixes=[Entry]()
        for item in entries where item.visible {
            cards[item.id]=item
            if item.mix {mixes.append(item)}
            else if !isV5,item.tags.hasPrefix("artist:"),!item.tags.contains(",") {
                singles[PromptBuilder.artistKey(item.tags)]=item
            }
        }
        let result=Index(cards:cards,solo:singles,mixes:mixes)
        books[book]=result
        return result
    }
    func nearby(_ row:RosterRow) async throws ->[RosterRow] {
        let shards=PaintAtlas.shared.near
        guard row.id>=0,shards.indices.contains(row.id/512) else {return []}
        let data=try await object(shards[row.id/512])
        let links=try JSONDecoder().decode([[Int]].self,from:data)
        guard links.indices.contains(row.id%512) else {return []}
        let roster=PaintAtlas.roster
        return links[row.id%512].compactMap{roster.indices.contains($0) ? roster[$0]:nil}
    }
    func picture(_ e:Entry,book:String) async throws ->VisualCard {
        guard let file=e.image,e.visible,!file.contains(".."),!file.contains(":") else {throw StudioError("无可用样图")}
        let base=e.assetCodexId ?? book
        guard let path=("images/"+base+"/"+file).addingPercentEncoding(withAllowedCharacters:.urlPathAllowed) else {
            throw StudioError("样图路径无效")
        }
        let bytes=try await fetch(path+(e.assetRev.map{"?v="+$0} ?? ""),cap:9_000_000)
        guard let image=ImageLoader.load(bytes,limit:720) else {throw StudioError("样图暂不可用")}
        return VisualCard(key:e.id,title:e.title,image:image,path:e.path.joined(separator:" › "),
                          preview:e.tags,negative:e.negative ?? "",book:book)
    }
    func pictures(_ entries:[Entry],book:String) async ->[VisualCard] {
        await withTaskGroup(of:(Int,VisualCard?).self,returning:[VisualCard].self) { group in
            var ready=[(Int,VisualCard)]()
            for (i,e) in entries.enumerated() {
                group.addTask { (i,try? await self.picture(e,book:book)) }
            }
            for await (i,photo) in group {if let photo {ready.append((i,photo))}}
            return ready.sorted{$0.0<$1.0}.map{$0.1}
        }
    }
    func sample(_ row:RosterRow) async throws ->VisualCard {
        let book="artist_nai5_personal"
        let db=try await index(book)
        guard let e=db.cards[row.entry] else {throw StudioError("该画师暂无可用样图")}
        return try await picture(e,book:book)
    }
    func examples(_ groups:[Int],model:String,mode:Exploration,refill:Bool) async throws ->[Entry] {
        guard let book=Self.book(model) else {return []}
        let db=try await index(book)
        var seen=Set<String>(),buckets=[[Entry]]()
        let roster=PaintAtlas.roster
        for id in groups {
            guard let group=PaintAtlas.shared.group(id) else {continue}
            let reps=group.reps.compactMap{roster.indices.contains($0) ? roster[$0]:nil}
            let members=PaintAtlas.members[id] ?? []
            var batch=[Entry]()
            let ordered=refill ? Array(members.dropFirst(mode.exemplarCount))+reps:reps+members
            for row in ordered {
                guard let entry=db.cards[row.entry] ?? db.solo[PromptBuilder.artistKey(row.name)],
                      !entry.mix,seen.insert(entry.id).inserted else {continue}
                batch.append(entry)
                if batch.count==mode.exemplarCount {break}
            }
            if !batch.isEmpty {buckets.append(batch)}
        }
        var output=[Entry]()
        for i in 0..<mode.exemplarCount {
            for bucket in buckets where bucket.indices.contains(i) {output.append(bucket[i])}
        }
        return output
    }
    func combinations(groups:[Int],names:[String],keywords:[String],model:String,limit:Int,skip:Set<String>) async throws ->[Entry] {
        guard let book=Self.book(model) else {return []}
        let db=try await index(book)
        let artists=Set(names.map(PromptBuilder.artistKey))
        var groupNames=Set<String>()
        for group in groups.prefix(3) {
            for item in PaintAtlas.members[group] ?? [] {groupNames.insert(PromptBuilder.artistKey(item.name))}
        }
        let words=keywords.map{$0.lowercased().replacingOccurrences(of:"_",with:" ")}
        var ranked=[(Int,Entry)]()
        for e in db.mixes {
            if !skip.isEmpty && skip.contains(StyleFormula.hash([model,e.tags,e.negative ?? ""])) {continue}
            let text=e.tags.lowercased().replacingOccurrences(of:"_",with:" ")
            var score=words.filter{text.contains($0)}.count*2
            let raw=e.tags as NSString
            var matching=Set<String>()
            for m in FormulaSyntax.namePattern.matches(in:e.tags,range:NSRange(location:0,length:raw.length)) {
                let key=PromptBuilder.artistKey(raw.substring(with:m.range(at:1)))
                if artists.contains(key) {score+=12}
                if groupNames.contains(key) {matching.insert(key)}
            }
            score+=min(matching.count,3)
            if score>0 {ranked.append((score,e))}
        }
        ranked.sort {a,b in a.0==b.0 ? a.1.id<b.1.id:a.0>b.0}
        return ranked.prefix(limit).map{$0.1}
    }
}


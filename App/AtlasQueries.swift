import Foundation

// Only use appearance statistics for comparing pictures. Each web lane gets
// a small vocabulary backed by real rows in that model's pinned book.
struct AtlasQueryBook:Decodable {
    let solo,mix:[[String]]
    let technique:[String:String]
    private static let books=(try? JSONDecoder().decode([String:AtlasQueryBook].self,from:Data(atlasQueryJSON.utf8))) ?? [:]
    static func book(_ model:String)->Self? {
        if model==Settings.full5 {return books["5"]}
        if model.hasPrefix("nai-diffusion-4-5-") {return books["45"]}
        return nil
    }
    static func descriptive(_ raw:String)->Bool {
        let value=raw.lowercased().replacingOccurrences(of:"_",with:" ").replacingOccurrences(of:"-",with:" ")
        let compact=value.filter{!$0.isWhitespace}
        let terms=["高对比","低对比","强对比","弱对比","冷暖对比","冷暖反差","鲜艳","高饱和","低饱和","暖色调","冷色调","highcontrast","lowcontrast","strongcontrast","colorcontrast","vibrantcolors","mutedcolor","warmcolors","coolcolors","highsaturation","lowsaturation"]
        return terms.contains{compact.contains($0)}
    }
    static func focused(_ terms:[PaintTerm])->[PaintTerm] {
        terms.filter{!descriptive($0.label) && !descriptive($0.search)}
    }
    func verified(_ topics:[PaintTerm],hints:[String])->[String] {
        let aliases=[
            "厚涂":["painterly"],"水墨":["ink (medium)"],"轮廓光":["rim light"],
            "可见笔触":["visible brushstrokes"],"半写实":["semi realistic"],
            "日系半写实":["semi-realistic"],"逆光":["backlight"],"平涂":["flat colors"],
            "粗线":["thick outlines"],"赛璐璐":["anime coloring"],"油画":["oil painting (medium)"]
        ]
        var used=Set<String>(),out=[String]()
        func collect(_ key:String) {
            let word=key.lowercased().replacingOccurrences(of:"_",with:" ")
            if let valid=technique[word],!Self.descriptive(valid),used.insert(valid).inserted {out.append(valid)}
        }
        for term in Self.focused(topics) {
            collect(term.search)
            if let variant=aliases[term.label],technique[term.search]==nil {for alt in variant {collect(alt)}}
        }
        for hint in hints {collect(hint)}
        return out
    }
    func queries(soloLane:Bool,groups:[Int],topics:[PaintTerm],hints:[String],used:Set<String>,limit:Int)->[String] {
        let table=soloLane ? solo:mix
        let buckets=groups.prefix(4).compactMap {table.indices.contains($0) ? table[$0]:nil}
        let artists=DiscoveryOrder.interleave(buckets)
        let terms=soloLane ? []:verified(topics,hints:hints)
        var out=[String]()
        var seen=used
        for query in terms+artists where !Self.descriptive(query) && seen.insert(query).inserted {
            out.append(query)
            if out.count>=limit {break}
        }
        return out
    }
}


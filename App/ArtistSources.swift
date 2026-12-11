import Foundation

struct ArtistSource: Identifiable {
    enum Fit: Int, CaseIterable {
        case preferred, exact, family, unspecified, other

        var title: String {
            switch self {
            case .preferred: return "首选法典"
            case .exact: return "当前底模"
            case .family: return "同代参考 · 核对 Full / Curated"
            case .unspecified: return "按词条核对底模"
            case .other: return "跨底模参考 · 需要测图"
            }
        }
    }
    let id: String
    let name: String
    let url: String
    let purpose: String
    let coverage: String
    let fit: Fit

    init(_ id: String, _ name: String, _ url: String, _ purpose: String, _ coverage: String, _ fit: Fit) {
        self.id = id
        self.name = name
        self.url = url
        self.purpose = purpose
        self.coverage = coverage
        self.fit = fit
    }

    var summary: [String: String] {
        ["id":id, "name":name, "purpose":purpose, "models":coverage, "fit":fit.title]
    }

    static func addressKey(_ address: String) -> String {
        guard var parts = URLComponents(string: address) else { return address }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        if parts.path.isEmpty { parts.path = "/" }
        if parts.path.count > 1 && parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.string ?? address
    }
}

extension Settings {
    var artistSources: [ArtistSource] {
        let v5 = naiModel == Self.full5
        let v45 = naiModel.hasPrefix("nai-diffusion-4-5-")
        let v4 = !v45 && naiModel.hasPrefix("nai-diffusion-4-")
        let assistant = "https://github.com/2332239652/novelai-assistant/blob/master/"
        let primary = codexURL.trimmingCharacters(in: .whitespacesAndNewlines)
        var sites: [ArtistSource] = []
        if ArtistSource.addressKey(primary) != ArtistSource.addressKey(Self.atlas),
           let url = URL(string: primary), url.scheme?.lowercased() == "https", url.host != nil,
           url.user == nil, url.password == nil {
            sites.append(ArtistSource("custom", "自定义首选法典", primary, "自选来源", "按词条确认", .preferred))
        }
        sites.append(ArtistSource("quicktag", "QuickTagCloud 法典", Self.atlas, "画师串与样图", "站内分册", sites.isEmpty ? .preferred : .unspecified))
        sites.append(ArtistSource("mix-v5", "社区 V5 画师串", assistant + "v5-confirmed-artist-strings.md",
                                  "带权重配方", "V5 Full 社区测图", v5 ? .exact : .other))
        sites.append(ArtistSource("mix-v45", "社区 V4.5 画师串", assistant + "artist-strings.md",
                                  "带权重配方", "V4.5，内分 Curated、Full 和通用条目", v45 ? .family : .other))
        if v5 || v45 {
            let model = v5 ? "V5" : "V4.5"
            sites.append(ArtistSource("tags", "TAGs · " + model, "https://tags.gallery/en/" + (v5 ? "v5" : "v4-5"),
                                      "单画师样图对照", model, .family))
        }
        sites.append(ArtistSource("grimoire", "NAI Grimoire 施法全书",
                                  "https://github.com/renchonghan/NAI-Grimoire#画风组合速查--verified-art-style-combos",
                                  "画师组合比例表", "组合表未标底模", .unspecified))
        sites.append(ArtistSource("sese", "SeSe 画风指南", "https://sese2000ai.com/novelai-v45-art-style-guide/",
                                  "画师混合示例与写法", "V5 / V4.5 指南，逐例核对", v5 || v45 ? .family : .other))
        sites.append(ArtistSource("myspell", "MySpellStorage 画风合成",
                                  "https://myspellstorage.com/【novelai-v3】アーティスト名による絵柄の影響【絵柄/",
                                  "双画师配比与对照图", "V4 与 V3 分节对照", v4 ? .family : .other))
        sites.append(ArtistSource("nai-bot", "NovelAI Bot 画师及画风", "https://nai-bot.pages.dev/ArtistStyle/",
                                  "常用画风串", "按条目确认", .unspecified))
        sites.append(ArtistSource("pingu", "Pingu 融合画风图鉴", "https://nai-bot.pages.dev/法典/artists-gallery/",
                                  "多画师融合配方与对照图", "V3", .other))
        var seen = Set<String>()
        let unique = sites.filter { seen.insert(ArtistSource.addressKey($0.url)).inserted }
        return ArtistSource.Fit.allCases.flatMap { fit in unique.filter { $0.fit == fit } }
    }

    var targetModelInfo: [String: Any] {
        ["id":naiModel, "label":naiLabel,
         "rule":"优先当前底模和 Full/Curated 版本；来源只标代际时逐条核对，跨版本标明待测。保持用户选择的生图模型。"]
    }
    // Imported plugins can still navigate directly with targetNAI.sources[].url.
    var targetNAI: [String: Any] {
        var model = targetModelInfo
        model["sources"] = artistSources.map { $0.summary.merging(["url":$0.url]) { _, url in url } }
        return model
    }
}

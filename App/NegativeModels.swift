import Foundation

enum NegativeGroup:String,Codable,CaseIterable {
    case quality="基础画质", anatomy="结构修正", style="画风纠偏", defect="本轮缺陷"
}
struct NegativeRule:Codable,Identifiable,Equatable {
    var id=UUID()
    var tag:String
    var group:NegativeGroup
    var weight:Double=1
    var enabled:Bool=true
    var locked:Bool=false
    var reason:String=""
    var issue:String? // nil = always in base; else activated only by this observed code
}
struct NegativeProfile:Codable,Equatable {
    var enabled=true
    var autoTune=true
    var maxTests=2
    var rules:[NegativeRule]
    static let standard=NegativeProfile(rules:NegativeEngine.defaults)
}
extension Settings {
    var ucProfile:NegativeProfile {
        get { negativeProfile ?? .standard }
        set { negativeProfile=newValue }
    }
}
struct NegativeIssue:Codable,Equatable {
    var code:String
    var evidence:String
}
struct NegativeEdit:Codable,Equatable {
    var anchor:UUID
    var rule:NegativeRule
    var issue:NegativeIssue
}
struct NegativeEffect:Codable,Identifiable {
    var id:UUID // TestImage.id
    var reference,model,style,artistKey:String
    var edit:NegativeEdit
    var kept:Bool
    var styleDelta,contentDelta:Int
}

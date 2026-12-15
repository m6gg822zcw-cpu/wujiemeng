import SwiftUI

// Only the scene goes through this filter. Never tokenize a library formula or UC here.
enum SubjectTags {
    private static let filters:[(NSRegularExpression,String)] = [
        (#"<[^<>]*>"#, " "),
        (#"[，、;\r\n；|]+"#, ","),
        (#"[:：]{2}(?=\s*[,}\]\)]|$)"#, " "),
        (#"(?<![\p{L}\p{N}_.])[-+]?(?:\d+(?:\.\d*)?|\.\d+)\s*[:：]{2}"#, " "),
        (#"[:：]{2}"#, " "),
        (#"[:：]\s*[-+]?(?:\d+(?:\.\d*)?|\.\d+)(?=\s*(?:[)\]}>）,]|$))"#, " "),
        (#"[\[\]{}()（）【】<>\\]+"#, " "),
        (#"(?i)(?:^|,)\s*(?:positive|subject|scene|绘画主体|主体|正面)\s*[:：]"#, ","),
        (#"(?:^|,)\s*[-+]?(?:\d+(?:\.\d*)?|\.\d+)\s*[:：](?!\d)"#, ","),
        (#"\s+"#, " ")
    ].map { (try! NSRegularExpression(pattern:$0.0),$0.1) }
    private static let rejected=try! NSRegularExpression(pattern:#"(?i)^(?:(?:artist|lora|embedding|weight|negative|uc|负面)\s*[:：_]|(?:masterpiece|best quality|amazing quality|very aesthetic|expert shading|absurdres|highres|break|and|[-+.\d]+)$)"#)
    static func plain(_ input:String)->String {
        var value=input
        for (regex,replacement) in filters {
            value=regex.stringByReplacingMatches(in:value,range:NSRange(value.startIndex...,in:value),withTemplate:replacement)
        }
        return value.split(separator:",").compactMap { part -> String? in
            let tag=part.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !tag.isEmpty,rejected.firstMatch(in:tag,range:NSRange(tag.startIndex...,in:tag))==nil else { return nil }
            return tag
        }.joined(separator:", ")
    }
    static func required(_ input:String)throws->String {
        let value=plain(input)
        guard !value.isEmpty else { throw StudioError("绘画主体没有可用内容，请填写人物、物体或场景") }
        return value
    }
}

extension Recipe {
    // Earlier versions saved the raw style string from the web browser in scene.
    var separatingLegacyStyle:Recipe {
        var result=self
        if formula==nil && artists.isEmpty && style.isEmpty &&
            (analysis=="网页画师串" || (originalPage != nil && scene.lowercased().contains("artist:"))) {
            result.style=scene
            result.scene=""
        }
        return result
    }
    func forSending() throws -> Recipe {
        var result=separatingLegacyStyle
        if !result.scene.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            result.scene=try SubjectTags.required(result.scene)
        }
        return result
    }
}

struct SubjectTrial {
    let title:String
    let check:String
    let text:String
    static let cases=[
        SubjectTrial(title:"站台读书",check:"坐姿、双手握书、双脚分离",text:"one adult woman, short dark bob, navy work jacket, white shirt, ochre scarf, sitting on a wooden bench, reading an open blue book, holding the book with both hands, left hand and right hand visible on opposite covers, brown boots, feet planted separately, full body, three quarter view, autumn railway platform"),
        SubjectTrial(title:"雨中相遇",check:"两人左右站位、雨伞和纸袋归属",text:"two adults, one adult woman in a mustard yellow raincoat on the left, one adult man in a teal coat on the right, standing a step apart, woman holding a red umbrella, man carrying a brown paper grocery bag, both facing each other, full bodies, shoes visible, wet city sidewalk, evening after rain"),
        SubjectTrial(title:"桌边静物",check:"物件数量、杯柄和遮挡关系",text:"a blue mug with a handle on the right, a white plate on the left, two green pears on the plate, a folded napkin behind the plate, wooden kitchen table, eye level view, no humans")
    ]
}

struct SubjectTrialPanel:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var agent:AgentEngine
    let recipe:Recipe
    @State private var selection=0
    @State private var inspect=false
    @State private var expanded=false
    private func section(_ title:String,_ text:String)->some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).foregroundStyle(Theme.violet).font(.subheadline.bold())
            Text(text.isEmpty ? "无":text).font(.footnote).textSelection(.enabled)
        }
    }
    var body:some View {
        DisclosureGroup(isExpanded:$expanded) {
            if expanded {
                let sample=SubjectTrial.cases[selection]
                VStack(alignment:.leading,spacing:12) {
                    Picker("选择主体",selection:$selection) {
                        ForEach(SubjectTrial.cases.indices,id:\.self) { i in Text(SubjectTrial.cases[i].title).tag(i) }
                    }.pickerStyle(.segmented)
                    Text("重点检查 · "+sample.check).font(.footnote).foregroundStyle(.secondary)
                    if let parts=try? PromptBuilder.parts(recipe.withSceneTags(sample.text),library:store.state.artists) {
                        section("正面 · 画师与画法",parts.positive)
                        section("绘画主体 · 不加权",parts.subject)
                        section("负面",parts.negative)
                        Toggle("生成后检查结构",isOn:$inspect)
                        Text(inspect ? "另调用一次视觉模型，仅发送新图与主体要求。结果保存在画廊，可能计费。":"仅生成 1 张，保留当前配方和历史最佳，不参与自动调权或学习。")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("用此主体生成 1 张") { agent.manualTest(trial:sample,inspect:inspect) }
                            .buttonStyle(.borderedProminent)
                    } else { Text("当前配方校验未通过，请先检查画师和原方。").foregroundStyle(.orange) }
                }.padding(.vertical,8)
            }
        } label: { Label("换主体测试",systemImage:"person.2") }
    }
}

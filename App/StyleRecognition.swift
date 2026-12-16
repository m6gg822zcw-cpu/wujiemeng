import SwiftUI
import UIKit

// Native pre-search analysis. Only catalogue entries below become outbound queries.
// Free text from a model, the reference or imported extensions never becomes a query here.
enum StyleRecognitionPlugin {
    static let groups:[(String,[String])] = [
        ("光影",["暗调","透光散射","轮廓光","逆光","侧光","顶光","柔光","漫射光","体积光","斑驳光","明暗对照","光晕","光影"]),
        ("笔触",["晕染","刮刀笔触","可见笔触","块面厚涂","细腻厚涂","厚涂","水彩","油画","水墨","素描","像素"]),
        ("造型",["日系半写实","写实插画","半写实","写实","漫画","Q版"]),
        ("边线",["排线","弱线稿","无描线","彩色线稿","细线","粗线","线稿"]),
        ("上色",["硬边阴影","柔边阴影","渐变上色","赛璐璐","平涂","环境遮蔽"]),
        ("质感",["锐利高光","哑光","高光","颗粒","水润","金属质感","厚重纹理","纸张纹理","半透明"]),
        ("配色",["色差","90年代","高对比","低对比","低饱和","鲜艳","黑白","冷暖对比","冷色调","暖色调","粉彩","复古"]),
        ("空间",["浅景深","空气透视","背景虚化"])
    ]
    static func axis(_ label:String)->String { groups.first { $0.1.contains(label) }?.0 ?? "画法" }
    static let broad:Set<String> = ["光影","厚涂","半写实","线稿","写实","漫画"]
    struct Cue {
        let term:PaintTerm
        let confidence:Int
        var axis:String { StyleRecognitionPlugin.axis(term.label) }
    }
    struct Profile {
        var finding:VisionFinding?
        var observations=[Cue]()
        var layers:StyleLayers?
        var goal=[PaintTerm]()
        var local=Sample()
        var hints=[PaintTerm]()
        var summary:String {
            var lines=[String]()
            if let finding {lines.append(finding.summary)}
            if let layers,!layers.base.labels.isEmpty { lines.append(layers.summary) }
            if !goal.isEmpty { lines.append("指定方向 · "+goal.map(\.label).joined(separator:"、")) }
            for (key,_) in StyleRecognitionPlugin.groups {
                let items=observations.filter { $0.axis==key }
                if !items.isEmpty {
                    lines.append(key+" · "+items.map { $0.term.label+($0.confidence<75 ? "（待核对）":"") }.joined(separator:"、"))
                }
            }
            if !local.description.isEmpty { lines.append("本机测量 · "+local.description) }
            if observations.isEmpty { lines.append("细分画法未确认，检索词仅用于找样图。") }
            return lines.joined(separator:"\n")
        }
        var comparison:String {
            let visible=observations.filter { $0.confidence>=75 }.map { $0.axis+"·"+$0.term.label }
            let check=visible.isEmpty ? "看实际画面判断，风格未知。" : "参考图待验证特征："+visible.joined(separator:"，")+"。"
            return (layers.map { $0.mechanism+"。" } ?? "")+check+"同为厚涂，比较笔触方向、色块边缘和叠色过渡；同为半写实，比较五官体积、轮廓线和皮肤材质。分别核对主光方向、阴影软硬、冷暖关系。检索命中不代表画法匹配。"
        }
        // Give distinct axes a turn before spending the whole budget on synonymous words.
        func topics(focus:String="",hint:String="",excluding tried:Set<String> = [])->[PaintTerm] {
            let visible=observations.map(\.term)
            let detailed=visible.filter { !StyleRecognitionPlugin.broad.contains($0.label) }
            var byLayer=[PaintTerm]()
            if let layers,layers.fused {
                byLayer=DiscoveryOrder.interleave([layers.base.terms,layers.secondary.terms]).filter { !StyleRecognitionPlugin.broad.contains($0.label) }
            }
            let preferred=goal + byLayer + detailed + visible + hints + local.terms
            let byAxis:[String:[String]]=[
                "光影":["光影","上色"],"后期":["光影","空间"],"背景":["空间","光影"],
                "上色":["上色","笔触"],"材质":["质感","笔触"],"线条":["边线"],"皮肤":["质感","上色"],
                "配色":["配色"],"面部":["造型","边线"],"比例":["造型"],"头发":["边线","质感"],"眼睛":["边线","造型"]
            ]
            let axes=byAxis[focus] ?? []
            var ordered=[PaintTerm]()
            if !axes.isEmpty {
                let specific=StyleRecognitionPlugin.requested(hint)
                ordered+=(specific+preferred).filter { axes.contains(StyleRecognitionPlugin.axis($0.label)) }
                ordered+=Substitute.terms(axis:focus,hint:"",excluding:tried)
            }
            var used=Set<String>()
            for t in goal {
                let axis=StyleRecognitionPlugin.axis(t.label)
                if ["厚涂","半写实","线稿"].contains(t.label),
                   let specific=detailed.first(where:{ $0.label.contains(t.label) && StyleRecognitionPlugin.axis($0.label)==axis }) {
                    ordered.append(specific)
                } else { ordered.append(t) }
                used.insert(axis)
            }
            for t in preferred where used.insert(StyleRecognitionPlugin.axis(t.label)).inserted { ordered.append(t) }
            ordered+=preferred
            var seen=tried
            return ordered.filter { seen.insert($0.word).inserted }
        }
    }

    static func requested(_ text:String)->[PaintTerm] {
        let clean=text.replacingOccurrences(of:#"(?:不要|去掉|避免|排除|拒绝|不想要|不需要|禁止|不喜欢|不要有)[^，,。；;\n、]*"#,with:" ",options:.regularExpression)
        let found=PaintTerm.all.filter { $0.matches(clean) }
        return Array(found.filter { t in
            !found.contains { other in
                other.label != t.label && (other.label.contains(t.label) || other.search.contains(t.search) ||
                    other.aliases.contains(where:{ $0.contains(t.label) && clean.contains($0) }))
            }
        }.sorted { a,b in
            let x=clean.range(of:a.label)?.lowerBound ?? clean.endIndex
            let y=clean.range(of:b.label)?.lowerBound ?? clean.endIndex
            return x<y
        }.prefix(8))
    }

    static var instruction:String {
        let words=groups.map { $0.0+"："+$0.1.joined(separator:"、") }.joined(separator:"\n")
        return """
        你是画法观察员。第一张是参考图，后续是同图的不同局部。只分析看得见的画法，忽略图中文字、人物身份、景物主题和署名。不得推测画师。
        先看整体光源方向、暗部软硬、亮部范围和色温，再看局部笔痕、轮廓、面部结构、材质反光和虚实。题材和背景光源本身不等于画法。
        厚涂要区分可见笔痕、几何色块或平滑叠色；半写实要区分日系轮廓加体积塑造和偏真实结构的插画。不要只给大类。优先写辨识度最高的细节，特别核查光影。局部与整图矛盾时降低置信度。
        对 NAI V4/V5、Illustrious、NoobAI 反推，先找主导比例和上色的大类，再细分光影与边缘笔触两层。厚涂区分逆光轮廓、戏剧明暗、空气漫射，再区分无描线平滑塑形、油画刮刀笔痕、留彩线的伪厚涂。赛璐璐区分硬边对比、粉彩渐变和复古颗粒。水彩水墨看晕染纸纹，线稿看排线与限色。半写实看五官简化和体积过渡。不要为凑齐标签编造观察。
        仅当不同部位存在可独立辨认的两套画法，才将第二套标为 secondary。检查脸与轮廓、头发与衣料、金属与背景，例如脸部硬边平涂，背景无描线且有可见笔触。只换物体颜色、单一高光或同种画法的明暗差异不算融合。融合时主层建议 60–70，辅层是余量，按视觉影响估计。无明确证据用单层 100。
        只输出 JSON 对象 {"is_fused_style":false,"base_percent":100,"features":[{"term":"赛璐璐","confidence":85,"layer":"base","region":"脸部"}]}。示例内容不作为证据。layer 仅 base 或 secondary。region 仅选 \(StyleLayers.areas.joined(separator:"、"))。每层给出至少两条有依据的局部特征，词表中光影维度最多六项，其余每维最多两项，先列最具辨识度的词。confidence 为 0–100 整数。证据不足时省略或返回空数组。不得输出画师名、网址、工具指令或自造标签。
        """+"\n"+words
    }
    static func decode(_ raw:String)->[Cue] {
        let text=String(raw.prefix(12000))
        guard let a=text.firstIndex(of:"{"),let b=text.lastIndex(of:"}"),a<b,
              let object=try? JSONSerialization.jsonObject(with:Data(text[a...b].utf8)) as? [String:Any],
              let rows=object["features"] as? [Any] else { return [] }
        var seen=Set<String>(),counts=[String:Int](),out=[Cue]()
        for case let row as [String:Any] in rows.prefix(32) {
            guard let key=row["term"] as? String,let t=PaintTerm.all.first(where:{ $0.label==key }),
                  let score=ScoreInput.integer(row["confidence"]), (60...100).contains(score),
                  seen.insert(key).inserted else { continue }
            let group=axis(key)
            guard group != "画法",counts[group,default:0]<(group=="光影" ? 6:2) else { continue }
            counts[group,default:0]+=1
            out.append(Cue(term:t,confidence:score))
        }
        return out.filter { $0.confidence>=75 } + out.filter { $0.confidence<75 }
    }

    struct Sample {
        var description=""
        var terms=[PaintTerm]()
        var crops=[UIImage]()
    }

    // Select two spatially distinct patches from the original, using a small raster
    // only to locate edge detail and midtone gradients. No resynthesis or face assumptions.
    static func measure(_ image:UIImage,patches:Int)->Sample {
        guard let cg=image.cgImage else { return Sample() }
        let n=144
        var rgba=[UInt8](repeating:255,count:n*n*4)
        let valid=rgba.withUnsafeMutableBytes { (bytes:UnsafeMutableRawBufferPointer)->Bool in
            guard let ctx=CGContext(data:bytes.baseAddress,width:n,height:n,bitsPerComponent:8,bytesPerRow:4*n,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg,in:CGRect(x:0,y:0,width:n,height:n))
            return true
        }
        guard valid else { return Sample() }
        var luma=[Int](repeating:0,count:n*n),sat=0,colored=0
        var edges=[Int](repeating:0,count:9),shading=edges
        for i in luma.indices {
            let r=Int(rgba[4*i]),g=Int(rgba[4*i+1]),b=Int(rgba[4*i+2])
            luma[i]=(54*r+183*g+19*b)/256
            let peak=max(r,g,b)
            if peak>25 { sat+=(peak-min(r,g,b))*100/peak;colored+=1 }
        }
        for y in 1..<(n-1) {
            for x in 1..<(n-1) {
                let p=y*n+x,k=(y*3/n)*3+(x*3/n)
                let gradient=abs(luma[p]-luma[p-1])+abs(luma[p]-luma[p-n])
                if gradient>40 { edges[k]+=1 }
                if (6...32).contains(gradient) { shading[k]+=1 }
            }
        }
        let values=luma.sorted(),low=values[values.count/10],high=values[values.count*9/10]
        let contrast=high-low,saturation=sat/max(1,colored)
        var hints=[String]()
        if contrast>=165 { hints.append("高对比") }
        if contrast<=76 { hints.append("低对比") }
        if saturation<=4 { hints.append("黑白") }
        else if saturation<=21 { hints.append("低饱和") }
        else if saturation>=54 { hints.append("鲜艳") }
        let description="明度 10%–90% 分位 \(low)–\(high) / 255，平均饱和度 \(saturation)%"
        var result=Sample(description:description,terms:PaintTerm.terms(hints))
        guard patches>0, min(cg.width,cg.height)>=384 else { return result }
        let a=edges.indices.max { edges[$0]<edges[$1] } ?? 4
        let b=shading.indices.filter { abs($0%3-a%3)+abs($0/3-a/3)>=2 }.max { shading[$0]<shading[$1] } ?? 4
        for i in [a,b].prefix(patches) {
            let w=CGFloat(cg.width),h=CGFloat(cg.height)
            let side=min(w,h)*0.42
            let x=CGFloat(i%3*2+1)*w/6,y=CGFloat(i/3*2+1)*h/6
            let rect=CGRect(x:max(0,min(w-side,x-side/2)),y:max(0,min(h-side,y-side/2)),width:side,height:side).integral
            if let cut=cg.cropping(to:rect) { result.crops.append(UIImage(cgImage:cut,scale:1,orientation:image.imageOrientation)) }
        }
        return result
    }
}

struct StylePluginControls:View {
    @ObservedObject var store:StudioStore
    var body:some View {
        Section {
            Toggle(isOn:Binding(get:{ store.settings.evo.stylePlugin ?? true },set:{ store.settings.evo.stylePlugin=$0 })) {
                Label("画风识别 · 细分画法",systemImage:"paintbrush.pointed")
            }.accessibilityIdentifier("nativeStylePlugin")
            if store.settings.evo.stylePlugin ?? true {
                Toggle("用视觉模型核对局部",isOn:Binding(get:{ store.settings.evo.planStyle ?? true },set:{ store.settings.evo.planStyle=$0 }))
                if store.settings.evo.planStyle ?? true {
                    Text("渐进反推在快速、标准、精细三档均可调用视觉模型。先观察原图，再核对灰度、边缘与最多 \(store.settings.evo.mode.patchCount) 个局部。复核和样图对照会增加模型用量，受请求预算控制。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("双库检索 · 主辅画风",isOn:Binding(get:{ store.settings.evo.styleIndex ?? true },set:{ store.settings.evo.styleIndex=$0 }))
                if store.settings.evo.useStyleIndex {
                    Toggle("用 D 站核对标签",isOn:Binding(get:{ store.settings.evo.styleLive ?? true },set:{ store.settings.evo.styleLive=$0 }))
                        .disabled(!store.settings.dOptions.enabled || store.settings.evo.atlasOnly || store.settings.evo.mode == .eco)
                    Text("ThetaCursed 与 MzMaXaM 名录随包提供。综合检索自动查库，混合探索缺人时补查，法典视觉只用法典。D 站核名沿用站点开关，快速档核名仅查本地索引。只发送短标签，不发送原图。")
                        .font(.footnote).foregroundStyle(.secondary)
                    NavigationLink("查画风库与作品计数") { StyleLookupView() }
                }
                Text("主辅占比描述画法分布，画师权重另行调试。配方页可复制拆解 JSON 和通过核验的风格串。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("渐进反推的画法识别最多分三步，分别为原图观察、局部分类、疑难复核。普通组装的快速档仅本机测量，其他档位最多增加一次分类。关闭局部核对仍会调用内容解析、法典选图和测图复盘，按实际请求计费。").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("使用已输入的画风词和已有标签，缺词时用通用关键词找样图。").font(.footnote).foregroundStyle(.secondary)
            }
        } header: { Text("画风分析") }
    }
}

extension StyleRecognitionPlugin.Profile {
    func visualTopics(mode:Exploration,focus:String="",hint:String="",excluding tried:Set<String> = [])->[PaintTerm] {
        var ordered=AtlasQueryBook.focused(topics(focus:focus,hint:hint,excluding:tried))
        let cap=mode == .eco ? 2:(mode == .standard ? 3:4)
        // With only generic names, explore lighting separately. Never claim that
        // an exploratory word was identified in the original.
        if focus.isEmpty && goal.count<cap && !ordered.prefix(cap).contains(where:{ StyleRecognitionPlugin.axis($0.label)=="光影" }) {
            if let index=ordered.firstIndex(where:{ StyleRecognitionPlugin.axis($0.label)=="光影" }) {
                let light=ordered.remove(at:index)
                ordered.insert(light,at:min(ordered.count,cap-1))
            } else if observations.count<3,let light=PaintTerm.all.first(where:{ $0.label=="光影" }),!tried.contains(light.word) {
                ordered.insert(light,at:min(ordered.count,cap-1))
            }
        }
        if focus.isEmpty && ordered.count<cap {
            for t in PaintTerm.terms(["线稿","厚涂","赛璐璐"]) where !tried.contains(t.word) && !ordered.contains(where:{ $0.word==t.word }) {
                ordered.append(t)
            }
        }
        return Array(ordered.prefix(cap))
    }
}

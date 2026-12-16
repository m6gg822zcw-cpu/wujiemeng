import SwiftUI
import UIKit

struct ArtistCreator:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var agent:AgentEngine
    private enum Field:Hashable { case name,style,scene,negative }
    @FocusState private var field:Field?
    private enum PaletteDestination:String,Identifiable {
        case artists,style
        var id:String {rawValue}
    }
    @State private var palette:PaletteDestination?
    @State private var resetting=false
    @State private var testing=false
    @State private var replacing=false
    @State private var feedback=""
    @State private var preview:TestImage?

    private var draft:CreatorDraft {store.creatorDraft}
    private var unavailable:Bool {store.busy || !store.ready}
    private var model:String {
        let s=store.settings
        return "\(s.naiLabel) · \(s.width) × \(s.height) · 种子 \(s.seed)"
    }
    private var recent:TestImage? {
        guard let id=agent.creatorTestID else {return nil}
        return store.state.images.first { $0.id==id }
    }

    var body:some View {
        let compiled=Result<CreatorProduct,Error> {try draft.compile(settings:store.settings,library:store.state.artists)}
        let product=try? compiled.get()
        VStack(spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    heading
                    if let recent { latest(recent) }
                    texts
                    switch compiled {
                    case .success(let output):
                        CreatorPreview(output:output,library:store.state.artists,feedback:$feedback)
                    case .failure(let error):
                        if !draft.style.isEmpty || !draft.artists.isEmpty || !draft.scene.isEmpty || !draft.negative.isEmpty {
                            Label(error.localizedDescription,systemImage:"exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                    }
                }.padding(.horizontal,20).padding(.vertical,12)
                    .frame(maxWidth:760).frame(maxWidth:.infinity)
            }.scrollDismissesKeyboard(.interactively)
            actions(product)
        }
        .sheet(item:$palette) { destination in
            CreatorPalette(store:store,initial:destination == .style ? .style:.artists)
        }
        .onChange(of:agent.creatorTestID) { _,id in
            if id != nil {feedback="测图已存入画廊，可在页首查看"}
        }
        .sheet(item:$preview) { image in
            OriginalImagePreview(url:Disk.imageURL(image.file))
        }
        .task(id:feedback) {
            guard !feedback.isEmpty else {return}
            do {
                try await Task.sleep(for:.seconds(3))
                feedback=""
            } catch {}
        }
    }

    private var heading:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                DreamHeading(title:"画师串创作",detail:store.settings.naiLabel+" · 独立草稿")
                Button { field=nil;resetting=true } label: {
                    Image(systemName:"arrow.counterclockwise").frame(width:44,height:44)
                }.accessibilityLabel("清空创作草稿").accessibilityIdentifier("creator-clear")
                    .disabled(unavailable || draft==CreatorDraft())
                    .confirmationDialog("清空创作草稿？",isPresented:$resetting,titleVisibility:.visible) {
                        Button("清空草稿",role:.destructive) {
                            guard !unavailable else {return}
                            store.creatorDraft=CreatorDraft()
                            feedback="已清空草稿"
                        }
                    } message: {Text("草稿中的锁定项也会移除。已保存的配方和测图会保留。")}
            }
            HStack {
                Image(systemName:"pencil.line").foregroundStyle(Theme.violet)
                TextField("配方名 · 可留空",text:$store.creatorDraft.name)
                    .focused($field,equals:.name).submitLabel(.done)
                    .accessibilityIdentifier("creator-name")
                Text("自动存草稿").font(.caption).foregroundStyle(.secondary)
            }.frame(minHeight:38).disabled(unavailable)
            Divider()
        }
    }

    private func latest(_ image:TestImage)->some View {
        Button {preview=image} label: {
            HStack(spacing:12) {
                GalleryImage(name:image.file,limit:240).frame(width:56,height:64)
                    .clipShape(RoundedRectangle(cornerRadius:7))
                VStack(alignment:.leading,spacing:4) {
                    Text("最近一次创作测图").font(.subheadline.bold()).foregroundStyle(Theme.ink)
                    Text("\(image.settings.naiLabel) · 种子 \(image.seed)").font(.caption).foregroundStyle(.secondary)
                    if let note=image.qualityHold {Text(note).font(.caption).foregroundStyle(.orange)}
                }
                Spacer()
                Image(systemName:"arrow.up.left.and.arrow.down.right").foregroundStyle(Theme.cyan)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("放大查看测图")
    }

    private func title(_ index:String,_ name:String)->some View {
        HStack(spacing:9) {
            Text(index).font(.caption.monospaced().bold()).foregroundStyle(Theme.violet)
            Text(name).font(.headline).accessibilityAddTraits(.isHeader)
        }
    }

    private func openPalette(style:Bool) {
        field=nil
        palette=style ? .style:.artists
    }

    private func editor(_ hint:String,_ text:Binding<String>,_ target:Field)->some View {
        TextField(hint,text:text,axis:.vertical)
            .font(.subheadline.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never)
            .lineLimit(1...6).focused($field,equals:target)
            .frame(maxWidth:.infinity,minHeight:38,alignment:.leading)
    }

    private var texts:some View {
        VStack(alignment:.leading,spacing:12) {
            VStack(alignment:.leading,spacing:2) {
                HStack {
                    title("01","画风词")
                    Spacer()
                    Button {openPalette(style:true)} label: {
                        Label("挑选画风",systemImage:"paintpalette").frame(minHeight:38)
                    }.font(.subheadline).accessibilityIdentifier("creator-styles")
                }
                editor("watercolor, soft lighting",$store.creatorDraft.style,.style)
                    .accessibilityIdentifier("creator-style")
            }
            Divider()
            artists
            Divider()
            VStack(alignment:.leading,spacing:6) {
                HStack {
                    title("03","绘画主体")
                    Spacer()
                    Text("自动去权重").font(.caption).foregroundStyle(.secondary)
                }
                editor("人物、动作或场景的英文标签",$store.creatorDraft.scene,.scene)
                    .accessibilityIdentifier("creator-subject")
            }
            Divider()
            negatives
            Divider()
        }.disabled(unavailable)
    }

    private var artists:some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                title("02","画师组合")
                if !draft.artists.isEmpty {
                    Text("\(draft.artists.filter(\.enabled).count)/\(draft.artists.count)")
                        .font(.caption.monospacedDigit()).foregroundStyle(Theme.violet)
                }
                Spacer()
                Button {openPalette(style:false)} label: {
                    Label("添加画师",systemImage:"plus").frame(minHeight:38)
                }.font(.subheadline.bold()).accessibilityIdentifier("creator-palette")
            }
            if draft.artists.isEmpty {
                Text("可以先单测画风，再逐位加入画师。支持手动输入和粘贴带权重的画师串。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(draft.artists) { artist in
                    CreatorArtistRow(artist:artist,draft:$store.creatorDraft)
                }
            }
        }
    }

    private var negatives:some View {
        VStack(alignment:.leading,spacing:2) {
            HStack {
                title("04","负面词")
                Spacer()
                Button("套用基础词") {
                    field=nil
                    if draft.negative.isEmpty {applyNegative()} else {replacing=true}
                }.font(.subheadline).frame(minHeight:38)
                    .accessibilityIdentifier("creator-baseline")
                    .confirmationDialog("替换这份草稿的负面词？",isPresented:$replacing,titleVisibility:.visible) {
                        Button("替换为基础词",role:.destructive) {applyNegative()}
                    } message: {Text("采用「负面词管理」中的基础词，跳过与当前正面冲突的项。")}
            }
            editor("可留空，或输入 NAI 负面词",$store.creatorDraft.negative,.negative)
                .accessibilityIdentifier("creator-negative")
        }
    }

    private func applyNegative() {
        guard !unavailable else {return}
        let text=[draft.style,SubjectTags.plain(draft.scene)].joined(separator:", ")
        let base=NegativeEngine.baseline(profile:store.settings.ucProfile,positive:text)
        guard !base.isEmpty else {
            feedback="没有适用的基础词，草稿未变"
            return
        }
        store.creatorDraft.negative=base
        feedback="已套用基础负面词"
    }

    private func actions(_ product:CreatorProduct?)->some View {
        VStack(spacing:8) {
            Divider()
            if !feedback.isEmpty {
                Text(feedback).font(.footnote.bold()).foregroundStyle(Theme.cyan).lineLimit(2)
            }
            if field != nil {
                HStack {
                    Text("草稿保存在本机").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("完成输入"){field=nil}.frame(minHeight:40)
                }.padding(.horizontal,20)
            } else {
                HStack(spacing:12) {
                    Button {
                        do {
                            let recipe=try store.saveCreator(draft)
                            feedback="已存入配方 · "+recipe.name
                        } catch {store.notice=error.localizedDescription}
                    } label: {
                        Label("保存配方",systemImage:"tray.and.arrow.down")
                            .frame(maxWidth:.infinity,minHeight:28)
                    }.buttonStyle(.bordered).accessibilityIdentifier("creator-save")
                    Button { testing=true } label: {
                        Label("试画 1 张",systemImage:"photo")
                            .frame(maxWidth:.infinity,minHeight:28)
                    }.buttonStyle(.borderedProminent).foregroundStyle(Theme.paper)
                        .accessibilityIdentifier("creator-test")
                        .confirmationDialog("提交一张 NAI 测图？",isPresented:$testing,titleVisibility:.visible) {
                            Button("确认试画 1 张") {
                                guard !unavailable,product != nil else {return}
                                agent.testCreator(draft)
                            }
                        } message: {
                            Text(model+"\n按当前草稿独立生成，可能产生费用。图片保存到画廊。")
                        }
                }.font(.subheadline.bold()).padding(.horizontal,16).disabled(unavailable || product==nil)
            }
        }.padding(.bottom,8).background(Theme.paper)
    }
}

// Bind by identity so a slider event arriving after a move or removal cannot
// edit the next artist at the same index.
private struct CreatorArtistRow:View {
    let artist:CreatorArtist
    @Binding var draft:CreatorDraft
    private var index:Int? {draft.artists.firstIndex { $0.id==artist.id }}
    private var name:String {artist.tag.hasPrefix("artist:") ? String(artist.tag.dropFirst(7)):artist.tag}
    private var weight:Binding<Double> {
        Binding(get:{artist.weight},set:{newValue in
            let value=(newValue*100).rounded()/100
            guard !artist.locked,value != artist.weight else {return}
            edit { $0.weight=value }
        })
    }
    private func edit(_ block:(inout CreatorArtist)->Void) {
        guard let i=index else {return}
        var copy=draft
        block(&copy.artists[i])
        draft=copy
    }
    private func canMove(_ offset:Int)->Bool {
        guard let i=index,!artist.locked,draft.artists.indices.contains(i+offset) else {return false}
        return !draft.artists[i+offset].locked
    }
    private func move(_ offset:Int) {
        guard let i=index,canMove(offset) else {return}
        var copy=draft
        copy.artists.swapAt(i,i+offset)
        draft=copy
    }
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:4) {
                Button {edit { $0.enabled.toggle() }} label: {
                    Image(systemName:artist.enabled ? "checkmark.circle.fill":"circle")
                        .frame(width:38,height:42).contentShape(Rectangle())
                }.disabled(artist.locked)
                    .accessibilityLabel((artist.enabled ? "停用 ":"启用 ")+name)
                Text(verbatim:name).lineLimit(2).font(.subheadline.monospaced().bold())
                    .foregroundStyle(artist.enabled ? Theme.ink:Color.secondary)
                Spacer(minLength:0)
                Button {edit { $0.locked.toggle() }} label: {
                    Image(systemName:artist.locked ? "lock.fill":"lock.open")
                        .foregroundStyle(artist.locked ? Theme.violet:Color.secondary)
                        .frame(width:38,height:42).contentShape(Rectangle())
                }.accessibilityLabel((artist.locked ? "解锁 ":"锁定 ")+name)
                Menu {
                    Button("上移",systemImage:"arrow.up") {move(-1)}.disabled(!canMove(-1))
                    Button("下移",systemImage:"arrow.down") {move(1)}.disabled(!canMove(1))
                    Button("恢复 1.00",systemImage:"arrow.counterclockwise") {edit { $0.weight=1 }}
                    Button(role:.destructive) {
                        guard let i=index,!draft.artists[i].locked else {return}
                        draft.artists.remove(at:i)
                    } label: {Label("移除",systemImage:"trash")}
                } label: {
                    Image(systemName:"ellipsis").frame(width:38,height:42).contentShape(Rectangle())
                }.disabled(artist.locked).accessibilityLabel("调整 "+name)
            }
            HStack(spacing:10) {
                Slider(value:weight,in:0.05...5,step:0.05)
                    .accessibilityLabel(name+" 权重").tint(Theme.violet)
                Text(String(format:"%.2f",locale:Locale(identifier:"en_US_POSIX"),artist.weight))
                    .font(.subheadline.monospaced().bold()).foregroundStyle(Theme.cyan)
                Stepper("微调 "+name,value:weight,in:0.05...5,step:0.01).labelsHidden()
            }.disabled(artist.locked || !artist.enabled)
        }.padding(.bottom,6).opacity(artist.enabled ? 1:0.65)
    }
}

private struct CreatorPreview:View {
    let output:CreatorProduct
    let library:[ArtistRecord]
    @Binding var feedback:String
    private func copy(_ text:String,_ title:String) {
        UIPasteboard.general.string=text
        feedback="已复制"+title
    }
    private func token(_ title:String,_ text:String)->some View {
        VStack(alignment:.leading,spacing:3) {
            HStack {
                Text(title).font(.caption.bold()).foregroundStyle(Theme.violet)
                Spacer()
                if !text.isEmpty {
                    Button("复制"){copy(text,title)}.font(.caption)
                        .frame(minHeight:32).accessibilityLabel("复制"+title)
                }
            }
            Text(verbatim:text.isEmpty ? "留空":text).font(.footnote.monospaced())
                .foregroundStyle(text.isEmpty ? Color.secondary:Theme.ink).textSelection(.enabled)
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("发送预览").font(.headline)
                Spacer()
                Button("复制完整正向") {copy(output.parts.prompt,"完整正向")}
                    .font(.subheadline).frame(minHeight:36)
            }
            ForEach(output.warnings.indices,id:\.self) { i in
                Label(output.warnings[i],systemImage:"exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.footnote)
            }
            token("正面 · 画师与画法",output.parts.positive)
            token("绘画主体",output.parts.subject)
            token("负面词",output.parts.negative)
            if !output.recipe.artists.isEmpty,
               let value=try? PromptBuilder.artistString(output.recipe,library:library+output.additions) {
                Button {copy(value,"画师串")} label: {
                    Label("仅复制画师串",systemImage:"doc.on.doc")
                }.font(.subheadline).frame(minHeight:40)
            }
        }.padding(.bottom,8)
    }
}

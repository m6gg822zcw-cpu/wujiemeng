import SwiftUI

struct DanControls:View {
    @ObservedObject var store:StudioStore
    var options:DanPreferences { store.settings.dOptions }
    private func flag(_ key:WritableKeyPath<DanPreferences,Bool>) -> Binding<Bool> {
        Binding(get:{ store.settings.dOptions[keyPath:key] },set:{ value in
            var p=store.settings.dOptions
            p[keyPath:key]=value
            store.settings.danbooru=p
        })
    }
    var body:some View {
        Section("模型检索") {
            Toggle("允许模型检索 Danbooru",isOn:flag(\.enabled))
            Toggle("严格筛选",isOn:flag(\.strict))
            Text("只看一般分级的单画师静态作品。原作短边至少 \(options.minSide) 像素，站内分至少 \(options.minScore)。预览还要通过清晰度、对比度和去重检查。")
                .font(.footnote).foregroundStyle(.secondary)
            Toggle("先由视觉模型单独复核",isOn:flag(\.screenWithAPI)).disabled(!options.enabled)
            Text("自动检索每批最多 3 张。开启单独复核后，每批增加一次识图请求，发给测图复盘所选接口，未选时使用主模型。评分至少 \(options.minArt) 分且没有明显缺陷才交给组装模型。不能确认时不采用。")
                .font(.footnote).foregroundStyle(.secondary)
            if options.screenWithAPI {
                Label(store.settings.visualChoice?.reviewer?.model ?? store.settings.model,systemImage:"eye")
                    .font(.footnote)
            } else if store.settings.reviewTextOnly {
                Text("主模型只收文字时，可查询标签。要自动选用 D 站画师，请开启单独复核。").font(.footnote).foregroundStyle(.orange)
            }
            Text("普通检索只发送检索词和筛选条件。手动查同图或开启自动查同图时，会另发主参考图的缩略图。自动组装时，视觉主模型可看到通过筛选的样图。站内分和画质分均不用于计算权重。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct DanSearchView:View {
    @ObservedObject var store:StudioStore
    @State private var kind:DanKind = .posts
    @State private var query=""
    @State private var results=DanResults()
    @State private var status=""
    @State private var work:Task<Void,Never>?
    @State private var ticket=UUID()
    @State private var toast=""
    @State private var filters=false

    var body:some View {
        List {
            Section {
                NavigationLink { DanAuthorizationView(store:store) } label: {
                    Label("D 站登录与授权",systemImage:"person.crop.circle.badge.checkmark")
                }
            }
            Section {
                Picker("检索类型",selection:$kind) {
                    ForEach(DanKind.allCases) { k in Text(k.title).tag(k) }
                }.pickerStyle(.segmented).disabled(work != nil)
                HStack {
                    TextField("单个画师名或 TAG，如 watercolor_(medium)",text:$query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
                        .onSubmit { search() }.disabled(work != nil)
                    if work != nil {
                        ProgressView()
                        Button("停止") { cancel() }.buttonStyle(.borderless)
                    } else {
                        Button("查询") { search() }.buttonStyle(.borderless)
                            .disabled(query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    }
                }
                if !status.isEmpty { Text(status).foregroundStyle(.secondary).font(.footnote) }
                if !toast.isEmpty { Text(toast).font(.footnote).foregroundStyle(.teal) }
            } header: { Text(store.settings.dOptions.strict ? "严格筛选" : "标准筛选") }
              footer: { Text("手动查询只做本机质检，不调用模型。点词条查看相应作品，长按样图下的 TAG 可复制。") }
            if !results.tags.isEmpty {
                Section("点选词条查看作品") {
                    ForEach(results.tags) { item in
                        Button {
                            query=item.name
                            kind = .posts
                            search(item.name)
                        } label: {
                            HStack {
                                Text(item.name)
                                Spacer()
                                Text("\(item.post_count) 张").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            ForEach(results.samples) { item in
                Section {
                    Image(uiImage:item.image).resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:350)
                        .clipShape(RoundedRectangle(cornerRadius:12))
                    Text(item.post.artist).font(.headline).textSelection(.enabled)
                    Text("\(item.post.image_width) × \(item.post.image_height) · 站内分 \(item.post.score) · 收藏 \(item.post.fav_count)")
                        .font(.caption).foregroundStyle(.secondary)
                    if !item.post.characters.isEmpty { Text("角色  "+item.post.characters.joined(separator:", ")).font(.footnote).textSelection(.enabled) }
                    Text(item.post.general.joined(separator:", ")).font(.footnote).textSelection(.enabled)
                    HStack {
                        if let url=URL(string:item.post.link) { Link("原帖 #\(item.id)",destination:url) }
                        Spacer()
                        Button("复制 TAG") {
                            UIPasteboard.general.string=item.post.general.joined(separator:", ")
                            toast="已复制通用 TAG"
                        }
                        Button("收藏画师") {
                            do {
                                _=try store.addArtist(tag:item.post.artist,source:item.post.link,evidence:item.evidence,note:"D 站手动选择 · NAI 效果待测")
                                toast="已加入画师库 · "+item.post.artist
                            } catch { toast=error.localizedDescription }
                        }.disabled(store.busy)
                    }.font(.subheadline).buttonStyle(.borderless)
                }
            }
            if results.samples.isEmpty && results.tags.isEmpty && work==nil {
                Section {
                    Text("从画法找画师").font(.headline)
                    ForEach(["watercolor_(medium)","rim_lighting","scenery","lineart"],id:\.self) { term in
                        Button(term) { query=term; kind = .posts; search(term) }
                    }
                }
            }
        }
        .navigationTitle("D 站检索").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.primaryAction) {
                Button("筛选",systemImage:"slider.horizontal.3") { filters=true }.disabled(work != nil)
            }
        }
        .sheet(isPresented:$filters) {
            NavigationStack {
                Form { DanControls(store:store) }
                    .navigationTitle("画质与来源").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("完成") { filters=false } }
            }
        }
        .onChange(of:kind) { _,_ in if work==nil { clear() } }
        .onChange(of:store.settings.dOptions.strict) { _,_ in clear() }
        .onDisappear { cancel() }
    }
    private func clear() { status=""; toast=""; results=DanResults() }
    private func cancel() {
        ticket=UUID()
        if work != nil { work?.cancel(); work=nil; status="已停止" }
    }
    private func search(_ term:String?=nil) {
        guard work==nil else { return }
        clear()
        let id=UUID(), options=store.settings.dOptions, type:DanKind=term==nil ? kind : .posts
        let raw=term ?? query
        ticket=id
        status=type == .posts ? "正在筛选样图…" : "正在检索词条…"
        work=Task {
            defer { if id==ticket { work=nil } }
            do {
                let found=try await DanAPI().search(raw,kind:type,options:options)
                guard !Task.isCancelled,id==ticket else { return }
                results=found
                status=type == .posts ? found.summary : "找到 \(found.tags.count) 个词条"
            } catch {
                guard !Task.isCancelled,id==ticket else { return }
                status=error.localizedDescription
            }
        }
    }
}

struct DanSheet:View {
    @ObservedObject var store:StudioStore
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            DanSearchView(store:store).toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

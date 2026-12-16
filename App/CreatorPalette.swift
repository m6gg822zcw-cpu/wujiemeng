import SwiftUI

// Only read local sources here. A choice updates the independent draft, never
// the active formula, the reference, or the working artist library.
struct CreatorPalette: View {
    enum Tab: String, CaseIterable { case artists="画师库", manual="手动录入", style="画风词" }
    @ObservedObject var store:StudioStore
    @Environment(\.dismiss) private var dismiss
    @State private var tab:Tab
    @State private var artistQuery=""
    @State private var termQuery=""
    @State private var hits=[PaletteArtist]()
    @State private var loading=true
    @State private var tag=""
    @State private var weight=1.0
    @State private var paste=""
    @State private var failure=""
    @State private var previous:Change?

    private struct Change {
        let before,after:CreatorDraft
        let message:String
    }
    init(store:StudioStore,initial:Tab = .artists) {
        self.store=store
        _tab=State(initialValue:initial)
    }
    var body:some View {
        NavigationStack {
            VStack(spacing:10) {
                Picker("创作素材",selection:$tab) {
                    ForEach(Tab.allCases,id:\.rawValue) { item in Text(item.rawValue).tag(item) }
                }.pickerStyle(.segmented).padding(.horizontal)
                switch tab {
                case .artists: artistList
                case .manual: manual
                case .style: techniqueList
                }
                if let last=previous,store.creatorDraft==last.after {
                    HStack {
                        Label(last.message,systemImage:"checkmark.circle.fill")
                            .font(.subheadline).foregroundStyle(Theme.cyan).lineLimit(2)
                        Spacer()
                        Button("撤销") {
                            guard store.creatorDraft==last.after else {return}
                            store.creatorDraft=last.before
                            previous=nil
                        }.frame(minHeight:44)
                    }.padding(.horizontal).background(Theme.panel)
                }
            }
            .navigationTitle("添加到创作").navigationBarTitleDisplayMode(.inline)
            .background(Theme.paper)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button("完成"){dismiss()}.accessibilityIdentifier("creator-palette-close")
                }
            }
            .alert("未加入草稿",isPresented:Binding(get:{!failure.isEmpty},set:{if !$0 {failure=""}})) {
                Button("好",role:.cancel){failure=""}
            } message: {Text(failure)}
        }
        .tint(Theme.cyan).preferredColorScheme(.dark)
    }

    private func search(_ query:Binding<String>,_ hint:String)->some View {
        HStack {
            Image(systemName:"magnifyingglass").foregroundStyle(Theme.violet)
            TextField(hint,text:query).textInputAutocapitalization(.never).autocorrectionDisabled()
            if !query.wrappedValue.isEmpty {
                Button {query.wrappedValue=""} label: {Image(systemName:"xmark.circle.fill")}
                    .accessibilityLabel("清空搜索")
            }
        }.padding(.horizontal,12).frame(minHeight:44)
            .background(Theme.panel,in:RoundedRectangle(cornerRadius:12)).padding(.horizontal)
    }

    private var artistList:some View {
        let selected=Set(store.creatorDraft.artists.map {PromptBuilder.artistKey($0.tag)})
        return VStack(spacing:8) {
            search($artistQuery,"画师名、别名或画法，如水彩")
            if loading {
                ProgressView("检索本机名录").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if hits.isEmpty {
                ContentUnavailableView {
                    Label("没有匹配的画师",systemImage:"person.crop.circle.badge.questionmark")
                } description: {
                    Text("换一个关键词，或直接录入已知画师名。")
                } actions: {
                    Button("手动录入"){tab = .manual}
                }
            } else {
                List {
                    Section {
                        ForEach(hits) { hit in
                            artistRow(hit,chosen:selected.contains(hit.id))
                        }
                    } header: {
                        Text("已选 \(selected.count) 位 · 可连续添加")
                    } footer: {
                        Text("跨模型名录只作线索，画风效果请用当前底模测图。")
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.immediately)
            }
        }
        .task(id:artistQuery) {
            loading=true
            let raw=artistQuery
            if !raw.isEmpty {try? await Task.sleep(for:.milliseconds(220))}
            guard !Task.isCancelled else {return}
            let saved=store.state.artists,model=store.settings.naiModel,style=store.creatorDraft.style
            let rows=await Task.detached(priority:.userInitiated) {
                PaletteArtist.lookup(raw,saved:saved,model:model,style:style)
            }.value
            guard !Task.isCancelled else {return}
            hits=rows
            loading=false
        }
    }
    private func artistRow(_ hit:PaletteArtist,chosen:Bool)->some View {
        Button {
            change("已添加 "+hit.tag) { try $0.add(hit.tag,source:hit.source) }
        } label: {
            HStack(spacing:10) {
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:hit.tag).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                    Text(verbatim:hit.note).font(.caption).foregroundStyle(Theme.violet).lineLimit(2)
                }
                Spacer()
                check(chosen)
            }.frame(minHeight:44).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(chosen).accessibilityIdentifier("creator-artist-"+hit.id)
    }
    private func check(_ chosen:Bool)->some View {
        Image(systemName:chosen ? "checkmark.circle.fill":"plus.circle")
            .font(.title3).foregroundStyle(chosen ? Theme.cyan:Theme.violet)
            .accessibilityLabel(chosen ? "已加入":"加入")
    }

    private var manual:some View {
        Form {
            Section("单个画师") {
                TextField("画师名或 artist:名称",text:$tag)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("creator-artist-name")
                Stepper("权重 · "+String(format:"%.2f",weight),value:$weight,in:0.05...5,step:0.05)
                Button("加入画师串") {
                    if change("已添加 "+tag,apply:{try $0.add(tag,weight:(weight*100).rounded()/100)}) {
                        tag=""
                        weight=1
                    }
                }.disabled(tag.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("creator-artist-add")
            }
            Section {
                TextField("1.20::artist:foo::, 0.65::artist:bar::",text:$paste,axis:.vertical)
                    .lineLimit(3...8).font(.subheadline.monospaced())
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("creator-artists-paste")
                Button("批量加入") {
                    if change("已加入整组画师",apply:{try $0.pasteArtists(paste)}) {paste=""}
                }.disabled(paste.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("creator-artists-append")
            } header: {
                Text("粘贴画师串")
            } footer: {
                Text("仅填画师，用逗号或换行分隔，支持 NAI 权重。遇到重复或格式错误时保留输入，整组都不会写入。")
            }
        }.scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
    }

    private var techniqueList:some View {
        let key=termQuery.lowercased().replacingOccurrences(of:"_",with:" ").trimmingCharacters(in:.whitespaces)
        let terms=PaintTerm.all.filter { item in
            let labels=[item.label,item.search,StyleRecognitionPlugin.axis(item.label)]+item.aliases
            return key.isEmpty || labels.contains { $0.lowercased().contains(key) }
        }
        let selected=Self.styleKeys(store.creatorDraft.style)
        return VStack(spacing:0) {
            search($termQuery,"搜索画风、光影或英文 TAG")
            if terms.isEmpty {
                ContentUnavailableView.search(text:termQuery)
            } else {
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:138),spacing:9)],spacing:9) {
                        ForEach(StyleRecognitionPlugin.groups.map { $0.0 }+["画法"],id:\.self) { axis in
                            let group=terms.filter {StyleRecognitionPlugin.axis($0.label)==axis}
                            if !group.isEmpty {
                                Section {
                                    ForEach(group,id:\.word) { term in
                                        technique(term,chosen:selected.contains(term.word))
                                    }
                                } header: {
                                    Text(axis).font(.subheadline.bold()).foregroundStyle(Theme.violet)
                                        .frame(maxWidth:.infinity,alignment:.leading).padding(.top,10)
                                }
                            }
                        }
                    }.padding(.horizontal).padding(.bottom,18)
                }.scrollDismissesKeyboard(.immediately)
            }
        }
    }
    private static func styleKeys(_ value:String)->Set<String> {
        Set(LabCompiler.split(value).map(StyleFilter.core))
    }
    private func technique(_ term:PaintTerm,chosen:Bool)->some View {
        let word=term.word.replacingOccurrences(of:"_",with:" ")
        return Button {
            change("已添加 · "+term.label) { draft in
                let text=draft.style.trimmingCharacters(in:.whitespacesAndNewlines)
                guard FormulaSyntax.boundary(text).isEmpty else {throw StudioError("请先闭合画风词中的权重或括号。")}
                guard !Self.styleKeys(text).contains(term.word) else {throw StudioError("这个画风词已经存在。")}
                let divider=text.isEmpty ? "":(text.hasSuffix(",") || text.hasSuffix("，") ? " ":", ")
                draft.style=text+divider+word
            }
        } label: {
            VStack(alignment:.leading,spacing:5) {
                HStack {
                    Text(term.label).font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                    Spacer(minLength:0)
                    check(chosen)
                }
                Text(verbatim:word).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
                .background(chosen ? Theme.cyan.opacity(0.1):Theme.panel,in:RoundedRectangle(cornerRadius:12))
        }.buttonStyle(.plain).disabled(chosen).accessibilityIdentifier("creator-term-"+term.word)
    }

    @discardableResult private func change(_ message:String,apply:(inout CreatorDraft)throws->Void)->Bool {
        let before=store.creatorDraft
        var next=before
        do {
            try apply(&next)
            store.creatorDraft=next
            previous=Change(before:before,after:next,message:message)
            return true
        } catch {
            failure=error.localizedDescription
            return false
        }
    }
}

// Prefer personal entries and exact matches. Bound the visible rows even on
// one-letter searches. All catalog I/O and matching run outside the main actor.
private struct PaletteArtist:Identifiable {
    let id,tag,source,note:String

    static func lookup(_ raw:String,saved:[ArtistRecord],model:String,style:String)->[Self] {
        let query=PromptBuilder.artistKey(String(raw.prefix(120)))
        var seen=Set<String>(),rows=[Self]()
        func add(_ name:String,_ source:String,_ note:String) {
            let id=PromptBuilder.artistKey(name)
            guard !id.isEmpty,seen.insert(id).inserted else {return}
            rows.append(Self(id:id,tag:name,source:source,note:note))
        }
        for row in saved.reversed() where query.isEmpty || PromptBuilder.artistKey(row.tag).contains(query) {
            add(row.tag,row.source,"我的画师")
            if rows.count==12 {break}
        }
        let db=StyleDatabase.shared
        let key=query.replacingOccurrences(of:" ",with:"_")
        if let exact=db.artists[key] {add("artist:"+exact.name,exact.source,"跨模型名录 · 精确匹配")}
        let terms=PaintTerm.terms(LabCompiler.split(query.isEmpty ? style:query))
        if !terms.isEmpty {
            for hit in db.rank(terms:terms,part:"画法").prefix(10) {
                add("artist:"+hit.entry.name,hit.entry.source,"画风线索 · "+hit.matched.joined(separator:"、"))
            }
        }
        for hit in NAICatalog.shared.find(query,model:model,type:"artist",limit:28) {
            add(hit.tag,hit.source,hit.basis(model))
        }
        if !key.isEmpty {
            let matches=db.artists.keys.filter { $0.contains(key) }.sorted { a,b in
                let left=a.hasPrefix(key),right=b.hasPrefix(key)
                return left==right ? a<b:left
            }
            for name in matches.prefix(35) {
                guard let hit=db.artists[name] else {continue}
                add("artist:"+hit.name,hit.source,"跨模型名录 · "+hit.catalogues.joined(separator:" / "))
            }
        }
        return rows
    }
}

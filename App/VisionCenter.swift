import SwiftUI

struct VisionCenter:View {
    @ObservedObject var store:StudioStore
    @ObservedObject var agent:AgentEngine
    @Environment(\.dismiss) private var dismiss
    @State private var tab=0
    @State private var query=""
    @State private var count=5
    @State private var records=[VisionExam]()
    @State private var directory=[RosterRow]()
    private let atlas=PaintAtlas.shared
    private var history:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("当前视觉模型").font(.caption).foregroundStyle(.secondary)
            Text(store.settings.visualChoice?.reviewer?.model ?? store.settings.model).font(.headline)
            Text("从分组中抽取非代表样图，只向视觉模型提供匿名图与档案。每题会调用模型并消耗额度，无需生图。分类与法典的一致率仅供判断常见混淆。")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("盲测数量",selection:$count) {
                ForEach([1,5,10,40],id:\.self){n in Text("\(n) 张").tag(n)}
            }.pickerStyle(.segmented)
            if agent.examining {
                Button("停止盲测"){agent.stop(reason:"已停止盲测")}.buttonStyle(.bordered)
            } else {
                Button("开始盲测"){agent.startVisionExam(count)}.buttonStyle(.borderedProminent).disabled(store.busy)
            }
            if !agent.examStatus.isEmpty {Text(agent.examStatus).font(.subheadline)}
            Divider()
            let right=records.filter{$0.correct}.count
            Text("累计一致 \(right) / \(records.count) · 覆盖 \(Set(records.map(\.expected)).count) 组").font(.headline)
            let mistakes=Dictionary(grouping:records.filter{!$0.correct}) { item in
                (atlas.group(item.expected)?.name ?? "未知")+" → "+(atlas.group(item.answer)?.name ?? "未知")
            }
            ForEach(mistakes.keys.sorted(),id:\.self){key in
                LabeledContent(key,value:"\(mistakes[key]?.count ?? 0) 次").font(.subheadline)
            }
            Text("同一组误判两次后，反推时会把这对画法加入复核。记录按模型、地址和法典版本分开保存在本机。").font(.caption).foregroundStyle(.secondary)
            if !records.isEmpty {
                Button("清除该模型的盲测记录",role:.destructive) {
                    UserDefaults.standard.removeObject(forKey:VisionExam.key(store.settings))
                    records=[]
                }.disabled(store.busy)
            }
        }
        .onAppear {records=VisionExam.history(store.settings)}
        .onChange(of:agent.examStatus){_,_ in records=VisionExam.history(store.settings)}
    }
    private var list:some View {
        LazyVStack(alignment:.leading,spacing:14) {
            TextField("查画法、旧称、技法词或画师",text:$query).textFieldStyle(.roundedBorder).autocorrectionDisabled()
            Text("10 大类 · \(atlas.groups.count) 组 · \(atlas.words.count) 条画法词 · 14,685 位画师")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(atlas.groups.filter{$0.contains(query)}) { g in
                NavigationLink { GroupLesson(group:g) } label:{
                    VStack(alignment:.leading,spacing:7) {
                        HStack {
                            Text(g.name).font(.headline)
                            Spacer()
                            Text(g.parent).font(.caption).foregroundStyle(.secondary)
                            Image(systemName:"chevron.right").font(.caption)
                        }
                        Text(g.definition).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }
                }
                Divider()
            }
            if !directory.isEmpty {
                Text("匹配画师 · 前 40 项").font(.headline)
                ForEach(directory) {row in
                    NavigationLink {ArtistLesson(row:row)} label:{
                        LabeledContent(row.name,value:atlas.group(row.group)?.name ?? "")
                    }
                }
            }
            Text("画法关键词").font(.headline)
            ForEach(atlas.words.filter{query.isEmpty || ($0.zh+" "+$0.axis+" "+$0.tag).localizedCaseInsensitiveContains(query)},id:\.tag) {w in
                VStack(alignment:.leading) {
                    Text(w.zh+" · "+w.axis).font(.footnote).foregroundStyle(.secondary)
                    Text(w.tag).font(.system(.subheadline,design:.monospaced)).textSelection(.enabled)
                }
            }
        }.task(id:query) {
            let key=query
            if key.isEmpty {directory=[];return}
            let result=await Task.detached(priority:.userInitiated) {
                Array(PaintAtlas.roster.lazy.filter{$0.name.localizedCaseInsensitiveContains(key)}.prefix(40))
            }.value
            if !Task.isCancelled {directory=result}
        }
    }
    var body:some View {
        NavigationStack {
            VStack {
                Picker("查看",selection:$tab) {
                    Text("原图观察").tag(0)
                    Text("画法档案").tag(1)
                    Text("模型盲测").tag(2)
                }.pickerStyle(.segmented).padding(.horizontal)
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        if tab==0 {
                            if let image=store.reference {
                                ProbeInspector(image:image).id(store.referenceRevision)
                                if let value=store.matchingLab?.finding {
                                    Text("本次反推").font(.headline)
                                    Text(value.summary).font(.subheadline).textSelection(.enabled)
                                    ForEach(value.groups,id:\.self) {id in
                                        if let group=atlas.group(id) {
                                            NavigationLink(group.name) { GroupLesson(group:group) }
                                        }
                                    }
                                }
                            } else {
                                ContentUnavailableView("在工坊选取参考图",systemImage:"viewfinder",description:Text("可在本机查看灰度、边缘与局部，无需调用模型。"))
                            }
                        } else if tab==1 {list}
                        else {history}
                    }.padding().frame(maxWidth:740,alignment:.leading)
                }.id(tab)
            }.navigationTitle("视觉研习").navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.confirmationAction) {Button("完成"){dismiss()}}}
        }
    }
}

private struct ProbeInspector:View {
    let image:UIImage
    @State private var mode=0
    @State private var result=VisionProbe.Render()
    @State private var point=CGPoint(x:0.5,y:0.4)
    @State private var scale=0.3
    private var box:ProbeBox {
        ProbeBox(region:"放大",x:min(1-scale,max(0,Double(point.x)-scale/2)),
                 y:min(1-scale,max(0,Double(point.y)-scale/2)),w:scale,h:scale)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Picker("图层",selection:$mode) {
                Text("原图").tag(0)
                Text("灰度").tag(1)
                Text("边缘").tag(2)
            }.pickerStyle(.segmented)
            let displayed=mode==1 ? result.gray:mode==2 ? result.edges:image
            Image(uiImage:displayed ?? image).resizable().scaledToFit()
                .overlay {
                    GeometryReader { geo in
                        Rectangle().stroke(.cyan,lineWidth:2)
                            .frame(width:geo.size.width*CGFloat(scale),height:geo.size.height*CGFloat(scale))
                            .offset(x:CGFloat(box.x)*geo.size.width,y:CGFloat(box.y)*geo.size.height)
                    }
                }
                .overlay {
                    GeometryReader { geo in
                        Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { value in
                            point=CGPoint(x:value.location.x/max(1,geo.size.width),y:value.location.y/max(1,geo.size.height))
                        })
                    }
                }
                .frame(maxWidth:.infinity,maxHeight:360)
            Text(result.reading).font(.caption).foregroundStyle(.secondary)
            Text("拖动选框查看原图细节").font(.subheadline)
            Slider(value:$scale,in:0.09...0.65).accessibilityLabel("取样范围")
            if let cropped=box.crop(image) {
                Image(uiImage:cropped).resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:250)
                Text(VisionProbe.inspect(cropped,side:96).reading).font(.caption)
            }
            Text("边缘强度和纹理响应会受压缩、分辨率和图案影响，只用于定位需要复查的区域。")
                .font(.caption).foregroundStyle(.secondary)
        }.task {
            result=await Task.detached(priority:.userInitiated) {VisionProbe.inspect(image,side:800)}.value
        }
    }
}

private struct GroupLesson:View {
    let group:PaintGroup
    @State private var search=""
    @State private var limit=30
    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:14) {
                Text(group.parent+" · \(group.count) 位画师 · \(group.samples) 张卡").font(.footnote).foregroundStyle(.secondary)
                Text(group.definition).font(.headline)
                Text(group.cue)
                Text(group.clues.joined(separator:"  ·  ")).font(.callout).foregroundStyle(Theme.cyan)
                Text("曾用路径  "+group.former+" / "+group.old).font(.caption).foregroundStyle(.secondary)
                if let other=group.alternative {
                    Divider()
                    Text("容易混淆 · "+other.name).font(.headline)
                    Text(group.difference)
                    HStack(alignment:.top,spacing:14) {
                        if let first=group.reps.first {ExampleTile(index:first,title:group.name)}
                        if let next=other.reps.first {ExampleTile(index:next,title:other.name)}
                    }
                    Text("对照组也可能共享部分特征。样图取自法典，点按按需加载。").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                TextField("组内查找画师",text:$search).textFieldStyle(.roundedBorder)
                let members=(PaintAtlas.members[group.id] ?? []).filter {search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)}
                ForEach(members.prefix(limit)) {row in
                    NavigationLink { ArtistLesson(row:row) } label:{Text(row.name)}
                }
                if members.count>limit {Button("显示更多"){limit+=40}}
            }.padding()
        }.navigationTitle(group.name)
    }
}
private struct ExampleTile:View {
    let index:Int
    let title:String
    @State private var photo:UIImage?
    @State private var caption="加载样图"
    var body:some View {
        VStack {
            if let photo {Image(uiImage:photo).resizable().scaledToFit()}
            else {
                Button(caption) {
                    guard PaintAtlas.roster.indices.contains(index) else {return}
                    caption="正在载入"
                    Task {
                        do {photo=try await VisionSource.shared.sample(PaintAtlas.roster[index]).image}
                        catch {caption="重试样图"}
                    }
                }.frame(maxWidth:.infinity,minHeight:105).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            }
            Text(title).font(.caption)
        }.frame(maxWidth:.infinity)
    }
}
private struct ArtistLesson:View {
    let row:RosterRow
    @State private var neighbors=[RosterRow]()
    @State private var status="查找相似画师"
    var body:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:14) {
                ExampleTile(index:row.id,title:PaintAtlas.shared.group(row.group)?.name ?? "")
                if let link=row.url {Link("在法典查看原条目",destination:link)}
                Divider()
                Button(status) {
                    status="正在读取法典相似度"
                    Task {
                        do {neighbors=try await VisionSource.shared.nearby(row);status="相似画师 · \(neighbors.count) 位"}
                        catch {status="未读到相似分组 · 重试"}
                    }
                }
                ForEach(neighbors) {item in
                    if let link=item.url {Link(item.name,destination:link)}
                }
            }.padding()
        }.navigationTitle(row.name)
    }
}


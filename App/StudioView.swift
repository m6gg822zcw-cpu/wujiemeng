import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import WebKit

struct SharePayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct StudioView: View {
    @ObservedObject var store: StudioStore
    @ObservedObject var browser: BrowserEngine
    @ObservedObject var agent: AgentEngine
    @StateObject private var leisure=LeisureBrowser()
    @ObservedObject private var researchNode = ResearchNode.shared
    @State private var browserRevision = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var showExtensions = false
    @State private var showLogs = false
    @State private var showAtlas=false
    @State private var showImport = false
    @State private var share: SharePayload?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if [1,4,6].contains(store.tab) {
                HStack(spacing:0) {
                    sectionButton("画风资料",6)
                    sectionButton("画师法典",1)
                    sectionButton("学习中心",4)
                }.padding(.horizontal,16)
            }
            ZStack {
                if store.tab == 1 || (agent.running && browser.requested) {
                    Group {
                        if let visit=browser.publicVisit {
                            ResearchPane(visit:visit,pointer:browser.pointer,canReturn:!store.busy,returnToAtlas:{ browser.attach() }) {
                                leisure.open(visit.address.absoluteString)
                                store.tab = 5
                            }
                        } else {
                            BrowserPane(store: store, browser: browser)
                        }
                    }
                        .id(browserRevision)
                        .opacity(store.tab == 1 ? 1 : 0.01)
                        .allowsHitTesting(store.tab == 1)
                        .accessibilityHidden(store.tab != 1)
                }
                if store.tab == 6 {
                    SourceLibrary(store:store,agent:agent)
                        .frame(maxWidth:.infinity,maxHeight:.infinity).background(Theme.paper)
                } else if store.tab == 0 {
                    Workbench(store: store, agent: agent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.paper)
                } else if store.tab == 7 {
                    ArtistCreator(store:store,agent:agent)
                        .frame(maxWidth:.infinity,maxHeight:.infinity).background(Theme.paper)
                } else if store.tab == 2 {
                    RecipePane(store: store, share: $share) { url in
                        Task {
                            store.tab = 1
                            do { try await browser.navigate(url) }
                            catch is CancellationError { return }
                            catch { store.notice = error.localizedDescription }
                        }
                    }
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.paper)
                } else if store.tab == 3 {
                    GalleryPane(store: store, agent:agent, share: $share)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.paper)
                } else if store.tab == 5 {
                    LeisurePane(session:leisure)
                        .frame(maxWidth:.infinity,maxHeight:.infinity).background(Theme.paper)
                } else if store.tab == 4 {
                    LearningCenter(store:store,learning:store.learning,share:$share)
                        .frame(maxWidth:.infinity,maxHeight:.infinity).background(Theme.paper)
                }
            }
            if researchNode.enabled && (agent.running || store.tab == 1) {
                NodeTelemetry(compact:true)
            }
            if !store.importStatus.isEmpty {ProgressView(store.importStatus).padding(8)}
            if agent.running { runningBar }
            bottomBar
        }
        .background(Theme.paper)
        .tint(Theme.cyan)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showExtensions) { NavigationStack { ExtensionCenter(store:store).toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { showExtensions = false } } } } }
        .sheet(isPresented: $showSettings) { SettingsPane(store: store) }
        .sheet(isPresented: $showLogs) { LogsPane(store: store) }
        .sheet(isPresented:$showAtlas) {
            if let report=agent.atlasReport {AtlasDetails(store:store,agent:agent,browser:browser,fallback:report)}
        }
        .sheet(item: $share) { ActivityView(items: $0.items) }
        .sheet(isPresented: $showImport) {
            StudioDocumentPicker(multiple: false) { urls in
                showImport = false
                if !urls.isEmpty {
                    Task { store.notice = await store.importDocuments(urls, allowBackup: true) }
                }
            }
        }
        .alert("无间梦境", isPresented: Binding(get: { !store.notice.isEmpty }, set: { if !$0 { store.notice = "" } })) {
            Button("知道了") { store.notice = "" }
        } message: { Text(store.notice) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            Diagnostics.shared.mark("系统内存警告")
            Task { await PublicDanTransport.shared.clearImages() }
            if leisure.hasPage {
                leisure.endSession()
                leisure.error="内存不足，已释放浏览页。"
            }
            if store.tab != 1 && !agent.running { browser.releasePage() }
        }
        .onChange(of: researchNode.route) { _, _ in
            browser.releasePage()
            browserRevision += 1
        }
        .onChange(of: store.tab) { _, tab in
            switch tab {
            case 1: Diagnostics.shared.mark("法典页")
            case 2: Diagnostics.shared.mark("配方页")
            case 3: Diagnostics.shared.mark("画廊页")
            case 4: Diagnostics.shared.mark("学习页")
            case 5: Diagnostics.shared.mark("浏览页")
            case 7: Diagnostics.shared.mark("画师串创作")
            default: Diagnostics.shared.mark("工坊页")
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { researchNode.resume(); agent.resumePublicSearch(); Diagnostics.shared.mark("恢复前台"); store.learning.refresh() }
            if phase == .background {
                researchNode.suspend()
                Diagnostics.shared.mark("进入后台")
                store.learning.pause()
                if store.tab != 1 && !agent.running { browser.releasePage() }
                Task { await store.flush() }
            }
            if phase == .background && agent.running && agent.pauseSearchIfPossible() {
                store.log("检索暂挂","短暂切换应用会保留当前网页，20 秒内返回后继续核对。")
            } else if phase == .background && agent.running {
                agent.stop(reason: "进入后台，任务已暂停")
                store.log("暂停", "iOS 进入后台，已停止当前任务，回到前台后可继续优化。")
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Image(systemName:"moon.stars.fill").font(.title2).foregroundStyle(Theme.action).accessibilityHidden(true)
            Text("无间梦境").font(.system(.title2,design:.serif,weight:.bold)).foregroundStyle(Theme.ink)
            Spacer()
            Button { showLogs = true } label: { Image(systemName: "list.bullet.rectangle").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle()) }
                .accessibilityLabel("操作记录").accessibilityIdentifier("history")
            Menu {
                Button("反推扩展",systemImage:"puzzlepiece.extension") { showExtensions = true }.disabled(store.busy)
                Button("连接与参数", systemImage: "slider.horizontal.3") { showSettings = true }
                Button("导出闪退诊断", systemImage: "stethoscope") {
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("Wujie-Diagnostics.txt")
                    do {
                        try Diagnostics.shared.report().write(to: file, atomically: true, encoding: .utf8)
                        share = SharePayload(items: [file])
                    } catch { store.notice = error.localizedDescription }
                }
                Button("导入配方或扩展", systemImage: "square.and.arrow.down") { showImport = true }.disabled(store.busy)
                Button("导出画师与配方", systemImage: "square.and.arrow.up") {
                    do { share = SharePayload(items: [try Disk.export(store.state)]) }
                    catch { store.notice = error.localizedDescription }
                }
            } label: { Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle()) }.accessibilityLabel("设置").accessibilityIdentifier("settingsMenu")
        }
        .padding(.horizontal, 20).padding(.vertical, 3)
        .background(Theme.paper)
        .overlay(alignment:.bottom) { Rectangle().fill(Theme.rim).frame(height:1) }
    }
    private var runningBar: some View {
        HStack {
            ProgressView().tint(Theme.cyan)
            VStack(alignment: .leading, spacing: 2) {
                if !agent.benchPrompt.isEmpty {
                    Text(agent.benchPrompt).font(.caption).lineLimit(2)
                } else if let report=agent.atlasReport,agent.progressive,report.active {
                    Button {showAtlas=true} label:{
                        Text(report.headline).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    }.accessibilityIdentifier("atlas-live-status")
                } else {Text(agent.stage).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)}
                Text(agent.progressive ? "第 \(agent.rounds) 轮 · 本批 \(agent.attempts) 张":"第 \(agent.rounds) 轮 · 实测 \(agent.attempts) · 空跑 \(agent.studyAttempts)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if browser.requested, store.tab != 1, agent.awaitingGeneration == nil {
                Button("查看网页") { store.tab = 1 }.buttonStyle(.bordered)
            }
            if let token=agent.awaitingGeneration {
                if !agent.benchPrompt.isEmpty { Button("跳过验证") { agent.declineBench(token) } }
                else if agent.awaitingStudy { Button("跳过") { agent.skipStudy(token) } }
                Button(agent.awaitingStudy ? "确认空跑":"确认测一张") { agent.confirmGeneration(token) }
                    .buttonStyle(.borderedProminent).foregroundStyle(Theme.paper)
            }
            Button(agent.progressive ? "暂停":"停止", role: .destructive) { agent.stop() }.buttonStyle(.bordered)
        }.padding(12).background(Theme.panel)
    }
    private func sectionButton(_ title:String,_ index:Int)->some View {
        Button { store.tab=index } label: {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(store.tab==index ? Theme.cyan:Color.secondary)
                .frame(maxWidth:.infinity,minHeight:40).contentShape(Rectangle())
                .overlay(alignment:.bottom) { if store.tab==index { Capsule().fill(Theme.cyan).frame(width:30,height:2) } }
        }.buttonStyle(.plain).accessibilityIdentifier("source-\(index)")
    }
    private var bottomBar: some View {
        HStack(spacing: 0) {
            tab("工坊", icon: "sparkle", value: 0)
            tab("创作", icon:"paintbrush.pointed.fill",value:7)
            tab("资料库", icon: "books.vertical", value: 6)
            tab("配方", icon: "slider.horizontal.3", value: 2)
            tab("画廊", icon: "photo.on.rectangle.angled", value: 3)
            tab("浏览器", icon:"safari",value:5)
        }.padding(.vertical, 3).background(Theme.paper)
            .overlay(alignment:.top) { Rectangle().fill(Theme.rim).frame(height:1) }
    }
    private func tab(_ name: String, icon: String, value: Int) -> some View {
        let active=store.tab==value || (value==6 && [1,4].contains(store.tab))
        return Button { store.tab = value } label: {
            VStack(spacing: 5) {
                Capsule().fill(active ? Theme.violet : Color.clear).frame(width:20,height:2)
                Image(systemName: icon).font(.system(size: 19, weight: .medium))
                Text(name).font(.caption.weight(active ? .bold : .regular)).lineLimit(1).minimumScaleFactor(0.75)
            }.foregroundStyle(active ? Theme.violet : Color.secondary).frame(maxWidth: .infinity,minHeight:44).contentShape(Rectangle())
        }.accessibilityLabel(name).accessibilityIdentifier("tab-\(value)")
    }
}

struct Workbench: View {
    @ObservedObject var store: StudioStore
    @ObservedObject var agent: AgentEngine
    @State private var selection: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var picking = false
    @State private var sceneDescription = ""
    @State private var extraSelection=[PhotosPickerItem]()
    @State private var extraImages=[UIImage]()
    @State private var restart=false
    @State private var photoProblem:String?
    @State private var visionOpen=false
    @State private var headerOnScreen=true
    private var hasExperiment:Bool {
        store.matchingLab != nil || (store.recipe != nil && store.selectedLab != nil)
    }
    private func clearTransientInputs() {
        selection=nil
        extraSelection=[]
        extraImages=[]
        sceneDescription=""
        photoProblem=nil
    }
    private var generationDimensions:String { "\(store.settings.width) × \(store.settings.height)" }
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:15) {
                DreamHeading(title:"反推工坊",detail:store.settings.naiLabel,expanded:true,animate:!store.busy && headerOnScreen)
                    .onGeometryChange(for:Bool.self) { proxy in
                        proxy.frame(in:.named("workbenchScroll")).maxY > 0
                    } action: { headerOnScreen=$0 }
                UnfinishedLabPicker(store:store,restored:clearTransientInputs)
                    .disabled(store.busy || loadingPhoto)
                if let run=store.matchingLab {
                    if !run.usesDirector {
                        AtlasPanel(store:store,agent:agent,browser:agent.browser,run:run)
                        Divider()
                    }
                    ExperimentPanel(store:store,agent:agent,run:run)
                        .id(run.id).disabled(loadingPhoto)
                } else if let saved=store.selectedLab,!saved.finished,!agent.progressive {
                    RestoreLabPrompt(store:store,run:saved,restored:clearTransientInputs)
                        .id(saved.id).disabled(store.busy || loadingPhoto)
                }
                Divider()
                Button { Diagnostics.shared.mark("选择参考图"); picking=true } label: {
                    HStack(spacing:14) {
                        Text("参考图").font(.headline).foregroundStyle(Theme.ink)
                        if let image=store.reference {
                            Image(uiImage:image).resizable().scaledToFit().frame(maxWidth:132,maxHeight:96)
                        } else { Image(systemName:"plus").foregroundStyle(Theme.violet) }
                        Text(loadingPhoto ? "读取中…" : store.reference == nil ? "上传参考图" : "更换图片").font(.subheadline).foregroundStyle(.secondary)
                        Spacer()
                    }.frame(minHeight:54).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(store.busy || loadingPhoto)
                    .photosPicker(isPresented:$picking,selection:$selection,matching:.images)
                if store.reference != nil {
                    HStack {
                        Text(photoProblem ?? "参考图已就绪").foregroundStyle(photoProblem == nil ? Theme.cyan:.orange)
                        Spacer(); Button("移除") { store.replaceReference(nil); selection=nil;extraSelection=[];extraImages=[] }.disabled(store.busy)
                    }.font(.caption)
                    Button {visionOpen=true} label:{Label("查看原图细节与画法",systemImage:"viewfinder")}.font(.subheadline)
                        .sheet(isPresented:$visionOpen){VisionCenter(store:store,agent:agent)}
                    PhotosPicker(selection:$extraSelection,maxSelectionCount:3,selectionBehavior:.ordered,matching:.images) {
                        Label(extraImages.isEmpty ? "补充画风参考（可选）":"辅助参考 \(extraImages.count) 张 · 仅用于画法分析",systemImage:"photo.stack")
                            .font(.caption)
                    }.disabled(store.busy || loadingPhoto)
                }
                Divider()
                HStack(alignment:.center,spacing:15) {
                    Text("画风描述").font(.headline)
                    TextField(text:$store.goal,axis:.vertical) {
                        Text("希望得到的画风或目标效果…").foregroundStyle(Theme.ink.opacity(0.56))
                    }.lineLimit(1...6).font(.body).disabled(store.busy)
                }.frame(minHeight:48)
                Divider()
                HStack {
                    Text("出图尺寸").font(.subheadline)
                    Spacer()
                    Menu {
                        AspectChoice(store:store)
                        Button("允许配方调整尺寸") { store.settings.fixedOutputSize=false;store.settings.followAspect=false }
                        Button("竖幅高清 · 1024 × 1536") { selectSize(1024,1536) }
                        Button("横幅高清 · 1536 × 1024") { selectSize(1536,1024) }
                        Button("方形高清 · 1280 × 1280") { selectSize(1280,1280) }
                        Button("标准竖幅 · 832 × 1216") { selectSize(832,1216) }
                    } label: {
                        Label { Text(verbatim:generationDimensions) } icon: { Image(systemName:"aspectratio") }
                            .font(.subheadline.monospacedDigit())
                    }
                    .accessibilityLabel("出图尺寸")
                    .accessibilityValue(Text(verbatim:generationDimensions))
                    .accessibilityIdentifier("generationSize").disabled(store.busy)
                }
                CanvasNotice(store:store)
                PrecisionBar(store:store)
                FormulaStrategyBar(store:store)
                Button {
                    if hasExperiment { restart=true }
                    else { agent.start(supplementaryReferences:extraImages,progressive:true) }
                } label: {
                    HStack { Text(hasExperiment ? "重新建立基准":"开始反推"); Image(systemName:"arrow.right") }
                        .font(.headline).frame(maxWidth:.infinity,minHeight:50)
                        .background(Theme.action,in:Capsule()).foregroundStyle(Theme.paper)
                }.buttonStyle(.plain).disabled(store.busy || loadingPhoto || (store.settings.evo.visualFirst && store.reference==nil) || (store.reference==nil && store.goal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty))
                .confirmationDialog("新建独立试验并重新生成内容基准？旧配方、图片和已保存的进度都会保留。",isPresented:$restart) {
                    Button("新建试验") { agent.start(supplementaryReferences:extraImages,progressive:true) }
                }
                if store.newDirector && store.reference != nil {
                    Text("模型先识别原图，可从画风词和主体开始实测。每轮对照原图，自主调词、调参、选画师或定稿。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if store.newDirector && !(store.settings.evo.visualFirst) {
                    Text("上传参考图可开启逐图复盘。仅填写描述时沿用文字创作流程。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if store.reference != nil {
                    Text(store.newStyleFirst ? "先校正构图，再单独测试画风词。每次只加一位画师，倒退就回退，最后换种子复测。":"基准图与画风检索同步进行。先校正构图，再测完整配方并逐项调整。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if store.matchingLab==nil,agent.discoveryRevision == store.referenceRevision, !agent.styleReport.isEmpty {
                    DisclosureGroup {
                        Text(agent.styleReport).font(.footnote).textSelection(.enabled)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    } label: {
                        Label("本次画风识别",systemImage:"paintbrush.pointed").font(.subheadline).foregroundStyle(Theme.cyan)
                    }
                }
                if agent.discoveryRevision == store.referenceRevision, !agent.discoverySummary.isEmpty {
                    Text(agent.discoverySummary).font(.footnote).textSelection(.enabled)
                }
                NegativeWorkbenchEntry(store:store)
                Divider()
                DisclosureGroup("高级设置与资料来源") {
                    if !store.newDirector { ArtistModePicker(store:store) }
                    DreamEntry(title:"查看资料库",symbol:"books.vertical",value:"检索与学习") { store.tab=6 }
                }.font(.subheadline)
                if let current = store.recipe, !agent.progressive {
                    if store.matchingLab != nil || store.selectedLab?.finished != false {
                        ContinueOptimization(store:store,agent:agent,draft:current,restored:clearTransientInputs)
                            .disabled(store.busy || loadingPhoto)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("用当前配方画新场景").font(.headline)
                        SubjectTrialPanel(store:store,agent:agent,recipe:current)
                        Text("绘画主体不加权，保留画师、画法和负面词的原有权重。").font(.caption).foregroundStyle(.secondary)
                        TextField("描述人物、动作和场景", text: $sceneDescription, axis: .vertical)
                            .textFieldStyle(.roundedBorder).lineLimit(2...6)
                        Button("描述转 TAG 并生一张图") { agent.manualTest(description: sceneDescription) }
                            .buttonStyle(.borderedProminent)
                            .disabled(sceneDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.disabled(store.busy)
                    Button { agent.manualTest() } label: {
                        Label("用当前配方测一张图", systemImage: "photo.artframe")
                            .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
                    }.disabled(store.busy)
                }
                Text("可在「浏览器」页上网。切到系统后台会暂停任务，返回工坊可继续。")
                    .font(.caption).foregroundStyle(.secondary)
                if let recipe = store.recipe {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("当前配方").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("查看") { store.tab = 2 }.font(.caption)
                        }
                        Text(recipe.name).font(.headline)
                        Text(store.proofLabel(recipe)).font(.caption.bold()).foregroundStyle(Theme.cyan)
                        Text(recipe.analysis.isEmpty ? "配方已保存，可以测图。" : recipe.analysis)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }.padding(.vertical,12).overlay(alignment:.top){ Divider() }
                }
                HStack(spacing: 12) {
                    stat("画师", store.state.artists.count)
                    stat("配方", store.state.recipes.count)
                    stat("测图", store.state.images.count)
                }
            }.padding(20).frame(maxWidth: 820)
                .frame(maxWidth: .infinity)
        }
        .coordinateSpace(name:"workbenchScroll")
        .task(id:store.referenceRevision) {
            photoProblem=nil
            guard let current=store.reference else { return }
            let checked=await Task.detached(priority:.utility) { QualityCheck.scan(current) }.value
            if !Task.isCancelled { photoProblem=checked.problem }
        }
        .task(id:extraSelection) {
            extraImages=[]
            guard !extraSelection.isEmpty else { return }
            loadingPhoto=true
            defer { loadingPhoto=false }
            for item in extraSelection {
                guard let data=try? await item.loadTransferable(type:Data.self),data.count<=32*1024*1024,
                      let image=await Task.detached(priority:.userInitiated,operation:{ ImageLoader.load(data,limit:896) }).value else {
                    if !Task.isCancelled { store.notice="有辅助图读取失败，请重新选择";extraImages=[] }
                    return
                }
                if Task.isCancelled { return }
                extraImages.append(image)
            }
        }
        .task(id: selection) {
            guard let item = selection else { return }
            loadingPhoto = true
            Diagnostics.shared.mark("读取参考图")
            do {
                defer { loadingPhoto = false }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self),
                          data.count <= 32 * 1024 * 1024,
                          let image = await Task.detached(priority: .userInitiated, operation: {
                              ImageLoader.load(data, limit: 3072)
                          }).value else {
                        throw StudioError("无法读取图片，或图片超过 32MB")
                    }
                    try Task.checkCancellation()
                    sceneDescription = ""
                    extraSelection=[]
                    extraImages=[]
                    store.replaceReference(image)
                    store.settings.matchAspect(image.size)
                } catch { if !Task.isCancelled { store.notice = error.localizedDescription } }
            }
        }
    }
    private func selectSize(_ width:Int,_ height:Int) {
        var settings=store.settings
        settings.width=width; settings.height=height; settings.fixedOutputSize=true;settings.followAspect=false
        store.settings=settings
    }
    private func stat(_ title: String, _ value: Int) -> some View {
        VStack(spacing: 5) {
            Text("\(value)").font(.title2.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.ink)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical,8)
    }
}

private struct ResearchWebView: UIViewRepresentable {
    let page: WKWebView
    func makeUIView(context: Context) -> WKWebView { page }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private struct ResearchPane: View {
    let visit: ResearchVisit
    let pointer: PagePointer
    let canReturn: Bool
    let returnToAtlas: () -> Void
    let openManually: () -> Void

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            DreamHeading(title:"画师检索",detail:ResearchNode.shared.enabled ? "SSH 节点" : nil).padding(.horizontal,16)
            VStack(alignment:.leading,spacing:6) {
                Text(visit.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(visit.address.absoluteString).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).textSelection(.enabled)
                HStack {
                    switch visit.phase {
                    case .connecting: ProgressView("正在连接网站")
                    case .reading: ProgressView("正在读取页面")
                    case .images(let ready,let total): ProgressView("样图解码 \(ready)/\(total)")
                    case .listed: Label("已提取搜索列表",systemImage:"list.bullet")
                    case .textOnly: Label("已读正文 · 无可见样图",systemImage:"doc.text")
                    case .finished: Label("已读正文和样图",systemImage:"checkmark.circle")
                    case .failed(let message): Text(message).foregroundStyle(.red)
                    case .stopped: Text("网页读取已停止")
                    }
                    Spacer()
                    if canReturn { Button("返回法典",action:returnToAtlas) }
                    Button("手动浏览",action:openManually)
                }.font(.caption)
            }.padding(12)
            ResearchWebView(page:visit.webView)
                .overlay { AgentPointerOverlay(pointer:pointer,view:visit.webView) }
                .id(ObjectIdentifier(visit.webView)).opacity(visit.committed ? 1 : 0)
                .accessibilityHidden(!visit.committed)
                .allowsHitTesting(visit.committed)
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(Theme.paper)
    }
}

struct BrowserPane: View {
    @ObservedObject var store: StudioStore
    @ObservedObject var browser: BrowserEngine
    @State private var address = ""
    @State private var candidates: [String] = []
    @State private var showExtract = false
    @State private var positive = ""
    @State private var negative = ""
    @State private var title = ""
    @State private var artistString = ""
    @State private var siteMixes: [String] = []
    @State private var sourceURL = ""
    @State private var extractionError = ""
    var body: some View {
        VStack(spacing: 0) {
            DreamHeading(title:"画师检索",detail:ResearchNode.shared.enabled ? "SSH 节点" : nil).padding(.horizontal,16)
            HStack {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                TextField(Settings.atlas, text: $address)
                    .font(.subheadline).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.URL).onSubmit { open() }
                Button { open() } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel("打开或刷新")
            }.padding(.vertical,5).overlay(alignment:.bottom){ Divider() }
                .padding(.horizontal, 14).padding(.top, 10).disabled(store.busy)
            HStack {
                Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left") }.accessibilityLabel("网页后退")
                Menu("来源") {
                    let sites = store.settings.artistSources
                    ForEach(ArtistSource.Fit.allCases, id: \.self) { fit in
                        let group = sites.filter { $0.fit == fit }
                        if !group.isEmpty {
                            Section(fit.title) {
                                ForEach(group) { site in
                                    Button { address = site.url; open() } label: {
                                        Text(site.name)
                                        Text(site.purpose + " · " + site.coverage)
                                    }
                                }
                            }
                        }
                    }
                }
                // Changing progress must not resize WKWebView between decoding and capture.
                HStack(spacing:5) {
                    if !browser.waitingStage.isEmpty || browser.loading {
                        ProgressView().controlSize(.mini)
                        Text(browser.imageProgress.isEmpty ? (browser.waitingStage.isEmpty ? "加载页面" : browser.waitingStage) : browser.imageProgress)
                            .monospacedDigit().foregroundStyle(Theme.cyan)
                    } else { Text(browser.title) }
                }.font(.caption).lineLimit(1).frame(maxWidth:.infinity,alignment:.leading).frame(height:28)
                Button("提取本页") {
                    Task {
                        do {
                            let page = try await browser.snapshot()
                            sourceURL = page["url"] as? String ?? browser.url
                            candidates = ((page["candidates"] as? [[String: Any]]) ?? []).compactMap { $0["tag"] as? String }
                            positive = page["positive"] as? String ?? ""
                            siteMixes = page["artistStrings"] as? [String] ?? []
                            negative = page["negative"] as? String ?? ""
                            title = page["heading"] as? String ?? ""
                            let weights = page["weights"] as? [[String: Any]] ?? []
                            artistString = weights.compactMap { pair -> String? in
                                guard let tag = pair["tag"] as? String, let w = pair["weight"] as? NSNumber else { return nil }
                                return String(format: "%.3g", locale: Locale(identifier: "en_US_POSIX"), w.doubleValue) + "::" + tag + "::"
                            }.joined(separator: ", ")
                            extractionError = ""
                            showExtract = true
                        } catch { store.notice = error.localizedDescription }
                    }
                }.font(.subheadline.weight(.semibold))
            }.padding(.horizontal,14).frame(minHeight:40).disabled(store.busy)
            if !browser.error.isEmpty {
                Text(browser.error).font(.caption).foregroundStyle(.red).padding(8)
            }
            if store.busy, !browser.requested {
                Text("模型尚未访问网站").font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                NativeBrowser(browser: browser)
                    .overlay { AgentPointerOverlay(pointer:browser.pointer,view:browser.webView) }
                    .background(Theme.panel).clipShape(UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18))
            }

        }
        .onAppear {
            if address.isEmpty { address = browser.hasPage ? browser.url : store.settings.codexURL }
            if store.tab == 1, !browser.hasPage, !store.busy, !browser.loading { open() }
        }
        .onChange(of: store.settings.codexURL) { _, new in address = new }
        .onChange(of: browser.url) { _, value in address = value }
        .sheet(isPresented: $showExtract) {
            NavigationStack {
                List {
                    if !extractionError.isEmpty { Text(extractionError).foregroundStyle(.red) }
                    if !positive.isEmpty {
                        Section(title.isEmpty ? "当前词条" : title) {
                            if !artistString.isEmpty {
                                Text(artistString).font(.subheadline.monospaced()).textSelection(.enabled)
                                Button("复制画师串") { UIPasteboard.general.string = artistString }
                            }
                            Text(positive).textSelection(.enabled)
                            Button("复制完整正向") { UIPasteboard.general.string = positive }
                            if !negative.isEmpty {
                                Text(negative).textSelection(.enabled)
                                Button("复制负向") { UIPasteboard.general.string = negative }
                            }
                            Button("原样保存到配方") {
                                do {
                                    let item=try StyleFormula(title:title.isEmpty ? "法典词条":title,source:sourceURL,
                                        model:store.settings.naiModel,positive:positive,negative:negative)
                                    try store.addRecipe(item.styleOnly(store.settings))
                                    showExtract = false
                                    store.tab = 2
                                } catch { extractionError = error.localizedDescription }
                            }
                        }
                    }
                    if positive.isEmpty && !siteMixes.isEmpty {
                        Section("本页画师串") {
                            ForEach(Array(siteMixes.enumerated()), id: \.offset) { _, mix in
                                VStack(alignment: .leading) {
                                    Text(mix).font(.caption.monospaced()).textSelection(.enabled)
                                    Button("另存为配方") {
                                        do {
                                            try store.addRecipe(Recipe(name: browser.title, artists: [], scene: "", style: mix, negative: "", analysis:"网页画师串", originalPage:sourceURL))
                                            showExtract = false
                                            store.tab = 2
                                        } catch { extractionError = error.localizedDescription }
                                    }
                                }
                            }
                        }
                    }
                    Text(candidates.isEmpty ? "打开法典词条详情后再提取画师。" : "点选下方画师加入画师库。")
                    ForEach(candidates, id: \.self) { tag in
                        Button {
                            do {
                                let proof = try browser.evidence(for: tag)
                                _ = try store.addArtist(tag: tag, source: proof.0, evidence: proof.1, note: "手动确认网页候选")
                            } catch { store.notice = error.localizedDescription }
                        } label: {
                            HStack {
                                Text(tag).foregroundStyle(Theme.ink)
                                Spacer()
                                Image(systemName: store.state.artists.contains { $0.tag == tag } ? "checkmark.circle.fill" : "plus.circle")
                            }
                        }
                    }
                }.navigationTitle("网页标签候选")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showExtract = false } } }
            }
        }
    }
    private func open() {
        Task {
            do { try await browser.navigate(address.isEmpty ? store.settings.codexURL : address) }
            catch is CancellationError { return }
            catch { browser.error = error.localizedDescription }
        }
    }
}

private struct BatchSelection {
    var active = false
    var ids: Set<UUID> = []

    mutating func toggle(_ id: UUID) {
        if !ids.insert(id).inserted { ids.remove(id) }
    }
}

private struct BatchControls: View {
    let noun: String
    let items: [UUID]
    @Binding var selection: BatchSelection
    var withdraw: ((Set<UUID>) throws -> Void)? = nil
    var impact=LabDeletionImpact()
    var forceRemove: ((Set<UUID>) async throws -> Void)? = nil
    private var ordinary:Set<UUID> {selection.ids.subtracting(impact.protected)}
    let remove: (Set<UUID>) async throws -> Void
    @State private var confirming = false
    @State private var failure = ""

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                if selection.active {
                    let allSelected = !items.isEmpty && selection.ids.count == items.count
                    Button(allSelected ? "取消全选" : "全选") { selection.ids = allSelected ? [] : Set(items) }
                    Spacer()
                    Button("删除（\(selection.ids.count)）", role: .destructive) { confirming = true }
                        .disabled(selection.ids.isEmpty)
                }
                Button(selection.active ? "取消" : "多选") {
                    selection = BatchSelection(active: !selection.active)
                    failure = ""
                }
            }.buttonStyle(.bordered)
            if !failure.isEmpty { Text(failure).font(.caption).foregroundStyle(.red) }
        }.confirmationDialog("删除选中的 \(selection.ids.count) \(noun)？", isPresented: $confirming, titleVisibility: .visible) {
            if let withdraw,!ordinary.isEmpty {
                Button(impact.protected.isEmpty ? "删除并撤回关联评价":"仅删除普通图并撤回其评价",role:.destructive) {
                    let ids=ordinary
                    Task {
                        do { try withdraw(ids); try await remove(ids); selection=BatchSelection() }
                        catch { failure=error.localizedDescription }
                    }
                }
            }
            if !ordinary.isEmpty {
                Button(impact.protected.isEmpty ? (withdraw == nil ? "确认删除" : "仅删除图片") : "保留关键图，仅删除 \(ordinary.count) 张普通图", role: .destructive) {
                    let ids = ordinary
                    Task {
                        do { try await remove(ids); selection = BatchSelection() }
                        catch { failure = error.localizedDescription }
                    }
                }
            }
            if !impact.protected.isEmpty,let forceRemove {
                Button("仍删除全部所选图片（含关键图）",role:.destructive) {
                    let ids=selection.ids
                    Task {
                        do {try await forceRemove(ids);selection=BatchSelection()}
                        catch {failure=error.localizedDescription}
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message:{
            if !impact.protected.isEmpty {Text(impact.warning)}
        }
    }
}

struct RecipePane: View {
    @ObservedObject var store: StudioStore
    @Binding var share: SharePayload?
    let openSource: (String) -> Void
    @State private var edit: Recipe?
    @State private var showPaste=false
    @State private var showLibrary = false
    @State private var batch = BatchSelection()
    @State private var deleting: Recipe?
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                HStack {
                    DreamHeading(title:"画师配方")
                    Spacer()
                    Button("画师库 · \(store.state.artists.count)") { showLibrary = true }.font(.subheadline)
                }
                Button { showPaste=true } label: { Label("粘贴画师串",systemImage:"doc.on.clipboard") }
                    .disabled(store.busy).sheet(isPresented:$showPaste){ FusionPaste(store:store) }
                if !store.state.recipes.isEmpty {
                    BatchControls(noun: "份配方", items: store.state.recipes.map(\.id), selection: $batch) {
                        try await store.deleteSelection(recipes: $0)
                    }.disabled(store.busy)
                }
                if store.state.recipes.isEmpty {
                    ContentUnavailableView("第一份画风，等你调配", systemImage: "paintpalette",
                                           description: Text("在工坊上传参考图，或打开创作页自己组合画师。"))
                }
                ForEach(store.state.recipes) { recipe in
                    if batch.active {
                        Button {
                            batch.toggle(recipe.id)
                        } label: {
                            HStack {
                                Image(systemName: batch.ids.contains(recipe.id) ? "checkmark.circle.fill" : "circle")
                                Text(recipe.name)
                                Spacer()
                            }.padding().background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                        }.disabled(store.busy)
                    } else {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Button {
                                store.currentRecipeID = recipe.id
                                store.save()
                            } label: {
                                HStack {
                                    Image(systemName: store.currentRecipeID == recipe.id ? "checkmark.circle.fill" : "circle")
                                    Text(recipe.name).font(.headline)
                                }
                            }.disabled(store.busy)
                            Spacer()
                            Button(role: .destructive) { deleting = recipe } label: { Image(systemName: "trash") }
                                .disabled(store.busy).accessibilityLabel("删除配方")
                            Button { edit = recipe } label: { Image(systemName: "pencil") }
                                .disabled(store.busy).accessibilityLabel("编辑配方")
                        }
                        Text(store.proofLabel(recipe)).font(.caption.bold()).foregroundStyle(Theme.cyan)
                        FormulaSourceLink(store:store,recipe:recipe)
                        if let target = recipe.targetImageModel { Text("组装时的生图模型 · " + target).font(.caption).foregroundStyle(.secondary) }
                        if !recipe.artists.isEmpty || recipe.originalPage != nil {
                            DisclosureGroup("画师来源") {
                                VStack(alignment: .leading, spacing: 9) {
                                    if let url = recipe.originalPage { sourceRow("原始配方", url) }
                                    ForEach(recipe.artists) { artist in
                                        if let record = store.state.artists.first(where: { $0.id == artist.id }) {
                                            sourceRow(record.tag, artist.source ?? record.source)
                                        }
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading).padding(.top, 6)
                            }.font(.subheadline)
                        }
                        if let artists = try? PromptBuilder.artistString(recipe, library: store.state.artists), !artists.isEmpty {
                            Text(artists).font(.subheadline.monospaced()).textSelection(.enabled)
                            Button("复制画师串") { UIPasteboard.general.string = artists }.font(.caption)
                        }
                        if let parameters = recipe.parameters {
                            Text(parameters.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        if !recipe.analysis.isEmpty {
                            Text(recipe.analysis).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let evidence=recipe.styleEvidence {
                            StyleReportView(evidence:evidence,recipe:recipe,library:store.state.artists)
                        }
                        DisclosureGroup("完整正负面提示词") {
                            VStack(alignment: .leading, spacing: 12) {
                                Text((try? PromptBuilder.build(recipe, library: store.state.artists)) ?? "")
                                    .font(.subheadline.monospaced()).textSelection(.enabled)
                                Divider()
                                Text(recipe.negative).font(.subheadline.monospaced()).textSelection(.enabled)
                            }.padding(.top, 12)
                        }.font(.subheadline)
                        HStack {
                            Button("复制正面") {
                                UIPasteboard.general.string = try? PromptBuilder.build(recipe, library: store.state.artists)
                            }
                            Button("复制负面") { UIPasteboard.general.string = recipe.negative }
                            Spacer()
                            Button {
                                let positive = (try? PromptBuilder.build(recipe, library: store.state.artists)) ?? ""
                                share = SharePayload(items: ["正面：\n\(positive)\n\n负面：\n\(recipe.negative)"])
                            } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("分享提示词")
                        }.font(.caption)
                    }.padding(.vertical,12).overlay(alignment:.top){ Divider() }
                    }
                }
            }.padding(20).frame(maxWidth: 900).frame(maxWidth: .infinity)
        }
        .alert("删除这份配方？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button("删除配方", role: .destructive) {
                do { try store.deleteRecipe(item.id) } catch { store.notice = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: { item in Text("“\(item.name)”将从配方列表移除，已生成的图保留。") }
        .sheet(item: $edit) { RecipeEditor(store: store, draft: $0) }
        .sheet(isPresented: $showLibrary) { ArtistLibrary(store: store) }
    }

    @ViewBuilder private func sourceRow(_ name: String, _ value: String) -> some View {
        let prefix = "导入资料："
        let address = value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : value
        if let url = URL(string:address), url.scheme == "https", let host = url.host {
            Button { openSource(address) } label: {
                VStack(alignment:.leading) {
                    Text(name)
                    Text(host).font(.caption).foregroundStyle(.secondary)
                }
            }.disabled(store.busy)
        } else { Text(name + " · " + value).font(.caption) }
    }
}

struct RecipeEditor: View {
    @ObservedObject var store: StudioStore
    @State var draft: Recipe
    @Environment(\.dismiss) private var dismiss
    @State private var error = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("配方") { TextField("配方名", text: $draft.name) }
                if let source=draft.formula {
                    FormulaEditorFields(draft:$draft,item:source,tested:store.state.images.contains(where:{
                        $0.recipe.formula?.id==source.id && $0.trial?.kind=="formula" && $0.usableForAnalysis && $0.trial?.grade.valid==true
                    }))
                }
                Section("画师权重") {
                    ForEach(FusionNames.issues(draft.artists),id:\.self) { Text($0).font(.footnote).foregroundStyle(.orange) }
                    ForEach($draft.artists) { $artist in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(store.state.artists.first { $0.id == artist.id }?.tag ?? "缺失画师")
                            Picker("分工",selection:Binding(get:{artist.role ?? "未指定"},set:{artist.role=$0=="未指定" ? nil:$0})) {
                                ForEach(["未指定"]+FusionNames.roles,id:\.self) { Text($0).tag($0) }
                            }
                            Toggle("锁定权重",isOn:Binding(get:{artist.locked == true},set:{artist.locked=$0})).font(.caption)
                            HStack {
                                Slider(value: $artist.weight, in: 0.05...5, step: 0.05).disabled(artist.locked==true)
                                Text(String(format: "%.2f", artist.weight)).monospaced().frame(width: 45)
                            }
                        }
                    }.onDelete { offsets in
                        if offsets.contains(where:{draft.artists[$0].locked==true}) { error="删除前请先解锁" }
                        else { draft.artists.remove(atOffsets:offsets) }
                    }.onMove { start,end in draft.artists.move(fromOffsets:start,toOffset:end) }
                    EditButton()
                    Menu("加入画师") {
                        ForEach(store.state.artists.filter { record in !draft.artists.contains { $0.id == record.id } }) { item in
                            Button(item.tag) { draft.artists.append(ArtistWeight(id: item.id, weight: 1, source:item.source)) }
                        }
                    }
                }.disabled(draft.formula != nil && draft.access != .full)
                Section("正面 · 风格与质量 TAG") { TextEditor(text: $draft.style).frame(minHeight: 70) }.disabled(draft.formula != nil && draft.access != .full)
                Section("绘画主体 · 不加权") {
                    TextEditor(text: $draft.scene).frame(minHeight: 90)
                    if draft.scene != SubjectTags.plain(draft.scene) {
                        Text("实际主体 · "+SubjectTags.plain(draft.scene)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("负面提示词") { TextEditor(text: $draft.negative).frame(minHeight: 90) }.disabled(draft.formula != nil && draft.access != .full)
                Section("观察与选择依据") { TextEditor(text: $draft.analysis).frame(minHeight: 70) }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }.navigationTitle("编辑配方").onAppear { draft=draft.separatingLegacyStyle }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            do { if draft.access == .full {try draft.authorize(store.state.artists)};try store.updateRecipe(draft.forSending()); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                }
        }
    }
}

struct ArtistLibrary: View {
    @ObservedObject var store: StudioStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    var body: some View {
        NavigationStack {
            List {
                ForEach(store.state.artists.filter { search.isEmpty || ($0.tag + $0.note).localizedCaseInsensitiveContains(search) }) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.tag).font(.headline).textSelection(.enabled)
                        if !item.note.isEmpty { Text(item.note).font(.subheadline).foregroundStyle(.secondary) }
                        Text(item.evidence).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        if let url = URL(string: item.source), url.scheme == "https" {
                            Link("查看标签来源", destination: url).font(.caption)
                        } else { Text(item.source).font(.caption).foregroundStyle(.secondary) }
                    }.padding(.vertical, 5)
                }
                if store.state.artists.isEmpty { Text("从法典提取后，每条画师标签都会保留来源。") }
            }.searchable(text: $search, prompt: "搜索标签或画风备注")
                .navigationTitle("画师库")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

private struct OriginalActions:View {
    let test:TestImage
    let open:()->Void
    @State private var size:CGSize?
    var body:some View {
        HStack {
            if let size { Text("\(Int(size.width)) × \(Int(size.height))").font(.caption.monospacedDigit()) }
            Spacer()
            Button(action:open) { Label("查看原图",systemImage:"eye") }
            ShareLink(item:Disk.imageURL(test.file)) { Label("导出原图",systemImage:"square.and.arrow.up") }
        }.font(.caption).frame(minHeight:44).task(id:test.file) {
            let url=Disk.imageURL(test.file)
            let pixels=await Task.detached(priority:.utility){ ImageLoader.pixelSize(url) }.value
            if !Task.isCancelled { size=pixels }
        }
    }
}

private actor GalleryDecoder {
    static let shared = GalleryDecoder()
    private let thumbnails:NSCache<NSString,UIImage> = {
        let cache=NSCache<NSString,UIImage>();cache.totalCostLimit=20*1024*1024;cache.countLimit=60;return cache
    }()
    func read(_ name: String, _ limit: Int) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let url=Disk.imageURL(name), key=(name+"|"+String(limit)) as NSString
        guard FileManager.default.fileExists(atPath:url.path) else { thumbnails.removeObject(forKey:key); return nil }
        if let image=thumbnails.object(forKey:key) { return image }
        let image=autoreleasepool { ImageLoader.load(url,limit:limit) }
        if limit<=1120, let image,let cg=image.cgImage { thumbnails.setObject(image,forKey:key,cost:cg.height*cg.bytesPerRow) }
        return image
    }
}
struct GalleryImage: View {
    let name: String
    let limit: Int
    @State private var image: UIImage?
    @State private var missing=false
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if missing { Text("本机图片缺失").font(.caption).foregroundStyle(.secondary) }
            else { Color.secondary.opacity(0.08).aspectRatio(0.72, contentMode: .fit) }
        }
        .task(id: name+"|"+String(limit)) {
            image=nil; missing=false
            let decoded = await GalleryDecoder.shared.read(name, limit)
            if !Task.isCancelled { image = decoded; missing = decoded == nil }
        }
        .onDisappear { image = nil }
    }
}
struct GalleryPane: View {
    @ObservedObject var store: StudioStore
    @ObservedObject var agent: AgentEngine
    @Binding var share: SharePayload?
    @State private var batch = BatchSelection()
    @State private var selected: TestImage?
    @State private var original: TestImage?
    @State private var detailOriginal=false
    @State private var confirmDelete = false
    @State private var deleteError = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DreamHeading(title:"成图",detail:store.state.images.isEmpty ? nil : "\(store.state.images.count) 张作品")
                if let latest=store.state.images.first, !batch.active {
                    Button { selected=latest } label: {
                        GalleryImage(name:latest.file,limit:1120).frame(maxWidth:.infinity,maxHeight:400)
                    }.buttonStyle(.plain).accessibilityLabel("查看最近成图")
                    OriginalActions(test:latest) { original=latest }
                    Divider()
                }
                if !store.state.images.isEmpty {
                    BatchControls(noun: "张原图", items: store.state.images.map(\.id), selection: $batch,
                        withdraw: {try store.learning.revokeImages($0)},
                        impact:store.state.deletionImpact(batch.ids),
                        forceRemove:{try await store.deleteSelection(images:$0,includingProtected:true)}) {
                        try await store.deleteSelection(images: $0)
                    }.disabled(store.busy)
                }
                if store.state.images.isEmpty {
                    ContentUnavailableView("还没有测图", systemImage: "photo.artframe", description: Text("先制作一份配方，再点击单张测图。"))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 14)], spacing: 14) {
                    ForEach(batch.active ? store.state.images[...] : store.state.images.dropFirst()) { test in
                        Button {
                            if batch.active { batch.toggle(test.id) } else { selected = test }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                GalleryImage(name: test.file, limit: 420)
                                    .clipShape(RoundedRectangle(cornerRadius: 16))
                                    .overlay(alignment: .topTrailing) {
                                        if batch.active {
                                            Image(systemName: batch.ids.contains(test.id) ? "checkmark.circle.fill" : "circle")
                                                .font(.title2).foregroundStyle(Theme.cyan).background(Theme.panel, in: Circle()).padding(6)
                                        }
                                    }
                                Text(test.recipe.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if let r=test.fusionReview,r.valid { Text(r.summary).font(.caption2).foregroundStyle(Theme.cyan) }
                                Text("Seed \(test.seed)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            }.foregroundStyle(Theme.ink)
                        }.disabled(batch.active && store.busy)
                    }
                }
            }.padding(20).frame(maxWidth: 1100).frame(maxWidth: .infinity)
        }.fullScreenCover(item:$original) { test in originalViewer(test) { original=nil } }
        .sheet(item: $selected) { test in
            let impact=store.state.deletionImpact([test.id])
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        GalleryImage(name: test.file, limit: 1280)
                        OriginalActions(test:test) { detailOriginal=true }
                        RequestDetails(recipe:test.recipe,prompt:test.prompt,negative:test.negative)
                        Text(test.recipe.name).font(.title3.bold())
                        Text("\(test.settings.width) × \(test.settings.height) · \(test.settings.steps) steps · CFG \(test.settings.scale, specifier: "%.1f")")
                            .font(.caption).foregroundStyle(.secondary)
                        Text("Seed \(test.seed) · \(test.settings.naiModel)").font(.caption).foregroundStyle(.secondary)
                        if let report = test.serverReview {
                            Text("服务器对比").font(.caption.bold()).foregroundStyle(.secondary)
                            Text(report).font(.subheadline).textSelection(.enabled)
                        }
                        LessonDetail(store:store,id:test.id)
                        if !test.review.isEmpty { Text(test.review).font(.subheadline) }
                        ContributionPanel(store:store,agent:agent,test:test) { selected=nil }
                        GalleryLearning(store:store,learning:store.learning,agent:agent,test:test) { selected=nil }
                        Text("正面").font(.headline)
                        Text(test.prompt).font(.subheadline.monospaced()).textSelection(.enabled)
                        Text("负面").font(.headline)
                        Text(test.negative).font(.subheadline.monospaced()).textSelection(.enabled)
                        Button("删除这张图片", role: .destructive) { confirmDelete = true }.disabled(store.busy)
                        if !deleteError.isEmpty { Text(deleteError).foregroundStyle(.red) }
                        if let run=store.state.progress(for:test.recipe.parentID ?? test.recipe.id) {
                            Button("恢复原任务 · "+run.shortTaskName) {
                                Task {
                                    do {try await store.restoreLabInputs(run);selected=nil;store.tab=0}
                                    catch {deleteError=error.localizedDescription}
                                }
                            }.disabled(store.busy)
                        }
                        Button("使用这张图的配方") {
                            do {
                                var copy = test.recipe
                                copy.id = UUID()
                                copy.name += " · 测图还原"
                                try store.addRecipe(copy)
                                store.tab = 2
                                selected = nil
                            } catch { store.notice = error.localizedDescription }
                        }.disabled(store.busy)
                    }.padding(20)
                }.fullScreenCover(isPresented:$detailOriginal) { originalViewer(test) { detailOriginal=false } }
                .onAppear { deleteError = "" }
                .alert("删除测图和本机原图？", isPresented: $confirmDelete) {
                    if impact.protected.isEmpty {
                        Button("同时撤回评价",role:.destructive) {
                            do { try store.learning.revokeImages([test.id]); try store.deleteImage(test.id); selected=nil }
                            catch { deleteError=error.localizedDescription }
                        }
                    }
                    Button(impact.protected.isEmpty ? "仅删除图片":"仍删除这张关键图", role: .destructive) {
                        do { try store.deleteImage(test.id,includingProtected:!impact.protected.isEmpty); selected = nil }
                        catch { deleteError = error.localizedDescription }
                    }
                    Button("取消", role: .cancel) {}
                } message:{
                    if !impact.protected.isEmpty {Text(impact.warning)}
                }.navigationTitle("测图详情").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { selected = nil } } }
            }
        }
    }
    private func originalViewer(_ test:TestImage,close:@escaping ()->Void)->some View {
        NavigationStack {
            OriginalImagePreview(url:Disk.imageURL(test.file)).navigationTitle("原图").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction){ Button("完成",action:close) } }
        }
    }

}

struct LogsPane: View {
    @ObservedObject var store: StudioStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(store.state.logs.reversed()) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(item.kind).font(.caption.weight(.semibold)).foregroundStyle(Theme.cyan)
                        Spacer()
                        Text(item.time, style: .time).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(item.text).font(.subheadline).textSelection(.enabled)
                }.padding(.vertical, 4)
            }.navigationTitle("操作记录")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() }.accessibilityIdentifier("logsClose") } }
        }
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

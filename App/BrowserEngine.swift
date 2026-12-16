import SwiftUI
import WebKit
import Combine
import Network

@MainActor final class BrowserEngine: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let pointer=PagePointer()
    @Published private(set) var imageProgress=""
    private var instance: WKWebView?
    private var usesNode = false
    private var provisionalRetry=false
    private let makeConfiguration: @MainActor () -> WKWebViewConfiguration
    init(configuration: @escaping @MainActor () -> WKWebViewConfiguration = { WKWebViewConfiguration() }) {
        makeConfiguration = configuration
        super.init()
    }
    @Published private(set) var requested = false
    var hasPage: Bool { hasCurrentDocument }
    func isShowing(_ source: ArtistSource) -> Bool {
        guard hasCurrentDocument, navigationFailure.isEmpty, let location=instance?.url else { return false }
        if source.id == "quicktag" { return location.host == URL(string:source.url)?.host }
        return ArtistSource.addressKey(location.absoluteString) == ArtistSource.addressKey(source.url)
    }
    var webView: WKWebView {
        if let instance { return instance }
        let config = makeConfiguration()
        ResearchNode.shared.apply(to: config)
        usesNode = !config.websiteDataStore.proxyConfigurations.isEmpty
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        instance = view
        Diagnostics.shared.mark("创建法典视图")
        return view
    }
    private var generation = 0
    var readinessTimeout: Duration = .seconds(20)
    @Published private(set) var waitingStage = ""
    private var waitTicket: UUID?
    private var pendingContent = PageExpectation()
    private var evidenceMoment: PageMoment?
    func cancelLoading() {
        pointer.clear()
        imageProgress=""
        generation &+= 1
        waitTicket = nil
        waitingStage = ""
        pendingContent = PageExpectation()
        evidenceMoment = nil
        extractedURL = ""
        if !hasCurrentDocument { pendingNavigation = nil }
        instance?.stopLoading()
        loading = false
    }
    func releasePage() {
        cancelLoading()
        instance?.navigationDelegate = nil
        instance?.uiDelegate = nil
        instance = nil
        committedNavigation = nil
        navigationFailure = ""
        requested = false
        publicVisit = nil
        displayedReader = nil
        url = ""
        error = ""
        title = "画师法典"
        pendingNavigation = nil
        extractedText = ""
        extractedURL = ""
        Diagnostics.shared.mark("释放法典视图")
    }
    var onFirstVisit: (() -> Void)?
    @Published private(set) var publicVisit: ResearchVisit?
    // Keep navigation policy active while the last research document is still on screen.
    private var displayedReader: PublicReader?

    private func announceVisit() {
        if !requested { requested = true }
        let reveal = onFirstVisit
        onFirstVisit = nil
        reveal?()
    }
    func attach() {
        if publicVisit != nil { publicVisit = nil; displayedReader = nil }
        announceVisit()
    }
    func showPublic(_ visit: ResearchVisit, reader: PublicReader) {
        displayedReader = reader
        publicVisit = visit
        announceVisit()
    }
    @Published var url = ""
    @Published var title = "画师法典"
    @Published var loading = false
    @Published var error = ""
    private var weightsByTag: [String: Set<Double>] = [:]
    private var evidenceByTag: [String: String] = [:]
    private var extractedText = ""
    private var extractedURL = ""
    private var pendingNavigation: WKNavigation?
    private var committedNavigation: WKNavigation?
    private var navigationFailure = ""
    private var hasCurrentDocument: Bool {
        guard let committedNavigation else { return false }
        return committedNavigation === pendingNavigation
    }
    private var reloadUsed = false

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        committedNavigation = nil
        extractedURL = ""
        extractedText = ""
        Diagnostics.shared.mark("网页进程退出")
        if !reloadUsed, webView.url != nil, UIApplication.shared.applicationState == .active, webView.window != nil {
            reloadUsed = true
            pendingNavigation = webView.reload()
        } else {
            navigationFailure = "法典网页进程已退出，请点击刷新"
            error = navigationFailure
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        pointer.clear()
        pendingNavigation = navigation
        committedNavigation = nil
        navigationFailure = ""
        extractedURL = ""
        evidenceMoment = nil
        loading = true
        error = ""
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard pendingNavigation === navigation else { return }
        committedNavigation = navigation
        url = webView.url?.absoluteString ?? url
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard pendingNavigation === navigation else { return }
        loading = false
        url = webView.url?.absoluteString ?? ""
        title = webView.title ?? "画师法典"
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard pendingNavigation === navigation, (error as NSError).code != NSURLErrorCancelled else { return }
        loading = false
        navigationFailure = error.localizedDescription
        self.error = navigationFailure
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard pendingNavigation === navigation, (error as NSError).code != NSURLErrorCancelled else { return }
        provisionalRetry=PublicReader.transient(error)
        loading = false
        navigationFailure = error.localizedDescription
        self.error = navigationFailure
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = navigationAction.request.url, ["https", "about"].contains(u.scheme ?? "") else {
            decisionHandler(.cancel)
            if navigationAction.targetFrame?.isMainFrame == true { error = "仅支持 HTTPS 网页" }
            return
        }
        if DanAPI.isDan(navigationAction.request.url) {
            decisionHandler(.cancel)
            if navigationAction.targetFrame?.isMainFrame == true { error="请从工作台的 D 站入口检索，样图需要先做质量检查" }
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let reply=response.response as? HTTPURLResponse, reply.statusCode >= 400 {
            navigationFailure=(reply.url?.host ?? "网站")+" 返回 HTTP "+String(reply.statusCode)
            error=navigationFailure
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    func navigate(_ value: String) async throws {
        guard let u = URL(string: value), u.scheme == "https", u.host != nil,
              u.user == nil, u.password == nil else { throw StudioError("法典网址须为 HTTPS") }
        guard !DanAPI.isDan(u) else { throw StudioError("D 站请使用带质检的专用检索") }
        attach()
        generation &+= 1
        let epoch = generation
        Diagnostics.shared.mark("打开法典")
        url = u.absoluteString
        title = u.host ?? "画师法典"
        committedNavigation = nil
        navigationFailure = ""
        loading = true
        error = ""
        extractedURL = ""
        reloadUsed = false
        pendingContent = PageExpectation()
        evidenceMoment = nil
        provisionalRetry=false
        guard let navigation = webView.load(URLRequest(url: u)) else {
            loading = false
            error = "无法发起网页请求"
            throw StudioError(error)
        }
        pendingNavigation = navigation
        do {
            let deadline=ContinuousClock.now + .seconds(30)
            do {
                _ = try await waitForPage(PageExpectation(change:.display),stage:"连接 "+(u.host ?? "法典"),deadline:deadline)
            } catch {
                try Task.checkCancellation()
                guard generation==epoch,usesNode,provisionalRetry,committedNavigation==nil,
                      pendingNavigation === navigation,ContinuousClock.now < deadline - .seconds(2) else { throw error }
                ResearchNode.shared.checkLatency()
                try await Task.sleep(for:.milliseconds(600))
                guard generation==epoch,pendingNavigation === navigation else { throw CancellationError() }
                provisionalRetry=false
                navigationFailure=""
                self.error=""
                guard let second=webView.load(URLRequest(url:u)) else { throw error }
                pendingNavigation=second
                _ = try await waitForPage(PageExpectation(change:.display),stage:"重连法典",deadline:deadline)
            }
        } catch is CancellationError { throw CancellationError() }
        catch {
            guard generation == epoch else { throw CancellationError() }
            // A committed page can still become usable after a slow resource or a DOM timeout.
            if !hasCurrentDocument { webView.stopLoading(); loading = false }
            self.error = error.localizedDescription
            throw error
        }
    }

    private func javascript(_ body: String, arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .defaultClient)
    }

    func snapshot(query: String = "",visibleOnly: Bool = false,deadline:ContinuousClock.Instant?=nil) async throws -> [String: Any] {
        guard hasPage else { throw StudioError("请先打开法典") }
        attach()
        let end = deadline ?? (ContinuousClock.now + readinessTimeout)
        let epoch = generation
        var result: [String:Any]
        while true {
            let state = try await waitForPage(pendingContent,stage:"等待读取当前页",deadline:end,visibleOnly:visibleOnly)
            guard let page = try await javascript(Self.snapshotScript,arguments:["searchTerm":String(query.prefix(100)),"visibleOnly":visibleOnly]) as? [String:Any] else {
                throw StudioError("无法读取当前页面")
            }
            let after = try await moment()
            guard generation == epoch else { throw CancellationError() }
            if visibleOnly, after.expectedImages==0, !after.complete {
                guard ContinuousClock.now<end else { throw PageReadTimeout(stage:"确认本屏是否有样图") }
                try await Task.sleep(for:.milliseconds(100))
                continue
            }
            if hasCurrentDocument, after.ready, !after.busy, (visibleOnly ? after.sameViewport(as:state) : after.sameScreen(as:state)) {
                result = page
                result["visibleImageCount"]=after.expectedImages
                evidenceMoment = after
                pendingContent = PageExpectation()
                break
            }
        }
        weightsByTag.removeAll()
        evidenceByTag.removeAll()
        for row in result["weights"] as? [[String: Any]] ?? [] {
            if let tag = row["tag"] as? String, let weight = row["weight"] as? Double, (0.05...5).contains(weight) {
                weightsByTag[PromptBuilder.artistKey(tag), default: []].insert(weight)
            }
        }
        extractedText = result.removeValue(forKey: "proofText") as? String ?? ""
        for row in result["candidates"] as? [[String: Any]] ?? [] {
            if let tag = row["tag"] as? String { evidenceByTag[PromptBuilder.artistKey(tag)] = row["evidence"] as? String ?? tag }
        }
        extractedURL = webView.url?.absoluteString ?? ""
        url = extractedURL
        return result
    }

    func discardPageEvidence() {
        extractedURL=""
        extractedText=""
        evidenceByTag.removeAll()
        weightsByTag.removeAll()
        evidenceMoment=nil
    }
    private struct CaptureShift:Error {}
    #if DEBUG
    var afterCaptureForTesting:(@MainActor (WKWebView) async throws -> Void)?
    #endif

    // Read text, artwork and crop positions within one bounded observation.
    // A retry never repeats the search, scroll, click, model call or image generation.
    func observedPage(query:String="",requireImage:Bool=false,atlasDetail:Bool?=nil) async throws
        -> (page:[String:Any],image:UIImage?,rows:[[String:Any]]) {
        let epoch=generation
        let end=ContinuousClock.now+readinessTimeout
        var initial:PageMoment?
        var finished=false
        defer { if !finished && generation==epoch { discardPageEvidence() } }
        for attempt in 0..<4 {
            try Task.checkCancellation()
            guard generation==epoch else { throw CancellationError() }
            if attempt>0 {
                discardPageEvidence()
                await pointer.point(in:webView,at:Self.artworkTargets,action:"画面变化，正在重读")
                try await Task.sleep(for:.milliseconds(120))
            }
            let page=try await snapshot(query:query,visibleOnly:true,deadline:end)
            guard generation==epoch,let expected=evidenceMoment else { throw CancellationError() }
            if let initial,!expected.sameLocation(as:initial) { throw StudioError("网页已切换，已放弃原页面的样图") }
            if initial==nil { initial=expected }
            if let detail=atlasDetail {
                guard webView.url?.host=="novelai.quicktagcloud.com",page["active"] as? Bool==detail else {
                    throw StudioError("法典详情状态已变化")
                }
            }
            if expected.expectedImages==0 && !requireImage && !(expected.quick && expected.empty.isEmpty) {
                await pointer.point(in:webView,at:"h1,h2,main p,article p",action:"读取页面")
                finished=true
                return (page,nil,[])
            }
            do {
                let result=try await captureOnce(expected:expected,deadline:end,readRows:atlasDetail != nil)
                finished=true
                return (page,result.image,result.rows)
            } catch is CaptureShift {
                if ContinuousClock.now>=end { break }
            }
        }
        throw PageReadTimeout(stage:"等待本屏样图稳定",detail:"已舍弃变化中的画面")
    }

    func screenshot() async throws -> UIImage {
        // Callers with precomputed crop coordinates may only reuse the exact same evidence.
        let expected=evidenceMoment
        let end=ContinuousClock.now+readinessTimeout
        for _ in 0..<4 {
            do {
                let result=try await captureOnce(expected:expected,deadline:end,readRows:false)
                return result.image
            } catch is CaptureShift {
                if ContinuousClock.now>=end { break }
                try await Task.sleep(for:.milliseconds(120))
            }
        }
        throw PageReadTimeout(stage:"等待本屏样图稳定")
    }

    private func captureOnce(expected:PageMoment?,deadline:ContinuousClock.Instant,readRows:Bool) async throws
        -> (image:UIImage,rows:[[String:Any]]) {
        try Task.checkCancellation()
        guard let view=instance,view.window != nil,hasCurrentDocument else { throw StudioError("法典页面尚未就绪") }
        let epoch=generation
        await pointer.point(in:view,at:Self.artworkTargets,action:"核对样图")
        let state=try await waitForPage(pendingContent,stage:"等待可见样图解码",visual:true,deadline:deadline)
        if let expected {
            guard expected.epoch==epoch,expected.sameLocation(as:state) else { throw StudioError("网页已切换，已放弃原页面的样图") }
            guard expected.sameViewport(as:state) else { throw CaptureShift() }
        }
        guard generation==epoch,instance===view else { throw CancellationError() }
        let bounds=view.bounds
        let captured=try await WebPageCapture.image(view)
        #if DEBUG
        try await afterCaptureForTesting?(view)
        #endif
        try Task.checkCancellation()
        guard generation==epoch,instance===view else { throw CancellationError() }
        var rows=[[String:Any]]()
        if readRows {
            guard let raw=try await javascript(Self.visualRows) as? [[String:Any]] else { throw CaptureShift() }
            rows=raw
        }
        let after=try await moment(visual:true)
        try Task.checkCancellation()
        guard generation==epoch,instance===view else { throw CancellationError() }
        guard hasCurrentDocument,view.bounds==bounds,after.sameFrame(as:state) else { throw CaptureShift() }
        return (captured,rows)
    }

    func click(_ id: String,visualKey:String?=nil) async throws {
        let before = try await moment()
        if let visualKey {
            // Never recenter the list for a visible work. That would skip the next row after closing its detail.
            await pointer.point(in:webView,at:"article.card:has([data-wujie-id='"+id+"'])",action:"查看作品",dwell:true)
            let current=try await javascript(Self.visualRows) as? [[String:Any]] ?? []
            guard let row=current.first(where:{ $0["id"] as? String==id }),let raw=row["key"] as? String,
                  ModelCache.digest(Data(raw.utf8))==visualKey else { throw StudioError("作品已变化，请重新选择") }
        } else {
            await pointer.point(in:webView,at:"[data-wujie-id='"+id+"']",action:"点击",scrollIntoView:true,dwell:true)
        }
        try Task.checkCancellation()
        let result = try await javascript("""
        const el = document.querySelector('[data-wujie-id="' + id + '"]');
        if (!el) return false;
        const text=(el.getAttribute('aria-label')||el.innerText||'').trim();
        const page=el.matches('[rel="next"],[rel="prev"],.pagination button,.pagination a')||/下一页|上一页|next page|previous page/i.test(text);
        const detail=el.matches('.card-detail-btn,.zoom-btn,#lightboxNext,#lightboxPrev,#lightboxClose');
        if(!keepPosition)el.scrollIntoView({block:'center'}); el.click(); return page?'page':detail?'detail':el.href?'page':'content';
        """, arguments: ["id": id,"keepPosition":visualKey != nil])
        guard let kind = result as? String else { throw StudioError("页面元素已变化，请重新读取页面") }
        try begin(kind == "page" ? .page : kind == "detail" ? .detail : .content,before:before)
        try await settle("等待点击后的内容")
    }
    func fill(_ id: String, value: String) async throws {
        let before = try await moment(term:value)
        await pointer.point(in:webView,at:"[data-wujie-id='"+id+"']",action:"输入检索词",scrollIntoView:true,dwell:true)
        try Task.checkCancellation()
        let result = try await javascript("""
        const el = document.querySelector('[data-wujie-id="' + id + '"]');
        if (!el || !['INPUT','TEXTAREA'].includes(el.tagName)) return false;
        const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
        const setter = Object.getOwnPropertyDescriptor(proto, 'value').set;
        setter.call(el, value);
        el.dispatchEvent(new Event('input', {bubbles:true}));
        el.dispatchEvent(new Event('change', {bubbles:true}));
        if (submit) {
          if (el.form) el.form.requestSubmit();
          else el.dispatchEvent(new KeyboardEvent('keydown', {key:'Enter',code:'Enter',bubbles:true}));
        }
        return true;
        """, arguments: ["id": id, "value": value, "submit": true])
        guard (result as? Bool) == true else { throw StudioError("未找到搜索输入框") }
        try begin(.search(value),before:before)
        try await settle("等待检索结果")
    }
    func selectCodex(_ label: String) async throws {
        guard hasPage, webView.url?.host == "novelai.quicktagcloud.com" else { throw StudioError("此操作仅适用于 QuickTagCloud 的可见法典库") }
        let before = try await moment()
        await pointer.point(in:webView,at:"#codexBtn,#codexSelect",action:"切换法典",dwell:true)
        try Task.checkCancellation()
        let ok = try await javascript("""
        const select = document.querySelector('#codexSelect');
        const option = Array.from(select?.options || []).find(o => !o.disabled && o.textContent.trim() === label);
        if (!option) return false;
        if (select.value !== option.value) {
            select.value = option.value;
            select.dispatchEvent(new Event('change', {bubbles:true}));
        }
        return true;
        """, arguments:["label":label])
        guard ok as? Bool == true else { throw StudioError("法典库名已变化，请从页面 books 中选择实际名称") }
        try begin(.book(label),before:before)
        try await settle("等待法典切换")
    }

    func scroll(_ pixels: Int) async throws {
        let before = try await moment()
        let moved = try await javascript("""
        let box=document.querySelector('#lightbox.is-open #lightboxScroll')||document.querySelector('article.card')?.parentElement;
        while(box&&box!==document.body&&!(box.scrollHeight>box.clientHeight+2&&/auto|scroll/.test(getComputedStyle(box).overflowY)))box=box.parentElement;
        if(!box||box===document.body)box=document.scrollingElement;
        if(!box)return false;
        const old=box.scrollTop;
        box.scrollBy({top:pixels,behavior:'instant'});
        return Math.abs(box.scrollTop-old)>0;
        """, arguments:["pixels":max(-3000,min(pixels,3000))])
        try begin(moved as? Bool == true ? .manualScroll : .content,before:before)
        try await settle("等待滚动后的内容")
        await pointer.point(in:webView,at:"article.card img,article.card,main p,article p",action:"滚动查看")
    }
    func suggestedWeight(for tag: String) -> Double? {
        guard !extractedURL.isEmpty, extractedURL == webView.url?.absoluteString else { return nil }
        guard let values = weightsByTag[PromptBuilder.artistKey(tag)], values.count == 1 else { return nil }
        return values.first
    }

    func evidence(for tag: String) throws -> (String, String) {
        guard extractedURL == webView.url?.absoluteString, !extractedURL.isEmpty else {
            throw StudioError("请先读取当前页面，再保存画师")
        }
        let key = PromptBuilder.artistKey(tag)
        if !key.isEmpty, let evidence = evidenceByTag[key] { return (extractedURL, String(evidence.prefix(600))) }
        let separators = CharacterSet(charactersIn: ",，|\t")
        if !key.isEmpty, let line = extractedText.components(separatedBy: .newlines).first(where: { line in
            line.components(separatedBy: separators).contains { PromptBuilder.artistKey($0) == key }
        }) {
            return (extractedURL, String(line.prefix(600)))
        }
        throw StudioError("当前正向条目中没有这条完整画师标签。请打开具体配方或核对画师样图。")
    }

    static let snapshotScript = """
    const visible = el => { const r=el.getBoundingClientRect(); return r.width>0 && r.height>0; };
    const quick = location.hostname==='novelai.quicktagcloud.com' || !!document.querySelector?.('#codexSelect');
    const candidates=[], artistStrings=[], elements=[], cards=[], seen=new Set(), weights=[];
    const add=(tag,evidence,weight=1)=>{
      tag=String(tag||'').trim();
      if(!tag||tag.length>120||seen.has(tag)||candidates.length>=80)return;
      seen.add(tag);
      candidates.push({tag,evidence:String(evidence||tag).slice(0,250),weight});
    };
    const mark=(el,label)=>{
      const id=String(elements.length);
      el.setAttribute('data-wujie-id',id);
      elements.push({id,type:el.tagName.toLowerCase(),text:String(label||el.getAttribute('aria-label')||el.innerText||el.getAttribute('placeholder')||'').trim().slice(0,140),href:(el.href||'').slice(0,350),inputType:el.type||''});
      return id;
    };
    if(document.querySelector)document.querySelectorAll('[data-wujie-id]').forEach(el=>el.removeAttribute('data-wujie-id'));
    const readArtists=prompt=>{
      const groups=[], numeric=[];
      let word='';
      const flush=()=>{
        const value=word.trim();
        word='';
        const match=value.match(/^artist:\\s*([^:,|\\t\\n]{1,105})$/i);
        if(!match||/^(?:作家名|アーティスト名|xxx|artist name|<.+>)$/i.test(match[1].trim()))return;
        let weight=1;
        for(const group of groups)weight*=group==='{'?1.05:1/1.05;
        for(const n of numeric)weight*=n;
        if(!Number.isFinite(weight)||weight<=0)return;
        const tag='artist:'+match[1].trim();
        add(tag,value,weight);
        if(weights.length<120&&!weights.some(x=>x.tag===tag&&x.weight===weight))weights.push({tag,weight});
      };
      for(const part of String(prompt).split(/(-?(?:\\d+(?:\\.\\d+)?|\\.\\d+)::|::|[{},\\[\\]，\\n])/)){
        if(!part)continue;
        if(part.endsWith('::')){
          // A number adjacent to a tag is its suffix, not the next weight.
          const suffix=part!=='::' && word.trim().length>0;
          if(suffix)word+=part.slice(0,-2);
          flush();
          if(part==='::'||suffix){if(numeric.length)numeric.pop();else groups.length=0;}
          else numeric.push(Number(part.slice(0,-2)));
        }else if(part==='{'||part==='['){flush();groups.push(part);}
        else if(part==='}'||part===']'){flush();groups.pop();}
        else if(part===','||part==='，'||part==='\\n')flush();
        else word+=part;
      }
      flush();
    };
    if(quick){
      const q=sel=>document.querySelector(sel);
      const clean=el=>{
        if(!el)return '';
        const node=el.cloneNode(true);
        node.querySelectorAll('.tag-zh-zh,.tag-zh-detail,button').forEach(x=>x.remove());
        return (node.textContent||'').trim();
      };
      const lb=q('#lightbox'), active=!!lb&&!lb.hidden&&lb.classList.contains('is-open');
      let positive='',negative='',heading='';
      if(active){
        heading=clean(q('#lightboxTitle'));
        positive=clean(q('#lightboxTags'));
        if(positive.startsWith('暂无站内可复制'))positive='';
        negative=clean(q('#lightboxNegative'));
        readArtists(positive);
        document.querySelectorAll('#artistStrip .artist-tile[title]').forEach(x=>{if(/^artist:/i.test(x.title))add(x.title,heading)});
        if(positive)artistStrings.push(positive);
        document.querySelectorAll('#lightboxClose,#lightboxPrev,#lightboxNext,#artistVersion button,#artistStrip .artist-tile,#artistPeekClose').forEach(el=>{if(visible(el))mark(el,el.title)});
      }else{
        const search=q('#search');
        if(search)mark(search,'搜索标题或标签');
        document.querySelectorAll('#onboardingSkip,#mobileSearchBtn,#searchScopeBtn,#codexBtn,#codexMenu button,#searchClear,#resumePrompt [data-close]').forEach(el=>{if(visible(el)&&elements.length<45)mark(el)});
        const nodes=Array.from(document.querySelectorAll('article.card')).filter(visible);
        let pane=nodes[0]?.parentElement;
        while(pane&&pane!==document.body&&!(/auto|scroll|hidden|clip/.test(getComputedStyle(pane).overflowY)&&pane.scrollHeight>pane.clientHeight+2))pane=pane.parentElement;
        const clip=pane&&pane!==document.body?pane.getBoundingClientRect():{top:0,bottom:innerHeight,left:0,right:innerWidth};
        nodes.sort((a,b)=>Math.abs(a.getBoundingClientRect().top)-Math.abs(b.getBoundingClientRect().top));
        for(const card of nodes.slice(0,24)){
          const r=card.getBoundingClientRect();
          const onScreen=r.bottom>Math.max(0,clip.top) && r.top<Math.min(innerHeight,clip.bottom) && r.right>Math.max(0,clip.left) && r.left<Math.min(innerWidth,clip.right);
          if(typeof visibleOnly!=='undefined' && visibleOnly && !onScreen)continue;
          const title=clean(card.querySelector('.card-title'));
          const prompt=clean(card.querySelector('.card-tags'));
          const path=clean(card.querySelector('.card-path'));
          const buttons=Array.from(card.querySelectorAll('.card-detail-btn,.zoom-btn'));
          const btn=buttons.find(visible)||buttons[0];
          const id=btn?mark(btn,'查看详情 '+title):'';
          cards.push({title:title.slice(0,130),prompt,path,detailID:id,onScreen});
          readArtists(prompt);
          if(prompt.includes('::')&&artistStrings.length<8)artistStrings.push(prompt);
        }
      }
      const book=clean(q('#codexBtnText'));
      const books=Array.from(q('#codexSelect')?.options||[]).filter(o=>!o.disabled).slice(0,80).map(o=>o.textContent.trim());
      return {url:location.href,title:document.title,book,books,active,heading,positive,negative,weights,
        proofText:[positive,...cards.map(c=>c.prompt)].join('\\n'),
        text:[book,heading,positive,negative,...cards.map(c=>c.title+' '+c.prompt)].join('\\n').slice(0,15000),
        elements,candidates,cards,artistStrings,
        ...(typeof searchTerm==='string'&&searchTerm.trim()?{queryHint:'使用搜索框 fill_input 在站内查询'}:{})};
    }
    const root=document.querySelector?.('.markdown-body,.entry-content,.post-content')||
      document.querySelector?.('main article,main,article')||document.body;
    const content=(root?.innerText||'').slice(0,550000);
    const query=typeof searchTerm==='string'?searchTerm.trim().toLowerCase():'';
    const headings=new Set(Array.from(root?.querySelectorAll?.('h1,h2,h3,h4,h5,h6')||[],el=>el.innerText.trim()));
    const negativeLines=new Set();
    for(const block of root?.querySelectorAll?.('[data-negative],[id*="negative" i],[class*="negative" i]')||[]){
      for(const line of (block.innerText||'').split('\\n'))if(line.trim())negativeLines.add(line.trim());
    }
    const lines=[];
    let negativeBlock=false;
    const negative=/^(?:negative(?:\\s+prompts?)?|undesired content|uc|负面(?:提示词)?|负向(?:提示词)?|反向(?:提示词)?|ネガティブ(?:プロンプト)?)(?=\\s|[:：]|$)/i;
    const inlineNegative=/(?:^|[\\s|;；])(?:negative(?:\\s+prompts?)?|undesired content|负面(?:提示词)?|负向(?:提示词)?|反向(?:提示词)?|ネガティブ(?:プロンプト)?)\\s*[:：]/i;
    for(const raw of content.split('\\n')){
      const line=raw.trim().replace(/^#{1,6}\\s+/, '');
      if(!line||negativeLines.has(line))continue;
      if(negative.test(line)){
        negativeBlock=!line.replace(negative,'').replace(/^[\\s:：]+/,'').trim();
        continue;
      }
      if(headings.has(line)||/^(?:positive(?: prompts?)?|prompt|正向(?:提示词)?|正面(?:提示词)?|プロンプト)(?:\\s*[:：]|\\s*$)/i.test(line))negativeBlock=false;
      if(negativeBlock)continue;
      const clean=line.split(inlineNegative,1)[0].trim();
      if(clean)lines.push(clean);
    }
    let excerpt=lines, matched=false;
    if(query){
      const hits=new Set();
      for(let i=0;i<lines.length&&hits.size<140;i++){
        if(!lines[i].toLowerCase().includes(query))continue;
        matched=true;
        for(let j=Math.max(0,i-2);j<Math.min(lines.length,i+8);j++)hits.add(j);
      }
      excerpt=Array.from(hits).sort((a,b)=>a-b).map(i=>lines[i]);
    }else if(typeof window!=='undefined'&&window.scrollY>100){
      const focus=document.elementFromPoint?.(window.innerWidth/2,window.innerHeight/3)?.closest('td,p,li,h2,h3,pre');
      const first=(focus?.innerText||'').trim().split('\\n')[0];
      const index=first?lines.findIndex(x=>x.includes(first)): -1;
      if(index>=0)excerpt=lines.slice(Math.max(0,index-3));
    }
    const text=excerpt.join('\\n').slice(0,11500);
    const positiveLines=new Set(lines);
    const inWindow=t=>!query||text.includes(t.trim());
    const rootNodes=sel=>Array.from(root?.querySelectorAll?.(sel)||document.querySelectorAll(sel));
    Array.from(document.querySelectorAll('a,button,input,textarea,select,[role="button"]')).filter(visible).slice(0,100).forEach(el=>mark(el));
    const suppressed=el=>!!el.closest?.('[id*="negative" i],[class*="negative" i],[data-negative],nav,footer');
    const negativeSections=content.split('\\n').some(line=>negative.test(line.trim().replace(/^#{1,6}\\s+/,''))||inlineNegative.test(line));
    const safeField=(el,value)=>!suppressed(el)&&inWindow(value)&&(!negativeSections||positiveLines.has(value.trim()));
    for(const el of rootNodes('[data-clipboard-text],[data-tag],[data-artist],[data-copy],button')){
      const t=el.getAttribute('data-clipboard-text')||el.getAttribute('data-tag')||el.getAttribute('data-artist')||el.getAttribute('data-copy');
      if(t&&safeField(el,t)&&!/[,，{}\\[\\]\\n]|::/.test(t))add(t,el.parentElement?.innerText);
    }
    const remember=t=>{if(t&&artistStrings.length<12&&!artistStrings.includes(t))artistStrings.push(t);};
    const recordMix=(raw,weightOnly=false)=>{
      const line=String(raw||'').trim().replaceAll(String.fromCharCode(96),'');
      if(!line||line.length>3500||negative.test(line)||inlineNegative.test(line))return;
      if(/artist:\\s*[^:,]+/i.test(line)){
        for(const cell of line.split(/[\\t|]/))readArtists(cell);
        if(/[,，]|::/.test(line))remember(line);
      }else if(weightOnly&&/-?\\d+(?:\\.\\d+)?::/.test(line))remember(line);
    };
    for(const line of text.split('\\n')){
      const copy=line.match(/^(.{1,120}?)\\s*COPY\\s*$/i);
      if(copy)add(copy[1],line);
      recordMix(line);
    }
    for(const el of rootNodes('pre,code,[data-clipboard-text],[data-copy],textarea,article img[alt],main img[alt]').slice(0,220)){
      const value=el.getAttribute('data-clipboard-text')||el.getAttribute('data-copy')||el.getAttribute('alt')||el.value||el.innerText||'';
      for(const line of value.split('\\n')){
        if(line&&safeField(el,line))recordMix(line,true);
      }
    }
    const tables=[];
    if(location.hostname==='github.com'&&(location.pathname||'').startsWith('/renchonghan/NAI-Grimoire')){
      const tagKey=t=>t.toLowerCase().replaceAll('_',' ').trim();
      const explicit=new Map();
      for(const line of lines){
        for(const m of line.matchAll(/artist:\\s*([\\w@.-]+(?:[ _][\\w@.-]+)*)\\s*(?=[,，|\\t\\]\\}:]|$)/gi))
          explicit.set(tagKey(m[1]),'artist:'+m[1].trim());
      }
      for(const table of rootNodes('table')){
        const head=table.querySelector('tr')?.innerText||'';
        if(!head.includes('组合')||!head.includes('比例'))continue;
        for(const row of table.querySelectorAll('tr')){
          const cells=Array.from(row.querySelectorAll('td'),td=>td.innerText.trim());
          if(cells.length<4||tables.length>=16)continue;
          if(query&&!cells.some(x=>x.toLowerCase().includes(query)))continue;
          const [,names,ratio,description]=cells;
          tables.push({names,ratio,description:description.slice(0,160)});
          const tags=names.split(/\\s*\\+\\s*/), values=ratio.split('/').map(x=>Number(x.trim()));
          if(tags.length!==values.length||!values.every(x=>Number.isFinite(x)&&x>=0.05&&x<=5))continue;
          tags.forEach((name,i)=>{
            if(!/^[\\w@-]+(?: [\\w@-]+)*$/.test(name))return;
            const tag=explicit.get(tagKey(name));
            if(!tag)return;
            add(tag,names+' | '+ratio,values[i]);
            if(weights.length<120)weights.push({tag,weight:values[i]});
          });
        }
      }
    }
    if(location.hostname==='myspellstorage.com'){
      for(const line of text.split('\\n')){
        const pairs=Array.from(line.matchAll(/アーティスト名\\s*[１２12]\\s*[:：]\\s*([a-z0-9][a-z0-9_ ()@.-]*?)(?=\\s*アーティスト名|$)/gi));
        if(pairs.length>=2){
          for(const p of pairs)add('artist:'+p[1].trim(),line);
          remember(pairs.map(p=>'artist:'+p[1].trim()).join(', '));
        }
      }
    }
    // Bare names in the site's artist-mixing example precede the subject tags.
    if(location.hostname==='sese2000ai.com'){
      const rows=text.split('\\n'), label=rows.findIndex(x=>x.includes('複数の作家名を混ぜる'));
      if(label>=0){
        const row=rows[label+1]||'', tags=row.split(',').map(x=>x.trim());
        if(tags.length>=3&&tags.slice(0,2).every(x=>/^[a-z][a-z _-]*$/i.test(x))){
          tags.slice(0,2).forEach(x=>add('artist:'+x,row));
          remember(tags.slice(0,2).map(x=>'artist:'+x).join(', '));
        }
      }
    }
    return {url:location.href,title:document.title,text,proofText:text,elements,candidates,weights,artistStrings,tables,
      ...(query?{query,matched:matched||tables.length>0}:{})};
    """
}

private struct PageMoment {
    let pendingDownloads: Int
    let document, content, screen, query, book, empty, media, render, page, position, scope: String
    let epoch, expectedImages, decodedImages: Int
    let ready, displayable, complete, busy, hasMatch, quick, imagesReady, detail: Bool

    init(_ raw: [String:Any], epoch: Int) {
        self.epoch = epoch
        pendingDownloads = raw["pendingDownloads"] as? Int ?? 0
        expectedImages=raw["expectedImages"] as? Int ?? 0
        decodedImages=raw["decodedImages"] as? Int ?? 0
        func string(_ key: String) -> String { raw[key] as? String ?? "" }
        func flag(_ key: String) -> Bool { raw[key] as? Bool == true }
        document = string("document")
        content = string("content")
        render = string("render")
        page = string("page")
        position = string("position")
        screen = string("screen")
        query = string("query")
        scope = string("scope")
        book = string("book")
        empty = string("empty")
        media = string("media")
        complete = flag("complete")
        displayable = flag("displayable")
        ready = flag("ready")
        busy = flag("busy")
        hasMatch = flag("hasMatch")
        quick = flag("quick")
        detail = flag("detail")
        imagesReady = flag("imagesReady")
    }

    func sameContent(as old: Self) -> Bool {
        document == old.document && content == old.content && book == old.book && query == old.query && empty == old.empty && page == old.page
    }
    func sameScreen(as old: Self) -> Bool { sameContent(as: old) && screen == old.screen }
    func sameLocation(as old:Self)->Bool {
        epoch==old.epoch && document==old.document && quick==old.quick && detail==old.detail &&
        page==old.page && scope==old.scope && book==old.book && query==old.query && (!detail || content==old.content)
    }
    func sameViewport(as old:Self)->Bool {
        // An infinite list may append rows below the fold during a valid screen capture.
        sameLocation(as:old) && empty==old.empty && screen==old.screen && (quick || content==old.content)
    }
    func sameFrame(as old:Self)->Bool {
        ready && !busy && imagesReady && old.ready && !old.busy && old.imagesReady &&
        sameViewport(as:old) && position==old.position && media==old.media &&
        expectedImages==old.expectedImages && decodedImages==old.decodedImages
    }
}

struct PageReadTimeout: LocalizedError {
    let stage: String
    var detail: String? = nil
    var errorDescription: String? {
        let message = "\(stage)等待超时，页面内容尚未确认"
        return detail.map { message+" · "+$0 } ?? message
    }
}

private enum PageChange {
    case display, content, search(String), page, scroll, manualScroll, book(String), detail
}

private struct PageExpectation {
    var change: PageChange = .content
    var before: PageMoment?

    var term: String {
        if case .search(let term) = change { return term }
        return ""
    }

    func accepts(_ now: PageMoment, sawLoading: Bool) -> Bool {
        if case .display = change { return now.displayable }
        guard now.ready, !now.busy else { return false }
        guard let before else { return true }
        let newDocument = before.document != now.document
        let newContent = before.content != now.content || before.empty != now.empty
        let changed = newDocument || newContent
        switch change {
        case .display, .content: return true
        case .book(let name): return now.book == name && (before.book == name || changed || now.render != before.render || (sawLoading && !now.empty.isEmpty))
        case .page: return newContent || (!newDocument && before.page != now.page && before.render != now.render)
        case .detail: return changed
        case .manualScroll: return changed || now.screen != before.screen || now.position != before.position
        case .scroll: return changed || now.screen != before.screen
        case .search(let term):
            guard !now.quick || now.query == term else { return false }
            let rendered = !newDocument && before.render != now.render
            if !now.empty.isEmpty { return changed || rendered || sawLoading || (before.query == term && before.empty == now.empty) }
            if now.quick {
                // The site also searches fields outside the compact card preview.
                return newContent || (now.hasMatch && (rendered || before.query == term))
            }
            return changed || rendered
        }
    }
}

extension BrowserEngine {
    // Only hint at load order. The page owns src/srcset, responsive variants
    // and original links. Do not proxy image bodies through JavaScript.
    static let imagePriorityScript = #"""
    (()=>{
        if (globalThis.__wujieViewport || !globalThis.IntersectionObserver) return;
        const watched = new WeakSet();
        const priority = (img,visible)=>{
            if(img.complete && img.naturalWidth>0) return;
            if('fetchPriority' in img) img.fetchPriority=visible?'high':'low';
            if(visible && img.loading==='lazy') img.loading='eager';
        };
        const observer=new IntersectionObserver(entries=>{
            for(const entry of entries){
                const img=entry.target;
                if(entry.isIntersecting) priority(img,true);
                else priority(img,false);
            }
        },{rootMargin:'32px'});
        const watch=img=>{
            if(watched.has(img) || img.closest('nav,header,button,.avatar'))return;
            watched.add(img);
            if(!img.hasAttribute('loading') && img.closest('article.card,figure,.artwork,main picture')) {
                img.loading='lazy';
            }
            observer.observe(img);
        };
        const scan=n=>{
            if(n.nodeType!==1)return;
            if(n.tagName==='IMG')watch(n);
            else n.querySelectorAll('img').forEach(watch);
        };
        const changes=new MutationObserver(batch=>{
            for(const change of batch){
                for(const n of change.addedNodes)scan(n);
                for(const n of change.removedNodes){
                    if(n.nodeType!==1 || n.isConnected)continue;
                    const forget=img=>{observer.unobserve(img);watched.delete(img);};
                    if(n.tagName==='IMG')forget(n);else n.querySelectorAll('img').forEach(forget);
                }
            }
        });
        changes.observe(document,{childList:true,subtree:true});
        if(document.documentElement)scan(document.documentElement);
        globalThis.__wujieViewport={observer,changes};
    })();
    """#

    fileprivate static let artworkTargets = "#lightbox.is-open img,article.card img,figure img,article img,main img,#b_results img,.results img,body > img,figure,picture,.artwork,[role='img'],[data-artwork-pending]"
    // This inspects the result area in the isolated client world. DOM IDs written by
    // snapshotScript and spinners or images outside the result viewport do not affect it.
    fileprivate static let readinessScript = #"""
    const q=s=>document.querySelector(s), all=(s,root=document)=>Array.from(root.querySelectorAll(s));
    const txt=e=>(e?.textContent||'').trim();
    const compact=s=>s.toLowerCase().replace(/_/g,' ').replace(/\s+/g,' ').trim();
    const shown=e=>!!e&&!e.hidden&&e.getClientRects().length>0&&getComputedStyle(e).visibility!=='hidden';
    const quick=location.hostname==='novelai.quicktagcloud.com'||!!q('#codexSelect');
    const detail=quick&&q('#lightbox.is-open:not([hidden])');
    const cards=quick&&!detail?all('article.card').filter(shown):[];
    const main=detail||q('main article, .markdown-body, .entry-content, .post-content, main, article:not(.card)')||document.body;
    const cardKey=c=>[c.getAttribute('data-id')||'',txt(c.querySelector('.card-title')),txt(c.querySelector('.card-path')),txt(c.querySelector('.card-tags')).slice(0,2400)].join('|');
    let pane=detail||cards[0]?.parentElement;
    while(pane&&pane!==document.body&&!(/auto|scroll|hidden|clip/.test(getComputedStyle(pane).overflowY)&&pane.scrollHeight>pane.clientHeight+2))pane=pane.parentElement;
    const clip=pane&&pane!==document.body?pane.getBoundingClientRect():{left:0,top:0,right:innerWidth,bottom:innerHeight};
    const inView=e=>{
        if(!shown(e))return false;
        const r=e.getBoundingClientRect();
        return r.width>0&&r.height>0&&r.top<Math.min(innerHeight,clip.bottom)&&r.bottom>Math.max(0,clip.top)&&
               r.left<Math.min(innerWidth,clip.right)&&r.right>Math.max(0,clip.left);
    };
    const status=all('[role="status"],#status,#empty,#emptyState,.empty-state,.no-results,[data-empty],.no-results__message').filter(shown);
    const emptyText=status.map(e=>txt(e)).find(s=>/^\s*0\s*条图片结果|无匹配|没有.{0,8}(结果|条目|匹配)|未找到|未搜索到|暂无.{0,5}(结果|条目)|没有更多|no (more )?(results|matches)|nothing found/i.test(s))||'';
    const currentWord=q('#search')?.value||'';
    const appliedWords=quick?all('.search-filter-chip-label').map(txt).filter(t=>t.startsWith('关键词 ')):[];
    const pendingWord=appliedWords.length>0&&!appliedWords.some(t=>compact(t.slice(4))===compact(currentWord));
    const matching=quick&&status.some(e=>/正在补充|正在匹配|正在检索/.test(txt(e)));
    const busy=pendingWord||matching||all('[aria-busy="true"],[role="progressbar"],.skeleton,.spinner,.loading,[data-loading="true"]').some(inView)||
        status.some(e=>inView(e)&&/正在加载|加载中|搜索中|^(loading|searching)\b/i.test(txt(e)))||
        (quick&&/加载中/.test(txt(q('#codexBtnText'))));
    const visibleCards=cards.filter(inView);
    const terms=[expectedTerm,...aliases].map(compact).filter(Boolean);
    const keys=cards.map(cardKey);
    const hash=value=>{
        let n=2166136261;
        for(let i=0;i<value.length;i++)n=Math.imul(n^value.charCodeAt(i),16777619);
        return (n>>>0).toString(36);
    };
    let tracker=globalThis.__wujieResultChanges;
    if(!tracker&&document.body){
        tracker=globalThis.__wujieResultChanges={revision:0};
        const relevant='.card-title,.card-tags,.card-path,#searchStatusLive,.search-filter-chip-label,#lightboxTags,#lightboxTitle,[data-empty],.empty-state,.no-results,#emptyState,#empty';
        const touches=node=>node.nodeType===1&&(node.matches('article.card')||node.matches(relevant)||!!node.querySelector(relevant));
        const observer=new MutationObserver(batch=>{
            if(batch.some(m=>m.target.parentElement?.closest(relevant)||m.target.closest?.(relevant)||
                Array.from(m.addedNodes).some(touches)||Array.from(m.removedNodes).some(touches)))tracker.revision++;
        });
        observer.observe(document.body,{childList:true,characterData:true,subtree:true});
    }
    const genericText=quick?'':(main?.innerText||'').trim().slice(0,48000);
    const bareShell=/^(?:loading[. …]*|(?:正在)?加载中[.。… ]*|please wait[. …]*)$/i.test(genericText);
    // Exclude page numbers and toolbars when determining whether a paginated article changed.
    const paragraphs=!quick&&main?all('h1,h2,h3,p,li:not(.pagination li),pre,td',main)
        .filter(e=>!e.closest('nav,.pagination,[role="navigation"]')).slice(0,200):[];
    const detailText=detail?[txt(q('#lightboxTitle')),txt(q('#lightboxTags')),txt(q('#lightboxNegative'))].join('|'):'';
    const content=quick?(detail?detailText:keys.join('\n')):(paragraphs.length?paragraphs.map(txt).join('\n'):genericText);
    const viewport=quick?(detail?detailText:visibleCards.map(cardKey).join('\n')):paragraphs.filter(inView).map(txt).join('\n');
    const mediaRoot=quick?(detail?[detail]:visibleCards):[main].filter(Boolean);
    const imgs=mediaRoot.flatMap(e=>all('img',e)).filter(el=>{
        if(el.hidden||getComputedStyle(el).display==='none'||getComputedStyle(el).visibility==='hidden'||el.closest('button,nav,header,.avatar,[role="navigation"],[aria-hidden="true"]'))return false;
        const r=el.getBoundingClientRect(), holder=el.closest('article.card,figure,picture')||el.parentElement;
        if(!quick && r.width>0 && r.height>0 && Math.max(r.width,r.height)<56)return false;
        return inView(el)||((!r.width||!r.height)&&holder&&inView(holder));
    });
    // A lazy figure can exist before the site inserts its img. Treat the slot as pending.
    const holders=mediaRoot.flatMap(e=>all('figure,picture,[role="img"],.card-image,.artwork,.image-placeholder,[data-artwork-pending]',e))
        .filter(e=>inView(e)&&!e.querySelector('img,svg,canvas,video,audio,pre,table,blockquote,code'));
    const backgrounds=holders.map(el=>{
        const value=getComputedStyle(el).backgroundImage||'';
        const match=value.match(/^url\(["']?(.*?)["']?\)$/);
        return match?{el,url:match[1]}:null;
    }).filter(Boolean);
    const pendingHolders=holders.filter(el=>!backgrounds.some(item=>el.contains(item.el)||item.el.contains(el))&&
        (el.matches('figure,picture,.image-placeholder,[data-artwork-pending]')));
    const outerPending=pendingHolders.filter(el=>!pendingHolders.some(parent=>parent!==el&&parent.contains(el)));
    const blankSlots=quick&&!detail?visibleCards.filter(c=>!c.querySelector('img')&&!backgrounds.some(item=>c.contains(item.el))).length:outerPending.length;
    const expectedImages=imgs.length+backgrounds.length+blankSlots;
    let pictures=[],decodedImages=0,imagesReady=blankSlots===0,pendingDownloads=0;
    if(visual){
        const viewport=window.visualViewport;
        const bounds=el=>{ const r=el.getBoundingClientRect(); return [r.left,r.top,r.width,r.height].map(Math.round).join(','); };
        pictures.push([innerWidth,innerHeight,viewport?.width,viewport?.height,viewport?.offsetLeft,viewport?.offsetTop].map(n=>Math.round(n||0)).join(','));
        const decoded=globalThis.__wujieDecodedImages??=new WeakMap();
        const retries=globalThis.__wujieMediaRetry??=new WeakMap();
        let boost=typeof imageBudget==='number' ? imageBudget : 2;
        for(const img of imgs){
            const url=img.currentSrc||img.getAttribute('src')||'';
            const lazy=img.dataset.src||img.dataset.lazySrc||img.dataset.original||'';
            const declared=img.dataset.src||img.dataset.lazySrc;
            const pendingSource=declared&&new URL(declared,document.baseURI).href!==url&&!img.getAttribute('srcset');
            const placeholder=pendingSource||(lazy&&(!url||/^(?:data:)|(?:placeholder|spacer|blank\.(?:gif|png))/i.test(url))&&url!==lazy)||
                              /(?:^|\/)(?:placeholder|spacer|transparent|blank)(?:[._-]|$)/i.test(url);
            pictures.push(url,bounds(img),img.naturalWidth,img.naturalHeight);
            if(typeof viaNode!=='undefined' && viaNode){
                if(!img.complete || pendingSource || (!url&&lazy)){
                    pendingDownloads++;
                    if(boost>0){
                        boost--;
                        if(img.loading==='lazy')img.loading='eager';
                        if('fetchPriority' in img && img.fetchPriority!=='high')img.fetchPriority='high';
                    }
                }else if(!placeholder && img.naturalWidth===0 && img.src.startsWith('https://') &&
                         img.src===url && !img.srcset && !img.closest('picture')){
                    // Retry only the original URL of a failed, visible image. Never restart a running download.
                    let retry=retries.get(img);
                    if(!retry||retry.url!==url){
                        retry={url,after:Date.now()+1200,used:false};
                        retries.set(img,retry);
                    }
                    if(!retry.used && Date.now()>=retry.after){
                        retry.used=true;
                        img.src=url;
                    }
                }
            }
            if(placeholder||!url||!img.complete||img.naturalWidth<=16||img.naturalHeight<=16){imagesReady=false;continue;}
            let state=decoded.get(img);
            if(!state||state.url!==url||(!state.done&&state.retryAt&&Date.now()>=state.retryAt)){
                state={url,done:typeof img.decode!=='function',retryAt:0};
                decoded.set(img,state);
                if(!state.done)img.decode().then(()=>state.done=true,()=>{state.retryAt=Date.now()+850;});
            }
            if(!state.done)imagesReady=false;else decodedImages++;
        }
        const cssImages=globalThis.__wujieDecodedBackgrounds??=new WeakMap();
        for(const item of backgrounds){
            pictures.push(item.url,bounds(item.el));
            let state=cssImages.get(item.el);
            if(!state||state.url!==item.url){
                const img=new Image();img.src=item.url;
                state={url:item.url,done:false};cssImages.set(item.el,state);
                img.decode().then(()=>{state.done=img.naturalWidth>16&&img.naturalHeight>16;},()=>{});
            }
            if(state.done)decodedImages++;else imagesReady=false;
        }
        if(quick&&!imgs.length&&!backgrounds.length)imagesReady=false;
    }
    const empty=(quick&&cards.length||detail)?'':emptyText;
    const displayable=!!document.body&&document.readyState!=='loading'&&(quick?
        (shown(q('#search'))||shown(q('#mobileSearchBtn'))||cards.length>0||!!empty):
        (!bareShell&&!!(genericText||expectedImages||main?.querySelector('input,button,img,canvas,video'))));
    const ready=!!document.body&&document.readyState!=='loading'&&(quick?
        (detail?!!(txt(q('#lightboxTags'))||txt(q('#lightboxTitle'))):cards.some(c=>txt(c.querySelector('.card-tags,.card-title')))||!!empty):
        (!bareShell&&!!(genericText||expectedImages||main?.querySelector('img,canvas,video')||empty)));
    return {document:globalThis.__wujieDocument??=(Date.now()+'-'+Math.random()),content:hash(content),screen:hash(viewport),
        query:currentWord,scope:q('#searchScopeBtn')?.dataset.scope||'',book:txt(q('#codexBtnText'))||txt(q('#codexSelect option:checked')),
        empty,media:hash(pictures.join('|')),ready,displayable,complete:document.readyState==='complete',busy,quick,detail:!!detail,imagesReady,expectedImages,decodedImages,pendingDownloads,render:String(tracker?.revision||0),
        page:txt(q('.pagination [aria-current="page"],nav [aria-current="page"],.pagination .active')),
        position:String(Math.round((q('#lightbox.is-open #lightboxScroll')||pane&&pane!==document.body&&pane||document.scrollingElement)?.scrollTop||0)),
        hasMatch:terms.length>0&&keys.some(k=>terms.some(t=>compact(k).includes(t)))};
    """#

    private func moment(term: String = "", visual: Bool = false) async throws -> PageMoment {
        try Task.checkCancellation()
        let epoch = generation
        let vocabulary=PaintTerm.all.first { $0.search==term || $0.label==term }
        let aliases=vocabulary.map { [$0.label,$0.search]+$0.aliases } ?? []
        guard let state = try await javascript(Self.readinessScript, arguments: ["expectedTerm":term,"aliases":aliases,"visual":visual,"viaNode":usesNode,"imageBudget":ResearchNode.shared.imageBudget]) as? [String:Any] else {
            throw StudioError("网页状态不可读")
        }
        guard generation == epoch else { throw CancellationError() }
        return PageMoment(state,epoch:epoch)
    }

    @discardableResult
    private func waitForPage(_ expectation: PageExpectation, stage: String, visual: Bool = false,
                             deadline: ContinuousClock.Instant? = nil,visibleOnly:Bool=false) async throws -> PageMoment {
        let usualEnd = deadline ?? (.now + readinessTimeout)
        var end = usualEnd
        let epoch = generation
        let ticket = UUID()
        waitTicket = ticket
        waitingStage = stage
        defer { if waitTicket == ticket { waitingStage = ""; imageProgress="" } }
        var previous: PageMoment?
        var stableSince = ContinuousClock.now
        var sawLoading = false
        while ContinuousClock.now < end {
            try Task.checkCancellation()
            guard generation == epoch, instance != nil else { throw CancellationError() }
            if !navigationFailure.isEmpty { throw StudioError(navigationFailure) }
            if hasCurrentDocument {
                do {
                    let current = try await moment(term:expectation.term,visual:visual)
                    guard generation == epoch else { throw CancellationError() }
                    if visual {
                        if usesNode, current.pendingDownloads > 0, end == usualEnd {
                            // A single, bounded extension for the current viewport, never for a new page.
                            end = usualEnd + min(readinessTimeout, .seconds(20))
                        }
                        let prefix = ContinuousClock.now >= usualEnd ? "节点仍在加载样图 " : "样图解码 "
                        let note=prefix+String(current.decodedImages)+"/"+String(current.expectedImages)
                        if imageProgress != note { imageProgress=note }
                    }
                    if current.busy || !current.ready { sawLoading = true }
                    if expectation.accepts(current,sawLoading:sawLoading) && (!visual || current.imagesReady) {
                        if let last = previous, (visual ? current.sameFrame(as:last) :
                            (visibleOnly ? current.sameViewport(as:last) : current.sameScreen(as:last))) {
                            if ContinuousClock.now - stableSince >= .milliseconds(300) {
                                if !error.isEmpty { error = "" }
                                return current
                            }
                        } else {
                            previous = current
                            stableSince = .now
                        }
                    } else { previous = nil }
                } catch let issue as NSError where issue.domain == WKError.errorDomain {
                    // The JS context can disappear while WebKit commits the new document.
                    previous = nil
                }
            } else { previous = nil; sawLoading = true }
            try await Task.sleep(for:.milliseconds(100))
        }
        throw PageReadTimeout(stage:stage,detail:visual && !imageProgress.isEmpty ? imageProgress : nil)
    }

    private func begin(_ change: PageChange, before: PageMoment) throws {
        try Task.checkCancellation()
        guard before.epoch == generation else { throw CancellationError() }
        generation &+= 1
        extractedURL = ""
        evidenceMoment = nil
        pendingContent = PageExpectation(change:change,before:before)
    }

    @discardableResult
    private func settle(_ stage: String) async throws -> PageMoment {
        let result = try await waitForPage(pendingContent,stage:stage)
        pendingContent = PageExpectation()
        return result
    }
}

struct NativeBrowser: UIViewRepresentable {
    let browser: BrowserEngine
    func makeUIView(context: Context) -> WKWebView { browser.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

extension BrowserEngine {
    // The ordinary snapshot query is only a hint on this site. Trigger its real search field.
    func searchAtlas(_ source:ArtistSource,terms:[PaintTerm],model:String) async throws -> [ArtistLead] {
        var result=[ArtistLead]()
        if source.id=="custom" {
            guard webView.url?.host==URL(string:source.url)?.host else { throw StudioError("法典已跳转") }
            for t in terms {
                let page=try await snapshot(query:t.label)
                guard page["matched"] as? Bool==true else { continue }
                for row in page["candidates"] as? [[String:Any]] ?? [] {
                    guard let name=row["tag"] as? String,name.lowercased().hasPrefix("artist:"),
                          let evidence=row["evidence"] as? String,t.matches(evidence),
                          let lead=ArtistLead(name,channel:.atlas,source:source.url,focus:t.label,evidence:evidence) else { continue }
                    result.append(lead)
                }
            }
            return result
        }
        let scan=try await scanAtlas(source,topics:terms,model:model,views:Exploration.standard.atlasViews,images:false)
        return scan.leads
    }
}

struct AtlasFrame {
    let label:String
    private enum Pixels { case bitmap(UIImage), jpeg(Data) }
    private let pixels:Pixels
    init(label:String,image:UIImage) { self.label=label; pixels = .bitmap(image) }
    private init(label:String,data:Data) { self.label=label; pixels = .jpeg(data) }
    var image:UIImage {
        switch pixels { case .bitmap(let image):return image;case .jpeg(let data):return UIImage(data:data) ?? UIImage() }
    }
    static func stored(label:String,image:UIImage) async throws -> Self {
        let data=await Task.detached(priority:.userInitiated){ image.jpegData(compressionQuality:0.91) }.value
        try Task.checkCancellation()
        guard let data else { throw StudioError("无法保存本屏样图") }
        return Self(label:label,data:data)
    }
}

struct AtlasScan {
    var leads=[ArtistLead]()
    var frames=[AtlasFrame]()
    var count=0
    var screens=0
    var notices=[String]()
    var suppressed=false
    var samples=[ArtistSample]()
    var lastPage:[String:Any]?
}

extension BrowserEngine {
    // Start each topic from its own empty scroll position, including nested scrollers.
    private func advanceAtlas(_ index:Int,total:Int,continuous:Bool=false) async throws -> String {
        let moved=try await javascript("""
        const cards=Array.from(document.querySelectorAll('article.card')).filter(c=>c.getBoundingClientRect().height>0);
        if(!cards.length)return 'end';
        let box=cards[0].parentElement;
        while(box && box!==document.body && !(box.scrollHeight>box.clientHeight+2 && /auto|scroll/.test(getComputedStyle(box).overflowY))) box=box.parentElement;
        if(!box || box===document.body)box=document.scrollingElement;
        if(!box)return 'end';
        const before=box.scrollTop, max=Math.max(0,box.scrollHeight-box.clientHeight);
        if(index===0) {
          const aligned=continuous&&document.querySelector('#searchScopeBtn')?.dataset.scope==='codex'&&document.querySelector('#search')?.value;
          const clipTop=box===document.scrollingElement?0:box.getBoundingClientRect().top;
          const start=aligned?Math.max(0,before+cards[0].getBoundingClientRect().top-clipTop-84):0;
          box.scrollTo({top:Math.min(max,start),behavior:'instant'});
          return 'top';
        }
        if(before>=max-2) {
          const next=Array.from(document.querySelectorAll('a[rel="next"],button[aria-label="下一页"],button[aria-label="Next page"],.pagination .next,#loadMore,button[data-load-more]'))
            .find(el=>el.getClientRects().length&&!el.disabled&&el.getAttribute('aria-disabled')!=='true');
          if(!next)return document.querySelector('[data-has-more="true"],[aria-busy="true"]:not([hidden])')?'growth':'end';
          if(next.href && new URL(next.href,location.href).origin!==location.origin)return 'end';
          next.setAttribute('data-wujie-next-page','1');
          return 'next';
        }
        const delta=Math.max(1,box.clientHeight*.92);
        const dest=continuous?before+delta:Math.max(before+delta,max*index/Math.max(1,total-1));
        box.scrollTo({top:Math.min(max,dest),behavior:'instant'});
        return 'scroll';
        """,arguments:["index":index,"total":total,"continuous":continuous])
        if moved as? String == "next" {
            let selector="[data-wujie-next-page='1']"
            await pointer.point(in:webView,at:selector,action:"下一页",scrollIntoView:true,dwell:true)
            try Task.checkCancellation()
            let advanced=try await javascript("const next=document.querySelector(selector); if(!next)return false; next.removeAttribute('data-wujie-next-page'); if(next.disabled||next.getAttribute('aria-disabled')==='true')return false; next.click(); return true;",arguments:["selector":selector])
            return advanced as? Bool==true ? "page":"end"
        }
        if moved as? String=="scroll" { await pointer.point(in:webView,at:"article.card img,article.card",action:"滚动查看") }
        return moved as? String ?? "end"
    }

    // The site's default global search lists unrelated prompt collections before
    // the artist dictionary. Select the active book using the site's own control.
    private func useArtistBookScope() async throws {
        let before=try await moment()
        guard before.quick,!before.detail else { throw StudioError("未进入画师词典") }
        if before.scope.isEmpty || before.scope=="codex" { return }
        guard before.scope=="site" else { throw StudioError("法典搜索范围无法确认") }
        await pointer.point(in:webView,at:"#searchScopeBtn,#mobileSearchBtn",action:"搜索当前画师词典",dwell:true)
        try Task.checkCancellation()
        guard generation==before.epoch else { throw CancellationError() }
        _=try await javascript("""
        const btn=document.querySelector('#searchScopeBtn');
        if(btn?.dataset.scope==='site')btn.click();
        """)
        let end=ContinuousClock.now+min(readinessTimeout,.seconds(5))
        while ContinuousClock.now<end {
            try Task.checkCancellation()
            let state=try await moment()
            guard generation==before.epoch,state.document==before.document else { throw CancellationError() }
            if state.scope=="codex" && state.book==before.book && !state.busy { return }
            try await Task.sleep(for:.milliseconds(100))
        }
        throw PageReadTimeout(stage:"切换至当前画师词典")
    }

    private func dismissAtlasGuide() async throws {
        _=try await javascript("""
        const tour=document.querySelector('#onboarding.show');
        if(tour) {
            document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',code:'Escape',bubbles:true}));
            if(tour.classList.contains('show'))tour.querySelector('#onboardingSkip')?.click();
        }
        const close=document.querySelector('#resumePrompt [data-close]');
        if(close?.getClientRects().length)close.click();
        """)
    }

    private func setAtlasQuery(_ keyword:String) async throws {
        let ok=try await javascript("""
        if(location.hostname!=='novelai.quicktagcloud.com')return false;
        const e=document.querySelector('#search');
        if(!(e instanceof HTMLInputElement)||!['text','search'].includes(e.type))return false;
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(e,term);
        for(const event of ['input','change'])e.dispatchEvent(new Event(event,{bubbles:true}));
        return true;
        """,arguments:["term":keyword])
        guard ok as? Bool==true else { throw StudioError("法典搜索框暂不可读") }
    }

    // Both visual selection and regular discovery submit the site's own input.
    // An unchanged, unconfirmed list is never used for a newly entered word.
    @discardableResult
    func enterAtlasKeyword(_ keyword:String) async throws -> Bool {
        try Task.checkCancellation()
        guard webView.url?.host=="novelai.quicktagcloud.com", hasCurrentDocument else { throw StudioError("法典页面不可用") }
        try await dismissAtlasGuide()
        let before=try await moment(term:keyword)
        guard !before.detail else { throw StudioError("请先返回法典作品列表") }
        if keyword.isEmpty && before.query.isEmpty && before.ready && !before.busy && before.empty.isEmpty {
            return true
        }
        discardPageEvidence()
        let action=keyword.isEmpty ? "返回分册":"搜索 "+String(keyword.prefix(24))
        await pointer.point(in:webView,at:"#search,#mobileSearchBtn",action:action,dwell:true)
        try Task.checkCancellation()
        guard generation==before.epoch else { throw CancellationError() }
        try await setAtlasQuery(keyword)
        try begin(.search(keyword),before:before)
        let stage=keyword.isEmpty ? "恢复法典分册":"等待“"+keyword+"”检索结果"
        let maxWait=min(readinessTimeout,usesNode ? .seconds(12) : .seconds(8))
        let epoch=generation
        let expectation=pendingContent
        let start=ContinuousClock.now
        let limit=start+readinessTimeout
        let result:PageMoment
        do {
            result=try await waitForPage(expectation,stage:stage,deadline:start+maxWait)
        } catch let timeout as PageReadTimeout {
            // A proxied page can finish binding the search input after it
            // displayed the first cards. Never extend a user-set deadline or
            // treat entering the same text twice as proof of fresh results.
            guard usesNode,!keyword.isEmpty,ContinuousClock.now<limit else {throw timeout}
            let current=try await moment(term:keyword)
            guard epoch==generation,current.epoch==epoch,current.document==before.document,
                  current.quick,!current.detail,current.book==before.book,current.scope==before.scope,
                  current.query==keyword || current.query.isEmpty,
                  webView.url?.host=="novelai.quicktagcloud.com" else {throw timeout}
            if !current.busy && (current.query.isEmpty ||
                (current.render==before.render && current.content==before.content)) {
                try await setAtlasQuery(keyword)
            }
            guard generation==epoch else {throw CancellationError()}
            result=try await waitForPage(expectation,stage:stage,deadline:limit)
        }
        pendingContent=PageExpectation()
        guard result.quick,!result.detail,result.query==keyword,
              before.scope != "codex" || (result.scope=="codex" && result.book==before.book),
              webView.url?.host=="novelai.quicktagcloud.com" else {
            throw StudioError("法典检索范围已改变")
        }
        return result.empty.isEmpty
    }

    func scanAtlas(_ source:ArtistSource,topics:[PaintTerm],model:String,views:Int,images:Bool,sampleArtist:String?=nil,sampleLimit:Int=3,styleAliases:Bool=false) async throws -> AtlasScan {
        var scan=AtlasScan()
        guard source.id=="quicktag", webView.url?.host=="novelai.quicktagcloud.com" else { throw StudioError("法典页面不可用") }
        attach()
        let initial = try await waitForPage(PageExpectation(),stage:"等待法典内容")
        let options = try await javascript("return Array.from(document.querySelector('#codexSelect')?.options||[]).filter(o=>!o.disabled).map(o=>o.textContent.trim());")
        let book = ArtistPool.preferredBook(options as? [String] ?? [],model:model)
        if let book,book != initial.book { try await selectCodex(book) }
        // For known artist names on a node, stay in the matching model's
        // book instead of waiting for every remote book to finish indexing.
        let localNames=usesNode && !topics.isEmpty && topics.allSatisfy { term in
            let key=PromptBuilder.artistKey(term.search).replacingOccurrences(of:" ",with:"_")
            return StyleDatabase.shared.artists[key] != nil
        }
        if book != nil && (styleAliases || localNames) { try await useArtistBookScope() }
        var keys=Set<String>()
        var streams=[[ArtistLead]]()
        for t in topics {
            try Task.checkCancellation()
            var seen=Set<String>(),seenViews=Set<String>(),lane=[ArtistLead]()
            var matched=false
            if AtlasQueryBook.descriptive(t.search) || AtlasQueryBook.descriptive(t.label) {
                scan.suppressed=true
                scan.notices.append("已拦截，未提交。对比度和饱和度仅用于图像评分，请选择具体技法或已收录的画师")
                continue
            }
            let queries:[String]
            if styleAliases,let index=AtlasQueryBook.book(model) {
                queries=index.verified([t],hints:[])
            } else {queries=styleAliases ? [t.search,t.label] : [t.search]}
            if queries.isEmpty {
                scan.suppressed=true
                scan.notices.append("本分册没有可核实的对应搜索词，未提交")
                continue
            }
            var tried=Set<String>()
            for keyword in queries where tried.insert(keyword).inserted {
                do {
                    if try await enterAtlasKeyword(keyword) { matched=true;break }
                } catch let timeout as PageReadTimeout {
                    scan.notices.append(timeout.localizedDescription)
                }
            }
            if !matched { streams.append([]);continue }
            for i in 0..<views {
                try Task.checkCancellation()
                let previous = try await moment()
                let movement = try await advanceAtlas(i,total:views)
                if movement == "end" { break }
                switch movement {
                case "page","growth": try begin(.page,before:previous)
                case "scroll": try begin(.scroll,before:previous)
                default: try begin(.content,before:previous)
                }
                guard webView.url?.host=="novelai.quicktagcloud.com" else { throw StudioError("法典已跳转") }
                let data: [String:Any]
                var frame:UIImage?
                do {
                    if images {
                        let result=try await observedPage()
                        data=result.page
                        frame=result.image
                    } else { data=try await snapshot() }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    discardPageEvidence()
                    let note=images ? " 屏未取得图像 · ":" 屏 · "
                    scan.notices.append(t.label+" · 第 "+String(i+1)+note+error.localizedDescription)
                    break
                }
                guard webView.url?.host=="novelai.quicktagcloud.com" else { throw StudioError("法典已跳转") }
                let label=data["book"] as? String ?? ""
                if let book,!label.contains(book) { break }
                let cards=data["cards"] as? [[String:Any]] ?? []
                let visible=cards.filter { $0["onScreen"] as? Bool==true }
                let signature=visible.map { ($0["title"] as? String ?? "")+"|"+($0["prompt"] as? String ?? "") }.joined(separator:"\n")
                if cards.isEmpty { break }
                if !signature.isEmpty && !seenViews.insert(signature).inserted { continue }
                if images {
                    guard !visible.isEmpty else { scan.notices.append(t.label+" · 本屏没有可见卡片"); break }
                    do {
                        guard let shot=frame else { throw StudioError("未取得本屏样图") }
                        let quality=await Task.detached(priority:.userInitiated){ QualityCheck.scan(shot,minimum:200) }.value
                        guard quality.passed else { throw StudioError(quality.problem ?? "样图画面不完整") }
                        let titles=visible.prefix(5).compactMap { $0["title"] as? String }.joined(separator:"、")
                        let caption=t.label+" · 第 \(i+1) 屏 · "+String(titles.prefix(90))
                        scan.frames.append(try await AtlasFrame.stored(label:caption,image:shot))
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        discardPageEvidence()
                        scan.notices.append(t.label+" · 第 "+String(i+1)+" 屏未取得图像 · "+error.localizedDescription)
                        break
                    }
                }
                scan.lastPage=data
                scan.screens+=1
                for card in (images ? visible : cards) {
                    let title=card["title"] as? String ?? ""
                    let prompt=card["prompt"] as? String ?? ""
                    guard seen.insert(title+"\n"+prompt).inserted else { continue }
                    scan.count+=1
                    let path=card["path"] as? String ?? ""
                    guard t.matches(title+" "+prompt+" "+path) else { continue }
                    // Global search results can include a card from a different model's book.
                    if let book, let cardBook=path.components(separatedBy:" › ").first,
                       (options as? [String])?.contains(cardBook) == true, cardBook != book { continue }
                    let detail=(book==nil ? "待核对底模 · ":"")+label+" · "+title+" · "+t.search
                    for tag in ArtistLead.positive(prompt) {
                        if let lead=ArtistLead(tag,channel:.atlas,source:source.url,focus:t.label,evidence:detail) {
                            lane.append(lead)
                        }
                    }
                }
                if let artist=sampleArtist,scan.samples.count<sampleLimit,
                   visible.contains(where:{ ArtistSample.belongs($0["prompt"] as? String ?? "",to:artist) }) {
                    do {
                        let found=try await atlasSamples(for:artist,limit:sampleLimit-scan.samples.count)
                        for item in found where !scan.samples.contains(where:{ ($0.fingerprint ^ item.fingerprint).nonzeroBitCount<=4 }) {
                            scan.samples.append(item)
                        }
                    } catch is CancellationError { throw CancellationError() }
                    catch { scan.notices.append(t.label+" · "+error.localizedDescription) }
                }
                if sampleArtist != nil && scan.samples.count>=sampleLimit { break }

            }
            streams.append(lane)
        }
        scan.leads=DiscoveryOrder.interleave(streams).filter { keys.insert($0.key).inserted }
        return scan
    }
}

// Read-only public research runs outside both the user's browser and the interactive atlas.
enum ResearchProvider:String,CaseIterable,Codable {
    case automatic="自动切换", bing="必应", duck="DuckDuckGo"
    var order:[Self] { self == .automatic ? [.bing,.duck]:[self] }
    func url(_ query:String,page:Int=1)->URL? {
        guard (1...100).contains(page) else { return nil }
        var parts=URLComponents()
        parts.scheme="https"
        parts.host=self == .duck ? "html.duckduckgo.com":"www.bing.com"
        parts.path=self == .duck ? "/html/":"/search"
        parts.queryItems=[URLQueryItem(name:"q",value:query)]
        if page>1 {
            if self == .duck {
                let offset=30*(page-1)
                parts.queryItems?.append(URLQueryItem(name:"s",value:String(offset)))
                parts.queryItems?.append(URLQueryItem(name:"dc",value:String(offset+1)))
            } else {
                parts.queryItems?.append(URLQueryItem(name:"first",value:String(10*(page-1)+1)))
            }
        }
        let encoded=parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        parts.percentEncodedQuery=encoded
        return parts.url
    }
}

struct ResearchHit {
    let title:String
    let url:URL
    let snippet:String
    let engine:String
    var id:String { String(ModelCache.digest(Data(url.absoluteString.utf8)).prefix(16)) }
    var payload:[String:String] {
        ["id":id,"title":title,"url":url.absoluteString,"snippet":snippet,"engine":engine]
    }
}

enum PublicDiscovery {
    static func query(_ raw:String)->String? {
        guard raw.utf8.count<=300,raw.rangeOfCharacter(from:.controlCharacters)==nil else { return nil }
        let q=raw.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
        guard (2...96).contains(q.count),q.split(separator:" ").count<=14,
              q.range(of:#"^[\p{L}\p{M}\p{N} ._+'()「」\-]+$"#,options:.regularExpression) != nil,
              q.range(of:#"(?i)(?:\b(?:bearer|password|authorization|token|secret|api[ _-]?key)\b|(?<![a-z0-9])sk[-_]|[a-z0-9_-]{30,}|[0-9]{8,}|密钥|口令|密码|https?[\s.]|www\.|\.[a-z]{2,}\b)"#,options:.regularExpression)==nil else { return nil }
        return q
    }
    static func allowed(_ u:URL)->Bool {
        guard u.scheme?.lowercased()=="https",u.user==nil,u.password==nil,u.port==nil || u.port==443,
              u.absoluteString.utf8.count<=1600,let host=u.host?.lowercased(),!DanAPI.isDan(u),
              host.range(of:#"^(?:[a-z0-9][a-z0-9\-]*\.)+[a-z][a-z0-9\-]*$"#,options:.regularExpression) != nil,
              ![".local",".lan",".internal",".localhost",".home",".arpa",".onion",".invalid",".test"].contains(where:{host.hasSuffix($0)}),
              u.absoluteString.range(of:#"(?i)[?&](?:key|sig|token|secret|access_token|auth|password|api_key|signature|x-amz-signature)="#,options:.regularExpression)==nil else { return false }
        return true
    }
    static func target(_ link:String)->URL? {
        guard link.utf8.count<=4096,var p=URLComponents(string:link),let h=p.host?.lowercased() else { return nil }
        func belongs(_ name:String)->Bool { h==name || h.hasSuffix("."+name) }
        var destination=p.url
        if belongs("duckduckgo.com") {
            guard let target=p.queryItems?.first(where:{$0.name=="uddg"})?.value else { return nil }
            destination=URL(string:target)
        } else if belongs("bing.com") {
            guard p.path=="/ck/a",var field=p.queryItems?.first(where:{$0.name=="u"})?.value else { return nil }
            if field.hasPrefix("a1") {
                field=String(field.dropFirst(2)).replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
                field+=String(repeating:"=",count:(4-field.count%4)%4)
                guard let bytes=Data(base64Encoded:field),let decoded=String(data:bytes,encoding:.utf8) else { return nil }
                field=decoded
            }
            destination=URL(string:field)
        }
        guard let url=destination,allowed(url),let resolved=URLComponents(url:url,resolvingAgainstBaseURL:false) else { return nil }
        p=resolved
        p.fragment=nil
        if let items=p.queryItems {
            let retained=items.filter { !$0.name.lowercased().hasPrefix("utm_") && !["fbclid","gclid"].contains($0.name) }
            if items.count != retained.count { p.queryItems=retained.isEmpty ? nil:retained }
        }
        return p.url
    }
    static func hits(_ rows:[[String:String]],engine:ResearchProvider)->[ResearchHit] {
        var seen=Set<String>(),result=[ResearchHit]()
        for row in rows.prefix(35) {
            guard let url=target(row["url"] ?? ""),let title=row["title"], !title.isEmpty,
                  seen.insert(ArtistSource.addressKey(url.absoluteString)).inserted else { continue }
            result.append(ResearchHit(title:String(title.prefix(120)),url:url,snippet:String((row["snippet"] ?? "").prefix(220)),engine:engine.rawValue))
            if result.count==30 { break }
        }
        return result
    }
    // Search snippets never qualify as artist evidence. Read the destination first.
    static func artists(_ text:String,url:URL,focus:String)->[ArtistLead] {
        guard allowed(url) else { return [] }
        var seen=Set<String>(),rows=[ArtistLead]()
        let pattern=#"(?i)(?<![\p{L}\p{N}_])artist:\s*([\p{L}\p{N}_.+!~\-]+(?:[ _]?\([\p{L}\p{N}_ .\-]+\))?)"#
        guard let re=try? NSRegularExpression(pattern:pattern) else { return [] }
        var negative=false
        for segment in text.prefix(48000).split(whereSeparator:{$0.isNewline}).prefix(1000) {
            let line=String(segment.prefix(2000))
            let lower=line.lowercased()
            if lower.hasPrefix("positive") || lower.hasPrefix("正面") || lower.hasPrefix("正向") { negative=false }
            if lower.contains("negative") || lower.contains("负向") || lower.contains("负面") || lower.contains("反向提示") { negative=true;continue }
            guard !negative,lower.contains("artist:") else { continue }
            let ns=line as NSString
            for m in re.matches(in:line,range:NSRange(location:0,length:ns.length)) {
                let before=ns.substring(to:m.range.location)
                if before.range(of:#"-\s*\d+(?:\.\d+)?\s*::\s*$"#,options:.regularExpression) != nil { continue }
                let name=ns.substring(with:m.range(at:1)).trimmingCharacters(in:CharacterSet(charactersIn:"."))
                guard let lead=ArtistLead(name,channel:.web,source:url.absoluteString,focus:focus,
                      evidence:"网页正文 · "+ns.substring(with:m.range)),seen.insert(lead.key).inserted else { continue }
                rows.append(lead)
                if rows.count>=16 { return rows }
            }
        }
        return rows
    }
    static let resultsJS = #"""
    const clean=(s,n)=>(s||'').replace(/\s+/g,' ').trim().slice(0,n);
    const nodes=document.querySelectorAll('li.b_algo h2 a, .b_algo h2 a, #b_results h2 a, .result__a, .result-link, [data-testid="result-title-a"]');
    return Array.from(nodes).slice(0,35).map(a=>{
        let row=a.closest('.b_algo,.result,article,tr');
        let note=row?.querySelector('.b_caption p,.b_lineclamp2,.result__snippet,[data-testid="result-snippet"]');
        return {url:a.href||'',title:clean(a.textContent,120),snippet:clean(note?.textContent,220)};
    });
    """#
    private static let publicStatusJS = #"""
    const visible=el=>el.getClientRects().length>0&&getComputedStyle(el).visibility!=='hidden';
    const busy=Array.from(document.querySelectorAll('[aria-busy="true"],[role="progressbar"],.result-skeleton')).some(visible);
    if(document.readyState==='loading'||busy)return null;
    """#
    static let settledResultsJS = publicStatusJS + "\nconst rows=(()=>{\n" + resultsJS + "\n})();\n" + #"""
    if(rows.length)return rows;
    const root=document.querySelector('#b_results,.results,#links,main')||document.body;
    const empty=Array.from(root?.querySelectorAll('.b_no,.no-results,.result--no-result,[role="status"]')||[])
        .some(e=>visible(e)&&/no (?:more )?results|did not match|没有.*结果|未找到/i.test(e.innerText));
    return empty?[]:null;
    """#
    // A read-only document cannot run a site's lazy loader. Only promote
    // explicitly declared, validated HTTPS sources in the current viewport.
    static let revealArtJS = #"""
    const root=document.querySelector('main article,.markdown-body,.entry-content,.post-content,main,article:not(.card)')||document.body;
    if(!root)return [];
    const candidates=Array.from(root.querySelectorAll('img')).filter(el=>{
        if(el.closest('button,nav,header,footer,.avatar,[role="navigation"],[aria-hidden=true],[hidden]'))return false;
        if(!el.getClientRects().length||getComputedStyle(el).visibility==='hidden')return false;
        const r=el.getBoundingClientRect();
        return (r.width>=96&&r.height>=64)||(!r.height||!r.width)&&!!(el.dataset.src||el.dataset.lazySrc||el.dataset.original||el.closest('picture,figure'))||
               (el.naturalWidth>=160&&el.naturalHeight>=100);
    });
    const visible=el=>{const r=el.getBoundingClientRect();return r.bottom>0&&r.top<innerHeight&&r.right>=0&&r.left<innerWidth;};
    if(!candidates.some(visible)&&candidates.length&&reveal)candidates[0].scrollIntoView({block:'center',behavior:'instant'});
    const pending=[];
    for(const el of candidates.filter(visible).slice(0,12)){
        if(el.loading==='lazy')el.loading='eager';
        const lazy=el.dataset.src||el.dataset.lazySrc||el.dataset.original;
        if(!lazy||el.srcset)continue;
        let url;
        try{url=new URL(lazy,document.baseURI).href;}catch{continue;}
        if(url===el.src||url===el.currentSrc)continue;
        if(!el.dataset.src&&!el.dataset.lazySrc&&el.src&&!/^(?:data:)|placeholder|spacer|blank[.]/i.test(el.src))continue;
        if(approved.includes(url))el.src=url;
        else pending.push(url);
    }
    return pending;
    """#
    static let articleJS = publicStatusJS + "\n" + #"""
    const root=document.querySelector('main article,.markdown-body,.entry-content,.post-content,article,main')||document.body;
    const value=(root?.innerText||'').trim().slice(0,48000);
    if(!value||/^(loading[. …]*|加载中[.。… ]*)$/i.test(value))return null;
    const shortShell=value.length<900&&/enable javascript|javascript (?:is )?required|verify (?:that )?you are human|checking your browser|请启用.{0,4}javascript|正在验证您的浏览器/i.test(value);
    if(shortShell||value.length<600&&/^(access denied|forbidden|404 (?:not found|page)|sign in to continue|请先登录|访问被拒绝|页面不存在|安全验证)/i.test(value))return null;
    if(root.querySelector('h1')?.innerText?.trim()===value&&!root.querySelector('figure img, picture img, img[data-src]'))return null;
    return value;
    """#

}

struct ResearchPage {
    let url:URL
    let text:String
    var frame:AtlasFrame? = nil
}

@MainActor protocol ResearchLoading {
    var lastFrame:AtlasFrame? { get }
    func results(_ query:String,engine:ResearchProvider) async throws -> [ResearchHit]
    func results(_ query:String,engine:ResearchProvider,page:Int) async throws -> [ResearchHit]
    func read(_ url:URL) async throws -> ResearchPage
    func focusResult(_ hit:ResearchHit) async
}

extension ResearchLoading {
    func focusResult(_ hit:ResearchHit) async {}
    var lastFrame:AtlasFrame? { nil }
    func results(_ query:String,engine:ResearchProvider,page:Int) async throws -> [ResearchHit] {
        if page==1 { return try await results(query,engine:engine) }
        return []
    }
}

struct ResearchVisit {
    enum Phase: Equatable { case connecting, reading, images(Int,Int), listed, textOnly, finished, failed(String), stopped }
    let webView: WKWebView
    var address: URL
    let title: String
    var phase: Phase
    var committed: Bool
}

@MainActor final class PublicReader:NSObject,ResearchLoading,WKNavigationDelegate {
    private weak var display: BrowserEngine?
    private(set) var lastFrame:AtlasFrame?
    private var visit: ResearchVisit?
    private var committed = false
    private var failure: String?
    private var retryNavigation=false
    init(display: BrowserEngine? = nil) {
        self.display = display
        super.init()
    }
    private func updateVisit(_ phase: ResearchVisit.Phase, address: URL? = nil) {
        guard var current = visit else { return }
        if let address { current.address = address }
        current.committed = committed
        current.phase = phase
        visit = current
        display?.showPublic(current,reader:self)
    }
    private var engineDomain:String?
    // Keep the live result list for the next selection instead of trying
    // to find a result link in the article most recently opened.
    private var searchVisit:ResearchVisit?
    private var resultLinks=[String:String]()
    private var selected:ResearchHit?
    private lazy var listing=makeView()
    private lazy var detail=makeView()
    private var web:WKWebView { engineDomain == nil ? detail:listing }
    private var appliedSearchRules=false
    private func makeView()->WKWebView {
        let c=WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        ResearchNode.shared.apply(to: c, publicPage:true)
        c.defaultWebpagePreferences.allowsContentJavaScript=false
        c.preferences.javaScriptCanOpenWindowsAutomatically=false
        let w=WKWebView(frame:CGRect(x:0,y:0,width:1024,height:760),configuration:c)
        w.navigationDelegate=self
        return w
    }
    private func prepareListing() async {
        guard !appliedSearchRules else { return }
        appliedSearchRules=true
        let rules = #"[{"trigger":{"url-filter":".*","resource-type":["image","media","font"]},"action":{"type":"block"}}]"#
        let compiled:WKContentRuleList?=await withCheckedContinuation { continuation in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier:"WujieSearchResults1",encodedContentRuleList:rules) { list,_ in
                continuation.resume(returning:list)
            }
        }
        if let compiled { listing.configuration.userContentController.add(compiled) }
    }
    private var active:WKNavigation?
    private func canRead(_ url:URL)->Bool {
        guard PublicDiscovery.allowed(url),let h=url.host?.lowercased() else { return false }
        guard let domain=engineDomain else { return true }
        return h==domain || h.hasSuffix("."+domain)
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        if webView !== web || action.navigationType == .linkActivated || action.navigationType == .formSubmitted {
            decisionHandler(.cancel); return
        }
        guard action.targetFrame?.isMainFrame==true,action.request.httpMethod=="GET",
              let u=action.request.url,canRead(u) else {
            if action.targetFrame?.isMainFrame==true { failure="此跳转无法用于读取公开资料" }
            decisionHandler(.cancel);return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,decidePolicyFor response:WKNavigationResponse,decisionHandler:@escaping (WKNavigationResponsePolicy)->Void) {
        guard webView === web else { decisionHandler(.cancel);return }
        guard let r=response.response as? HTTPURLResponse,let u=r.url,canRead(u),(200...299).contains(r.statusCode),
              r.expectedContentLength<4_000_000,
              ["text/html","text/plain","text/markdown","application/xhtml+xml"].contains(r.mimeType ?? "") else {
            if response.isForMainFrame {
                if let reply=response.response as? HTTPURLResponse, !(200...299).contains(reply.statusCode) {
                    failure="网站返回 HTTP "+String(reply.statusCode)
                } else { failure="网站返回的内容无法作为网页读取" }
            }
            decisionHandler(.cancel);return
        }
        decisionHandler(.allow)
    }
    func webView(_ view:WKWebView,didCommit navigation:WKNavigation!) {
        guard active === navigation, let url=view.url, canRead(url) else { return }
        committed=true
        updateVisit(.reading,address:url)
    }
    func webView(_ view:WKWebView,didFail navigation:WKNavigation!,withError error:Error) {
        if active === navigation, failure == nil { failure=error.localizedDescription }
    }
    func webView(_ view:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) {
        if active === navigation, failure == nil {
            failure=error.localizedDescription
            retryNavigation=Self.transient(error)
        }
    }
    static func transient(_ error:Error)->Bool {
        let issue=error as NSError
        return issue.domain==NSURLErrorDomain &&
            [NSURLErrorNetworkConnectionLost,NSURLErrorCannotConnectToHost,NSURLErrorNotConnectedToInternet].contains(issue.code)
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) { if webView === web { failure="网页进程已退出" } }

    private func load(_ url:URL,domain:String?,title:String) async throws -> (URL,WKNavigation) {
        retryNavigation=false
        do { return try await beginLoad(url,domain:domain,title:title) }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            guard retryNavigation,!committed,ResearchNode.shared.enabled else { throw error }
            ResearchNode.shared.checkLatency()
            try await Task.sleep(for:.milliseconds(600))
            return try await beginLoad(url,domain:domain,title:title+" · 重连")
        }
    }

    private func beginLoad(_ url:URL,domain:String?,title:String) async throws -> (URL,WKNavigation) {
        try Task.checkCancellation()
        engineDomain=domain
        if domain != nil { await prepareListing();try Task.checkCancellation() }
        guard canRead(url) else { throw StudioError("仅支持公开 HTTPS 页面") }
        display?.pointer.clear()
        lastFrame=nil
        committed=false
        failure=nil
        visit=ResearchVisit(webView:web,address:url,title:title,phase:.connecting,committed:false)
        updateVisit(.connecting)
        guard let navigation=web.load(URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:20)) else {
            updateVisit(.failed("无法发起网页请求"))
            throw StudioError("公开网页导航失败")
        }
        active=navigation
        let deadline=ContinuousClock.now + .seconds(20)
        do {
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                guard active === navigation else { throw CancellationError() }
                if let failure { throw StudioError(failure) }
                if committed,let current=web.url,canRead(current) { return (current,navigation) }
                try await Task.sleep(for:.milliseconds(100))
            }
            throw PageReadTimeout(stage:"连接 "+(url.host ?? "网站"))
        } catch {
            if active === navigation {
                active=nil
                web.stopLoading()
                updateVisit(error is CancellationError ? .stopped : .failed(error.localizedDescription))
            }
            throw error
        }
    }

    private func revealArtwork(at source:URL,navigation:WKNavigation) async throws {
        let raw=try await web.callAsyncJavaScript(PublicDiscovery.revealArtJS,
            arguments:["reveal":true,"approved":[String]()],in:nil,contentWorld:.defaultClient)
        try Task.checkCancellation()
        guard active===navigation,web.url==source else { throw StudioError("原网页已跳转") }
        let urls=(raw as? [String] ?? []).filter { value in
            guard let url=URL(string:value) else { return false }
            return PublicDiscovery.allowed(url)
        }
        if !urls.isEmpty {
            _=try await web.callAsyncJavaScript(PublicDiscovery.revealArtJS,
                arguments:["reveal":false,"approved":urls],in:nil,contentWorld:.defaultClient)
        }
    }

    private func artwork(at source:URL, navigation:WKNavigation) async throws -> AtlasFrame? {
        try await revealArtwork(at:source,navigation:navigation)
        let viaNode = !web.configuration.websiteDataStore.proxyConfigurations.isEmpty
        let usualEnd = ContinuousClock.now + .seconds(20)
        var end = usualEnd
        func inspect() async throws -> PageMoment {
            try Task.checkCancellation()
            guard active === navigation,web.url==source else { throw StudioError("样图所属网页已变化") }
            guard let state=try await web.callAsyncJavaScript(BrowserEngine.readinessScript,
                arguments:["expectedTerm":"","aliases":[String](),"visual":true,"viaNode":viaNode,"imageBudget":ResearchNode.shared.imageBudget],in:nil,contentWorld:.defaultClient) as? [String:Any] else {
                throw StudioError("无法读取样图加载状态")
            }
            return PageMoment(state,epoch:0)
        }
        var previous:PageMoment?
        var stableSince=ContinuousClock.now
        var lastProgress=""
        while ContinuousClock.now<end {
            let state=try await inspect()
            if viaNode, state.pendingDownloads > 0 { end = usualEnd + .seconds(20) }
            if state.expectedImages==0 {
                // No external script can insert artwork here. A visible text body
                // needn't wait for unrelated fonts, ads or offscreen resources.
                if !state.ready || state.busy { try await Task.sleep(for:.milliseconds(125)); continue }
                if previous==nil { return nil }
                throw StudioError("样图在读取期间消失，请重新打开")
            }
            let progress=String(state.decodedImages)+"/"+String(state.expectedImages)
            if progress != lastProgress {
                updateVisit(.images(state.decodedImages,state.expectedImages));lastProgress=progress
                await display?.pointer.point(in:web,at:BrowserEngine.artworkTargets,action:"核对样图")
            }
            if !state.busy,state.imagesReady,let before=previous,state.sameScreen(as:before),state.media==before.media,
               ContinuousClock.now-stableSince >= .milliseconds(300) {
                let shot=try await WebPageCapture.image(web)
                let after=try await inspect()
                guard after.sameScreen(as:state),after.imagesReady,after.media==state.media,active===navigation,web.url==source else {
                    throw StudioError("截图时网页样图已变化")
                }
                let quality=await Task.detached(priority:.userInitiated){ QualityCheck.scan(shot,minimum:200) }.value
                guard quality.passed else { throw StudioError(quality.problem ?? "网页样图不可读") }
                return try await AtlasFrame.stored(label:visit?.title ?? (source.host ?? "公开网页"),image:shot)
            }
            if previous?.sameScreen(as:state) != true || previous?.media != state.media || !state.imagesReady || state.busy { stableSince = .now }
            previous=state
            try await Task.sleep(for:.milliseconds(125))
        }
        throw PageReadTimeout(stage:"等待网页样图解码",detail:lastProgress)
    }

    private func settled<T:Equatable>(_ script:String,at source:URL,navigation:WKNavigation,
                                      stage:String,as type:T.Type) async throws -> T {
        defer { if active === navigation { active=nil } }
        let deadline=ContinuousClock.now + .seconds(12)
        var previous:T?
        var stableSince=ContinuousClock.now
        do {
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                guard active === navigation else { throw CancellationError() }
                if let failure { throw StudioError(failure) }
                guard web.url==source else { throw StudioError("读取时网页已跳转") }
                let raw=try await web.callAsyncJavaScript(script,arguments:[:],in:nil,contentWorld:.defaultClient)
                try Task.checkCancellation()
                guard active === navigation, web.url==source else { throw StudioError("读取时网页已变化") }
                if let value=raw as? T {
                    if previous==value {
                        if ContinuousClock.now-stableSince >= .milliseconds(300) {
                            await display?.pointer.point(in:web,at:".b_algo h2 a,.result__a,article h1,main h1,article p,main p,h1",action:"读取网页")
                            // A result list is an index only. Never submit SERP thumbnails as art.
                            var frame:AtlasFrame?
                            if engineDomain == nil { frame=try await artwork(at:source,navigation:navigation) }
                            let confirmation=try await web.callAsyncJavaScript(script,arguments:[:],in:nil,contentWorld:.defaultClient)
                            try Task.checkCancellation()
                            guard active===navigation,web.url==source else { throw StudioError("网页已变化，请重新读取") }
                            guard (confirmation as? T)==value else { previous=nil;stableSince = .now;continue }
                            lastFrame=frame
                            if engineDomain != nil { updateVisit(.listed) }
                            else {
                                updateVisit(frame == nil ? .textOnly:.finished)
                                if display != nil { try await Task.sleep(for:.milliseconds(350)) }
                            }
                            return value
                        }
                    } else { previous=value; stableSince = .now }
                } else { previous=nil }
                try await Task.sleep(for:.milliseconds(100))
            }
            throw PageReadTimeout(stage:stage)
        } catch {
            if active === navigation {
                updateVisit(error is CancellationError ? .stopped : .failed(error.localizedDescription))
            }
            throw error
        }
    }

    func results(_ query:String,engine:ResearchProvider) async throws -> [ResearchHit] {
        try await results(query,engine:engine,page:1)
    }
    func results(_ query:String,engine:ResearchProvider,page:Int) async throws -> [ResearchHit] {
        guard let url=engine.url(query,page:page) else { return [] }
        searchVisit=nil
        resultLinks.removeAll()
        selected=nil
        let (source,navigation)=try await load(url,domain:engine == .duck ? "duckduckgo.com":"bing.com",title:engine.rawValue+" · "+query+" · 第 "+String(page)+" 页")
        let rows=try await settled(PublicDiscovery.settledResultsJS,at:source,navigation:navigation,
                                   stage:"等待第 "+String(page)+" 页公开搜索结果",as:[[String:String]].self)
        let hits=PublicDiscovery.hits(rows,engine:engine)
        searchVisit=visit
        for row in rows {
            if let raw=row["url"],let target=PublicDiscovery.target(raw) {
                resultLinks[target.absoluteString]=raw
            }
        }
        return hits
    }
    func focusResult(_ hit:ResearchHit) async {
        selected=hit
        guard let display,let list=searchVisit,listing.url==list.address,
              let link=resultLinks[hit.url.absoluteString],!Task.isCancelled else { return }
        display.showPublic(list,reader:self)
        if listing.window == nil { try? await Task.sleep(for:.milliseconds(95)) }
        guard !Task.isCancelled else { return }
        let mark = #"""
        document.querySelectorAll('[data-wujie-open]').forEach(a=>a.removeAttribute('data-wujie-open'));
        const a=Array.from(document.querySelectorAll('h2 a,.result__a,.result-link,[data-testid="result-title-a"]')).find(a=>a.href===link);
        if(!a)return false;
        a.setAttribute('data-wujie-open','1');
        return true;
        """#
        let found=try? await listing.callAsyncJavaScript(mark,arguments:["link":link],in:nil,contentWorld:.defaultClient)
        if found as? Bool == true {
            await display.pointer.point(in:listing,at:"[data-wujie-open]",action:"打开原网页",scrollIntoView:true,dwell:true)
        }
    }
    func read(_ url:URL) async throws -> ResearchPage {
        // Navigate to the decoded, validated hit, never a search-engine tracking URL.
        let label=selected?.url == url ? (selected?.title ?? ""):""
        selected=nil
        let title="原网页 · "+(label.isEmpty ? (url.host ?? "核对正文"):label)
        let (source,navigation)=try await load(url,domain:nil,title:title)
        let text=try await settled(PublicDiscovery.articleJS,at:source,navigation:navigation,stage:"等待公开网页正文",as:String.self)
        return ResearchPage(url:source,text:text,frame:lastFrame)
    }
}

struct SampleSource: Codable, Equatable {
    var id:Int
    let label:String
    let location:String
    var webURL:URL? {
        if let url=URL(string:location),url.scheme=="https",url.host != nil { return url }
        return nil
    }
}

struct ArtistSample {
    static let minimumQuality=75
    var source:SampleSource
    let image:UIImage
    let fingerprint:UInt64
}

extension BrowserEngine {
    // Only pixels of a visible illustration associated with one positive artist tag can be
    // used for a candidate grade. Page-wide screenshots can contain several unrelated works.
    fileprivate func atlasSamples(for artist:String,limit:Int) async throws -> [ArtistSample] {
        let expected=PromptBuilder.artistKey(artist)
        let state=try await waitForPage(pendingContent,stage:"等待画师样图",visual:true)
        guard let prior=evidenceMoment,state.sameViewport(as:prior) else { return [] }
        let js = #"""
        const out=[];
        for(const card of document.querySelectorAll('article.card')){
          const tags=card.querySelector('.card-tags')?.cloneNode(true);
          if(!tags)continue;
          tags.querySelectorAll('.tag-zh-zh,button').forEach(n=>n.remove());
          const prompt=tags.textContent.trim();
          if(!prompt||prompt.length>4000||/[.…]{2,}|…/.test(prompt)||!prompt.toLowerCase().replace(/_/g,' ').includes(name))continue;
          const title=card.querySelector('.card-title')?.textContent.trim()||'';
          for(const img of card.querySelectorAll('img')){
            const r=img.getBoundingClientRect(), url=img.currentSrc||img.src;
            if(!img.complete||img.naturalWidth<120||img.naturalHeight<120||r.width<20||r.height<20||
               r.bottom<=0||r.right<=0||r.top>=innerHeight||r.left>=innerWidth||!url)continue;
            const x=Math.max(0,r.left)+Math.min(r.width,innerWidth-Math.max(0,r.left))/2;
            const y=Math.max(0,r.top)+Math.min(r.height,innerHeight-Math.max(0,r.top))/2;
            if(!card.contains(document.elementFromPoint(x,y)))continue;
            const scale=Math.min(1,720/Math.max(img.naturalWidth,img.naturalHeight));
            const canvas=document.createElement('canvas');
            canvas.width=Math.max(1,Math.round(img.naturalWidth*scale));
            canvas.height=Math.max(1,Math.round(img.naturalHeight*scale));
            let pixels='';
            try{canvas.getContext('2d').drawImage(img,0,0,canvas.width,canvas.height);pixels=canvas.toDataURL('image/jpeg',.82).split(',')[1]}catch{}
            const link=card.querySelector('a[href]')?.href||location.href;
            out.push({prompt,title,link,url,pixels,x:r.left/innerWidth,y:r.top/innerHeight,w:r.width/innerWidth,h:r.height/innerHeight});
            break;
          }
          if(out.length>=limit)break;
        }
        return out;
        """#
        let raw=try await javascript(js,arguments:["name":expected.replacingOccurrences(of:"_",with:" "),"limit":limit])
        let after=try await moment(visual:true)
        guard after.sameFrame(as:state) else { return [] }
        var rows=[ArtistSample](),frame:UIImage?
        for row in raw as? [[String:Any]] ?? [] {
            guard let tags=row["prompt"] as? String,ArtistSample.belongs(tags,to:artist),
                  let title=row["title"] as? String,let url=row["link"] as? String,
                  !DanAPI.isDan(URL(string:row["url"] as? String ?? "")) else { continue }
            let link=URL(string:url)
            let locator=link?.scheme=="https" && link?.host=="novelai.quicktagcloud.com" ? url:Settings.atlas
            var image:UIImage?
            if let text=row["pixels"] as? String,!text.isEmpty,let data=Data(base64Encoded:text) { image=UIImage(data:data) }
            if image==nil,let x=row["x"] as? Double,let y=row["y"] as? Double,
               let w=row["w"] as? Double,let h=row["h"] as? Double,x>=0,y>=0,x+w<=1,y+h<=1 {
                if frame==nil { frame=try await screenshot() }
                if let cg=frame?.cgImage {
                    let rect=CGRect(x:x*Double(cg.width),y:y*Double(cg.height),width:w*Double(cg.width),height:h*Double(cg.height))
                    if let cropped=cg.cropping(to:rect.integral) { image=UIImage(cgImage:cropped) }
                }
            }
            if let image {
                let check=QualityCheck.scan(image,minimum:120)
                if check.passed {
                    rows.append(ArtistSample(source:SampleSource(id:rows.count+1,label:"法典单画师示例 · "+title,location:locator),
                                             image:image,fingerprint:check.fingerprint))
                }
            }
        }
        let final=try await moment(visual:true)
        guard final.sameFrame(as:state) else { return [] }
        return rows
    }
}

extension ArtistSample {
    static func belongs(_ prompt:String,to artist:String)->Bool {
        let target=PromptBuilder.artistKey(artist)
        let tags=FusionNames.parse(prompt)
        let keys=Set(tags.map { PromptBuilder.artistKey($0.tag) })
        let fields=prompt.components(separatedBy:CharacterSet(charactersIn:",，\n"))
        let marked=fields.filter { $0.range(of:"artist:",options:.caseInsensitive) != nil }.count
        guard !target.isEmpty,keys==[target],marked<=tags.count,tags.allSatisfy({$0.weight>0}) else { return false }
        // Some NAI recipes list a second known artist without an artist: prefix.
        let wrappers=CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"{}[]"))
        for field in fields {
            let bare=PromptBuilder.artistKey(field.trimmingCharacters(in:wrappers))
            if bare != target,FusionNames.known.contains(bare) { return false }
        }
        return true
    }
}

struct VisualCard {
    let key:String
    let title:String
    let image:UIImage
    var path=""
    var preview=""
    var negative=""
    var book=""
    var entryID=""
    // Keep the viewport hash for click safety. Stable catalogue IDs let
    // native and browser cards match even when thumbnails are resized.
    var comparisonID:String {entryID.isEmpty || entryID.utf8.count>256 ? "web:"+key:entryID}
    var lane:Int {
        if path.contains("画风组") || title.contains("画风") {return 2}
        if path.contains("单画师") {return 1}
        if preview.isEmpty { return 0 }
        return FormulaSyntax.names(preview).count==1 ? 1:2
    }
}

struct VisualWork {
    let title:String
    let prompt:String
    let image:UIImage
    let fingerprint:UInt64
    var tags:[String] { FormulaSyntax.names(prompt) }
    var negative=""
    var path=""
    var book=""
    var source=Settings.atlas
    var parameters=""
    var declared:Int?
    func formula(_ model:String,rank:Int,preview:String?)throws->StyleFormula {
        if !book.isEmpty,ArtistPool.preferredBook([book],model:model)==nil {
            throw StudioError("法典分册与当前模型不一致")
        }
        let marker=(path+" "+title).lowercased()
        if (marker.contains("nai5f") && model != Settings.full5) ||
            (marker.contains("nai4.5") && !model.contains("-4-5-")) { throw StudioError("样图版本与底模不符") }
        return try StyleFormula(title:title,source:source,model:model,positive:prompt,negative:negative,
            path:path,parameters:parameters,declared:declared,preview:preview,rank:rank)
    }
}

extension BrowserEngine {
    // The isolated world crops actual visible pixels, without giving the selector
    // access to card titles, tags or HTML. Re-resolve the card before each click.
    private static let visualRows = #"""
    const box=document.querySelector('#lightbox.is-open:not([hidden])');
    const root=box?[box]:Array.from(document.querySelectorAll('article.card'));
    const vw=window.visualViewport?.width||innerWidth,vh=window.visualViewport?.height||innerHeight;
    const results=[];
    for(const card of root){
        const buttons=Array.from(card.querySelectorAll('.card-detail-btn,.zoom-btn'));
        const button=buttons.find(e=>e.getBoundingClientRect().width>0&&e.getBoundingClientRect().height>0)||buttons[0];
        if(!box&&!button)continue;
        const images=Array.from(card.querySelectorAll('img')).filter(img=>img.complete&&img.naturalWidth>=96&&img.naturalHeight>=96);
        images.sort((a,b)=>b.clientWidth*b.clientHeight-a.clientWidth*a.clientHeight);
        for(const img of images) {
            const r=img.getBoundingClientRect();
            const x=Math.max(0,r.left),y=Math.max(0,r.top);
            const w=Math.min(r.right,vw)-x,h=Math.min(r.bottom,vh)-y;
            if(w<54||h<54||w*h<r.width*r.height*.45)continue;
            const front=document.elementFromPoint(x+w/2,y+h/2);
            if(!front||!card.contains(front))continue;
            const text=sel=>card.querySelector(sel)?.textContent?.trim()||'';
            const title=text(box?'#lightboxTitle':'.card-title');
            const key=[card.dataset.id||'',title,text('.card-path'),text('.card-tags').slice(0,512),img.currentSrc||img.src].join('|');
            results.push({key,title,entryID:card.dataset.id||'',path:text('.card-path'),preview:text('.card-tags'),id:button?.getAttribute('data-wujie-id')||'',x:x/vw,y:y/vh,w:w/vw,h:h/vh});
            break;
        }
    }
    return results.sort((a,b)=>a.y-b.y||a.x-b.x);
    """#


    private func visualPixels(detail:Bool) async throws -> [(VisualCard,String)] {
        let observation=try await observedPage(requireImage:true,atlasDetail:detail)
        let rows=observation.rows,listing=observation.page
        guard let pixels=observation.image?.cgImage else { throw StudioError("未取得法典作品") }
        let book=listing["book"] as? String ?? ""
        let books=listing["books"] as? [String] ?? []
        var items=[(VisualCard,String)]()
        for row in rows {
            if !detail,let path=row["path"] as? String,let origin=path.components(separatedBy:" › ").first,
               !book.isEmpty,books.contains(origin),origin != book { continue }
            guard let raw=row["key"] as? String, let title=row["title"] as? String,
                  let x=row["x"] as? Double,let y=row["y"] as? Double,
                  let w=row["w"] as? Double,let h=row["h"] as? Double else { continue }
            let size=CGSize(width:pixels.width,height:pixels.height)
            let rect=CGRect(x:x*size.width,y:y*size.height,width:w*size.width,height:h*size.height).integral
            guard let cropped=pixels.cropping(to:rect),min(cropped.width,cropped.height)>=80 else { continue }
            let image=UIImage(cgImage:cropped)
            let key=ModelCache.digest(Data(raw.utf8))
            let card=VisualCard(key:key,title:title,image:image,path:row["path"] as? String ?? "",
                preview:row["preview"] as? String ?? "",negative:listing["negative"] as? String ?? "",book:book,
                entryID:row["entryID"] as? String ?? "")
            items.append((card,listing["positive"] as? String ?? ""))
        }
        return items
    }

    func prepareVisualBook(model:String,clearSearch:Bool=true) async throws {
        guard webView.url?.host=="novelai.quicktagcloud.com" else { throw StudioError("请先打开画师法典") }
        attach()
        _=try await waitForPage(PageExpectation(change:.display),stage:"等待法典界面")
        _=try await javascript("""
        for(const sel of ['#lightbox.is-open #lightboxClose']){
            const el=document.querySelector(sel);if(el?.getClientRects().length)el.click();
        }
        """)
        try await dismissAtlasGuide()
        let current=try await waitForPage(PageExpectation(),stage:"等待画师作品")
        let books=try await javascript("return Array.from(document.querySelector('#codexSelect')?.options||[]).filter(o=>!o.disabled).map(o=>o.textContent.trim())") as? [String] ?? []
        guard let match=ArtistPool.preferredBook(books,model:model) else { throw StudioError("法典没有与当前底模匹配的分册") }
        if current.book != match { try await selectCodex(match) }
        try await useArtistBookScope()
        if clearSearch { try await enterAtlasKeyword("") }
        let ready=try await moment()
        guard ready.book.contains(match),(!clearSearch || ready.query.isEmpty) else { throw StudioError("法典分册或检索范围不匹配") }
    }

    func nextVisualScreen(index:Int,views:Int,keyword:String?=nil) async throws -> [VisualCard]? {
        try Task.checkCancellation()
        let prior=try await moment()
        if let keyword,prior.query != keyword { throw StudioError("法典检索词已变化，放弃旧结果") }
        try await dismissAtlasGuide()
        let move=try await advanceAtlas(index,total:views,continuous:true)
        if move=="end" { return nil }
        try begin(move=="top" ? .content:move=="scroll" ? .manualScroll:.page,before:prior)
        let items=try await visualPixels(detail:false)
        if let keyword,evidenceMoment?.query != keyword || evidenceMoment?.book != prior.book || evidenceMoment?.scope != prior.scope {
            discardPageEvidence()
            throw StudioError("法典检索词或分册已变化，放弃旧结果")
        }
        return items.map { $0.0 }
    }

    func inspectWork(_ chosen:VisualCard) async throws -> VisualWork {
        guard webView.url?.host=="novelai.quicktagcloud.com" else { throw StudioError("法典地址变化") }
        _=try await snapshot(visibleOnly:true)
        let rows=try await javascript(Self.visualRows) as? [[String:Any]] ?? []
        let matched=rows.first { row in
            guard let raw=row["key"] as? String else { return false }
            return ModelCache.digest(Data(raw.utf8))==chosen.key
        }
        guard let id=matched?["id"] as? String,!id.isEmpty,id.allSatisfy(\.isNumber) else { throw StudioError("原作品已移出视野，未使用旧编号") }
        do {
            try await click(id,visualKey:chosen.key)
            var work:VisualWork?
            for pass in 0..<2 {
                try Task.checkCancellation()
                if pass>0 { try await Task.sleep(for:.milliseconds(320)) }
                _=try await javascript(#"""
                const box=document.querySelector('#lightbox.is-open');
                const expand=Array.from(box?.querySelectorAll('button,[role=button]')||[]).filter(b=>/^(展开|展开全部|查看更多|显示全部|show more)$/i.test(b.textContent.trim()));
                for (const b of expand) if(b.getClientRects().length)b.click();
                """#)
                let details=try await visualPixels(detail:true)
                guard let (art,text)=details.first else {continue}
                let metadata=try await javascript(Self.formulaFields) as? [String:Any] ?? [:]
                guard let confirmed=metadata["text"] as? String,confirmed==text,
                      (metadata["title"] as? String ?? "")==art.title,
                      (metadata["negativeText"] as? String ?? "")==art.negative,
                      metadata["collapsed"] as? Bool != true else {continue}
                let prompt=metadata["positive"] as? String ?? text
                let negative=metadata["negative"] as? String ?? art.negative
                guard StyleFormula.readable(prompt),negative.isEmpty || StyleFormula.readable(negative) else { continue }
                let check=await Task.detached(priority:.userInitiated) { QualityCheck.scan(art.image,minimum:160) }.value
                guard check.passed else { throw StudioError("详情图画质未通过") }
                let source=(webView.url?.host=="novelai.quicktagcloud.com" ? webView.url?.absoluteString:nil) ?? Settings.atlas
                work=VisualWork(title:art.title.isEmpty ? chosen.title:art.title,prompt:prompt,image:art.image,
                    fingerprint:check.fingerprint,negative:negative,path:chosen.path,book:art.book,
                    source:source,parameters:metadata["params"] as? String ?? "",declared:metadata["count"] as? Int)
                break
            }
            guard let work else { throw StudioError("两次读取均未确认完整原文，已跳过本作品，不拆取画师") }
            try await closeVisualWork()
            return work
        } catch is CancellationError { throw CancellationError() }
        catch { try? await closeVisualWork();throw error }
    }

    private func closeVisualWork() async throws {
        guard (try await javascript("return !!document.querySelector('#lightbox.is-open')")) as? Bool==true else { return }
        let prior=try await moment()
        await pointer.point(in:webView,at:"#lightboxClose",action:"返回作品列表",dwell:true)
        try Task.checkCancellation()
        _=try await javascript("document.querySelector('#lightboxClose')?.click()")
        try begin(.detail,before:prior)
        _=try await settle("返回法典作品列表")
    }
}

extension BrowserEngine {
    // Read original tags, not translated display labels. No clipboard access.
    private static let formulaFields = #"""
    const root=document.querySelector('#lightbox.is-open');
    if(!root)return {};
    const read=sel=>{
        const n=document.querySelector(sel)?.cloneNode(true);
        if(!n)return '';
        n.querySelectorAll('.tag-zh-zh,.tag-zh-detail,button').forEach(x=>x.remove());
        return n.textContent.trim();
    };
    const text=read('#lightboxTags'), negativeText=read('#lightboxNegative');
    const buttons=Array.from(root.querySelectorAll('button,[role=button]'));
    const raw=(match,fallback)=>{
        const b=buttons.find(el=>match.test(el.textContent.trim()));
        const data=b?.getAttribute('data-clipboard-text')||b?.getAttribute('data-copy-text')||'';
        if(!data)return fallback;
        const stem=fallback.replace(/(?:\.{3}|…).*$/s,'').trim();
        if(stem&&!data.includes(stem))return '';
        return data;
    };
    const positive=raw(/复制正向|复制正面|copy positive/i,text);
    const negative=raw(/复制负向|复制负面|copy negative/i,negativeText);
    const params=read('#lightboxParams,#lightboxParameters,[data-generation-parameters],.generation-params');
    const count=(root.textContent||'').match(/画师\s*(\d+)\s*位/);
    const collapsed=buttons.some(b=>b.getClientRects().length&&/^(展开|展开全部|显示全部|show more)$/i.test(b.textContent.trim()));
    return {title:read('#lightboxTitle'),text,negativeText,positive,negative,params,count:count?Number(count[1]):null,collapsed};
    """#

    // Use the catalogue filter if present. With older layouts the two lanes
    // are still selected independently from the path on each visible card.
    func atlasLane(_ lane:Int) async throws -> Bool {
        guard webView.url?.host=="novelai.quicktagcloud.com" else {return false}
        let target=lane==1 ? "单画师词典":lane==2 ? "画风组词典":"全部"
        let switched=try await javascript(#"""
        if(document.querySelector('#lightbox.is-open'))return false;
        const tabs=Array.from(document.querySelectorAll('button,[role=tab],[role=button],.filter-chip,.category-tab'));
        const label=e=>(e.textContent||'').trim().replace(/\s+/g,'').replace(/[\d,]+$/,'');
        const items=tabs.filter(e=>e.getClientRects().length&&['单画师词典','画风组词典','全部'].includes(label(e)));
        if(!items.some(e=>label(e)==='单画师词典')||!items.some(e=>label(e)==='画风组词典'))return false;
        const item=items.find(e=>label(e)===desired);
        if(!item)return false;
        if(!item.classList.contains('active')&&item.getAttribute('aria-selected')!=='true')item.click();
        return true;
        """#,arguments:["desired":target]) as? Bool ?? false
        if switched {
            discardPageEvidence()
            try await Task.sleep(for:.milliseconds(260))
        }
        return switched
    }
}

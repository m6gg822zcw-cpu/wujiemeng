import SwiftUI
import WebKit
import Combine

@MainActor final class BrowserEngine: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    private var instance: WKWebView?
    @Published private(set) var requested = false
    var hasPage: Bool { instance?.url != nil }
    var webView: WKWebView {
        if let instance { return instance }
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        instance = view
        Diagnostics.shared.mark("创建法典视图")
        return view
    }
    private var generation = 0
    func cancelLoading() {
        generation &+= 1
        instance?.stopLoading()
        loading = false
    }
    func releasePage() {
        cancelLoading()
        instance?.navigationDelegate = nil
        instance?.uiDelegate = nil
        instance = nil
        requested = false
        pendingNavigation = nil
        extractedText = ""
        extractedURL = ""
        Diagnostics.shared.mark("释放法典视图")
    }
    func attach() { if !requested { requested = true } }
    @Published var url = ""
    @Published var title = "画师法典"
    @Published var loading = false
    @Published var error = ""
    private var weightsByTag: [String: Set<Double>] = [:]
    private var evidenceByTag: [String: String] = [:]
    private var extractedText = ""
    private var extractedURL = ""
    private var pendingNavigation: WKNavigation?
    private var reloadUsed = false

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        extractedURL = ""
        extractedText = ""
        Diagnostics.shared.mark("网页进程退出")
        if !reloadUsed, webView.url != nil, UIApplication.shared.applicationState == .active, webView.window != nil {
            reloadUsed = true
            pendingNavigation = webView.reload()
        } else {
            error = "法典网页进程已退出，请点击刷新"
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        extractedURL = ""
        loading = true
        error = ""
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        url = webView.url?.absoluteString ?? ""
        title = webView.title ?? "画师法典"
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        loading = false
        self.error = error.localizedDescription
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        loading = false
        self.error = error.localizedDescription
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let u = navigationAction.request.url, ["https", "about"].contains(u.scheme ?? "") else {
            decisionHandler(.cancel)
            error = "仅支持 HTTPS 网页"
            return
        }
        if DanAPI.isDan(navigationAction.request.url) {
            decisionHandler(.cancel)
            error="请从工作台的 D 站入口检索，样图需要先做质量检查"
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    func navigate(_ value: String,polls:Int=120) async throws {
        guard let u = URL(string: value), u.scheme == "https", u.host != nil,
              u.user == nil, u.password == nil else { throw StudioError("法典网址须为 HTTPS") }
        guard !DanAPI.isDan(u) else { throw StudioError("D 站请使用带质检的专用检索") }
        attach()
        generation &+= 1
        let epoch = generation
        Diagnostics.shared.mark("打开法典")
        loading = true
        error = ""
        extractedURL = ""
        reloadUsed = false
        pendingNavigation = webView.load(URLRequest(url: u))
        for _ in 0..<polls {
            try await Task.sleep(nanoseconds: 250_000_000)
            guard generation == epoch else { throw CancellationError() }
            if !loading {
                if !error.isEmpty { throw StudioError(error) }
                try await Task.sleep(nanoseconds: 500_000_000)
                return
            }
        }
        webView.stopLoading()
        loading = false
        throw StudioError("法典加载超时，可在法典页手动重试或处理验证")
    }

    private func javascript(_ body: String, arguments: [String: Any] = [:]) async throws -> Any? {
        try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .defaultClient)
    }

    func snapshot(query: String = "") async throws -> [String: Any] {
        guard hasPage else { throw StudioError("请先打开法典") }
        if webView.url?.host == "novelai.quicktagcloud.com" {
            for _ in 0..<24 {
                try Task.checkCancellation()
                let ready = try await javascript("return !!document.querySelector('article.card,#lightbox.is-open') || !!document.querySelector('#codexSelect option') && !document.querySelector('#codexBtnText')?.textContent.includes('加载中');")
                if ready as? Bool == true { break }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        let script = Self.snapshotScript
        guard var result = try await javascript(script, arguments:["searchTerm":String(query.prefix(100))]) as? [String: Any] else {
            throw StudioError("无法读取当前页面")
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

    func screenshot() async throws -> UIImage {
        try Task.checkCancellation()
        let bounds = webView.bounds
        guard webView.window != nil, !webView.isLoading, bounds.width >= 50, bounds.height >= 50,
              bounds.width.isFinite, bounds.height.isFinite else { throw StudioError("法典页面尚未就绪") }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        configuration.snapshotWidth = NSNumber(value: Double(min(480, bounds.width, 900 * bounds.width / bounds.height)))
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UIImage, Error>) in
            webView.takeSnapshot(with: configuration) { image, error in
                if let image { continuation.resume(returning: image) }
                else { continuation.resume(throwing: error ?? StudioError("网页截图失败，请打开法典页重试")) }
            }
        }
    }

    func click(_ id: String) async throws {
        let epoch = generation
        let result = try await javascript("""
        const el = document.querySelector('[data-wujie-id="' + id + '"]');
        if (!el) return false;
        el.scrollIntoView({block:'center'}); el.click(); return true;
        """, arguments: ["id": id])
        guard (result as? Bool) == true else { throw StudioError("页面元素已变化，请重新读取页面") }
        // Allow document and client-side navigations to settle; no credential or script bridge is exposed.
        try await Task.sleep(nanoseconds: 800_000_000)
        for _ in 0..<80 {
            guard generation == epoch else { throw CancellationError() }
            if !loading { break }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        if loading { throw StudioError("网页仍在加载，请重新读取") }
    }
    func fill(_ id: String, value: String) async throws {
        let epoch = generation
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
        try await Task.sleep(nanoseconds: 1_000_000_000)
        for _ in 0..<80 {
            guard generation == epoch else { throw CancellationError() }
            if !loading { break }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
    }
    func selectCodex(_ label: String) async throws {
        guard hasPage, webView.url?.host == "novelai.quicktagcloud.com" else { throw StudioError("此操作仅适用于 QuickTagCloud 的可见法典库") }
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
        extractedURL = ""
        try await Task.sleep(nanoseconds: 650_000_000)
    }

    func scroll(_ pixels: Int) async throws {
        _ = try await javascript("const box=document.querySelector('#lightbox.is-open #lightboxScroll'); (box||window).scrollBy(0,pixels); return true;", arguments: ["pixels": max(-3000, min(pixels, 3000))])
        try await Task.sleep(nanoseconds: 500_000_000)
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
          flush();
          if(part==='::'){if(numeric.length)numeric.pop();else groups.length=0;}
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
        return (node.textContent||'').trim().slice(0,8000);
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
        nodes.sort((a,b)=>Math.abs(a.getBoundingClientRect().top)-Math.abs(b.getBoundingClientRect().top));
        for(const card of nodes.slice(0,24)){
          const title=clean(card.querySelector('.card-title'));
          const prompt=clean(card.querySelector('.card-tags')).slice(0,900);
          const btn=card.querySelector('.card-detail-btn')||card.querySelector('.zoom-btn');
          const id=btn?mark(btn,'查看详情 '+title):'';
          const r=card.getBoundingClientRect();
          cards.push({title:title.slice(0,130),prompt,detailID:id,onScreen:r.bottom>0 && r.top<innerHeight && r.right>0 && r.left<innerWidth});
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
    let image:UIImage
}

struct AtlasScan {
    var leads=[ArtistLead]()
    var frames=[AtlasFrame]()
    var count=0
    var screens=0
}

extension BrowserEngine {
    // Start each topic from its own empty scroll position, including nested scrollers.
    private func advanceAtlas(_ index:Int,total:Int) async throws -> Bool {
        let moved=try await javascript("""
        const cards=Array.from(document.querySelectorAll('article.card')).filter(c=>c.getBoundingClientRect().height>0);
        if(!cards.length)return false;
        let box=cards[0].parentElement;
        while(box && box!==document.body && !(box.scrollHeight>box.clientHeight+2 && /auto|scroll/.test(getComputedStyle(box).overflowY))) box=box.parentElement;
        if(!box || box===document.body)box=document.scrollingElement;
        if(!box)return false;
        const before=box.scrollTop, max=Math.max(0,box.scrollHeight-box.clientHeight);
        if(index===0) {
          box.scrollTo({top:0,behavior:'instant'});
          return true;
        }
        if(before>=max-2) {
          const next=document.querySelector('a[rel="next"],button[aria-label="下一页"],button[aria-label="Next page"],.pagination button.next');
          if(!next||next.disabled||next.getAttribute('aria-disabled')==='true')return false;
          if(next.href && new URL(next.href,location.href).origin!==location.origin)return false;
          next.click();
          return true;
        }
        const delta=Math.max(1,box.clientHeight*.92);
        const dest=Math.max(before+delta,max*index/Math.max(1,total-1));
        box.scrollTo({top:Math.min(max,dest),behavior:'instant'});
        return true;
        """,arguments:["index":index,"total":total])
        return moved as? Bool == true
    }

    func scanAtlas(_ source:ArtistSource,topics:[PaintTerm],model:String,views:Int,images:Bool) async throws -> AtlasScan {
        var scan=AtlasScan()
        guard source.id=="quicktag", webView.url?.host=="novelai.quicktagcloud.com" else { throw StudioError("法典页面不可用") }
        let page=try await snapshot()
        let book=ArtistPool.preferredBook(page["books"] as? [String] ?? [],model:model)
        if let book,book != page["book"] as? String { try await selectCodex(book) }
        var keys=Set<String>()
        var streams=[[ArtistLead]]()
        for t in topics {
            try Task.checkCancellation()
            let ok=try await javascript("""
            if(location.hostname!=='novelai.quicktagcloud.com')return false;
            const e=document.querySelector('#search');
            if(!(e instanceof HTMLInputElement)||!['text','search'].includes(e.type))return false;
            Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set.call(e,term);
            for(const event of ['input','change'])e.dispatchEvent(new Event(event,{bubbles:true}));
            return true;
            """,arguments:["term":t.search])
            guard ok as? Bool==true else { throw StudioError("法典搜索框暂不可读") }
            try await Task.sleep(nanoseconds:700_000_000)
            var seen=Set<String>(),seenViews=Set<String>(),lane=[ArtistLead]()
            for i in 0..<views {
                try Task.checkCancellation()
                let advanced=try await advanceAtlas(i,total:views)
                if !advanced && i>0 { break }
                try await Task.sleep(nanoseconds:i==0 ? 200_000_000:600_000_000)
                guard webView.url?.host=="novelai.quicktagcloud.com" else { throw StudioError("法典已跳转") }
                let data=try await snapshot()
                let label=data["book"] as? String ?? ""
                if let book,!label.contains(book) { break }
                let cards=data["cards"] as? [[String:Any]] ?? []
                let visible=cards.filter { $0["onScreen"] as? Bool==true }
                let signature=visible.map { ($0["title"] as? String ?? "")+"|"+($0["prompt"] as? String ?? "") }.joined(separator:"\n")
                if !signature.isEmpty && !seenViews.insert(signature).inserted { break }
                scan.screens+=1
                for card in cards {
                    let title=card["title"] as? String ?? ""
                    let prompt=card["prompt"] as? String ?? ""
                    guard seen.insert(title+"\n"+prompt).inserted else { continue }
                    scan.count+=1
                    guard t.matches(title+" "+prompt) else { continue }
                    let detail=(book==nil ? "待核对底模 · ":"")+label+" · "+title+" · "+t.search
                    for tag in ArtistLead.positive(prompt).prefix(8) {
                        if let lead=ArtistLead(tag,channel:.atlas,source:source.url,focus:t.label,evidence:detail) {
                            lane.append(lead)
                        }
                    }
                }
                if images,!visible.isEmpty,let shot=try? await screenshot(),QualityCheck.scan(shot,minimum:200).passed {
                    let titles=visible.prefix(5).compactMap { $0["title"] as? String }.joined(separator:"、")
                    let caption=t.label+" · 第 \(i+1) 屏 · "+String(titles.prefix(90))
                    scan.frames.append(AtlasFrame(label:caption,image:shot))
                }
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
              q.range(of:#"(?i)(?:\b(?:bearer|password|authorization|token|secret|api[ _-]?key)\b|sk[-_]|[a-z0-9_-]{30,}|[0-9]{8,}|密钥|口令|密码|https?[\s.]|www\.|\.[a-z]{2,}\b)"#,options:.regularExpression)==nil else { return nil }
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
}

struct ResearchPage {
    let url:URL
    let text:String
}

@MainActor protocol ResearchLoading {
    func results(_ query:String,engine:ResearchProvider) async throws -> [ResearchHit]
    func results(_ query:String,engine:ResearchProvider,page:Int) async throws -> [ResearchHit]
    func read(_ url:URL) async throws -> ResearchPage
}

extension ResearchLoading {
    func results(_ query:String,engine:ResearchProvider,page:Int) async throws -> [ResearchHit] {
        if page==1 { return try await results(query,engine:engine) }
        return []
    }
}

@MainActor final class PublicReader:NSObject,ResearchLoading,WKNavigationDelegate {
    private var loaded=false
    private var failed=false
    private var engineDomain:String?
    private lazy var web:WKWebView = {
        let c=WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.defaultWebpagePreferences.allowsContentJavaScript=false
        c.preferences.javaScriptCanOpenWindowsAutomatically=false
        let w=WKWebView(frame:CGRect(x:0,y:0,width:1024,height:760),configuration:c)
        w.navigationDelegate=self
        return w
    }()
    private var active:WKNavigation?
    private func canRead(_ url:URL)->Bool {
        guard PublicDiscovery.allowed(url),let h=url.host?.lowercased() else { return false }
        guard let domain=engineDomain else { return true }
        return h==domain || h.hasSuffix("."+domain)
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        guard action.targetFrame?.isMainFrame==true,action.request.httpMethod=="GET",
              let u=action.request.url,canRead(u) else {
            if action.targetFrame?.isMainFrame==true { failed=true }
            decisionHandler(.cancel);return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,decidePolicyFor response:WKNavigationResponse,decisionHandler:@escaping (WKNavigationResponsePolicy)->Void) {
        guard let r=response.response as? HTTPURLResponse,let u=r.url,canRead(u),(200...299).contains(r.statusCode),
              r.expectedContentLength<4_000_000,
              ["text/html","text/plain","text/markdown","application/xhtml+xml"].contains(r.mimeType ?? "") else {
            if response.isForMainFrame { failed=true }
            decisionHandler(.cancel);return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
        if active===navigation { loaded=true }
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) {
        if active===navigation { failed=true }
    }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) {
        if active===navigation { failed=true }
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) { failed=true }
    private func load(_ url:URL,domain:String?) async throws -> URL {
        try Task.checkCancellation()
        engineDomain=domain
        guard canRead(url) else { throw StudioError("仅支持公开 HTTPS 页面") }
        loaded=false;failed=false
        active=web.load(URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:7))
        defer { active=nil;web.stopLoading() }
        for _ in 0..<75 {
            try await Task.sleep(nanoseconds:100_000_000)
            if failed { break }
            if loaded,let current=web.url,canRead(current) { return current }
        }
        throw StudioError("公开网页超时或无法读取")
    }
    func results(_ query:String,engine:ResearchProvider) async throws -> [ResearchHit] {
        try await results(query,engine:engine,page:1)
    }
    func results(_ query:String,engine:ResearchProvider,page:Int) async throws -> [ResearchHit] {
        guard let url=engine.url(query,page:page) else { return [] }
        _=try await load(url,domain:engine == .duck ? "duckduckgo.com":"bing.com")
        let raw=try await web.callAsyncJavaScript(PublicDiscovery.resultsJS,arguments:[:],in:nil,contentWorld:.defaultClient)
        return PublicDiscovery.hits(raw as? [[String:String]] ?? [],engine:engine)
    }
    func read(_ url:URL) async throws -> ResearchPage {
        let source=try await load(url,domain:nil)
        let body=try await web.callAsyncJavaScript("return (document.body?.innerText||'').slice(0,48000);",arguments:[:],in:nil,contentWorld:.defaultClient)
        guard let text=body as? String, !text.isEmpty,web.url==source else { throw StudioError("网页正文不可读") }
        return ResearchPage(url:source,text:text)
    }
}

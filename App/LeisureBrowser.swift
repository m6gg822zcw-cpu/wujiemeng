import SwiftUI
import WebKit
import Combine

enum WebSearch:String,CaseIterable {
    case bing="必应", baidu="百度", google="Google", duck="DuckDuckGo"
    static func allowed(_ url:URL)->Bool {
        url.scheme?.lowercased()=="https" && !(url.host ?? "").isEmpty && url.user==nil && url.password==nil
    }
    func destination(_ input:String)->URL? {
        let text=input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty,text.count<=4096 else { return nil }
        if !text.contains(where:{$0.isWhitespace}) {
            let host=text.prefix(while:{!"/?#".contains($0)})
            if host.contains(".") && !host.contains("@") && !text.contains("://") && !host.contains(":") {
                guard let url=URL(string:"https://"+text),Self.allowed(url) else { return nil }
                return url
            }
            if host.contains("@") { return nil }
        }
        if let scheme=URLComponents(string:text)?.scheme,!scheme.isEmpty {
            guard let url=URL(string:text),Self.allowed(url) else { return nil }
            return url
        }
        let base:String
        switch self {
        case .bing:base="https://www.bing.com/search"
        case .baidu:base="https://www.baidu.com/s"
        case .google:base="https://www.google.com/search"
        case .duck:base="https://duckduckgo.com/"
        }
        var parts=URLComponents(string:base)
        parts?.queryItems=[URLQueryItem(name:self == .baidu ? "wd":"q",value:text)]
        let encoded=parts?.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        parts?.percentEncodedQuery=encoded
        return parts?.url
    }
}

// This page has no agent bridge, model tools, source registry or credential store.
@MainActor final class LeisureBrowser:NSObject,ObservableObject,WKNavigationDelegate,WKUIDelegate {
    @Published var input=""
    @Published var engine=WebSearch.bing
    @Published var home=true
    @Published var loading=false
    @Published var previous=false
    @Published var next=false
    @Published var location=""
    @Published var error=""
    private var page:WKWebView?
    var hasPage:Bool { page != nil }
    var webView:WKWebView {
        if let page { return page }
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback=true
        config.preferences.javaScriptCanOpenWindowsAutomatically=false
        let web=WKWebView(frame:.zero,configuration:config)
        web.navigationDelegate=self
        web.uiDelegate=self
        web.allowsBackForwardNavigationGestures=true
        page=web
        return web
    }
    func open(_ value:String) {
        guard let url=engine.destination(value) else { error="请输入搜索词或 HTTPS 网址"; return }
        error=""
        home=false
        input=url.absoluteString
        webView.load(URLRequest(url:url))
    }
    func endSession() {
        page?.stopLoading()
        page?.navigationDelegate=nil
        page?.uiDelegate=nil
        page=nil
        home=true
        previous=false
        next=false
        loading=false
        input=""
        location=""
        error=""
    }
    func showHome() {
        page?.stopLoading()
        page?.pauseAllMediaPlayback(completionHandler:nil)
        home=true
        loading=false
        input=""
        error=""
    }
    func resume() {
        input=location
        home=false
    }
    func refresh() {
        if loading { page?.stopLoading(); loading=false }
        else if page?.url != nil { page?.reload() }
        else { open(input) }
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,
                 decisionHandler:@escaping (WKNavigationActionPolicy)->Void) {
        guard let url=action.request.url,WebSearch.allowed(url) || (url.absoluteString=="about:blank" && action.targetFrame?.isMainFrame==false) else {
            decisionHandler(.cancel)
            if action.targetFrame?.isMainFrame==true { error="仅支持 HTTPS 网页" }
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView:WKWebView,createWebViewWith configuration:WKWebViewConfiguration,
                 for action:WKNavigationAction,windowFeatures:WKWindowFeatures)->WKWebView? {
        if action.targetFrame==nil,let url=action.request.url,WebSearch.allowed(url) { webView.load(action.request) }
        return nil
    }
    func webView(_ webView:WKWebView,didStartProvisionalNavigation navigation:WKNavigation!) {
        loading=true
        error=""
    }
    func webView(_ webView:WKWebView,didCommit navigation:WKNavigation!) {
        location=webView.url?.absoluteString ?? ""
        previous=webView.canGoBack
        next=webView.canGoForward
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) {
        loading=false
        self.webView(webView,didCommit:navigation)
    }
    private func failure(_ issue:Error) {
        guard (issue as NSError).code != NSURLErrorCancelled else { return }
        loading=false
        error=issue.localizedDescription
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { failure(error) }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { failure(error) }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) {
        loading=false
        error="网页进程已退出，可点刷新重新载入。"
    }
    func pauseMedia() { page?.pauseAllMediaPlayback(completionHandler:nil) }
}

private struct LeisurePage:UIViewRepresentable {
    let web:WKWebView
    func makeUIView(context:Context)->WKWebView { web }
    func updateUIView(_ uiView:WKWebView,context:Context) {}
}

struct LeisurePane:View {
    @ObservedObject var session:LeisureBrowser
    @FocusState private var editing:Bool
    @State private var clearing=false
    private func go() { editing=false; session.open(session.input) }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Menu {
                    Picker("搜索引擎",selection:$session.engine) {
                        ForEach(WebSearch.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }
                } label:{ Image(systemName:"magnifyingglass.circle.fill").font(.title2) }
                .accessibilityLabel("切换搜索引擎")
                TextField("搜索或输入网址",text:$session.input)
                    .focused($editing).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.webSearch).submitLabel(.go).onSubmit(go)
                    .accessibilityIdentifier("leisure-address")
                if editing && !session.input.isEmpty {
                    Button { session.input="" } label:{ Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel("清空地址")
                }
                Button(action:go) { Image(systemName:"arrow.right.circle.fill").font(.title2) }.accessibilityLabel("前往")
            }.padding(10).background(Theme.panel,in:Capsule()).padding(.horizontal,12).padding(.vertical,6)
            if !session.error.isEmpty {
                Text(session.error).font(.footnote).foregroundStyle(.orange).padding(6)
            }
            if session.home {
                ScrollView {
                    VStack(spacing:18) {
                        Image(systemName:"safari").font(.system(size:54,weight:.light)).foregroundStyle(Theme.action)
                        Text("随心浏览").font(.title2.bold())
                        Text("使用 "+session.engine.rawValue+" 搜索 · 与模型查法典的页面相互独立")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if !session.location.isEmpty {
                            Button { session.resume() } label:{ Label("返回上次网页",systemImage:"clock.arrow.circlepath") }
                        }
                        LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12) {
                            shortcut("哔哩哔哩","play.tv","https://m.bilibili.com")
                            shortcut("豆瓣","film","https://m.douban.com")
                            shortcut("维基百科","book","https://zh.wikipedia.org")
                            shortcut("知乎","bubble.left.and.text.bubble.right","https://www.zhihu.com")
                        }
                        Text("切换应用内页面会保留网页。清除会话后，此页的浏览记录和登录状态会一并清除。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.horizontal,20).padding(.top,32)
                }.scrollDismissesKeyboard(.immediately).frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                if session.loading { ProgressView().controlSize(.small).padding(3) }
                LeisurePage(web:session.webView).frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            HStack {
                Button { session.webView.goBack() } label:{ Image(systemName:"chevron.left") }
                    .disabled(session.home || !session.previous).accessibilityLabel("后退")
                Spacer()
                Button { session.webView.goForward() } label:{ Image(systemName:"chevron.right") }
                    .disabled(session.home || !session.next).accessibilityLabel("前进")
                Spacer()
                Button { editing=false;session.showHome() } label:{ Image(systemName:"house") }.accessibilityLabel("浏览首页")
                Spacer()
                Button { session.refresh() } label:{ Image(systemName:session.loading ? "xmark":"arrow.clockwise") }
                    .disabled(session.home).accessibilityLabel(session.loading ? "停止加载":"刷新")
                Spacer()
                Button { clearing=true } label:{ Image(systemName:"trash") }.disabled(!session.hasPage).accessibilityLabel("清除会话")
            }.font(.title3).buttonStyle(.borderless).padding(.horizontal,24).frame(height:44)
        }
        .onChange(of:session.location) { _,url in if !editing && !session.home { session.input=url } }
        .onDisappear { session.pauseMedia() }
        .confirmationDialog("关闭浏览页并清除本次登录状态？",isPresented:$clearing,titleVisibility:.visible) {
            Button("清除浏览会话",role:.destructive) { session.endSession() }
        }
    }
    private func shortcut(_ name:String,_ icon:String,_ url:String)->some View {
        Button { editing=false;session.open(url) } label:{
            Label(name,systemImage:icon).font(.subheadline.weight(.medium)).frame(maxWidth:.infinity,minHeight:56)
                .background(Theme.panel,in:RoundedRectangle(cornerRadius:14))
        }
    }
}

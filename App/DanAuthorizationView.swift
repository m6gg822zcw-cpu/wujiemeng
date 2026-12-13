import SwiftUI
import SafariServices

// Use the system browser for passwords and two-factor checks. This controller
// does not inject JavaScript, inspect pages, or export browser session data.
private struct DanOfficialPage:UIViewControllerRepresentable {
    let url:URL
    func makeUIViewController(context:Context) -> SFSafariViewController {
        let controller=SFSafariViewController(url:url)
        controller.dismissButtonStyle = .done
        return controller
    }
    func updateUIViewController(_ controller:SFSafariViewController,context:Context) {}
}
private enum DanPage:String,Identifiable {
    case login,create,manage,profile,webSearch
    var id:String { rawValue }
    var url:URL {
        switch self {
        case .login: return DanGrant.login
        case .create: return DanGrant.create
        case .manage: return DanGrant.manage
        case .profile: return DanGrant.profile
        case .webSearch: return DanGrant.webSearch
        }
    }
}

struct DanAuthorizationView:View {
    @ObservedObject var store:StudioStore
    @AppStorage(DanGrant.autoSlot) private var autoID=""
    @State private var page:DanPage?
    @State private var bound:UUID?
    @State private var account=""
    @State private var username=""
    @State private var key=""
    @State private var status=""
    @State private var diagnostic=""
    @State private var issue:DanAccessIssue?
    @State private var confirmPhoto=false
    @State private var photoRevision:UUID?
    private var bindingNew:Bool { bound==nil || editing }
    private var checkName:String { bindingNew ? username : account }
    @State private var editing=false
    @State private var confirmRemove=false
    @State private var work:Task<Void,Never>?
    @State private var ticket=UUID()
    private var blocked:Bool { store.busy || work != nil }
    var body:some View {
        Form {
            Section {
                Label(bound==nil ? "尚未授权" : "已绑定 · "+account,
                      systemImage:bound==nil ? "person.crop.circle" : "checkmark.shield.fill")
                    .foregroundStyle(bound==nil ? Color.secondary : Color.teal)
                    .font(.headline).privacySensitive()
                if bound != nil {
                    Button("重新验证授权") { verify(new:false) }
                    Button(editing ? "取消更换" : "更换账号或密钥") {
                        clearDiagnosis()
                        editing.toggle()
                        username=editing ? account : ""
                        key=""
                        status=""
                    }
                }
                if work != nil { ProgressView("正在连接 D 站…") }
                if !status.isEmpty { Text(status).font(.footnote) }
                if let issue {
                    Text(issue.message).font(.footnote).foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
                if !diagnostic.isEmpty { Text(diagnostic).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("Danbooru · IQDB 同图检索") }
            if issue != nil { recovery }
            if bindingNew { setup }
            if let bound { searchSection(bound) }
            if issue==nil {
                Section("账号与访问检查") {
                    checkButtons
                }
            }
            Section {
                Button("到 D 站管理或撤销密钥") { page = .manage }
                if bound != nil {
                    Button("解除本机授权",role:.destructive) { confirmRemove=true }
                }
                Text("本机解绑会清除保存的密钥并关闭自动查图。要让密钥在其他设备也失效，请在 D 站官网撤销。网页登录状态由官网单独管理。")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("授权管理") }
        }
        .navigationTitle("D 站登录与授权").navigationBarTitleDisplayMode(.inline)
        .disabled(blocked)
        .onAppear { reload() }
        .onDisappear {
            ticket=UUID()
            work?.cancel()
            work=nil
            if page==nil { key="" }
        }
        .onChange(of:username) { _,_ in
            diagnostic=""
            if bindingNew { issue=nil }
        }
        .sheet(item:$page) { item in DanOfficialPage(url:item.url).ignoresSafeArea() }
        .confirmationDialog("清除这台手机的 D 站授权？",isPresented:$confirmRemove,titleVisibility:.visible) {
            Button("解除本机授权",role:.destructive) {
                do {
                    try DanGrant.remove()
                    clearDiagnosis()
                    autoID=""
                    store.danTrace=nil
                    username=""
                    key=""
                    editing=false
                    reload()
                    status="本机已解绑，自动查图已关闭。"
                } catch { status="本机密钥删除失败，请解锁手机后重试。" }
            }
            Button("取消",role:.cancel) {}
        }
    }
    private func clearDiagnosis() {
        issue=nil
        diagnostic=""
        status=""
    }
    @ViewBuilder private var checkButtons:some View {
        if !checkName.isEmpty {
            Button("检查公开账号等级") { inspectAccount() }
            Text("仅向 D 站查询该用户名的公开状态，不发密钥和图片。通过此项不代表已授权。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Button("查看官网账号状态") { page = .profile }
        Button("检查密钥权限和 IP 限制") { page = .manage }
        Button("打开 D 站网页搜图") { page = .webSearch }
        Text("网页搜图需要在官网手动选图，App 不会自动上传或读取网页登录信息。")
            .font(.footnote).foregroundStyle(.secondary)
    }
    @ViewBuilder private var recovery:some View {
        Section("排查授权问题") {
            checkButtons
            Button("修正后重新验证") { verify(new:bindingNew) }
                .disabled(bindingNew && (username.isEmpty || key.isEmpty))
            if bindingNew,store.settings.dOptions.enabled,store.reference != nil,
               issue == .denied || issue == .integrity {
                Button("用当前参考图验证并查出处") {
                    photoRevision=store.referenceRevision
                    confirmPhoto=true
                }.disabled(key.isEmpty || username.isEmpty)
                .confirmationDialog("允许将当前主参考图的缩略图发往 D 站？",isPresented:$confirmPhoto,titleVisibility:.visible) {
                    Button("发送缩略图并验证") {
                        guard photoRevision==store.referenceRevision,let photo=store.reference else {
                            status="参考图已变化，请重新确认。"
                            return
                        }
                        verify(new:true,photo:photo)
                    }
                    Button("取消",role:.cancel) {}
                } message: {
                    Text("发送最长边 512 像素的 JPEG 进行一次实际搜图。只有请求成功才保存授权，不会开启自动查图。")
                }
            }
        }
    }
    private func inspectAccount() {
        guard !blocked else { return }
        let tag=UUID(), name=checkName
        ticket=tag
        diagnostic=""
        work=Task { @MainActor in
            defer { if ticket==tag { work=nil } }
            do {
                let result=try await DanIQDB.shared.checkPublicName(name)
                guard !Task.isCancelled,ticket==tag,checkName==name else { return }
                diagnostic=result.message
            } catch {
                guard !Task.isCancelled,ticket==tag,checkName==name else { return }
                diagnostic=(error as? DanAccessIssue)?.message ?? (error as? StudioError)?.message ?? DanAccessIssue.unavailable.message
            }
        }
    }
    @ViewBuilder private var setup:some View {
        Section {
            Button { page = .login } label: {
                Label("登录 D 站并创建专用密钥",systemImage:"safari")
            }
            Button("已登录，直接创建密钥") { page = .create }
            Text("在官网展开 iqdb_queries，勾选 create（iqdb_queries:create）。只选 show 或 Read-only 不能上传查图，权限留空会授予全部权限。复制新密钥后点“完成”。已有密钥可直接编辑权限。")
                .font(.footnote).foregroundStyle(.secondary)
        } header: { Text("第一步 · 官方网站授权") }
        Section {
            TextField("D 站用户名（非邮箱）",text:$username)
                .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            HStack {
                SecureField("粘贴 API Key",text:$key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                Text(key.isEmpty ? "未填写" : "已填写").font(.caption).foregroundStyle(.secondary)
            }
            Button("验证并保存到本机") { verify(new:true) }
                .accessibilityIdentifier("danVerifyKey")
                .disabled(username.isEmpty || key.isEmpty)
            Text("普通验证不会上传图片。请粘贴官网创建时显示的完整密钥，不填密码或验证码。密钥只存本机钥匙串，仅发送到 D 站同图接口。")
                .font(.footnote).foregroundStyle(.secondary)
        } header: { Text("第二步 · 绑定到无间梦境") }
    }
    @ViewBuilder private func searchSection(_ id:UUID) -> some View {
        Section {
            if !store.settings.dOptions.enabled {
                Text("请先在“画质与来源”开启“允许模型检索 Danbooru”。").foregroundStyle(.orange)
            }
            if let photo=store.reference {
                Button { lookup(photo,id:id) } label: {
                    Label("用当前参考图查出处",systemImage:"magnifyingglass")
                }.disabled(!store.settings.dOptions.enabled)
            } else {
                Text("在工坊选择主参考图后，可在这里手动查出处。").foregroundStyle(.secondary)
            }
            Toggle("独立反推时自动查同图",isOn:Binding(get:{ autoID==id.uuidString },set:{ on in
                autoID=on ? id.uuidString : ""
            })).disabled(!store.settings.dOptions.enabled && autoID != id.uuidString)
            Text("手动查图或启用自动查图后，手机会把主参考图重绘成最长边 512 像素的 JPEG 发给 D 站。自动模式会将通过筛选的画师线索交给模型核验。请只使用允许上传的图片。")
                .font(.footnote).foregroundStyle(.secondary)
            if let trace=store.danTrace,trace.usable(id:id,revision:store.referenceRevision,options:store.settings.dOptions) {
                Text(trace.summary).font(.subheadline)
                ForEach(trace.matches) { row in
                    if let url=URL(string:row.link) {
                        Link(destination:url) {
                            VStack(alignment:.leading,spacing:4) {
                                Label(row.artist,systemImage:"arrow.up.right.square")
                                Text("D 站 #\(row.id) · 同图分 \(Int(row.score))/100")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        } header: { Text("同图查找") }
    }
    private func reload() {
        let loaded=DanGrant.current()
        bound=loaded?.id
        account=loaded?.username ?? ""
    }
    private func verify(new:Bool,photo:UIImage?=nil) {
        guard !blocked else { return }
        clearDiagnosis()
        let pending:DanGrant
        do {
            if new { pending=try DanGrant(username:username,token:key) }
            else if let saved=DanGrant.current(),saved.id==bound { pending=saved }
            else { reload();status="无法读取本机授权。";return }
        } catch { status=error.localizedDescription; return }
        let tag=UUID()
        ticket=tag
        work=Task { @MainActor in
            defer { if ticket==tag { work=nil } }
            do {
                let revision=store.referenceRevision
                let options=store.settings.dOptions
                var preview:Data?
                if let photo {
                    guard new,options.enabled,photo===store.reference else { throw CancellationError() }
                    try await QualityCheck.validate([photo])
                    try Task.checkCancellation()
                    guard tag==ticket,revision==store.referenceRevision,options==store.settings.dOptions else { return }
                    preview=try DanTrace.thumbnail(photo)
                }
                let hits=try await DanIQDB.shared.query(pending,thumbnail:preview)
                try Task.checkCancellation()
                guard tag==ticket,!store.busy else { return }
                if new {
                    try pending.save()
                    store.danTrace=nil
                    autoID=""
                    key=""
                    username=""
                    editing=false
                    reload()
                }
                status=new ? "已验证并保存。可手动查图或开启自动查图。" : "当前授权可用。"
                if let preview,let original=UIImage(data:preview),revision==store.referenceRevision,
                   options==store.settings.dOptions {
                    do {
                        let matches=try await DanTrace.verify(hits,original:original,options:options,transport:PublicDanTransport.shared)
                        guard tag==ticket,revision==store.referenceRevision,options==store.settings.dOptions,
                              DanGrant.current()?.id==pending.id else { return }
                        store.danTrace=DanTrace(account:pending.id,revision:revision,options:options,matches:matches)
                        status="已通过实际搜图并保存授权，自动查图仍关闭。"
                    } catch {
                        if tag==ticket { status="已保存授权，暂时无法核验样图。可稍后手动查图。" }
                    }
                }
            } catch {
                guard tag==ticket,!Task.isCancelled else { return }
                if let access=error as? DanAccessIssue {
                    issue=access
                } else { status=(error as? StudioError)?.message ?? "验证未完成，请重试。" }
            }
        }
    }
    private func lookup(_ photo:UIImage,id:UUID) {
        guard !blocked,let grant=DanGrant.current(),grant.id==id else { reload();return }
        let tag=UUID()
        ticket=tag
        clearDiagnosis()
        work=Task { @MainActor in
            defer { if ticket==tag { work=nil } }
            do {
                _=try await store.traceReference(photo,account:grant,options:store.settings.dOptions,automatic:false)
            } catch {
                guard tag==ticket,!Task.isCancelled else { return }
                if let access=error as? DanAccessIssue {
                    issue=access
                } else { status=(error as? StudioError)?.message ?? "查图未完成，请重试。" }
            }
        }
    }
}

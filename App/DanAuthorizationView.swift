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
    case login,create,manage
    var id:String { rawValue }
    var url:URL {
        switch self {
        case .login: return DanGrant.login
        case .create: return DanGrant.create
        case .manage: return DanGrant.manage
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
                        editing.toggle()
                        username=editing ? account : ""
                        key=""
                        status=""
                    }
                }
                if work != nil { ProgressView("正在连接 D 站…") }
                if !status.isEmpty { Text(status).font(.footnote) }
            } header: { Text("Danbooru · IQDB 同图检索") }
            if bound==nil || editing { setup }
            if let bound { searchSection(bound) }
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
            key=""
        }
        .sheet(item:$page) { item in DanOfficialPage(url:item.url).ignoresSafeArea() }
        .confirmationDialog("清除这台手机的 D 站授权？",isPresented:$confirmRemove,titleVisibility:.visible) {
            Button("解除本机授权",role:.destructive) {
                do {
                    try DanGrant.remove()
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
    @ViewBuilder private var setup:some View {
        Section {
            Button { page = .login } label: {
                Label("登录 D 站并创建专用密钥",systemImage:"safari")
            }
            Button("已登录，直接创建密钥") { page = .create }
            Text("在 danbooru.donmai.us 完成登录和验证。只勾选 iqdb_queries:create，权限留空会授予全部权限。创建后复制完整密钥，点“完成”回到这里。已有专用密钥可直接填写。")
                .font(.footnote).foregroundStyle(.secondary)
        } header: { Text("第一步 · 官方网站授权") }
        Section {
            TextField("D 站用户名（非邮箱）",text:$username)
                .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            SecureField("粘贴 API Key",text:$key)
                .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            Button("验证并保存到本机") { verify(new:true) }
                .disabled(username.isEmpty || key.isEmpty)
            Text("验证不上传图片。密钥只保存在本机钥匙串，只向 D 站同图接口发送。不要将密码或验证码填到这里。")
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
    private func verify(new:Bool) {
        guard !blocked else { return }
        let pending:DanGrant
        do {
            if new { pending=try DanGrant(username:username,token:key) }
            else if let saved=DanGrant.current(),saved.id==bound { pending=saved }
            else { reload();status="无法读取本机授权。";return }
        } catch { status=error.localizedDescription; return }
        let tag=UUID()
        ticket=tag
        status=""
        work=Task { @MainActor in
            defer { if ticket==tag { work=nil } }
            do {
                _=try await DanIQDB.shared.query(pending)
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
            } catch {
                guard tag==ticket,!Task.isCancelled else { return }
                status=(error as? StudioError)?.message ?? "验证未完成，请重试。"
            }
        }
    }
    private func lookup(_ photo:UIImage,id:UUID) {
        guard !blocked,let grant=DanGrant.current(),grant.id==id else { reload();return }
        let tag=UUID()
        ticket=tag
        status=""
        work=Task { @MainActor in
            defer { if ticket==tag { work=nil } }
            do {
                _=try await store.traceReference(photo,account:grant,options:store.settings.dOptions,automatic:false)
            } catch {
                guard tag==ticket,!Task.isCancelled else { return }
                status=(error as? StudioError)?.message ?? "查图未完成，请重试。"
            }
        }
    }
}

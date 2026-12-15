import Foundation
import SwiftUI

struct ReviewProfile: Codable, Identifiable, Equatable {
    var id = UUID()
    var model = ""
    var base = ""
    var sendImage = true
    var outputLimit:Int?
    var credentialBase: String?
    var account: String { "reviewer." + id.uuidString + "|" + (base.isEmpty ? (credentialBase ?? "") : base) }

    func connection(primary: Settings, primaryKey: String, override: String) throws -> (Settings, String) {
        var s = primary
        s.model = model
        if let outputLimit { s.maxTokens=outputLimit }
        s.apiBase = base.isEmpty ? primary.apiBase : base
        let endpoint = try APIURL.endpoint(s.apiBase, path: "models")
        let sharesEndpoint = endpoint == (try? APIURL.endpoint(primary.apiBase, path: "models"))
        let key = !override.isEmpty ? override : (sharesEndpoint ? primaryKey : "")
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StudioError("请填写该辅助接口的 API Key") }
        return (s, key)
    }
    func storedKey(primaryBase: String, read: (String) -> String) -> String {
        if base.isEmpty && credentialBase != primaryBase { return "" }
        return read(account)
    }
}

struct ReviewerSettings: View {
    @ObservedObject var store: StudioStore
    let primaryKey: String
    @State private var editing: ReviewProfile?
    private var profiles: [ReviewProfile] { store.settings.reviewers ?? [] }

    var body: some View {
        List {
            ForEach(profiles) { profile in
                Button { editing = profile } label: {
                    VStack(alignment: .leading) {
                        Text(profile.model)
                        Text(profile.base.isEmpty ? "使用主模型连接" : profile.base)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.onDelete { offsets in
                var kept = profiles
                for i in offsets { try? Keychain.write(kept[i].account, value: "") }
                kept.remove(atOffsets: offsets)
                store.settings.reviewers = kept
            }
            Button("添加协作模型") { editing = ReviewProfile() }
        }.navigationTitle("协作模型")
        .sheet(item: $editing) { profile in
            ReviewerEditor(store: store, original: profile, primaryKey: primaryKey)
        }
    }
}

struct ReviewerEditor: View {
    let visualOnly: Bool
    @ObservedObject var store: StudioStore
    let primaryKey: String
    let original: ReviewProfile
    @State private var draft: ReviewProfile
    @State private var key: String
    @State private var error = ""
    @State private var models: [String] = []
    @State private var loading = false
    @State private var loadedKey: String?
    @Environment(\.dismiss) private var dismiss

    init(store: StudioStore, original: ReviewProfile, primaryKey: String, visualOnly: Bool = false) {
        self.visualOnly=visualOnly
        self.primaryKey = primaryKey
        self.store = store
        self.original = original
        _draft = State(initialValue: original)
        let saved = original.storedKey(primaryBase: store.settings.apiBase, read: Keychain.read)
        _key = State(initialValue: saved)
        _loadedKey = State(initialValue: saved.isEmpty ? nil : saved)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("辅助接口") {
                    TextField("API 地址，留空使用主地址", text: $draft.base).keyboardType(.URL)
                        .onChange(of: draft.base) { _, _ in
                            if let loadedKey, key == loadedKey { key = "" }
                            loadedKey = nil
                            models = []
                            error = ""
                        }
                    SecureField("辅助模型 API Key", text: $key)
                        .accessibilityIdentifier("reviewerKey")
                        .onChange(of: key) { _, _ in models = []; error = "" }
                    Text("地址相同时，留空可共用主 Key；填写后优先使用辅助 Key。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(loading ? "正在连接…" : "连接并读取模型列表") { Task { await fetchModels() } }
                        .accessibilityIdentifier("reviewerFetchModels")
                }.disabled(loading)
                Section("模型") {
                    if !models.isEmpty {
                        Picker("从列表选择", selection: $draft.model) {
                            if !models.contains(draft.model) { Text(draft.model.isEmpty ? "请选择模型" : draft.model).tag(draft.model) }
                            ForEach(models, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    TextField("手动输入模型 ID", text: $draft.model)
                }
                Section("最大输出 Token") {
                    Toggle("跟随主模型",isOn:Binding(get:{draft.outputLimit==nil},set:{ draft.outputLimit=$0 ? nil:0 }))
                    if draft.outputLimit != nil {
                        OutputLimit(value:Binding(get:{draft.outputLimit ?? 0},set:{draft.outputLimit=$0}))
                    }
                }
                if visualOnly {
                    Text("启用副 API 复盘后，会发送参考图和测图的缩略图。请使用可信的双图视觉模型。保存后返回上页点选副 API 生效。").font(.footnote).foregroundStyle(.secondary)
                } else { Toggle("发送参考图", isOn: $draft.sendImage) }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(visualOnly ? "复盘副 API" : "协作模型")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(loading) }
            }
        }
    }
    @MainActor private func fetchModels() async {
        loading = true
        defer { loading = false }
        do {
            var p = draft
            p.base = p.base.trimmingCharacters(in: .whitespacesAndNewlines)
            let (s, token) = try p.connection(primary: store.settings, primaryKey: primaryKey, override: key)
            models = try await APIClient().models(settings: s, key: token)
            error = models.isEmpty ? "接口返回空列表，可手动填写模型 ID" : ""
        } catch { models = []; self.error = error.localizedDescription }
    }
    private func save() {
        do {
            var p = draft
            p.model = p.model.trimmingCharacters(in: .whitespacesAndNewlines)
            p.base = p.base.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !p.model.isEmpty else { throw StudioError("请填写模型 ID") }
            _ = try p.connection(primary: store.settings, primaryKey: primaryKey, override: key)
            p.credentialBase = p.base.isEmpty && !key.isEmpty ? store.settings.apiBase : nil
            try Keychain.write(p.account, value: key)
            if visualOnly {
                p.sendImage=true
                store.settings.visualAPI=p
            } else {
                var profiles = store.settings.reviewers ?? []
                if let i = profiles.firstIndex(where: { $0.id == p.id }) { profiles[i] = p }
                else { profiles.append(p) }
                store.settings.reviewers = profiles
            }
            if original.account != p.account { try? Keychain.write(original.account, value: "") }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct PanelMember {
    let settings: Settings
    let key: String
    let sendImage: Bool
}
struct PanelOpinion {
    let index: Int
    let model: String
    let comment: String
    let succeeded: Bool
}

enum ReviewPanel {
    static func collect(members: [PanelMember], assess: @escaping (Int, PanelMember) async throws -> String,
                        received: @escaping (PanelOpinion) async -> Void) async throws -> [PanelOpinion] {
        try await withThrowingTaskGroup(of: PanelOpinion.self) { group in
            var next = 0
            var results: [PanelOpinion] = []
            func schedule(_ index: Int) {
                let member = members[index]
                group.addTask {
                    try Task.checkCancellation()
                    do {
                        let comment = try await assess(index, member)
                        try Task.checkCancellation()
                        return PanelOpinion(index: index, model: member.settings.model, comment: comment, succeeded: true)
                    } catch {
                        try Task.checkCancellation()
                        return PanelOpinion(index: index, model: member.settings.model,
                                            comment: error.localizedDescription, succeeded: false)
                    }
                }
            }
            while next < min(3, members.count) { schedule(next); next += 1 }
            while let result = try await group.next() {
                try Task.checkCancellation()
                results.append(result)
                await received(result)
                if next < members.count { schedule(next); next += 1 }
            }
            return results.sorted { $0.index < $1.index }
        }
    }
}

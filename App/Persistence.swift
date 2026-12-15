import Foundation
import Security
import UIKit
import Combine

enum Keychain {
    private static let service = "com.wujie.artiststudio"
    static func read(_ key: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: key, kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var data: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &data) == errSecSuccess,
              let bytes = data as? Data else { return "" }
        return String(data: bytes, encoding: .utf8) ?? ""
    }
    static func write(_ key: String, value: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service, kSecAttrAccount as String: key
        ]
        if value.isEmpty {
            let result=SecItemDelete(query as CFDictionary)
            guard result==errSecSuccess || result==errSecItemNotFound else { throw StudioError("无法从钥匙串移除授权") }
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecItemNotFound {
            var entry = query
            for (k, v) in attributes { entry[k] = v }
            guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else {
                throw StudioError("无法保存到钥匙串")
            }
        } else if updated != errSecSuccess {
            throw StudioError("钥匙串更新失败")
        }
    }
}

enum Disk {
    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WujieAtelier", isDirectory: true)
    }
    static func prepare() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Images"), withIntermediateDirectories: true)
    }
    static func load() throws -> SavedState {
        try prepare()
        let url = root.appendingPathComponent("state.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return SavedState() }
        return try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: url))
    }
    static func save(_ state: SavedState) throws {
        try prepare()
        let data = try JSONEncoder().encode(state)
        try data.write(to: root.appendingPathComponent("state.json"), options: [.atomic, .completeFileProtection])
    }
    static func imageURL(_ name: String) -> URL { root.appendingPathComponent("Images").appendingPathComponent(name) }
    static func export(_ state: SavedState) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("无间梦境_配方与画师库.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Generated image records stay on device; export recipes and provenance, without keys.
        let export = SavedState(artists: state.artists, recipes: state.recipes, images: [], logs: [])
        try encoder.encode(export).write(to: file, options: .atomic)
        return file
    }
}

@MainActor final class StudioStore: ObservableObject {
    let learning = LearningStore()
    @Published var settings: Settings {
        didSet {
            let changed = oldValue.naiModel != settings.naiModel || oldValue.model != settings.model ||
                oldValue.inference?.credentialSlot != settings.inference?.credentialSlot
            if changed || oldValue.inference != settings.inference || oldValue.dOptions != settings.dOptions {
                danTrace=nil
            }
            if changed || oldValue.inference != settings.inference {
                inferenceReport = nil
                referenceRevision = UUID()
                if changed { currentRecipeID = nil; learning.reset() }
                if ready { learning.configure(settings) }
            }
            if let data = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(data, forKey: "studio.settings.v1")
            }
        }
    }
    @Published var extensions: [AnalysisExtension] = []
    @Published var archivedModules=[AnalysisExtension]()
    @Published var state: SavedState
    private(set) var proofDigest:String?
    @Published private(set) var reference: UIImage?
    @Published private(set) var ready = false
    private var restoring = false
    private var writable = false
    private lazy var writer = StateWriter { [weak self] message in
        DispatchQueue.main.async { self?.notice = "保存失败 · " + message }
    }
    @Published private(set) var referenceRevision = UUID()
    @Published var preferredFormula:StyleFormula?
    @Published var inferenceReport: InferenceResult?
    @Published var danTrace:DanTrace?
    func replaceReference(_ image: UIImage?) {
        if let digest=proofDigest,state.labReferences.contains(digest) {writer.keepLabPhoto(digest)}
        if reference != nil {preferredFormula=nil}
        danTrace=nil
        referenceRevision = UUID()
        learning.reset()
        inferenceReport = nil
        if image != nil {
            currentRecipeID = nil
            if goal == UserDefaults.standard.string(forKey:"studio.lastAnalysisGoal") { goal = "" }
        }
        proofDigest=image.flatMap { $0.jpegData(compressionQuality:0.92) }.map(ModelCache.digest)
        reference = image
        writer.reference(image)
    }
    func flush() async { await writer.flush() }
    @Published var goal = "" {
        didSet { UserDefaults.standard.set(goal, forKey: "studio.goal") }
    }
    @Published var currentRecipeID: UUID? = nil {
        didSet { UserDefaults.standard.set(currentRecipeID?.uuidString ?? "", forKey: "studio.recipe") }
    }
    @Published var notice = ""
    @Published var tab = 0
    @Published var busy = false

    init() {
        if let data = UserDefaults.standard.data(forKey: "studio.settings.v1"),
           var saved = try? JSONDecoder().decode(Settings.self, from: data) {
            if !UserDefaults.standard.bool(forKey: "studio.migrated.110") {
                saved.migrateFromV1()
                if let encoded = try? JSONEncoder().encode(saved) {
                    UserDefaults.standard.set(encoded, forKey: "studio.settings.v1")
                }
            }
            if saved.evolution == nil {
                saved.upgradeLimits()
                if let data=try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data,forKey:"studio.settings.v1") }
            }
            if saved.followAspect==nil && saved.fixedOutputSize==nil && (saved.width != 1024 || saved.height != 1536) {
                saved.fixedOutputSize=true
            }
            saved.migrateOutputPolicy()
            if let encoded=try? JSONEncoder().encode(saved) { UserDefaults.standard.set(encoded,forKey:"studio.settings.v1") }
            settings = saved
        } else { var s=Settings(); s.upgradeLimits(); s.migrateOutputPolicy(); settings=s }
        UserDefaults.standard.set(true, forKey: "studio.migrated.110")
        state = SavedState()
        goal = UserDefaults.standard.string(forKey: "studio.goal") ?? ""
    }
    func restore() async {
        guard !restoring, !ready else { return }
        restoring = true
        Diagnostics.shared.mark("恢复数据")
        do {
            let loaded = try await Task.detached(priority: .userInitiated) { try Disk.load() }.value
            state = loaded
            state.assessments=loaded.assessments?.filter { $0.fresh }
            writable = true
            let selection = UserDefaults.standard.string(forKey: "studio.recipe")
            if let selection {
                currentRecipeID = loaded.recipes.first(where: { $0.id.uuidString == selection })?.id
            } else {
                currentRecipeID = loaded.recipes.first?.id
            }
        } catch {
            notice = "历史读取失败，已保护原文件。本次配方仅临时保留，请先导出。"
            Diagnostics.shared.mark("历史读取失败")
        }
        let file = Disk.root.appendingPathComponent("reference.jpg")
        if FileManager.default.fileExists(atPath: file.path) {
            let pair = await Task.detached(priority: .userInitiated) {
                (ImageLoader.load(file,limit:3072),(try? Data(contentsOf:file)).map(ModelCache.digest))
            }.value
            proofDigest=pair.1
            reference=pair.0
        }
        let extensionFile = Disk.root.appendingPathComponent("extensions-v1.json")
        if FileManager.default.fileExists(atPath:extensionFile.path) {
            do {
                extensions = try await Task.detached(priority:.userInitiated) {
                    try JSONDecoder().decode([AnalysisExtension].self,from:Data(contentsOf:extensionFile))
                }.value
                try archiveNativeCopies()
            } catch { notice = "扩展库读取失败 · " + error.localizedDescription }
        }
        await learning.restore(settings)
        ready = true
        restoring = false
        Diagnostics.shared.mark("工坊就绪")
    }
    var recipe: Recipe? { state.recipes.first { $0.id == currentRecipeID } }
    var prompt: String {
        guard let recipe else { return "" }
        return (try? PromptBuilder.build(recipe, library: state.artists)) ?? ""
    }
    func save() {
        if writable { writer.submit(state) }
    }
    func log(_ kind: String, _ text: String) {
        // Never log arbitrary provider error bodies, credentials, raw model requests or images.
        state.logs.append(RunLog(kind: kind, text: String(text.prefix(3000))))
        state.logs = Array(state.logs.suffix(250))
        save()
    }
    func addArtist(tag: String, source: String, evidence: String, note: String) throws -> ArtistRecord {
        let clean = try PromptBuilder.validTag(tag)
        let key = PromptBuilder.artistKey(clean)
        if let record = state.artists.first(where: { PromptBuilder.artistKey($0.tag) == key }) {
            return record
        }
        let item = ArtistRecord(tag: clean, source: source, evidence: String(evidence.prefix(600)), note: note)
        state.artists.append(item)
        save()
        return item
    }
    func addRecipe(_ recipe: Recipe) throws {
        _ = try PromptBuilder.build(recipe, library: state.artists)
        state.recipes.insert(recipe, at: 0)
        currentRecipeID = recipe.id
        save()
    }
    func updateRecipe(_ recipe: Recipe) throws {
        _ = try PromptBuilder.build(recipe, library: state.artists)
        guard let i = state.recipes.firstIndex(where: { $0.id == recipe.id }) else { return }
        state.recipes[i] = recipe
        save()
    }
    func deleteRecipe(_ id: UUID) throws {
        guard writable, !busy else { throw StudioError("当前无法删除配方") }
        var updated = state
        updated.recipes.removeAll { $0.id == id }
        updated.forgetLabs([id])
        try writer.commitDeletion(updated, image: nil)
        discardUnusedReferences(previous:state,updated:updated)
        state = updated
        if currentRecipeID == id { currentRecipeID = state.recipes.first?.id }
    }

    func deleteImage(_ id: UUID) throws {
        guard writable, !busy else { throw StudioError("当前无法删除测图") }
        guard let image = state.images.first(where: { $0.id == id }) else { return }
        guard !image.file.isEmpty, image.file != ".", image.file != "..", !image.file.contains("/") else {
            throw StudioError("图片路径无效")
        }
        var updated = state
        updated.images.removeAll { $0.id == id }
        let shared = updated.images.contains { $0.file == image.file }
        try writer.commitDeletion(updated, image: shared ? nil : Disk.imageURL(image.file))
        state = updated
    }

    func deleteSelection(recipes: Set<UUID> = [], images: Set<UUID> = []) async throws {
        guard writable, !busy else { throw StudioError("当前无法删除，请稍后再试") }
        guard !recipes.isEmpty || !images.isEmpty else { return }
        busy = true
        defer { busy = false }
        var updated = state
        let removed = Set(updated.images.filter { images.contains($0.id) }.map(\.file))
        updated.recipes.removeAll { recipes.contains($0.id) }
        updated.forgetLabs(recipes)
        updated.images.removeAll { images.contains($0.id) }
        let orphaned = removed.subtracting(updated.images.map(\.file))
        guard orphaned.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else {
            throw StudioError("图片路径无效")
        }
        try await writer.commitBatch(updated, images: orphaned.map(Disk.imageURL))
        if !recipes.isEmpty { discardUnusedReferences(previous:state,updated:updated) }
        state = updated
        if let currentRecipeID, recipes.contains(currentRecipeID) { self.currentRecipeID = updated.recipes.first?.id }
    }

    func importData(_ data: Data) throws {
        let incoming = try JSONDecoder().decode(SavedState.self, from: data)
        guard incoming.artists.count <= 20000, incoming.recipes.count <= 5000 else {
            throw StudioError("导入文件过大")
        }
        var remap: [UUID: UUID] = [:]
        var importedSources: [UUID:String] = [:]
        // Validate before committing so a failed import leaves the current library intact.
        var merged = state
        for item in incoming.artists {
            importedSources[item.id] = item.source
            _ = try PromptBuilder.validTag(item.tag)
            let key = PromptBuilder.artistKey(item.tag)
            if let existing = merged.artists.first(where: { PromptBuilder.artistKey($0.tag) == key }) {
                remap[item.id] = existing.id
            } else {
                var record = item
                record.id = UUID()
                if !item.source.hasPrefix("导入资料：") { record.source = "导入资料：" + item.source }
                remap[item.id] = record.id
                merged.artists.append(record)
            }
        }
        for var item in incoming.recipes {
            item.id = UUID()
            item.artists = try item.artists.map {
                guard let newID = remap[$0.id] else { throw StudioError("配方引用了缺失的画师") }
                guard $0.outputTag==nil || FusionNames.clean($0.outputTag ?? "")==FusionNames.clean(merged.artists.first(where:{$0.id==newID})?.tag ?? "") else { throw StudioError("配方画师与输出标签不一致") }
                return ArtistWeight(id:newID,weight:$0.weight,source:$0.source ?? importedSources[$0.id],locked:$0.locked,
                                    role:$0.role.flatMap { FusionNames.roles.contains($0) ? $0:nil },outputTag:$0.outputTag)
            }
            _ = try PromptBuilder.build(item, library: merged.artists)
            merged.recipes.insert(item, at: 0)
        }
        state = merged
        currentRecipeID = state.recipes.first?.id
        save()
    }
}

// Archive the original bytes only on switching photos. Re-encoding the
// restored JPEG would change the reference digest on every relaunch.
extension Disk {
    static func labPhoto(_ digest:String)->URL? {
        guard digest.count==64,digest.allSatisfy({$0.isHexDigit}) else {return nil}
        return root.appendingPathComponent("lab-"+digest+".jpg")
    }
    static func readLabPhoto(_ digest:String)throws->Data {
        guard let url=labPhoto(digest) else {throw StudioError("原图标识无效")}
        for file in [url,imageURL("source-"+digest+".jpg"),root.appendingPathComponent("reference.jpg")] {
            if let data=try? Data(contentsOf:file),ModelCache.digest(data)==digest {return data}
        }
        throw StudioError("原图未保留，请重新选择相同的原图，再选回这份配方。")
    }
}

extension StudioStore {
    private func discardUnusedReferences(previous:SavedState,updated:SavedState) {
        for digest in previous.labReferences.subtracting(updated.labReferences) {
            if let file=Disk.labPhoto(digest) {try? FileManager.default.removeItem(at:file)}
        }
    }

    func restoreLabInputs(_ run:LabRun) async throws {
        guard !busy,currentRecipeID==run.id,state.progress(for:run.id) != nil else {
            throw StudioError("请先选择要恢复的配方。")
        }
        let next=try run.restoring(settings,baseline:labImage(run.baseline))
        let old=referenceRevision
        busy=true
        defer {busy=false}
        if reference==nil || proofDigest != run.reference {
            await flush()
            let data=try await Task.detached(priority:.userInitiated) {
                try Disk.readLabPhoto(run.reference)
            }.value
            guard referenceRevision==old,currentRecipeID==run.id,let image=UIImage(data:data) else {
                throw StudioError("参考图已变化，请重新核对。")
            }
            if let digest=proofDigest,state.labReferences.contains(digest) {writer.keepLabPhoto(digest)}
            referenceRevision=UUID()
            preferredFormula=nil
            learning.reset()
            inferenceReport=nil
            danTrace=nil
            proofDigest=run.reference
            reference=image
            writer.reference(image,original:data)
        }
        settings=next
        goal=run.goal
        currentRecipeID=run.id
        checkpoint(run)
        await flush()
    }
}

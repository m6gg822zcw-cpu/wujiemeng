import Foundation
import Security
import UIKit
import Combine

enum Keychain {
    private static let service = "com.wujie.artiststudio"
    static func read(_ key: String) -> String { (try? checkedRead(key)) ?? "" }
    static func checkedRead(_ key:String) throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: key, kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var data: CFTypeRef?
        let status=SecItemCopyMatching(query as CFDictionary, &data)
        if status == errSecItemNotFound {return ""}
        guard status == errSecSuccess,let bytes=data as? Data,
              let value=String(data:bytes,encoding:.utf8) else {throw StudioError("无法读取钥匙串，请解锁后重试")}
        return value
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

// Both tokens are updated in one protected Keychain write. Slots derive from
// actual request destinations, including any gateway prefix and port.
// Pre-5.3 global slots have no verifiable origin and are never sent.
struct ConnectionSecrets {
    static let account="studio.endpoint-keys.v1"
    enum Service:String {case model,nai}
    private var values=[String:String]()
    init() {}
    static func load() throws -> Self {
        try decode(Keychain.checkedRead(account))
    }
    static func decode(_ raw:String)throws->Self {
        var result=Self()
        if !raw.isEmpty {result.values=try JSONDecoder().decode([String:String].self,from:Data(raw.utf8))}
        return result
    }
    static func slot(_ service:Service,base:String)throws->String {
        let path=service == .model ? "chat/completions":"ai/generate-image"
        let url=try APIURL.endpoint(base,path:path)
        guard let host=url.host?.lowercased(),!host.isEmpty,
              var parts=URLComponents(url:url,resolvingAgainstBaseURL:false),
              (1...65535).contains(parts.port ?? 443) else {throw StudioError("连接地址无效")}
        parts.host=host
        if parts.port==443 {parts.port=nil}
        guard let identity=parts.string else {throw StudioError("连接地址无效")}
        return service.rawValue+"."+ModelCache.digest(Data(identity.utf8))
    }
    func token(_ service:Service,base:String)->String {
        guard let id=try? Self.slot(service,base:base) else {return ""}
        return values[id] ?? ""
    }
    static func reader(_ settings:Settings)->(String)->String {
        let modelBase=settings.apiBase, naiBase=settings.naiBase
        return { name in
            guard let service=Service(rawValue:name) else {return Keychain.read(name)}
            return (try? Self.load().token(service,base:service == .model ? modelBase:naiBase)) ?? ""
        }
    }
    func save(_ settings:Settings,model:String,nai:String,
              write:(String,String)throws->Void = {try Keychain.write($0,value:$1)}) throws {
        var updated=values
        for (service,base,token) in [(Service.model,settings.apiBase,model),(Service.nai,settings.naiBase,nai)] {
            let id=try Self.slot(service,base:base)
            let clean=token.trimmingCharacters(in:.whitespacesAndNewlines)
            guard clean.rangeOfCharacter(from:.controlCharacters)==nil else {throw StudioError("密钥含有控制符")}
            updated[id]=clean.isEmpty ? nil:clean
        }
        if updated != values {
            let data=try JSONEncoder().encode(updated)
            try write(Self.account,String(decoding:data,as:UTF8.self))
        }
    }
}

struct ConnectionDraft {
    private(set) var apiBase:String
    private(set) var naiBase:String
    var model:String
    var naiModel:String
    var automated:Bool
    var modelKey:String
    var naiKey:String
    private let secrets:ConnectionSecrets
    init(_ s:Settings,secrets:ConnectionSecrets) {
        self.secrets=secrets
        apiBase=s.apiBase; naiBase=s.naiBase; model=s.model; naiModel=s.naiModel
        modelKey=secrets.token(.model,base:s.apiBase)
        naiKey=secrets.token(.nai,base:s.naiBase)
        automated=s.automatedTests && !naiKey.isEmpty
    }
    mutating func move(_ service:ConnectionSecrets.Service,to next:String) {
        let before=service == .model ? apiBase:naiBase
        guard next != before else {return}
        let old=try? ConnectionSecrets.slot(service,base:before)
        let new=try? ConnectionSecrets.slot(service,base:next)
        if service == .model {
            apiBase=next
            if old==nil || old != new {modelKey=secrets.token(.model,base:next)}
        } else {
            naiBase=next
            if old==nil || old != new {naiKey=secrets.token(.nai,base:next); automated=false}
        }
    }
    var official:Bool {
        URL(string:naiBase.trimmingCharacters(in:.whitespacesAndNewlines))?.host?.lowercased()
            .trimmingCharacters(in:CharacterSet(charactersIn:".")) == "image.novelai.net"
    }
    func applying(to active:Settings)->Settings {
        var next=active
        next.apiBase=apiBase.trimmingCharacters(in:.whitespacesAndNewlines)
        next.naiBase=naiBase.trimmingCharacters(in:.whitespacesAndNewlines)
        next.model=model.trimmingCharacters(in:.whitespacesAndNewlines)
        next.naiModel=naiModel
        next.automatedTests=automated && !official
        return next
    }
    func saved(over active:Settings,write:(String,String)throws->Void = {try Keychain.write($0,value:$1)}) throws -> Settings {
        let result=applying(to:active)
        try secrets.save(result,model:modelKey,nai:naiKey,write:write)
        return result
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
        var snapshot = try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: url))
        for index in snapshot.images.indices where snapshot.images[index].comparison?.regional_delta != nil {
            snapshot.images[index].normalizeComparisonUnits()
        }
        return snapshot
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
    private var stateRevision:UInt64=0
    @Published var importStatus=""
    @Published var state: SavedState {didSet {stateRevision &+= 1}}
    private(set) var proofDigest:String?
    @Published private(set) var reference: UIImage?
    @Published private(set) var ready = false
    private var restoring = false
    private var writable = false
    private let generationWriter:StateWriter?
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

    init(generationWriter:StateWriter?=nil) {
        self.generationWriter=generationWriter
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
    var creatorWritable:Bool { (ready && writable) || (!ready && !restoring && generationWriter != nil) }
    var creatorDraft:CreatorDraft {
        get { state.creatorDraft ?? CreatorDraft() }
        set {
            guard creatorWritable,!busy,newValue != state.creatorDraft else {return}
            state.creatorDraft=newValue
            save()
        }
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

    func deleteImage(_ id: UUID, includingProtected:Bool=false) throws {
        guard writable, !busy else { throw StudioError("当前无法删除测图") }
        guard let image = state.images.first(where: { $0.id == id }) else { return }
        guard !image.file.isEmpty, image.file != ".", image.file != "..", !image.file.contains("/") else {
            throw StudioError("图片路径无效")
        }
        var updated = state
        let impact=updated.deletionImpact([id])
        guard includingProtected || impact.protected.isEmpty else {throw StudioError(impact.warning)}
        try updated.detachLabImages([id])
        updated.images.removeAll { $0.id == id }
        let shared = updated.images.contains { $0.file == image.file }
        try writer.commitDeletion(updated, image: shared ? nil : Disk.imageURL(image.file))
        state = updated
    }

    func deleteSelection(recipes: Set<UUID> = [], images: Set<UUID> = [], includingProtected:Bool=false) async throws {
        guard writable, !busy else { throw StudioError("当前无法删除，请稍后再试") }
        guard !recipes.isEmpty || !images.isEmpty else { return }
        busy = true
        defer { busy = false }
        var updated = state
        let keep=includingProtected ? Set<UUID>():updated.deletionImpact(images).protected
        let removable=images.subtracting(keep)
        guard !removable.isEmpty || !recipes.isEmpty else {throw StudioError("所选图片均为任务关键图，已保留。")}
        let removed = Set(updated.images.filter { removable.contains($0.id) }.map(\.file))
        updated.recipes.removeAll { recipes.contains($0.id) }
        updated.forgetLabs(recipes)
        try updated.detachLabImages(removable)
        updated.images.removeAll { removable.contains($0.id) }
        let orphaned = removed.subtracting(updated.images.map(\.file))
        guard orphaned.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else {
            throw StudioError("图片路径无效")
        }
        try await writer.commitBatch(updated, images: orphaned.map(Disk.imageURL))
        if !recipes.isEmpty { discardUnusedReferences(previous:state,updated:updated) }
        state = updated
        if !keep.isEmpty {notice="已保留 \(keep.count) 张任务关键图"}
        if let currentRecipeID, recipes.contains(currentRecipeID) { self.currentRecipeID = updated.recipes.first?.id }
    }

    func importBackup(_ data:Data) async throws {
        guard writable,busy else {throw StudioError("当前资料库不可写，未导入")}
        let snapshot=state, version=stateRevision
        let merged=try await Task.detached(priority:.userInitiated) {
            try BackupMerger.merge(data,into:snapshot)
        }.value
        try Task.checkCancellation()
        guard stateRevision==version else {throw StudioError("资料库已变化，请重新导入")}
        try await writer.commitBatch(merged,images:[])
        state=merged
        currentRecipeID=merged.recipes.first?.id
    }
    // Synchronous entry point for existing in-memory fixtures.
    func importData(_ data:Data)throws {
        state=try BackupMerger.merge(data,into:state)
        currentRecipeID=state.recipes.first?.id
        save()
    }
}

enum BackupMerger {
    static func merge(_ data:Data,into current:SavedState)throws -> SavedState {
        let incoming=try JSONDecoder().decode(SavedState.self,from:data)
        guard incoming.artists.count<=20000,incoming.recipes.count<=5000 else {throw StudioError("导入文件过大")}
        var merged=current
        var byName=[String:ArtistRecord](), byOldID=[UUID:ArtistRecord]()
        for row in current.artists {
            let key=PromptBuilder.artistKey(row.tag)
            if byName[key]==nil {byName[key]=row}
        }
        var origins=[UUID:String]()
        for row in incoming.artists {
            try Task.checkCancellation()
            guard byOldID[row.id]==nil else {throw StudioError("备份含重复的画师编号")}
            let key=PromptBuilder.artistKey(try PromptBuilder.validTag(row.tag))
            origins[row.id]=row.source
            if let existing=byName[key] {byOldID[row.id]=existing;continue}
            var copy=row
            copy.id=UUID()
            if !copy.source.hasPrefix("导入资料：") {copy.source="导入资料："+copy.source}
            merged.artists.append(copy)
            byName[key]=copy
            byOldID[row.id]=copy
        }
        var recipes=[Recipe]()
        for var item in incoming.recipes {
            try Task.checkCancellation()
            item.id=UUID()
            var library=[ArtistRecord]()
            item.artists=try item.artists.map {weight in
                guard let artist=byOldID[weight.id] else {throw StudioError("配方引用了缺失的画师")}
                if let output=weight.outputTag,FusionNames.clean(output) != FusionNames.clean(artist.tag) {
                    throw StudioError("配方画师与输出标签不一致")
                }
                library.append(artist)
                return ArtistWeight(id:artist.id,weight:weight.weight,source:weight.source ?? origins[weight.id],locked:weight.locked,
                    role:weight.role.flatMap {FusionNames.roles.contains($0) ? $0:nil},outputTag:weight.outputTag)
            }
            _=try PromptBuilder.build(item,library:library)
            recipes.append(item)
        }
        merged.recipes.insert(contentsOf:recipes.reversed(),at:0)
        return merged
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
        throw StudioError("原图未保留，请选择相同的原图，再打开此任务。")
    }
}

extension StudioStore {
    private func discardUnusedReferences(previous:SavedState,updated:SavedState) {
        for digest in previous.labReferences.subtracting(updated.labReferences) {
            if let file=Disk.labPhoto(digest) {try? FileManager.default.removeItem(at:file)}
        }
    }

    func restoreLabInputs(_ request:LabRun) async throws {
        // Always resolve the latest receipt, never write back an old view snapshot.
        guard !busy,let run=state.progress(for:request.id) else {
            throw StudioError("任务已变化，请重新选择。")
        }
        let previous=currentRecipeID
        let priorSettings=settings
        let next=try run.restoring(settings,baseline:labImage(run.baseline))
        let old=referenceRevision
        busy=true
        defer {busy=false}
        if reference==nil || proofDigest != run.reference {
            await flush()
            let data=try await Task.detached(priority:.userInitiated) {
                try Disk.readLabPhoto(run.reference)
            }.value
            guard referenceRevision==old,currentRecipeID==previous,settings==priorSettings,
                  state.progress(for:run.id)?.reference==run.reference,let image=UIImage(data:data) else {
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
        guard proofDigest==run.reference,reference != nil,let latest=state.progress(for:run.id),
              latest.compatible(next,reference:proofDigest,goal:run.goal) else {
            throw StudioError("原图或任务设置不匹配，未继续。")
        }
        settings=next
        goal=latest.goal
        preferredFormula=nil
        currentRecipeID=state.recipes.contains(where:{$0.id==latest.id}) ? latest.id:nil
        checkpoint(latest)
        await flush()
    }
}

extension StudioStore {
    // The injectable writer is for isolated stores without a shared on-disk archive.
    // A production instance must have finished restoring a writable history.
    private func generationSink()throws->StateWriter {
        if !ready, !restoring, let generationWriter { return generationWriter }
        guard ready && writable else {
            throw StudioError("历史不可写，未提交生图。请先导出资料并恢复本机存档。")
        }
        return writer
    }

    func reserveGeneration(job:UUID,digest:String,progress:LabRun?=nil) async throws -> UUID {
        try Task.checkCancellation()
        let sink=try generationSink()
        let previous=state.lab
        if let progress {
            guard progress.id==job,previous?.id==job else { throw StudioError("任务已切换，未提交生图") }
            state.lab=progress
        }
        let receipt=GenerationReceipt(job:job,digest:digest)
        let prior=state.generationReceipts
        state.generationReceipts=Array(([receipt]+(prior ?? [])).prefix(128))
        do {
            try await sink.commitGeneration(state)
            try Task.checkCancellation()
            return receipt.id
        } catch {
            // No request has left the device. Drop the tentative sent bit so
            // retrying the save does not require confirming a fictitious charge.
            if progress != nil, state.lab?.id==job { state.lab=previous }
            state.generationReceipts=prior
            save()
            if error is CancellationError { throw error }
            throw StudioError("提交记录保存失败，未提交生图。请检查设备可用空间或解锁后继续。")
        }
    }

    // Store the corrected checkpoint and non-delivery outcome together.
    // A delayed response from a previous attempt must not free a later one.
    func recordNonDelivery(_ receipt:UUID,failure:GenerationFailure,progress:LabRun?=nil) async throws {
        let sink=try generationSink()
        guard let records=state.generationReceipts,
              let i=records.firstIndex(where:{$0.id==receipt}),
              records[i].status == .awaitingResponse,records[i].image==nil,
              records.first(where:{$0.job==records[i].job})?.id==receipt else {
            throw StudioError("生图回执已变化，已保留当前进度，请核对任务记录。")
        }
        var snapshot=state
        if let progress {
            guard progress.id==records[i].job,let current=state.lab,current.id==progress.id,
                  current.pending?.key==progress.pending?.key,
                  current.bench?.pending?.id==progress.bench?.pending?.id,
                  current.pending?.image==progress.pending?.image,
                  current.bench?.pending?.image==progress.bench?.pending?.image,
                  current.blocked,!progress.blocked else {
                throw StudioError("待处理请求已变化，未覆盖当前进度。")
            }
            snapshot.lab=progress
        }
        snapshot.generationReceipts?[i].status=failure.status
        snapshot.generationReceipts?[i].failureCode=failure.code
        state=snapshot
        do {try await sink.commitGeneration(snapshot)}
        catch {
            throw StudioError(failure.localizedDescription+"。恢复记录未写入磁盘，请检查可用空间并保留当前画面。")
        }
    }

    func recordDelivery(_ receipt:UUID,image:UUID?) async throws {
        guard let i=state.generationReceipts?.firstIndex(where:{$0.id==receipt && $0.status == .awaitingResponse}) else {
            throw StudioError("无法关联本次出图记录，已暂停。请检查画廊，勿重复提交。")
        }
        state.generationReceipts?[i].status = .delivered
        state.generationReceipts?[i].image=image
        do {
            try await generationSink().commitGeneration(state)
        } catch {
            throw StudioError("已收到图片，保存记录失败。请保留当前画面并导出，勿重复提交。")
        }
    }
}

// Only files written by FormulaPreview and LearningOrigin are eligible.
// Gallery originals, studies, lab archives and unknown files are never candidates.
struct StoragePreview {
    var sourceBytes=0, formulaBytes=0, cachedBytes=0
    var removable=[String:Int]()
    var reclaimable:Int {removable.values.reduce(0,+)}
    static func scan(_ states:[SavedState],folder:URL,protect:Set<String> = [],
                     journal:LearningJournal=LearningJournal()) throws -> Self {
        var keep=protect
        var knownGroups=Set<String>()
        for state in states {
            for image in state.images {
                keep.insert(image.file)
                if let origin=image.origin {
                    keep.formUnion(origin.files)
                    knownGroups.insert(origin.group)
                }
                if let hash=image.proofReference {keep.insert("source-"+hash+".jpg")}
                if let name=image.recipe.formula?.preview {keep.insert(name)}
            }
            for item in state.recipes {
                if let name=item.formula?.preview {keep.insert(name)}
            }
            var jobs=Array((state.parkedLabs ?? [:]).values)
            if let current=state.lab {jobs.append(current)}
            for run in jobs {
                keep.insert("source-"+run.reference+".jpg")
                keep.formUnion(run.extraFiles)
                for source in run.sources {if let name=source.preview {keep.insert(name)}}
                if let name=run.pending?.recipe.formula?.preview {keep.insert(name)}
                if let name=run.priority?.preview {keep.insert(name)}
                for pick in run.atlas?.picks ?? [] {if let name=pick.preview {keep.insert(name)}}
            }
        }
        let groups=(journal.rows+journal.pending).filter{!$0.revoked && !knownGroups.contains($0.feedback.reference_group)}
        let uncertain=groups.contains{$0.feedback.group_size != 1}
        let singles=Set(groups.map{$0.feedback.reference_group})
        let urls=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        var result=Self()
        for url in urls {
            let name=url.lastPathComponent
            let source=name.hasPrefix("source-")
            let prefix=source ? "source-":"formula-"
            guard name.hasPrefix(prefix),name.hasSuffix(".jpg") else {continue}
            let hash=String(name.dropFirst(prefix.count).dropLast(4))
            guard hash.count==64,hash.allSatisfy({$0.isHexDigit}) else {continue}
            let meta=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard meta.isRegularFile==true,meta.isSymbolicLink != true,let size=meta.fileSize else {continue}
            if source {result.sourceBytes+=size} else {result.formulaBytes+=size}
            if keep.contains(name) {continue}
            if source && (uncertain || (!singles.isEmpty && singles.contains(ModelCache.digest(Data(hash.utf8))))) {continue}
            result.removable[name]=size
        }
        return result
    }
}

extension StudioStore {
    func storagePreview(removing confirmed:Set<String> = []) async throws -> StoragePreview {
        guard ready,writable,!busy else {throw StudioError("请等待当前任务结束或资料库可写后重试")}
        busy=true
        defer {busy=false}
        await writer.flush()
        let current=state, journal=learning.journal
        var protected=Set(learning.origin?.files ?? [])
        if let name=preferredFormula?.preview {protected.insert(name)}
        if let digest=proofDigest {protected.insert("source-"+digest+".jpg")}
        let exclusions=protected
        var preview=try await Task.detached(priority:.utility) {
            let manager=FileManager.default
            let root=Disk.root
            let folder=root.appendingPathComponent("Images")
            let states=[current,try Disk.load()]
            var combined=journal
            let archive=root.appendingPathComponent("learning-v1.json")
            if manager.fileExists(atPath:archive.path) {
                let saved=try JSONDecoder().decode(LearningJournal.self,from:Data(contentsOf:archive))
                combined.rows+=saved.rows
                combined.pending+=saved.pending
            }
            var keep=exclusions
            let context=root.appendingPathComponent("current-source-v2.json")
            if manager.fileExists(atPath:context.path) {
                let old=try JSONDecoder().decode(LearningOrigin.self,from:Data(contentsOf:context))
                keep.formUnion(old.files)
            }
            var plan=try StoragePreview.scan(states,folder:folder,protect:keep,journal:combined)
            for name in confirmed.intersection(Set(plan.removable.keys)) {
                try manager.removeItem(at:folder.appendingPathComponent(name))
                let amount=plan.removable.removeValue(forKey:name) ?? 0
                if name.hasPrefix("source-") {plan.sourceBytes-=amount} else {plan.formulaBytes-=amount}
            }
            return plan
        }.value
        preview.cachedBytes=await VisionSource.shared.diskUsage()
        return preview
    }
}

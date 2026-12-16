import SwiftUI

@MainActor final class LearningStore: ObservableObject {
    @Published private(set) var journal = LearningJournal()
    @Published private(set) var capability: LearningCapability?
    @Published private(set) var stats: LearningStats?
    @Published private(set) var items: [LearningItem] = []
    @Published private(set) var status = "持续学习未开启"
    @Published private(set) var syncNote = ""
    @Published private(set) var syncing = false
    @Published private(set) var origin: LearningOrigin?
    @Published var styles: [String] = [] { didSet { if oldValue != styles { invalidate() } } }
    @Published var issue = "none" { didSet { if oldValue != issue { invalidate() } } }
    @Published var mode = "match" { didSet { if oldValue != mode { invalidate() } } }
    @Published var skip = false { didSet { if oldValue != skip { invalidate() } } }
    private(set) var generation = UUID()
    private var lookup: Task<LearningResult,Error>?
    private var worker: Task<Void,Never>?
    private var workerID = UUID()
    private var cfg: InferenceConnection?
    private var model = ""
    private var task = UUID()
    private var readable = false
    private var archive: URL { Disk.root.appendingPathComponent("learning-v1.json") }
    private var context: URL { Disk.root.appendingPathComponent("current-source-v2.json") }
    var enabled: Bool { cfg?.preferences.enabled == true }
    var bound: UUID? {
        guard let cfg, enabled else { return nil }
        return journal.bindings[cfg.credentialSlot]?.store_id
    }
    var active: [LearningRow] {
        guard let cfg, let bound else { return [] }
        return journal.rows.filter { $0.service == cfg.credentialSlot && $0.feedback.store_id == bound &&
            $0.feedback.target_nai_model == model && !$0.revoked }
    }
    var version: Int { capability?.memory_version ?? -1 }
    var pendingCount: Int { journal.pending.count }

    func restore(_ settings:Settings) async {
        let url = archive, source = context
        do {
            let pair = try await Task.detached(priority:.utility) { () -> (LearningJournal,LearningOrigin?) in
                let file = FileManager.default
                let saved = file.fileExists(atPath:url.path) ? try JSONDecoder().decode(LearningJournal.self,from:Data(contentsOf:url)) : LearningJournal()
                if let data = try? Data(contentsOf:source), let prior = try? JSONDecoder().decode(LearningOrigin.self,from:data),
                   prior.model == settings.naiModel, let first = prior.files.first, !first.contains("/"),
                   let primary = try? Data(contentsOf:Disk.root.appendingPathComponent("reference.jpg")),
                   first == "source-" + ModelCache.digest(primary) + ".jpg" {
                    return (saved,prior)
                }
                return (saved,nil)
            }.value
            journal = pair.0
            readable = true
            configure(settings,restoring:true)
            if let previous = pair.1, enabled {
                origin = previous
                task = previous.task
                skip = previous.optedOut
            }
        } catch {
            status = "评价记录读取失败，原文件已保留"
            syncNote = status
        }
    }
    func configure(_ settings:Settings,restoring:Bool = false) {
        let previous = cfg
        let switched = previous?.credentialSlot != settings.inference?.credentialSlot || model != settings.naiModel
        pause()
        cfg = settings.inference
        model = settings.naiModel
        capability = nil
        mode = cfg?.preferences.mode ?? "match"
        stats = nil
        if (switched || !enabled) && !restoring { reset() } else { invalidate() }
        if enabled {
            status = "正在检查私有学习库"
            refresh()
        } else { status = "持续学习未开启" }
    }
    func pause() {
        workerID = UUID()
        worker?.cancel()
        worker = nil
        syncing = false
        lookup?.cancel()
    }
    func invalidate() {
        lookup?.cancel()
        lookup = nil
        generation = UUID()
        items = []
        if enabled { status = skip ? "本次不使用记忆" : "按当前参考图检索经验" }
    }
    func reset() {
        task = UUID()
        origin = nil
        if readable { try? FileManager.default.removeItem(at:context) }
        styles = []
        issue = "none"
        mode = cfg?.preferences.mode ?? "match"
        skip = false
        invalidate()
    }

    func prepare(_ images:[UIImage], settings:Settings, fresh:Bool, parent:UUID? = nil) async throws {
        guard enabled, readable, !images.isEmpty else { return }
        let before = task
        var current: LearningOrigin
        if let old = origin, old.model == settings.naiModel && (!fresh || (images.count == 1 && old.files.count == 1)) {
            current = old
        } else {
            do { current = try await LearningOrigin.capture(images,model:settings.naiModel,task:before) }
            catch { origin = nil; status = "原图无法归档，本次不记录评价"; return }
        }
        try Task.checkCancellation()
        guard before == task, cfg == settings.inference, model == settings.naiModel else { throw CancellationError() }
        if fresh || (origin?.optedOut == true && !skip) { task = UUID(); invalidate() }
        current.task = task
        current.parent = parent
        current.optedOut = skip
        origin = current
        if let bytes = try? JSONEncoder().encode(current) {
            try? bytes.write(to:context,options:[.atomic,.completeFileProtection])
        }
    }
    func groupWith(_ source: LearningOrigin) {
        guard var current = origin, current.files.count == 1, source.files.count == 1,
              current.model == source.model else { return }
        task=UUID()
        current.group=source.group
        current.task=task
        origin=current
        invalidate()
        if let data=try? JSONEncoder().encode(current) { try? data.write(to:context,options:[.atomic,.completeFileProtection]) }
    }
    private func persist(_ next:LearningJournal) throws {
        guard readable else { throw StudioError("评价记录当前不可写") }
        try Disk.prepare()
        try JSONEncoder().encode(next).write(to:archive,options:[.atomic,.completeFileProtection])
        journal = next
    }
    private func bind(_ cap:LearningCapability, service:String) throws {
        guard cap.available else { throw LearningHTTP(status:503) }
        if let previous=journal.bindings[service], previous.store_id == cap.store_id,
           (previous.memory_version ?? 0) > (cap.memory_version ?? 0) { throw LearningHTTP(status:409) }
        if journal.bindings[service] != cap {
            var next = journal
            next.bindings[service] = cap
            try persist(next)
            invalidate()
            stats = nil
        }
        capability = cap
    }
    func refresh() {
        guard enabled, readable, let cfg, !syncing else { return }
        let id = UUID()
        workerID = id
        syncing = true
        worker = Task { [weak self] in
            guard let self else { return }
            defer { if id == self.workerID { self.syncing=false; self.worker=nil } }
            let service=cfg.credentialSlot
            let client=LearningClient(connection:cfg)
            var retries = 0
            while !Task.isCancelled && id == self.workerID {
                do {
                    let h = try await InferenceClient.health(cfg,.load(cfg))
                    try Task.checkCancellation()
                    guard id == self.workerID else { return }
                    guard let cap = h.learning, cap.available, let key = cap.store_id else {
                        self.capability=nil; self.stats=nil; self.invalidate()
                        self.status = h.learning == nil || h.learning?.contract != "learning-v1" ?
                            "服务器需升级才能跨任务检索，原反推仍可使用" : "学习库暂不可用，沿用原流程"
                        self.syncNote=self.status
                        return
                    }
                    try self.bind(cap,service:service)
                    self.syncNote = cfg.preferences.sync ? "已连接学习库" : "同步已暂停"
                    if self.items.isEmpty { self.status = self.skip ? "本次不使用记忆" : "学习库就绪 · 可选画风标签" }
                    while cfg.preferences.sync, let row = self.journal.next(service:service,store:key) {
                        try Task.checkCancellation()
                        let receipt = try await client.send(row)
                        try Task.checkCancellation()
                        guard id == self.workerID else { return }
                        var next = self.journal
                        try next.accept(receipt,for:row)
                        let updated = LearningCapability(contract:"learning-v1",ready:true,store_id:key,
                                                        memory_version:max(self.version,receipt.memory_version))
                        next.bindings[service] = updated
                        try self.persist(next)
                        self.capability=updated
                        self.invalidate()
                        self.stats=nil
                        retries=0
                    }
                    let count = try await client.stats(self.model)
                    try Task.checkCancellation()
                    guard id == self.workerID, count.store_id == key else { return }
                    try self.bind(.init(contract:"learning-v1",ready:true,store_id:key,memory_version:count.memory_version),service:service)
                    self.stats = count
                    self.syncNote = !cfg.preferences.sync ? "同步已暂停" :
                        (self.pendingCount>0 ? "有待同步记录，仅原服务与原库可接收" : "同步完成")
                    if cfg.preferences.sync, self.journal.next(service:service,store:key) != nil { continue }
                    return
                } catch {
                    guard !Task.isCancelled, id == self.workerID else { return }
                    self.syncNote = error.localizedDescription
                    if let http=error as? LearningHTTP, http.status==409 {
                        self.invalidate()
                        self.capability=nil
                        if let h=try? await InferenceClient.health(cfg,.load(cfg)), let c=h.learning,
                           id == self.workerID, !Task.isCancelled { try? self.bind(c,service:service) }
                        return
                    }
                    let code = (error as? LearningHTTP)?.status
                    if code == 401 { self.capability=nil; self.invalidate() }
                    if retries >= 2 || (code != nil && code != 429 && code != 503) { return }
                    retries += 1
                    try? await Task.sleep(for:.seconds(retries*2))
                }
            }
        }
    }
    func remember(_ feedback:LearningFeedback, service:String) throws {
        guard enabled, service == cfg?.credentialSlot, feedback.store_id == bound,
              feedback.evaluated, feedback.target_nai_model == model else {
            throw StudioError("请检查当前学习库、底模与评价选项")
        }
        if let old = journal.rows.first(where:{ $0.id == feedback.event_id }) {
            guard !old.revoked, old.feedback.revision+1 == feedback.revision,
                  old.service==service,old.feedback.a == feedback.a,old.feedback.b == feedback.b else {
                throw StudioError("评价已变更，请重新打开")
            }
        } else if feedback.revision != 1 { throw StudioError("缺少原评价") }
        var next = journal
        next.enqueue(LearningRow(service:service,feedback:feedback))
        try persist(next)
        invalidate()
        refresh()
    }
    func revoke(_ ids: Set<UUID>) throws {
        var next = journal
        for var row in journal.rows where ids.contains(row.id) && !row.revoked {
            row.revoked=true
            row.updated=Date()
            row.feedback.revision+=1
            row.eligibility="none"
            next.enqueue(row)
        }
        try persist(next)
        invalidate()
        refresh()
    }
    func revokeImages(_ ids:Set<UUID>) throws {
        let rows = journal.rows.filter { ids.contains($0.feedback.a.test_id) || ($0.feedback.b.map { ids.contains($0.test_id) } ?? false) }
        if !rows.isEmpty { try revoke(Set(rows.map(\.id))) }
    }
    func export() throws -> URL {
        struct Entry: Encodable { let feedback: LearningFeedback; let revoked:Bool; let synced:Int }
        let values = journal.rows.map { Entry(feedback:$0.feedback,revoked:$0.revoked,synced:$0.synced) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("无间梦境_脱敏评价.json")
        try JSONEncoder().encode(values).write(to:url,options:[.atomic,.completeFileProtection])
        return url
    }
    func accepts(_ hint: LearningHint) -> Bool {
        enabled && !skip && hint.task == task && hint.generation == generation
    }
    func retrieve(stage:String, artists:[LearnedArtist], explicit:[String], continuing:Bool, weak:String = "") async -> LearningHint? {
        lookup?.cancel()
        items=[]
        guard enabled, !skip, let cfg, let current=origin, !current.optedOut,
              current.task==task, current.model==model,
              let key=capability?.store_id, capability?.available==true else { return nil }
        guard !journal.paused(service:cfg.credentialSlot,store:key) else { status="改评或撤回待同步，暂不使用记忆"; return nil }
        let tags = styles.isEmpty ? LearningRules.planningTags(explicit,weak:weak) : LearningRules.normalize(styles)
        guard !tags.isEmpty else { status="可选画风标签，跳过后按原流程分析"; return nil }
        let q = LearningQuery(store_id:key,target_nai_model:model,reference_group:current.group,group_size:current.files.count,
                              stage:stage,mode:mode,style_tags:tags,issue:issue,artists:artists,limit:4,budget_tokens:cfg.preferences.budget)
        generation=UUID()
        let token=generation
        let request = Task<LearningResult,Error> {
            try await withThrowingTaskGroup(of:LearningResult.self) { group in
                group.addTask { try await LearningClient(connection:cfg).retrieve(q) }
                group.addTask { try await Task.sleep(for:.milliseconds(800)); throw URLError(.timedOut) }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        }
        lookup=request
        do {
            let result = try await withTaskCancellationHandler(operation:{try await request.value},onCancel:{request.cancel()})
            guard !Task.isCancelled, generation==token, current==origin, key==result.store_id,
                  result.memory_version >= version, cfg==self.cfg else { return nil }
            if result.memory_version > version {
                try bind(.init(contract:"learning-v1",ready:true,store_id:key,memory_version:result.memory_version),service:cfg.credentialSlot)
            }
            items=LearningRules.filter(result,query:q)
            status=items.isEmpty ? "还没有同类测图，按原流程分析" : (items.contains{$0.delta != nil} ? "找到经多组实测支持的方向" : "仅供参考 · 相似案例")
            return LearningHint(items:items,query:q,task:task,version:version,generation:generation,continuing:continuing)
        } catch {
            if generation==token { status="未取得经验，按原流程分析"; if (error as? LearningHTTP)?.status==409 { refresh() } }
            return nil
        }
    }
    func proof(_ item:LearningItem) async throws -> LearningProof {
        guard enabled,!skip,let cfg,items.contains(where:{$0.id==item.id}) else { throw LearningHTTP(status:404) }
        let token=generation
        let proof=try await LearningClient(connection:cfg).evidence(item.id)
        guard token==generation, proof.id==item.id, proof.memory_version==version else { throw LearningHTTP(status:404) }
        return proof
    }
}

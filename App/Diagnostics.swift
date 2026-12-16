import Foundation
import MetricKit
import UIKit

// Only static event names are recorded. Do not store URLs, credentials, form values or prompt content.
final class Diagnostics: NSObject, MXMetricManagerSubscriber {
    static let shared = Diagnostics()
    private let queue = DispatchQueue(label: "studio.diagnostics", qos: .utility)
    private let defaults = UserDefaults.standard
    private let historyKey = "studio.lifecycle"
    private let metricKey = "studio.metrics"

    func start() {
        mark("启动")
        MXMetricManager.shared.add(self)
    }
    func mark(_ event: StaticString) {
        let now = Date()
        queue.async {
            var items = self.defaults.stringArray(forKey: self.historyKey) ?? []
            items.append(ISO8601DateFormatter().string(from: now) + "  " + event.description)
            self.defaults.set(Array(items.suffix(64)), forKey: self.historyKey)
        }
    }
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let bytes = payload.jsonRepresentation()
            guard bytes.count < 1500000 else { mark("系统诊断报告过大"); continue }
            queue.async { self.defaults.set(bytes, forKey: self.metricKey) }
        }
    }
    @MainActor func report() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let device = UIDevice.current
        let history = defaults.stringArray(forKey: historyKey) ?? []
        let metrics = defaults.data(forKey: metricKey).flatMap { String(data: $0, encoding: .utf8) }
        return (["无间梦境 \(version) · \(device.model) · iOS \(device.systemVersion)", "最近操作（UTC）"] + history + ["系统诊断", metrics ?? "暂未收到系统报告"]).joined(separator: "\n")
    }
}

// Coalesce ordinary snapshots only. A generation receipt is a write barrier:
// never replace it with a later snapshot, and acknowledge the actual disk result.
final class StateWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "atelier.persistence", qos: .utility)
    private let lock = NSLock()
    private struct Snapshot {
        let state: SavedState
        let receipt: CheckedContinuation<Void, Error>?
    }
    private var pending = [Snapshot]()
    private var active = false
    private let write: (SavedState) throws -> Void
    private let failure: (String) -> Void
    init(write: @escaping (SavedState) throws -> Void = Disk.save, failure: @escaping (String) -> Void) {
        self.write = write
        self.failure = failure
    }
    func submit(_ state: SavedState) {
        enqueue(Snapshot(state:state,receipt:nil))
    }
    func commitGeneration(_ state:SavedState) async throws {
        try await withCheckedThrowingContinuation { (ack: CheckedContinuation<Void, Error>) in
            enqueue(Snapshot(state:state,receipt:ack))
        }
    }
    private func enqueue(_ snapshot:Snapshot) {
        lock.lock()
        if let last=pending.last, last.receipt == nil { pending.removeLast() }
        pending.append(snapshot)
        let start = !active
        active = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }
    private func drain() {
        while true {
            lock.lock()
            guard !pending.isEmpty else { active = false; lock.unlock(); return }
            let snapshot = pending.removeFirst()
            lock.unlock()
            do {
                try autoreleasepool { try write(snapshot.state) }
                snapshot.receipt?.resume()
            } catch {
                if let ack=snapshot.receipt { ack.resume(throwing:error) }
                else { failure(error.localizedDescription) }
            }
        }
    }
    func commitDeletion(_ state: SavedState, image: URL?) throws {
        try queue.sync { try removeImages(image.map { [$0] } ?? [], saving: state) }
    }

    func commitBatch(_ state: SavedState, images: [URL]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.removeImages(images, saving: state)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func removeImages(_ urls: [URL], saving state: SavedState) throws {
        let manager = FileManager.default
        var staged: [(source: URL, temporary: URL)] = []
        do {
            for url in urls where manager.fileExists(atPath: url.path) {
                let temporary = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try manager.moveItem(at: url, to: temporary)
                staged.append((url, temporary))
            }
            try write(state)
        } catch {
            var rollbackError: Error?
            for entry in staged.reversed() {
                do { try manager.moveItem(at: entry.temporary, to: entry.source) }
                catch { rollbackError = error }
            }
            throw rollbackError ?? error
        }
        for entry in staged { try? manager.removeItem(at: entry.temporary) }
    }

    func flush() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async { c.resume() }
        }
    }
    func keepLabPhoto(_ digest:String) {
        queue.async {
            guard let url=Disk.labPhoto(digest),!FileManager.default.fileExists(atPath:url.path) else {return}
            do {
                let data=try Data(contentsOf:Disk.root.appendingPathComponent("reference.jpg"))
                guard ModelCache.digest(data)==digest else {return}
                try data.write(to:url,options:[.atomic,.completeFileProtection])
            } catch {self.failure("原图未能归档，请保留原文件")}
        }
    }
    func reference(_ image: UIImage?, original:Data?=nil) {
        queue.async {
            do {
                let file = Disk.root.appendingPathComponent("reference.jpg")
                if let image {
                    try Disk.prepare()
                    guard let data = original ?? image.jpegData(compressionQuality: 0.92) else { throw StudioError("图片编码失败") }
                    try data.write(to: file, options: [.atomic, .completeFileProtection])
                } else if FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.removeItem(at: file)
                }
            } catch { self.failure(error.localizedDescription) }
        }
    }
}

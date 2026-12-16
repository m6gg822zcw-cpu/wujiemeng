import SwiftUI
import UniformTypeIdentifiers
import UIKit

enum StudioDocument {
    case backup(Data)
    case module(AnalysisExtension)

    static let skillType = UTType(importedAs: "com.wujie.artiststudio.skill")
    static let pickerTypes: [UTType] = [skillType, .json, .zip, .plainText, .data]

    static func read(_ url: URL, allowBackup: Bool) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let limit = allowBackup ? 16 * 1024 * 1024 : ExtensionImport.byteLimit
        var coordinationError: NSError?
        var result: Result<Self, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { local in
            result = Result {
                let info = try local.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                guard info.isDirectory != true else { throw StudioError("请选择文件夹中的文件") }
                guard (info.fileSize ?? 0) <= limit else { throw StudioError("文件超过导入大小上限") }
                let data = try Data(contentsOf: local, options: .mappedIfSafe)
                guard !data.isEmpty, data.count <= limit else { throw StudioError("文件为空或超过导入大小上限") }
                return try parse(data, filename: url.lastPathComponent, allowBackup: allowBackup)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw StudioError("文件提供方未返回可读取的副本") }
        return try result.get()
    }

    private static func parse(_ data: Data, filename: String, allowBackup: Bool) throws -> Self {
        if data.starts(with: [0x50, 0x4b, 0x03, 0x04]) {
            return .module(try ExtensionImport.parse(data, filename: "import.zip"))
        }
        let file = URL(fileURLWithPath: filename)
        var ext = file.pathExtension.lowercased()
        if ["download", "txt", "bin"].contains(ext) {
            let original = file.deletingPathExtension().pathExtension.lowercased()
            if ["skill", "json", "md", "js", "zip"].contains(original) { ext = original }
        }
        let prefix = String(decoding: data.prefix(1024), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}")))
        if prefix.lowercased().hasPrefix("<!doctype html") || prefix.lowercased().hasPrefix("<html") {
            throw StudioError("选中的是网页，请从下载项选择原始扩展文件")
        }
        let looksLikeJSON = prefix.hasPrefix("{") || prefix.hasPrefix("[")
        if ext == "json" || (looksLikeJSON && !["js", "md"].contains(ext) &&
            (try? JSONSerialization.jsonObject(with: data)) != nil) {
            let value = try JSONSerialization.jsonObject(with: data)
            if let object = value as? [String: Any], object["artists"] != nil && object["recipes"] != nil {
                guard allowBackup else { throw StudioError("这是画师与配方备份，请从首页菜单导入") }
                return .backup(data)
            }
            return .module(try ExtensionImport.parse(data, filename: file.deletingPathExtension().lastPathComponent + ".json"))
        }
        let name = file.deletingPathExtension().lastPathComponent + "." + ext
        return .module(try ExtensionImport.parse(data, filename: name))
    }
}

// Import a provider-managed document as a local copy before parsing it.
struct StudioDocumentPicker: UIViewControllerRepresentable {
    let multiple: Bool
    let finish: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: StudioDocument.pickerTypes, asCopy: true)
        picker.allowsMultipleSelection = multiple
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finish: ([URL]) -> Void
        init(finish: @escaping ([URL]) -> Void) { self.finish = finish }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish([]) }
    }
}

@MainActor extension StudioStore {
    func importDocuments(_ urls: [URL], allowBackup: Bool) async -> String {
        guard !busy else { return "当前任务正在运行，请在任务结束后导入" }
        busy=true
        defer {busy=false;importStatus=""}
        var messages: [String] = []
        for (index,url) in urls.enumerated() {
            importStatus="正在读取文件 · "+String(index+1)+" / "+String(urls.count)
            do {
                let file = try await Task.detached(priority: .userInitiated) {
                    try StudioDocument.read(url, allowBackup: allowBackup)
                }.value
                switch file {
                case .backup(let data):
                    importStatus="正在核对画师与配方…"
                    try await importBackup(data)
                    messages.append("已导入画师与配方")
                case .module(let item):
                    if NativeModules.includes(item) {
                        messages.append("已由工坊内置，跳过重复安装 · "+item.name)
                        continue
                    }
                    if extensions.contains(where: { $0.kind == item.kind && $0.name == item.name && $0.hooks == item.hooks && $0.source == item.source }) {
                        messages.append("已安装 · " + item.name)
                    } else if let identifier = item.identifier, !identifier.isEmpty,
                              let i = extensions.firstIndex(where: { $0.identifier == identifier && $0.kind == item.kind && $0.restoredCopy != true }) {
                        var updated = item
                        updated.id = extensions[i].id
                        updated.enabled = extensions[i].enabled
                        var list = extensions
                        list[i] = updated
                        try updateExtensions(list)
                        messages.append("已更新 · " + item.name)
                    } else {
                        try updateExtensions(extensions + [item])
                        messages.append("已导入 · " + item.name)
                    }
                }
            } catch {
                messages.append(url.lastPathComponent + " · " + error.localizedDescription)
            }
        }
        return messages.joined(separator: "\n")
    }
}

import Foundation
import UIKit
import WebKit

enum ExtensionHook: String, Codable, CaseIterable {
    case analysis, review, tags
    var label: String {
        switch self { case .analysis: return "参考图反推"; case .review: return "配方复核"; case .tags: return "描述转 TAG" }
    }
}
enum ExtensionKind: String, Codable {
    case preset, skill, plugin
    var label: String { switch self { case .preset: return "预设"; case .skill: return "Skill"; case .plugin: return "插件" } }
}
struct AnalysisExtension: Codable, Identifiable {
    var id = UUID()
    var name: String
    var kind: ExtensionKind
    var hooks: [ExtensionHook]
    var source: String
    var enabled = true
    var identifier: String?
    var restoredCopy:Bool?
}

enum ExtensionBudget {
    // Share the budget fairly. Hand spare capacity from shorter items to longer ones.
    static func divide(_ lengths:[Int],limit:Int) -> [Int] {
        var result=Array(repeating:0,count:lengths.count)
        var space=max(0,limit-max(0,lengths.count-1)*2)
        let order=lengths.indices.sorted { lengths[$0]<lengths[$1] }
        for (offset,index) in order.enumerated() {
            let n=min(lengths[index],space/(order.count-offset))
            result[index]=n
            space-=n
        }
        return result
    }
}

enum ExtensionImport {
    static let byteLimit = 8 * 1024 * 1024
    static func parse(_ data: Data, filename: String) throws -> AnalysisExtension {
        let url = URL(fileURLWithPath: filename)
        let ext = url.pathExtension.lowercased()
        guard data.count <= byteLimit else { throw StudioError("单个扩展文件上限为 8 MB") }
        if ext == "zip" || (ext == "skill" && data.starts(with: [0x50,0x4b])) {
            let files = try ZipContents.read(data, limit: byteLimit) { path in
                let parts = path.split(separator: "/")
                return !parts.contains(where: { $0 == ".." || $0 == "__MACOSX" || $0.hasPrefix(".") }) &&
                    ["json","md","txt","js"].contains(URL(fileURLWithPath: path).pathExtension.lowercased())
            }
            func basename(_ path: String) -> String { URL(fileURLWithPath:path).lastPathComponent.lowercased() }
            if let manifest = files.first(where: { ["manifest.json","plugin.json"].contains(basename($0.name)) }) {
                guard var obj = try JSONSerialization.jsonObject(with: manifest.data) as? [String:Any] else { throw StudioError("manifest.json 格式错误") }
                if let entry = obj["entry"] as? String {
                    let folder = String(manifest.name.dropLast(URL(fileURLWithPath:manifest.name).lastPathComponent.count))
                    guard let item = files.first(where:{ $0.name == folder + entry }),
                          let code = String(data:item.data,encoding:.utf8) else { throw StudioError("找不到入口文件 \(entry)") }
                    obj["source"] = code
                }
                return try parseJSON(obj, fallback:url.deletingPathExtension().lastPathComponent)
            }
            if let skill = files.first(where:{ basename($0.name) == "skill.md" }) {
                var module = try parse(skill.data, filename: "SKILL.md")
                let folder = String(skill.name.dropLast("SKILL.md".count))
                for file in files where file.name.hasPrefix(folder + "references/") {
                    if let text = String(data:file.data,encoding:.utf8) { module.source += "\n\n# \(file.name)\n\(text)" }
                }
                return module
            }
            let supported = files.filter { ["json","js","md","txt"].contains(URL(fileURLWithPath:$0.name).pathExtension.lowercased()) }
            guard supported.count == 1, let item = supported.first else { throw StudioError("ZIP 需要 manifest.json、SKILL.md 或单个扩展文件") }
            return try parse(item.data, filename:item.name)
        }
        guard var text = String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines),
              !text.isEmpty else { throw StudioError("文件为空或非 UTF-8 文本") }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        let name = url.deletingPathExtension().lastPathComponent
        if ext == "json" {
            let value = try JSONSerialization.jsonObject(with: Data(text.utf8))
            if let obj = value as? [String:Any] { return try parseJSON(obj, fallback:name) }
            if let entries = value as? [[String:Any]] { return try parseJSON(["prompts":entries],fallback:name) }
            throw StudioError("无法识别预设或插件 JSON")
        }
        let kind: ExtensionKind
        switch ext { case "md","skill": kind = .skill; case "txt": kind = .preset; case "js": kind = .plugin
        default: throw StudioError("支持 JSON、TXT、Markdown、JS、ZIP 和 .skill") }
        var title = name
        if kind == .skill {
            let lines = text.components(separatedBy:.newlines)
            if lines.first == "---", let close = lines.dropFirst().firstIndex(of:"---"),
               let row = lines[1..<close].first(where:{ $0.hasPrefix("name:") }) {
                title = String(row.dropFirst(5)).trimmingCharacters(in:CharacterSet(charactersIn:" \"'"))
            } else if let heading = lines.first(where:{ $0.hasPrefix("# ") }) { title = String(heading.dropFirst(2)) }
        }
        return AnalysisExtension(name:title.isEmpty ? name : title,kind:kind,hooks:ExtensionHook.allCases,source:text)
    }

    private static func parseJSON(_ obj: [String:Any], fallback: String) throws -> AnalysisExtension {
        let name = obj["name"] as? String ?? fallback
        let rawKind = obj["kind"] as? String ?? "preset"
        guard let kind = ExtensionKind(rawValue:rawKind) else { throw StudioError("未知扩展类型 \(rawKind)") }
        if let version = obj["apiVersion"] as? Int, version != 1 { throw StudioError("此版本支持 apiVersion 1") }
        let hooks = try (obj["hooks"] as? [String] ?? ExtensionHook.allCases.map(\.rawValue)).map { raw in
            guard let value = ExtensionHook(rawValue:raw) else { throw StudioError("未知运行阶段 \(raw)") }
            return value
        }
        var source = obj["source"] as? String ?? obj["instructions"] as? String ?? obj["prompt"] as? String ?? obj["content"] as? String ?? ""
        if kind == .preset, let prompts = obj["prompts"] as? [[String:Any]] {
            var selected = prompts
            if let orders = obj["prompt_order"] as? [[String:Any]], let order = orders.last?["order"] as? [[String:Any]] {
                selected = order.filter { $0["enabled"] as? Bool != false }.compactMap { item in
                    guard let id = item["identifier"] as? String else { return nil }
                    return prompts.first { $0["identifier"] as? String == id }
                }
            }
            source = selected.filter { $0["enabled"] as? Bool != false }.compactMap { $0["content"] as? String }.joined(separator:"\n\n")
        } else if kind == .preset, source.isEmpty { source = obj["main_prompt"] as? String ?? "" }
        guard !hooks.isEmpty, !source.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw StudioError("扩展缺少有效阶段或内容") }
        return AnalysisExtension(name:name,kind:kind,hooks:hooks,source:source, identifier:obj["identifier"] as? String)
    }
}

@MainActor enum LocalAnalysisPlugin {
    // Each plugin gets a fresh worker in an ephemeral, offline document.
    static func run(source: String, input: [String:Any]) async throws -> String {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame:.zero, configuration:cfg)
        defer { view.stopLoading() }
        view.loadHTMLString("""
        <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'; worker-src blob:; script-src blob:; connect-src 'none'"><title>DreamPlugin</title>
        """, baseURL:nil)
        var ready = false
        for _ in 0..<100 {
            try Task.checkCancellation()
            if (try? await view.evaluateJavaScript("document.title")) as? String == "DreamPlugin" { ready = true; break }
            try await Task.sleep(nanoseconds:50_000_000)
        }
        guard ready else { throw StudioError("插件运行环境启动超时") }
        let result = try await view.callAsyncJavaScript(Self.runner, arguments:["source":source,"input":input], in:nil,contentWorld:.page)
        try Task.checkCancellation()
        guard let value = result as? String, !value.isEmpty else { throw StudioError("插件未返回分析结果") }
        return value
    }
    static let runner = #"""
    const suffix = '\n;self.onmessage = async e => { try { const r = await analyze(e.data); const text = typeof r === "string" ? r : JSON.stringify(r); if (!text || text.length > 32000) throw Error("插件输出为空或过长"); self.postMessage({ok:true,text}); } catch(e) { self.postMessage({ok:false,text:String(e.message||e)}); } };';
    const url = URL.createObjectURL(new Blob([source, suffix], {type:"text/javascript"}));
    try {
      return await new Promise((resolve,reject)=>{
        const worker = new Worker(url);
        const timer = setTimeout(()=>finish(false,"插件运行超时"),5000);
        function finish(ok,text){ clearTimeout(timer); worker.terminate(); ok ? resolve(text) : reject(new Error(text)); }
        worker.onmessage = e => finish(e.data?.ok === true, String(e.data?.text || "").slice(0,32000));
        worker.onerror = e => finish(false, e.message || "请检查插件入口 analyze(input)");
        worker.postMessage(input);
      });
    } finally { URL.revokeObjectURL(url); }
    """#
}

@MainActor extension StudioStore {
    private func sampledColors(_ image: UIImage) -> [[Int]] {
        guard let cg = image.cgImage else { return [] }
        var bytes = [UInt8](repeating:0,count:8 * 8 * 4)
        bytes.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data:buffer.baseAddress,width:8,height:8,bitsPerComponent:8,bytesPerRow:32,
                                      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
            ctx.interpolationQuality = .medium
            ctx.draw(cg,in:CGRect(x:0,y:0,width:8,height:8))
        }
        return stride(from:0,to:bytes.count,by:4).map { [Int(bytes[$0]),Int(bytes[$0 + 1]),Int(bytes[$0 + 2])] }
    }

    func deleteExtensions(ids: Set<UUID>) throws {
        guard !busy else { throw StudioError("请等待当前任务结束后再删除扩展") }
        try updateExtensions(extensions.filter { !ids.contains($0.id) })
    }

    func updateExtensions(_ items: [AnalysisExtension]) throws {
        try Disk.prepare()
        try JSONEncoder().encode(items).write(to:Disk.root.appendingPathComponent("extensions-v1.json"),options:[.atomic,.completeFileProtection])
        extensions = items
    }
    func extensionNotes(_ phase: ExtensionHook, goal: String, draft: [String:Any] = [:], limit:Int? = nil) async throws -> String {
        for skipped in extensions where skipped.enabled && skipped.hooks.contains(phase) && NativeModules.includes(skipped) {
            log("扩展跳过",phase.label+" · "+skipped.name+" 已内置")
        }
        let active = extensions.filter { item in
            item.enabled && item.hooks.contains(phase) && !NativeModules.includes(item)
        }
        guard !active.isEmpty else { return "" }
        var input: [String:Any] = ["apiVersion":1,"phase":phase.rawValue,"goal":goal,"draft":draft,"targetNAI":settings.targetNAI,"reference":NSNull()]
        if active.contains(where:{ $0.kind == .plugin }), let ref = reference {
            input["reference"] = ["width":Int(ref.size.width),"height":Int(ref.size.height),"dataURL":try ref.modelDataURL(maxSide:512),"rgb8x8":sampledColors(ref)] as [String:Any]
        }
        var notes: [String] = []
        var labels: [String] = []
        for item in active {
            try Task.checkCancellation()
            do {
                let result: String
                if item.kind == .plugin { result = try await LocalAnalysisPlugin.run(source:item.source,input:input) }
                else { result = item.source }
                notes.append("[\(item.kind.label) · \(item.name)]\n" + result)
                labels.append(item.name)
                log("扩展", phase.label + " · " + item.name + (item.kind == .plugin ? " · 已执行":" · 已读取"))
            } catch {
                try Task.checkCancellation()
                log("扩展失败", phase.label + " · " + item.name + " · " + error.localizedDescription)
            }
        }
        if let limit {
            let quotas=ExtensionBudget.divide(notes.map { $0.prefix(limit+1).count },limit:limit)
            for i in notes.indices {
                let chunk=notes[i].prefix(quotas[i])
                if chunk.endIndex != notes[i].endIndex {
                    log("扩展篇幅",phase.label+" · "+labels[i]+" · "+(chunk.isEmpty ? "本次未使用":"已截短至 \(quotas[i]) 字符"))
                }
                notes[i]=String(chunk)
            }
        }
        return notes.filter{!$0.isEmpty}.joined(separator:"\n\n")
    }
}

// Fingerprint the actual entry file. A matching display name or ID is insufficient.
enum NativeModules {
    static func includes(_ item:AnalysisExtension)->Bool {
        guard item.hooks == [.analysis,.review] else {return false}
        let hash=ModelCache.digest(Data(item.source.utf8))
        switch hash {
        case "ac02b15c90416b88c6a3cb48e1ba755fc38a17c1f92bc554bf1532915cb74016":
            return item.kind == .plugin && item.identifier==HuaPiLibrary.identifier
        case "48d0654f29cda1915af618b4370ff4d840537df503afc7275c61580d32ec3b2a":
            return item.kind == .skill && item.identifier==nil
        case "e64a020fb83304e3518984f8066700ec81d941dd8789277f8c2c6f57446c9e46":
            return item.kind == .skill && item.identifier=="com.wujie.style-recognition"
        case "564bc20c5218db388b4fc68ecf3f702d711fc678d6f13cb3a0130da84712a3ca":
            return item.kind == .skill && item.name=="画风识别" && item.identifier==nil
        default: return false
        }
    }
}

@MainActor extension StudioStore {
    // Commit the backup before changing the active list. A restart between the
    // two writes repeats the migration without replacing earlier backups.
    func archiveNativeCopies() throws {
        let url=Disk.root.appendingPathComponent("extension-archive-42.json")
        var archive=[AnalysisExtension]()
        if FileManager.default.fileExists(atPath:url.path) {
            archive=try JSONDecoder().decode([AnalysisExtension].self,from:Data(contentsOf:url))
        }
        archivedModules=archive
        let old=extensions.filter{ $0.restoredCopy != true && NativeModules.includes($0) }
        guard !old.isEmpty else {return}
        for item in old where !archive.contains(where:{$0.id==item.id && $0.source==item.source}) { archive.append(item) }
        try Disk.prepare()
        try JSONEncoder().encode(archive).write(to:url,options:[.atomic,.completeFileProtection])
        archivedModules=archive
        try updateExtensions(extensions.filter{$0.restoredCopy==true || !NativeModules.includes($0)})
        log("整合","已归档 \(old.count) 项内置原版，保留自定义扩展")
    }

    func restoreEditableCopy(_ item:AnalysisExtension) throws {
        guard !busy else { throw StudioError("请等待当前任务结束") }
        if extensions.contains(where:{$0.restoredCopy==true && $0.source==item.source}) { return }
        var copy=item
        copy.id=UUID()
        copy.restoredCopy=true
        copy.enabled=false
        copy.name+=" · 副本"
        try updateExtensions(extensions+[copy])
    }
}


import SwiftUI

@main @MainActor struct WujieAtelierApp: App {
    @StateObject private var store: StudioStore
    @StateObject private var browser: BrowserEngine
    @StateObject private var agent: AgentEngine

    @State private var pendingDocuments: [URL] = []
    @State private var openingDocument = false

    init() {
        Diagnostics.shared.start()
        let s = StudioStore()
        let b = BrowserEngine()
        _store = StateObject(wrappedValue: s)
        _browser = StateObject(wrappedValue: b)
        _agent = StateObject(wrappedValue: AgentEngine(store: s, browser: b))
    }
    var body: some Scene {
        WindowGroup {
            Group {
                if store.ready { StudioView(store: store, browser: browser, agent: agent) }
                else { ProgressView("正在打开工坊…") }
            }
            .task {
                await ResearchNode.shared.restore()
                await store.restore()
                if !ResearchNode.shared.startupError.isEmpty { store.notice = ResearchNode.shared.startupError }
            }
            .onOpenURL { url in
                guard url.isFileURL else { return }
                pendingDocuments.append(url)
                openPendingDocuments()
            }
            .onChange(of: store.ready) { _, _ in openPendingDocuments() }
        }
    }

    private func openPendingDocuments() {
        guard store.ready, !openingDocument, !pendingDocuments.isEmpty else { return }
        openingDocument = true
        Task {
            var reports: [String] = []
            while !pendingDocuments.isEmpty {
                let url = pendingDocuments.removeFirst()
                reports.append(await store.importDocuments([url], allowBackup: true))
            }
            openingDocument = false
            store.notice = reports.joined(separator: "\n")
        }
    }
}

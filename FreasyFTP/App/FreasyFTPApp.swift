import SwiftUI

@main
struct FreasyFTPApp: App {
    @State private var siteStore = SiteStore()
    @State private var transferManager = TransferManager()
    @State private var session: SessionManager
    @State private var showingNewSiteSheet = false

    init() {
        let transferManager = TransferManager()
        _transferManager = State(initialValue: transferManager)
        _session = State(initialValue: SessionManager(transferManager: transferManager))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(siteStore)
                .environment(session)
                .environment(transferManager)
                .sheet(isPresented: $showingNewSiteSheet) {
                    SiteEditorView(site: Site(), isNew: true) { site, password in
                        siteStore.add(site, password: password)
                    }
                }
        }
        .defaultSize(width: 1000, height: 640)
        .commands {
            CommandGroup(after: .newItem) {
                Button("New Site…") {
                    showingNewSiteSheet = true
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }
    }
}
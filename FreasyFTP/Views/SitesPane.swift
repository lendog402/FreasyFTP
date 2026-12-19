import SwiftUI

struct SitesPane: View {
    @Environment(SiteStore.self) private var store
    @Environment(SessionManager.self) private var session
    @State private var showingNewSiteSheet = false
    @State private var siteToEdit: Site?

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Sites")
                    .font(.headline)
                Spacer()
                Button {
                    showingNewSiteSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.plain)
                .help("Add a site")
            }
            .padding(.horizontal)
            .padding(.vertical, 10)

            Divider()

            // Site list
            List {
                ForEach(store.sites) { site in
                    SiteRow(site: site)
                        .contextMenu {
                            Button("Connect") {
                                connect(to: site)
                            }
                            Button("Edit…") {
                                siteToEdit = site
                            }
                            Button("Delete", role: .destructive) {
                                store.delete(site)
                            }
                        }
                        .onTapGesture(count: 2) {
                            connect(to: site)
                        }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if store.sites.isEmpty {
                    ContentUnavailableView(
                        "No Saved Sites",
                        systemImage: "server.rack",
                        description: Text("Add a site to get started.")
                    )
                }
            }
            .contextMenu {
                Button("New Site…") {
                    showingNewSiteSheet = true
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showingNewSiteSheet) {
            SiteEditorView(site: Site(), isNew: true) { site, password in
                store.add(site, password: password)
            }
        }
        .sheet(item: $siteToEdit) { site in
            SiteEditorView(
                site: site,
                isNew: false,
                initialPassword: store.password(for: site) ?? ""
            ) { updated, password in
                store.update(updated, password: password)
            }
        }
    }

    private func connect(to site: Site) {
        let password = store.password(for: site) ?? ""
        Task {
            await session.connect(to: site, password: password)
        }
    }
}

struct SiteRow: View {
    let site: Site

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(site.name.isEmpty ? "Untitled" : site.name)
                .font(.body)
            Text(site.host)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }
}
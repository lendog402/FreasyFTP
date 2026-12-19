import Foundation
import Observation

@Observable
final class SiteStore {
    private(set) var sites: [Site] = []

    private let saveURL: URL

    init() {
        let fileManager = FileManager.default
        let supportDirectory = fileManager
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!
        let appDirectory = supportDirectory
            .appendingPathComponent("FreasyFTP", isDirectory: true)

        try? fileManager.createDirectory(at: appDirectory, withIntermediateDirectories: true)

        saveURL = appDirectory.appendingPathComponent("sites.json")
        load()
    }

    // MARK: - CRUD

    func add(_ site: Site, password: String) {
        sites.append(site)
        KeychainStore.setPassword(password, for: site.id)
        save()
    }

    func update(_ site: Site, password: String) {
        guard let index = sites.firstIndex(where: { $0.id == site.id }) else { return }
        sites[index] = site
        KeychainStore.setPassword(password, for: site.id)
        save()
    }

    func delete(_ site: Site) {
        sites.removeAll { $0.id == site.id }
        KeychainStore.deletePassword(for: site.id)
        save()
    }

    func password(for site: Site) -> String? {
        KeychainStore.password(for: site.id)
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: saveURL),
              let decoded = try? JSONDecoder().decode([Site].self, from: data) else {
            return
        }
        sites = decoded
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sites) else { return }
        try? data.write(to: saveURL)
    }
}
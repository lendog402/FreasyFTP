import Foundation
import Observation

@Observable
@MainActor
final class SessionManager {
    private(set) var isConnected = false
    private(set) var currentPath = "/"
    private(set) var entries: [RemoteEntry] = []
    private(set) var isLoading = false
    private(set) var error: String?

    private var client: FTPClient?
    var currentSite: Site?
    private let transferManager: TransferManager

    init(transferManager: TransferManager) {
        self.transferManager = transferManager
    }

    // MARK: - Connection

    func connect(to site: Site, password: String) async {
        isLoading = true
        error = nil

        let client = FTPClient(
            host: site.host,
            port: site.port,
            username: site.username,
            password: password
        )
        self.client = client
        self.currentSite = site
        transferManager.setClient(client)

        do {
            try await client.connect()
            try await client.changeDirectory(to: "/")
            currentPath = "/"
            isConnected = true
            await loadDirectory()
        } catch {
            self.error = error.localizedDescription
            disconnect()
        }

        isLoading = false
    }

    func disconnect() {
        Task {
            await client?.disconnect()
            client = nil
            currentSite = nil
            isConnected = false
            currentPath = "/"
            entries = []
        }
    }

    // MARK: - Directory

    func loadDirectory() async {
        guard let client else { return }

        do {
            entries = try await client.list()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func navigate(to path: String) async {
        guard let client else { return }
        isLoading = true

        do {
            try await client.changeDirectory(to: path)
            currentPath = path
            await loadDirectory()
        } catch {
            self.error = error.localizedDescription
        }

        isLoading = false
    }

    func refresh() async {
        await loadDirectory()
    }

    // MARK: - Error handling

    func clearError() {
        error = nil
    }
}
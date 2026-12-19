import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct RemotePane: View {
    @Environment(SessionManager.self) private var session
    @Environment(TransferManager.self) private var transferManager

    var body: some View {
        VStack(spacing: 0) {
            if session.isConnected {
                // Connection bar
                ConnectionBar()

                Divider()

                // Path bar
                PathBar()

                Divider()

                // File list
                FileList()

                // Transfer queue (shown when there are transfers)
                if !transferManager.transfers.isEmpty {
                    Divider()
                    TransferQueueView()
                }
            } else {
                ContentUnavailableView(
                    "Not Connected",
                    systemImage: "network",
                    description: Text("Choose a site from the sidebar to connect.")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ConnectionBar: View {
    @Environment(SessionManager.self) private var session

    var body: some View {
        HStack {
            // Connection indicator
            Circle()
                .fill(session.isConnected ? .green : .gray)
                .frame(width: 8, height: 8)

            Text(siteName)
                .font(.headline)
                .lineLimit(1)

            Spacer()

            // Disconnect button
            Button {
                session.disconnect()
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.plain)
            .help("Disconnect")
        }
        .padding()
        .background(.bar)
    }

    private var siteName: String {
        session.currentSite?.name ?? "Connected"
    }
}

struct PathBar: View {
    @Environment(SessionManager.self) private var session

    var body: some View {
        HStack {
            // Up button
            Button {
                Task {
                    if let parent = parentDirectory {
                        await session.navigate(to: parent)
                    }
                }
            } label: {
                Image(systemName: "arrow.up")
            }
            .buttonStyle(.plain)
            .disabled(parentDirectory == nil || session.currentPath == "/")
            .help("Go to parent directory")

            // Current path
            Text(session.currentPath)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)

            Spacer()

            // Refresh button
            Button {
                Task {
                    await session.refresh()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain)
            .disabled(session.isLoading)
            .help("Refresh")
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var parentDirectory: String? {
        guard session.currentPath != "/",
              !session.currentPath.isEmpty else { return nil }
        let url = URL(fileURLWithPath: session.currentPath)
        let parent = url.deletingLastPathComponent().path
        return parent == "/" ? "/" : parent
    }
}

struct FileList: View {
    @Environment(SessionManager.self) private var session
    @Environment(TransferManager.self) private var transferManager

    var body: some View {
        List {
            ForEach(session.entries) { entry in
                FileRow(entry: entry)
            }
        }
        .listStyle(.inset)
        .overlay {
            if session.entries.isEmpty && !session.isLoading {
                ContentUnavailableView(
                    "Empty folder",
                    systemImage: "folder",
                    description: Text("This folder is empty.")
                )
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers: providers)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }

            let fileName = url.lastPathComponent
            let destinationPath = "\(session.currentPath)/\(fileName)"

            let transfer = Transfer(
                localURL: url,
                remotePath: destinationPath,
                direction: .upload
            )

            Task { @MainActor in
                transferManager.enqueue(transfer)
            }
        }

        return true
    }
}

struct FileRow: View {
    let entry: RemoteEntry
    @Environment(SessionManager.self) private var session
    @Environment(TransferManager.self) private var transferManager

    var body: some View {
        HStack {
            Image(systemName: entry.kind == .directory ? "folder.fill" : "doc.fill")
                .foregroundStyle(entry.kind == .directory ? .blue : .secondary)
                .frame(width: 20)

            Text(entry.name)
                .font(.body)

            Spacer()

            if entry.kind == .file, let size = entry.size {
                Text(formattedSize(size))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let modified = entry.modified {
                Text(modified, format: .dateTime.year().month().day())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            if entry.kind == .file {
                Button {
                    download()
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
            }
        }
    }

    private func formattedSize(_ size: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(size))
    }

    /// Asks where to save the file, then enqueues the download.
    private func download() {
        // Read the values we need before entering the panel callback.
        let directory = session.currentPath
        let name = entry.name
        let manager = transferManager

        let panel = NSSavePanel()
        panel.nameFieldStringValue = name

        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return }

        let remotePath = directory.hasSuffix("/")
            ? directory + name
            : directory + "/" + name

        let transfer = Transfer(
            localURL: url,
            remotePath: remotePath,
            direction: .download
        )

        Task { @MainActor in
            manager.enqueue(transfer)
        }
    }
}

struct TransferQueueView: View {
    @Environment(TransferManager.self) private var transferManager

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text("Transfers")
                    .font(.headline)
                Spacer()
                if !transferManager.transfers.isEmpty {
                    Button("Clear Completed") {
                        transferManager.clearCompleted()
                    }
                    .buttonStyle(.plain)
                    .disabled(!transferManager.transfers.contains { $0.status == .completed || $0.status == .failed })
                }
            }
            .padding()

            Divider()

            // Transfer list
            if transferManager.transfers.isEmpty {
                Spacer()
                Text("No transfers")
                    .foregroundStyle(.secondary)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List {
                    ForEach(transferManager.transfers) { transfer in
                        TransferRow(transfer: transfer)
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(height: 200)
    }
}

struct TransferRow: View {
    let transfer: Transfer

    var body: some View {
        VStack {
            HStack {
                // Direction icon
                Image(systemName: transfer.direction == .upload ? "arrow.up" : "arrow.down")
                    .foregroundStyle(.blue)
                    .frame(width: 20)

                // File name
                Text(transfer.displayName)
                    .font(.body)

                Spacer()

                // Progress text
                Text(transfer.formattedProgress)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Progress bar
            ProgressView(value: transfer.progress ?? 0)
                .progressViewStyle(.linear)
        }
        .padding(.vertical, 2)
    }
}
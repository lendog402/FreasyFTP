import Foundation
import Observation

@Observable
@MainActor
final class TransferManager {
    private(set) var transfers: [Transfer] = []
    private var client: FTPClient?
    private var isProcessing = false

    // MARK: - Client management

    func setClient(_ client: FTPClient?) {
        self.client = client
    }

    // MARK: - Queue management

    func enqueue(_ transfer: Transfer) {
        transfers.append(transfer)
        processQueue()
    }

    func cancel(_ transfer: Transfer) {
        guard let index = transfers.firstIndex(where: { $0.id == transfer.id }) else { return }
        transfers[index].status = .failed
        transfers[index].error = "Cancelled"
        processQueue()
    }

    func clearCompleted() {
        transfers.removeAll { $0.status == .completed || $0.status == .failed }
    }

    // MARK: - Processing

    private func processQueue() {
        guard !isProcessing else { return }
        guard let nextTransfer = transfers.first(where: { $0.status == .queued }) else { return }

        isProcessing = true

        Task {
            await processTransfer(nextTransfer)
            isProcessing = false
            processQueue()  // Process the next one
        }
    }

    private func processTransfer(_ transfer: Transfer) async {
        guard let client else { return }

        // Update status
        if let index = transfers.firstIndex(where: { $0.id == transfer.id }) {
            transfers[index].status = .transferring
        }

        do {
            switch transfer.direction {
            case .upload:
                try await client.upload(from: transfer.localURL, to: transfer.remotePath) { [weak self] bytesTransferred, totalBytes in
                    Task { @MainActor in
                        self?.updateProgress(transfer.id, bytesTransferred: bytesTransferred, totalBytes: totalBytes)
                    }
                }
            case .download:
                try await client.download(from: transfer.remotePath, to: transfer.localURL) { [weak self] bytesTransferred, totalBytes in
                    Task { @MainActor in
                        self?.updateProgress(transfer.id, bytesTransferred: bytesTransferred, totalBytes: totalBytes)
                    }
                }
            }

            // Mark as completed
            if let index = transfers.firstIndex(where: { $0.id == transfer.id }) {
                transfers[index].status = .completed
            }
        } catch {
            // Mark as failed
            if let index = transfers.firstIndex(where: { $0.id == transfer.id }) {
                transfers[index].status = .failed
                transfers[index].error = error.localizedDescription
            }
        }
    }

    private func updateProgress(_ id: UUID, bytesTransferred: Int64, totalBytes: Int64?) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        transfers[index].bytesTransferred = bytesTransferred
        transfers[index].totalBytes = totalBytes
    }
}
import Foundation

struct Transfer: Identifiable, Hashable {
    let id = UUID()
    let localURL: URL
    let remotePath: String
    let direction: Direction
    var status: Status = .queued
    var bytesTransferred: Int64 = 0
    var totalBytes: Int64?
    var error: String?

    enum Direction: String {
        case upload
        case download
    }

    enum Status: String {
        case queued
        case transferring
        case completed
        case failed
    }

    var displayName: String {
        localURL.lastPathComponent
    }

    var progress: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return Double(bytesTransferred) / Double(totalBytes)
    }

    var formattedProgress: String {
        let transferred = ByteCountFormatter.string(fromByteCount: bytesTransferred, countStyle: .file)
        guard let totalBytes else {
            return transferred
        }
        let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        return "\(transferred) / \(total)"
    }
}
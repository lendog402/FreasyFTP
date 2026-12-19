import Foundation

enum FTPError: LocalizedError {
    case notConnected
    case connectionFailed(String)
    case authenticationFailed(String)
    case transferFailed(String)
    case serverError(String)
    case invalidResponse(String)
    case localFileError(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Not connected to the server."
        case .connectionFailed(let message):
            return "Connection failed: \(message)"
        case .authenticationFailed(let message):
            return "Authentication failed: \(message)"
        case .transferFailed(let message):
            return "Transfer failed: \(message)"
        case .serverError(let message):
            return "Server error: \(message)"
        case .invalidResponse(let message):
            return "Invalid server response: \(message)"
        case .localFileError(let message):
            return "Local file error: \(message)"
        }
    }
}
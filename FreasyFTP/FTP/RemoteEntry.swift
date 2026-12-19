import Foundation

struct RemoteEntry: Identifiable, Hashable {
    var id: String { name + kind.rawValue }

    let name: String
    let kind: Kind
    let size: Int?
    let modified: Date?

    enum Kind: String {
        case directory
        case file
    }
}
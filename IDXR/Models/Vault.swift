import Foundation

struct Vault: Codable, Equatable {
    static let currentSchema = 1

    var schemaVersion: Int
    var groups: [PasswordGroup]

    static let empty = Vault(schemaVersion: currentSchema, groups: [])

    var passwordCount: Int {
        groups.reduce(0) { $0 + $1.items.count }
    }
}

struct PasswordGroup: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var items: [PasswordItem]
}

enum PasswordListEntry: Equatable {
    case group(UUID)
    case item(UUID)
}

struct PasswordItem: Codable, Equatable, Identifiable {
    var id: UUID
    var label: String
    var username: String
    var password: String
    var updatedAt: Date
}

extension Date {
    /// Short month, no "at": `30 Nov 2026 12:20 PM`
    var idxrStamp: String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = "d MMM yyyy h:mm a"
        return formatter.string(from: self)
    }
}

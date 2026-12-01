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

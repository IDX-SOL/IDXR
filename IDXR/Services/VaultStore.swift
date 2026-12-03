import CryptoKit
import Foundation

enum AppPaths {
    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("IDXR", isDirectory: true)
    }

    static var vaultURL: URL {
        supportDirectory.appendingPathComponent("vault.enc")
    }

    static var notesDirectory: URL {
        supportDirectory.appendingPathComponent("Notes", isDirectory: true)
    }

    static var tasksDirectory: URL {
        supportDirectory.appendingPathComponent("Tasks", isDirectory: true)
    }
}

enum VaultError: LocalizedError {
    case sealFailed
    case unreadable
    case newerThanApp

    var errorDescription: String? {
        switch self {
        case .sealFailed:
            return "The vault could not be encrypted."
        case .unreadable:
            return "The vault file could not be opened with the key in this Mac’s Keychain."
        case .newerThanApp:
            return "This vault was written by a newer IDXR. Install that newer app to open it."
        }
    }
}

struct LoadedVault {
    var vault: Vault
    var didMigrate: Bool
}

struct VaultStore {
    var vaultURL: URL

    init(vaultURL: URL = AppPaths.vaultURL) {
        self.vaultURL = vaultURL
    }

    func load(key: SymmetricKey) throws -> LoadedVault {
        guard FileManager.default.fileExists(atPath: vaultURL.path) else {
            return LoadedVault(vault: .empty, didMigrate: false)
        }
        let data = try Data(contentsOf: vaultURL)
        let plain: Data
        do {
            let box = try AES.GCM.SealedBox(combined: data)
            plain = try AES.GCM.open(box, using: key)
        } catch {
            throw VaultError.unreadable
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(Vault.self, from: plain)
        if decoded.schemaVersion > Vault.currentSchema {
            throw VaultError.newerThanApp
        }
        let migrated = migrate(decoded)
        return LoadedVault(vault: migrated, didMigrate: migrated != decoded)
    }

    func save(_ vault: Vault, key: SymmetricKey) throws {
        let vault = migrate(vault)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        let plain = try encoder.encode(vault)
        let sealed = try AES.GCM.seal(plain, using: key)
        guard let combined = sealed.combined else { throw VaultError.sealFailed }

        let directory = vaultURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try combined.write(to: vaultURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: vaultURL.path)
    }

    /// Bumps older vaults forward. Add field transforms here before raising `Vault.currentSchema`.
    func migrate(_ vault: Vault) -> Vault {
        guard vault.schemaVersion < Vault.currentSchema else { return vault }
        var vault = vault
        vault.schemaVersion = Vault.currentSchema
        return vault
    }
}

enum NoteCipher {
    private static let magic = Data("IDX1".utf8)

    static func isSealed(_ data: Data) -> Bool {
        data.starts(with: magic)
    }

    static func seal(_ plain: Data, key: SymmetricKey) throws -> Data {
        let sealed = try AES.GCM.seal(plain, using: key)
        guard let combined = sealed.combined else { throw VaultError.sealFailed }
        return magic + combined
    }

    static func open(_ data: Data, key: SymmetricKey) throws -> Data {
        guard data.count > magic.count, isSealed(data) else { throw VaultError.unreadable }
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(magic.count))
            return try AES.GCM.open(box, using: key)
        } catch {
            throw VaultError.unreadable
        }
    }
}

@MainActor
final class VaultSession: ObservableObject {
    enum Phase: Equatable {
        case locked
        case unlocking
        case unlocked
        case failed(String)
    }

    @Published private(set) var phase: Phase = .locked
    @Published private(set) var vault = Vault.empty
    @Published private(set) var lastError: String?

    private var key: SymmetricKey?
    private var unlockTask: Task<Void, Never>?
    private let store: VaultStore
    private let biometric = BiometricLock()
    private var undoStack: [Vault] = []
    private var redoStack: [Vault] = []
    private var dragBaseline: Vault?
    private var suppressUndo = false
    private var applyingUndo = false

    init(store: VaultStore = VaultStore()) {
        self.store = store
    }

    func unlock() {
        guard canStartUnlock else { return }
        unlockTask?.cancel()
        biometric.cancel()
        phase = .unlocking
        lastError = nil
        unlockTask = Task { @MainActor in
            do {
                let key = try await biometric.unlock()
                if Task.isCancelled { return }
                let existed = FileManager.default.fileExists(atPath: store.vaultURL.path)
                let loaded = try store.load(key: key)
                if Task.isCancelled { return }
                self.key = key
                vault = loaded.vault
                phase = .unlocked
                if !existed || loaded.didMigrate {
                    try store.save(loaded.vault, key: key)
                }
            } catch let error as UnlockError where error == .cancelled {
                if !Task.isCancelled { phase = .locked }
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    func lock() {
        unlockTask?.cancel()
        unlockTask = nil
        biometric.cancel()
        key = nil
        vault = .empty
        undoStack.removeAll()
        redoStack.removeAll()
        dragBaseline = nil
        suppressUndo = false
        applyingUndo = false
        phase = .locked
    }

    func undo() {
        guard phase == .unlocked, let step = undoStack.popLast() else { return }
        push(&redoStack, vault)
        applyingUndo = true
        vault = step
        persist()
        applyingUndo = false
    }

    func redo() {
        guard phase == .unlocked, let step = redoStack.popLast() else { return }
        push(&undoStack, vault)
        applyingUndo = true
        vault = step
        persist()
        applyingUndo = false
    }

    func beginDragUndo() {
        guard !applyingUndo, dragBaseline == nil else { return }
        dragBaseline = vault
        suppressUndo = true
    }

    func endDragUndo(moved: Bool) {
        suppressUndo = false
        defer { dragBaseline = nil }
        guard moved, let before = dragBaseline, before != vault else { return }
        push(&undoStack, before)
        redoStack.removeAll()
    }

    func savePassword(id: UUID?, label: String, username: String, password: String, groupName: String) {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let groupName = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        let unchanged = existingUnchanged(id: id, label: label, username: username, password: password, groupName: groupName)
        if unchanged { return }
        mutate { vault in
            let item = PasswordItem(
                id: id ?? UUID(),
                label: label,
                username: username,
                password: password,
                updatedAt: Date()
            )
            if let place = vault.groups.enumerated().compactMap({ groupIndex, group -> (Int, Int)? in
                guard let itemIndex = group.items.firstIndex(where: { $0.id == item.id }) else { return nil }
                return (groupIndex, itemIndex)
            }).first {
                let currentName = vault.groups[place.0].name.trimmingCharacters(in: .whitespacesAndNewlines)
                let sameGroup = currentName.compare(groupName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                if sameGroup {
                    vault.groups[place.0].items[place.1] = item
                    return
                }
            }
            var emptied: [UUID] = []
            for index in vault.groups.indices {
                let hadItem = vault.groups[index].items.contains { $0.id == item.id }
                vault.groups[index].items.removeAll { $0.id == item.id }
                let name = vault.groups[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
                if hadItem, vault.groups[index].items.isEmpty, !name.isEmpty {
                    emptied.append(vault.groups[index].id)
                }
            }
            vault.groups.removeAll { emptied.contains($0.id) }
            if groupName.isEmpty {
                if let index = vault.groups.firstIndex(where: {
                    $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }) {
                    vault.groups[index].items.append(item)
                } else {
                    vault.groups.append(PasswordGroup(id: UUID(), name: "", items: [item]))
                }
            } else if let index = vault.groups.firstIndex(where: { group in
                group.name.compare(groupName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                vault.groups[index].items.append(item)
            } else {
                vault.groups.append(PasswordGroup(id: UUID(), name: groupName, items: [item]))
            }
        }
    }

    private func existingUnchanged(id: UUID?, label: String, username: String, password: String, groupName: String) -> Bool {
        guard let id else { return false }
        guard let group = vault.groups.first(where: { $0.items.contains { $0.id == id } }),
              let item = group.items.first(where: { $0.id == id }) else { return false }
        let sameGroup = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(groupName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        return sameGroup && item.label == label && item.username == username && item.password == password
    }

    func deleteItem(_ id: UUID) {
        mutate { vault in
            for index in vault.groups.indices {
                vault.groups[index].items.removeAll { $0.id == id }
            }
        }
    }

    func addGroup(named name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter a group name." }
        if vault.groups.contains(where: {
            $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            return "A group named \(trimmed) already exists."
        }
        mutate { vault in
            vault.groups.append(PasswordGroup(id: UUID(), name: trimmed, items: []))
        }
        return nil
    }

    func renameGroup(_ id: UUID, to name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter a group name." }
        guard let current = vault.groups.first(where: { $0.id == id }) else { return nil }
        if current.name == trimmed { return nil }
        if current.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame,
           vault.groups.contains(where: {
               $0.id != id && $0.name.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
           }) {
            return "A group named \(trimmed) already exists."
        }
        mutate { vault in
            guard let index = vault.groups.firstIndex(where: { $0.id == id }) else { return }
            vault.groups[index].name = trimmed
        }
        return nil
    }

    /// Rewrites group membership from the visible row order. A password under a group name joins that group.
    /// The modified time stays as it is.
    func applyPasswordOrder(_ rows: [PasswordListEntry]) {
        mutate { vault in
            var itemsByID: [UUID: PasswordItem] = [:]
            for group in vault.groups {
                for item in group.items {
                    itemsByID[item.id] = item
                }
            }
            var groupsByID: [UUID: PasswordGroup] = [:]
            for group in vault.groups {
                groupsByID[group.id] = group
            }
            var orderedGroupIDs: [UUID] = []
            var itemsForGroup: [UUID: [PasswordItem]] = [:]
            var loose: [PasswordItem] = []
            var currentGroup: UUID?
            for row in rows {
                switch row {
                case .group(let id):
                    guard groupsByID[id] != nil else { continue }
                    currentGroup = id
                    if !orderedGroupIDs.contains(id) {
                        orderedGroupIDs.append(id)
                    }
                    if itemsForGroup[id] == nil {
                        itemsForGroup[id] = []
                    }
                case .item(let id):
                    guard let item = itemsByID[id] else { continue }
                    if let currentGroup {
                        itemsForGroup[currentGroup, default: []].append(item)
                    } else {
                        loose.append(item)
                    }
                }
            }
            var result: [PasswordGroup] = []
            if !loose.isEmpty {
                let existingID = vault.groups.first {
                    $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }?.id ?? UUID()
                result.append(PasswordGroup(id: existingID, name: "", items: loose))
            }
            for id in orderedGroupIDs {
                guard var group = groupsByID[id] else { continue }
                group.items = itemsForGroup[id] ?? []
                result.append(group)
            }
            vault.groups = result
        }
    }

    /// Moves a password in the list. `anchor` nil places it on the first line under the group.
    /// The modified time stays as it is.
    func movePassword(_ itemID: UUID, toGroup groupID: UUID, anchor: UUID?, placeAfter: Bool) {
        mutate { vault in
            var moving: PasswordItem?
            for index in vault.groups.indices {
                if let itemIndex = vault.groups[index].items.firstIndex(where: { $0.id == itemID }) {
                    moving = vault.groups[index].items.remove(at: itemIndex)
                    break
                }
            }
            guard let moving else { return }
            guard let groupIndex = vault.groups.firstIndex(where: { $0.id == groupID }) else { return }
            var insertAt = 0
            if let anchor, anchor != itemID,
               let anchorIndex = vault.groups[groupIndex].items.firstIndex(where: { $0.id == anchor }) {
                insertAt = placeAfter ? anchorIndex + 1 : anchorIndex
            }
            let limit = vault.groups[groupIndex].items.count
            vault.groups[groupIndex].items.insert(moving, at: min(max(0, insertAt), limit))
        }
    }

    /// Moves a whole group (name + passwords) one step up or down among the other groups.
    func moveGroup(_ groupID: UUID, down: Bool) {
        mutate { vault in
            guard let index = vault.groups.firstIndex(where: { $0.id == groupID }) else { return }
            let target = down ? index + 1 : index - 1
            guard vault.groups.indices.contains(target) else { return }
            vault.groups.swapAt(index, target)
        }
    }

    /// Removes the group name. Passwords stay on this Mac and can be put in a group from Edit.
    func releaseGroup(_ id: UUID) {
        mutate { vault in
            guard let index = vault.groups.firstIndex(where: { $0.id == id }) else { return }
            if vault.groups[index].items.isEmpty {
                vault.groups.remove(at: index)
            } else {
                vault.groups[index].name = ""
            }
        }
    }

    func deleteGroup(_ id: UUID) {
        mutate { vault in
            vault.groups.removeAll { $0.id == id }
        }
    }

    private var canStartUnlock: Bool {
        switch phase {
        case .locked, .failed:
            return true
        case .unlocking, .unlocked:
            return false
        }
    }

    private func mutate(_ body: (inout Vault) -> Void, recordUndo: Bool = true) {
        guard key != nil else { return }
        let before = vault
        body(&vault)
        vault.groups.removeAll { group in
            group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && group.items.isEmpty
        }
        if recordUndo, !applyingUndo, !suppressUndo, before != vault {
            push(&undoStack, before)
            redoStack.removeAll()
        }
        persist()
    }

    private func push(_ stack: inout [Vault], _ step: Vault) {
        stack.append(step)
        if stack.count > 40 { stack.removeFirst() }
    }

    private func persist() {
        guard let key else { return }
        do {
            try store.save(vault, key: key)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }
}

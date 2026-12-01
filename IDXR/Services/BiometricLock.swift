import CryptoKit
import Foundation
import LocalAuthentication
import Security

enum UnlockError: LocalizedError, Equatable {
    case unavailable(String)
    case cancelled
    case keychain(OSStatus)
    case invalidKey

    var errorDescription: String? {
        switch self {
        case .unavailable(let message):
            return message
        case .cancelled:
            return "Unlock was cancelled."
        case .keychain(let status):
            if status == errSecAuthFailed || status == errSecInteractionNotAllowed {
                return "The vault key is in the Keychain, but this copy of IDXR is not allowed to read it. Install a build signed with the same IDXR Local certificate."
            }
            return "The vault key could not be read from the Keychain (\(status))."
        case .invalidKey:
            return "The vault key in the Keychain is unusable."
        }
    }
}

/// Asks for Touch ID, or the Mac password when no fingerprint is set up, then reads the vault key.
@MainActor
final class BiometricLock {
    private let service = "local.idxr.app"
    private let account = "vault-key"
    private var context: LAContext?

    func cancel() {
        context?.invalidate()
        context = nil
    }

    /// Touch ID, or the Mac password when this Mac has no fingerprint.
    func authenticate(reason: String) async throws {
        _ = try await authorizedContext(reason: reason, reuseDuration: 0)
    }

    func unlock() async throws -> SymmetricKey {
        try await key(reason: "Unlock your passwords")
    }

    /// The same Keychain key the password vault uses, after Touch ID or the Mac password.
    func key(reason: String) async throws -> SymmetricKey {
        let context = try await authorizedContext(reason: reason, reuseDuration: 0)
        if let existing = try readKey(context: context) {
            guard existing.count == 32 else { throw UnlockError.invalidKey }
            return SymmetricKey(data: existing)
        }
        let created = SymmetricKey(size: .bits256)
        let data = created.withUnsafeBytes { Data($0) }
        try storeKey(data, context: context)
        return created
    }

    private func authorizedContext(reason: String, reuseDuration: TimeInterval) async throws -> LAContext {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        context.touchIDAuthenticationAllowableReuseDuration = reuseDuration
        self.context = context
        defer { self.context = nil }

        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            throw UnlockError.unavailable(policyError?.localizedDescription ?? "This Mac cannot ask for Touch ID or your password right now.")
        }

        do {
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .appCancel, .systemCancel:
                throw UnlockError.cancelled
            default:
                throw UnlockError.unavailable(error.localizedDescription)
            }
        }
        return context
    }

    private func readKey(context: LAContext) throws -> Data? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(readQuery(context: context) as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        if status == errSecParam || status == errSecAuthFailed {
            var retryItem: CFTypeRef?
            let retry = SecItemCopyMatching(readQuery(context: nil) as CFDictionary, &retryItem)
            if retry == errSecItemNotFound { return nil }
            guard retry == errSecSuccess, let data = retryItem as? Data else {
                throw UnlockError.keychain(retry)
            }
            return data
        }
        guard status == errSecSuccess, let data = item as? Data else {
            throw UnlockError.keychain(status)
        }
        return data
    }

    private func storeKey(_ data: Data, context: LAContext) throws {
        let status = SecItemAdd(addQuery(data, context: context) as CFDictionary, nil)
        if status == errSecSuccess { return }
        if status == errSecDuplicateItem {
            try updateKey(data, context: context)
            return
        }
        if status == errSecParam || status == errSecAuthFailed {
            let retry = SecItemAdd(addQuery(data, context: nil) as CFDictionary, nil)
            if retry == errSecSuccess { return }
            if retry == errSecDuplicateItem {
                try updateKey(data, context: nil)
                return
            }
            throw UnlockError.keychain(retry)
        }
        throw UnlockError.keychain(status)
    }

    private func updateKey(_ data: Data, context: LAContext?) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(baseQuery(context: context) as CFDictionary, attributes as CFDictionary)
        guard status == errSecSuccess else { throw UnlockError.keychain(status) }
    }

    private func baseQuery(context: LAContext?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
        if let context {
            // The same authorization that just unlocked the section is reused for this read.
            query[kSecUseAuthenticationContext as String] = context
        }
        return query
    }

    private func readQuery(context: LAContext?) -> [String: Any] {
        var query = baseQuery(context: context)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return query
    }

    private func addQuery(_ data: Data, context: LAContext?) -> [String: Any] {
        var query = baseQuery(context: context)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecAttrLabel as String] = "IDXR Vault Key"
        return query
    }
}

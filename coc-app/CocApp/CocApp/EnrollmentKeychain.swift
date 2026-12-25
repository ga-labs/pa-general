import CocCore
import Foundation
import Security

/// Where this iPad's enrollment is kept.
protocol EnrollmentStorage: Sendable {
    /// nil: not enrolled.
    func load() throws -> Enrollment?
    /// Replaces the one before.
    func save(_ enrollment: Enrollment) throws
    /// Throws if a save wouldn't work now. An enrollment code works only once, so this is asked before using it.
    func checkWritable() throws
}

struct KeychainError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
        "\(SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error") (\(status))"
    }
}

/// The Keychain, for this iPad only: not in backups, not synced, and readable only while it is unlocked.
struct EnrollmentKeychain: EnrollmentStorage {
    var service = "com.greenanalyticslabs.coc.enrollment"

    private func item(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    func load() throws -> Enrollment? {
        var query = item("relay")
        query[kSecReturnData] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw KeychainError(status: status) }
        return try JSONDecoder().decode(Enrollment.self, from: data)
    }

    func save(_ enrollment: Enrollment) throws { try write(JSONEncoder().encode(enrollment), "relay") }

    func checkWritable() throws {
        try write(Data("x".utf8), "check")
        try delete("check")
    }

    func delete(_ account: String = "relay") throws {
        let status = SecItemDelete(item(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    /// Updates in place, so a failure leaves the old value.
    private func write(_ data: Data, _ account: String) throws {
        let values: [CFString: Any] = [kSecValueData: data,
                                       kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(item(account) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item(account).merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
}

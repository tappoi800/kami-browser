import CommonCrypto
import CryptoKit
import Foundation
import Security

/// A password as it is kept: only something to compare with.
struct PasswordHash: Codable, Equatable {
    var salt: Data
    var rounds: Int
    var hash: Data

    init(_ password: String, rounds: Int = 300_000) {
        salt = Self.random(16)
        self.rounds = rounds
        hash = Self.derive(password, salt: salt, rounds: rounds)
    }

    func matches(_ password: String) -> Bool {
        let other = Self.derive(password, salt: salt, rounds: rounds)
        return other.count == hash.count && zip(other, hash).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func derive(_ password: String, salt: Data, rounds: Int) -> Data {
        // The same letters may be typed in several ways: bring them to one form.
        let password = Array(password.precomposedStringWithCompatibilityMapping.utf8).map { CChar(bitPattern: $0) }
        let salt = [UInt8](salt)
        var out = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &out, out.count)
        precondition(status == kCCSuccess)
        return Data(out)
    }

    static func random(_ count: Int) -> Data {
        SymmetricKey(size: .init(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }
}

/// What opens a locked profile. It lives in the keychain (which iCloud Keychain carries to the person's
/// other devices), never in a file.
struct ProfileSecret: Codable, Equatable {
    /// Seals the profile's files.
    var key: Data
    var password: PasswordHash
    /// The number Google gives the account that may set a new password.
    var google: String?
    var code: PasswordHash?

    init(password: String) {
        key = PasswordHash.random(32)
        self.password = PasswordHash(password)
    }

    var sealing: SymmetricKey { SymmetricKey(data: key) }

    /// Twenty letters without those that look alike.
    static func newCode() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let picks = (0..<20).map { _ in String(letters.randomElement()!) }
        return stride(from: 0, to: 20, by: 5).map { picks[$0..<$0 + 5].joined() }.joined(separator: "-")
    }

    static func tidy(code: String) -> String { code.uppercased().filter { $0.isLetter || $0.isNumber } }
}

enum Keychain {
    private static let service = "com.tappoi800.kamibrowser.profile"

    private static func query(_ id: String, _ synced: Any) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: id, kSecAttrSynchronizable: synced]
    }

    static func secret(_ id: String) -> ProfileSecret? {
        var query = query(id, kSecAttrSynchronizableAny)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(ProfileSecret.self, from: data)
    }

    @discardableResult
    static func keep(_ secret: ProfileSecret, _ id: String) -> Bool {
        guard let data = try? JSONEncoder().encode(secret) else { return false }
        // Changing in place first: a failure on the way must not lose the key.
        if SecItemUpdate(query(id, kSecAttrSynchronizableAny) as CFDictionary, [kSecValueData: data] as CFDictionary) == errSecSuccess { return true }
        for synced in [true, false] {
            var item = query(id, synced)
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
            if SecItemAdd(item as CFDictionary, nil) == errSecSuccess { return true }
        }
        return false
    }

    static func forget(_ id: String) { SecItemDelete(query(id, kSecAttrSynchronizableAny) as CFDictionary) }
}

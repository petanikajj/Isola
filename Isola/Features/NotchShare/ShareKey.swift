import CryptoKit
import Foundation
import Security

/// The pairing key: 20 Crockford base32 chars shown as "XXXXX-XXXXX-XXXXX-XXXXX". Macs that hold the same
/// key can complete the TLS-PSK handshake; nobody else can.
nonisolated enum ShareKey {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let service = "app.isola.notchshare"
    private static let account = "pairing-key"

    static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: 20)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return generate()   // practically unreachable; never fall back to weak randomness
        }
        return format(String(bytes.map { alphabet[Int($0) & 31] }))   // 256 % 32 == 0: no modulo bias
    }

    /// Canonical form of user input, or nil when it isn't a valid key.
    static func normalize(_ input: String) -> String? {
        let chars: [Character] = input.uppercased().filter { $0 != "-" && !$0.isWhitespace }.map {
            switch $0 {
            case "O": "0"
            case "I", "L": "1"
            default: $0
            }
        }
        guard chars.count == 20, chars.allSatisfy(alphabet.contains) else { return nil }
        return format(String(chars))
    }

    private static func format(_ raw: String) -> String {
        stride(from: 0, to: 20, by: 5).map { i in
            String(raw.dropFirst(i).prefix(5))
        }.joined(separator: "-")
    }

    /// 32-byte TLS pre-shared key derived from the key text; nil if the text isn't a valid key.
    static func psk(for key: String) -> Data? {
        guard let normalized = normalize(key) else { return nil }
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(normalized.utf8)),
                                             salt: Data("isola-share-v1".utf8), outputByteCount: 32)
        return derived.withUnsafeBytes { Data($0) }
    }

    /// Public tag other Macs with the same key recognize; says nothing about the key itself. nil if the text isn't a valid key.
    static func fingerprint(of key: String) -> String? {
        guard let normalized = normalize(key) else { return nil }
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(normalized.utf8)),
                                             salt: Data("isola-share-v1".utf8), info: Data("fingerprint".utf8), outputByteCount: 8)
        return derived.withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
    }

    // MARK: Keychain

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func load() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Updates in place, so a failed save never loses the key that already works.
    @discardableResult static func save(_ key: String) -> Bool {
        let data = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var q = query
        q[kSecValueData as String] = data
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}

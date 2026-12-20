import CommonCrypto
import CryptoKit
import Foundation
import Security

/// v1 wire layout: magic, version byte, salt, CryptoKit combined nonce/ciphertext/tag.
/// The version fixes the KDF cost so files cannot request arbitrary work.
enum BackupEnvelope {
    private static let magic = Data("SMBACKUP".utf8)
    private static let prefix = magic + Data([1])
    private static let saltSize = 16

    enum Failure: LocalizedError {
        case invalid, unsupported, unavailable, emptyPassword

        var errorDescription: String? {
            switch self {
            case .invalid: String(localized: "Incorrect password or damaged backup.")
            case .unsupported: String(localized: "Unsupported encrypted backup version.")
            case .unavailable: String(localized: "Backup encryption is unavailable.")
            case .emptyPassword: String(localized: "Enter a backup password.")
            }
        }
    }

    static func isEncrypted(_ data: Data) -> Bool { data.starts(with: magic) }

    private static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        guard !password.isEmpty else { throw Failure.emptyPassword }
        let bytes = password.precomposedStringWithCanonicalMapping.utf8CString
        var derived = [UInt8](repeating: 0, count: 32)
        let status = bytes.withUnsafeBufferPointer { buffer in
            salt.withUnsafeBytes { raw in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                    buffer.baseAddress, buffer.count - 1,
                    raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &derived, 32)
            }
        }
        guard status == kCCSuccess else { throw Failure.unavailable }
        return SymmetricKey(data: derived)
    }

    static func seal(_ data: Data, password: String) throws -> Data {
        var salt = Data(count: saltSize)
        let status = salt.withUnsafeMutableBytes {
            SecRandomCopyBytes(kSecRandomDefault, saltSize, $0.baseAddress!)
        }
        guard status == errSecSuccess else { throw Failure.unavailable }
        let header = prefix + salt
        let box = try AES.GCM.seal(data, using: key(password, salt: salt), authenticating: header)
        guard let combined = box.combined else { throw Failure.unavailable }
        return header + combined
    }

    static func open(_ data: Data, password: String) throws -> Data {
        guard data.starts(with: prefix) else { throw Failure.unsupported }
        let count = prefix.count + saltSize
        guard data.count >= count + 12 + 16 else { throw Failure.invalid }
        let header = data.prefix(count)
        let secret = try key(password, salt: header.suffix(saltSize))
        do {
            let box = try AES.GCM.SealedBox(combined: data.dropFirst(count))
            return try AES.GCM.open(box, using: secret, authenticating: header)
        } catch {
            throw Failure.invalid
        }
    }
}

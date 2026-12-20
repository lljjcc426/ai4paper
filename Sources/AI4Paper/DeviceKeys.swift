import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Device-bound storage for local builds whose code signature changes on every update.
struct DeviceKeys {
    static let local: Self? = {
        guard SecureEnclave.isAvailable else { return nil }
        let support = URL.applicationSupportDirectory
        #if DEBUG
        return Self(directory: support.appendingPathComponent("AI4Paper-Development.credentials"))
        #else
        return Self(directory: support.appendingPathComponent("AI4Paper.credentials"))
        #endif
    }()

    let directory: URL
    private typealias DeviceKey = SecureEnclave.P256.KeyAgreement.PrivateKey
    private static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256

    private struct Envelope: Codable {
        let wrappedKey: Data
        let encapsulatedKey: Data
        let ciphertext: Data
    }

    // Do not expose the user's endpoint in filenames. The same scope is bound
    // into HPKE so a file moved to another endpoint cannot be used there.
    func file(for scope: String) -> URL {
        let name = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name).appendingPathExtension("a4pkey")
    }

    private func context() -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

    // Missing means eligible for migration. An empty file records explicit removal
    // and prevents an old Keychain entry from being silently reimported.
    func hasKey(for scope: String) -> Bool? {
        let size = try? file(for: scope).resourceValues(forKeys: [.fileSizeKey]).fileSize
        return size.map { $0 > 0 }
    }

    func read(_ scope: String, legacy: () throws -> String) throws -> String {
        let url = file(for: scope)
        guard FileManager.default.fileExists(atPath: url.path) else {
            let token = try legacy()
            if !token.isEmpty { try save(token, for: scope) }
            return token
        }
        let data = try Data(contentsOf: url)
        if data.isEmpty { return "" }
        do {
            let box = try PropertyListDecoder().decode(Envelope.self, from: data)
            let key = try DeviceKey(dataRepresentation: box.wrappedKey, authenticationContext: context())
            var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: Self.suite,
                                               info: Data(scope.utf8), encapsulatedKey: box.encapsulatedKey)
            return String(decoding: try recipient.open(box.ciphertext), as: UTF8.self)
        } catch {
            throw ReadingError("暂时无法读取本机加密的 API Key。请解锁 Mac 后重试，或在「模型设置」重新填写。")
        }
    }

    func save(_ token: String, for scope: String) throws {
        var data = Data()
        if !token.isEmpty {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                               .privateKeyUsage, nil) else {
                throw ReadingError("无法创建本机密钥，未保存 API Key。")
            }
            let key = try DeviceKey(accessControl: access, authenticationContext: context())
            var sender = try HPKE.Sender(recipientKey: key.publicKey, ciphersuite: Self.suite, info: Data(scope.utf8))
            let ciphertext = try sender.seal(Data(token.utf8))
            data = try PropertyListEncoder().encode(Envelope(wrappedKey: key.dataRepresentation,
                                                            encapsulatedKey: sender.encapsulatedKey,
                                                            ciphertext: ciphertext))
        }
        let fm = FileManager.default
        var folder = directory
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        let url = file(for: scope)
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

import Foundation
import CryptoKit

/// Criptografía de Connect, byte-a-byte con Android `ConnectCrypto.kt`
/// (contextos de wire `bitchord-connect/v1 *` para hablar con el escritorio).
enum ConnectCrypto {
    static let nonceBytes = 16

    /// Contextos de wire: mismos strings que Android/desktop para interoperar.
    private static let pairContext = Data("bitchord-connect/v1 pair".utf8)
    private static let keyInfo = Data("bitchord-connect/v1 key".utf8)
    private static let sessionInfo = Data("bitchord-connect/v1 session".utf8)

    static func nonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: nonceBytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    static func randomId() -> String {
        var bytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func generateKeyPair() -> P256.KeyAgreement.PrivateKey {
        P256.KeyAgreement.PrivateKey()
    }

    /// X9.62 uncompressed: 0x04 || X || Y (65 bytes).
    static func encodePublic(_ key: P256.KeyAgreement.PublicKey) -> Data {
        key.x963Representation
    }

    static func decodePublic(_ raw: Data) throws -> P256.KeyAgreement.PublicKey {
        try P256.KeyAgreement.PublicKey(x963Representation: raw)
    }

    static func agree(own: P256.KeyAgreement.PrivateKey, peer: P256.KeyAgreement.PublicKey) throws -> Data {
        let secret = try own.sharedSecretFromKeyAgreement(with: peer)
        return secret.withUnsafeBytes { Data($0) }
    }

    static func transcript(
        clientId: String,
        serverId: String,
        clientNonce: Data,
        serverNonce: Data,
        clientPub: Data,
        serverPub: Data
    ) -> Data {
        var hasher = SHA256()
        hasher.update(data: pairContext)
        hasher.update(data: Data([0]))
        hasher.update(data: Data(clientId.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: Data(serverId.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: clientNonce)
        hasher.update(data: serverNonce)
        hasher.update(data: clientPub)
        hasher.update(data: serverPub)
        return Data(hasher.finalize())
    }

    static func pairingCode(shared: Data, transcript: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: transcript, using: SymmetricKey(data: shared))
        let bytes = Array(mac)
        let n = (UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])) & 0x7fff_ffff
        return String(format: "%06d", n % 1_000_000)
    }

    static func pairingKey(shared: Data, transcript: Data) -> Data {
        hkdf(ikm: shared, salt: transcript, info: keyInfo, length: 32)
    }

    static func sessionKeys(pairingKey: Data, clientNonce: Data, serverNonce: Data) -> (Data, Data) {
        let okm = hkdf(ikm: pairingKey, salt: clientNonce + serverNonce, info: sessionInfo, length: 64)
        return (Data(okm.prefix(32)), Data(okm.suffix(32)))
    }

    /// Canal AES-256-GCM con contador creciente (como Android `Channel`).
    final class Channel {
        private let sendKey: SymmetricKey
        private let receiveKey: SymmetricKey
        private var sendCounter: UInt64 = 0
        private var lastRecv: UInt64 = 0
        private let lock = NSLock()

        init(sendKey: Data, receiveKey: Data) {
            self.sendKey = SymmetricKey(data: sendKey)
            self.receiveKey = SymmetricKey(data: receiveKey)
        }

        func seal(_ plaintext: Data) throws -> Data {
            lock.lock(); defer { lock.unlock() }
            sendCounter &+= 1
            var nonce = Data(count: 12)
            var counter = sendCounter.bigEndian
            withUnsafeBytes(of: &counter) { nonce.replaceSubrange(4..<12, with: $0) }
            let sealed = try AES.GCM.seal(plaintext, using: sendKey, nonce: AES.GCM.Nonce(data: nonce))
            guard let combined = sealed.combined else { throw ConnectCryptoError.sealFailed }
            // Android: 8-byte counter || ciphertext+tag (nonce tail = counter)
            var out = Data()
            withUnsafeBytes(of: &counter) { out.append(contentsOf: $0) }
            // combined = nonce(12) || ciphertext || tag; strip leading nonce, keep cipher+tag
            out.append(combined.dropFirst(12))
            return out
        }

        func open(_ frame: Data) throws -> Data {
            lock.lock(); defer { lock.unlock() }
            guard frame.count > 8 + 16 else { throw ConnectCryptoError.openFailed }
            let counterBE = frame.prefix(8)
            let counter = counterBE.withUnsafeBytes { $0.load(as: UInt64.self).bigEndian }
            guard counter > lastRecv else { throw ConnectCryptoError.replay }
            lastRecv = counter
            var nonce = Data(count: 12)
            nonce.replaceSubrange(4..<12, with: counterBE)
            let body = frame.dropFirst(8)
            let sealed = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: body.dropLast(16), tag: body.suffix(16))
            return try AES.GCM.open(sealed, using: receiveKey)
        }
    }

    private static func hkdf(ikm: Data, salt: Data, info: Data, length: Int) -> Data {
        let key = SymmetricKey(data: ikm)
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: salt, info: info, outputByteCount: length)
        return derived.withUnsafeBytes { Data($0) }
    }
}

enum ConnectCryptoError: Error {
    case sealFailed
    case openFailed
    case replay
}

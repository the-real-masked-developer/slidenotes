import Foundation
import CryptoKit

/// Calculs du partage avec le PC (docs/design/PARTAGE_PC.md) : jumelage par comparaison de code,
/// clé de session, trames chiffrées. Sans état : vérifié avec les vecteurs de `tests/vectors/share-v1.json`.
enum ShareCrypto {
    enum Failure: Error { case badKey, badFrame, badNonce }

    static func sha256(_ parts: Data...) -> Data {
        var hasher = SHA256()
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }

    private static func label(_ text: String) -> Data { Data(text.utf8) }

    /// Engagement de l'appareil (étape 2) : publié avant de connaître le nonce du PC.
    static func commitment(devicePublic: Data, pcPublic: Data, deviceNonce: Data) -> Data {
        sha256(label("SNv1-commit"), devicePublic, pcPublic, deviceNonce)
    }

    /// Code à comparer sur les deux écrans (0…999 999).
    static func code(pcPublic: Data, devicePublic: Data, pcNonce: Data, deviceNonce: Data) -> Int {
        let digest = sha256(label("SNv1-sas"), pcPublic, devicePublic, pcNonce, deviceNonce)
        let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return Int(value % 1_000_000)
    }

    /// « 707 019 »
    static func codeText(_ code: Int) -> String {
        String(format: "%03ld %03ld", code / 1000, code % 1000)
    }

    /// Clé de jumelage `K` (32 octets), à partir de la clé privée de l'appareil et de la clé publique du PC.
    static func pairingKey(privateKey: P256.KeyAgreement.PrivateKey, peerPublic: Data, pcNonce: Data, deviceNonce: Data) throws -> Data {
        guard let peer = try? P256.KeyAgreement.PublicKey(x963Representation: peerPublic) else { throw Failure.badKey }
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        let z = shared.withUnsafeBytes { Data($0) }
        return sha256(label("SNv1-key"), z, pcNonce, deviceNonce)
    }

    static func hmac(_ key: Data, _ parts: Data...) -> Data {
        var mac = HMAC<SHA256>(key: SymmetricKey(data: key))
        for part in parts { mac.update(data: part) }
        return Data(mac.finalize())
    }

    static func deviceProof(_ key: Data) -> Data { hmac(key, label("SNv1-device-ok")) }
    static func pcProof(_ key: Data) -> Data { hmac(key, label("SNv1-pc-ok")) }

    /// Comparaison en temps constant (preuves).
    static func same(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func sessionKey(pairingKey: Data, pcNonce: Data, deviceNonce: Data) -> Data {
        hmac(pairingKey, label("SNv1-session"), pcNonce, deviceNonce)
    }

    /// Sens des trames : 1 = PC → appareil, 2 = appareil → PC.
    static let fromPC: UInt8 = 1
    static let fromDevice: UInt8 = 2

    static func nonce(direction: UInt8, counter: UInt64) -> Data {
        var data = Data([direction, 0, 0, 0])
        withUnsafeBytes(of: counter.bigEndian) { data.append(contentsOf: $0) }
        return data
    }

    /// `nonce ‖ chiffré ‖ étiquette`.
    static func seal(_ plain: Data, key: Data, direction: UInt8, counter: UInt64) throws -> Data {
        let nonce = try AES.GCM.Nonce(data: nonce(direction: direction, counter: counter))
        guard let combined = try AES.GCM.seal(plain, using: SymmetricKey(data: key), nonce: nonce).combined else { throw Failure.badFrame }
        return combined
    }

    /// Refuse une trame au mauvais nonce (rejeu, désordre) ou qui ne se déchiffre pas.
    static func open(_ frame: Data, key: Data, direction: UInt8, counter: UInt64) throws -> Data {
        guard frame.count >= 28, Data(frame.prefix(12)) == nonce(direction: direction, counter: counter) else { throw Failure.badNonce }
        let box = try AES.GCM.SealedBox(combined: frame)
        return try AES.GCM.open(box, using: SymmetricKey(data: key))
    }

    /// Longueur sur 4 octets gros-boutiste, puis le contenu.
    static func framed(_ body: Data) -> Data {
        var data = Data()
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { data.append(contentsOf: $0) }
        data.append(body)
        return data
    }

    static let maxFrame = 8 * 1024 * 1024
}

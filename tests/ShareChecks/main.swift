import Foundation
import CryptoKit

// Vérifie le protocole de partage avec le PC contre les vecteurs communs (mêmes valeurs côté C#).
func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data(("FAIL: " + message + "\n").utf8))
        exit(1)
    }
}

let url = URL(fileURLWithPath: "tests/vectors/share-v1.json")
let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
func b(_ key: String) -> Data { Data(base64Encoded: json[key] as! String)! }

let pcPriv = try P256.KeyAgreement.PrivateKey(rawRepresentation: b("pcPrivate"))
let devPriv = try P256.KeyAgreement.PrivateKey(rawRepresentation: b("devicePrivate"))
require(pcPriv.publicKey.x963Representation == b("pcPublic"), "clé publique du PC")
require(devPriv.publicKey.x963Representation == b("devicePublic"), "clé publique de l'appareil")

let commit = ShareCrypto.commitment(devicePublic: b("devicePublic"), pcPublic: b("pcPublic"), deviceNonce: b("deviceNonce"))
require(commit == b("commitment"), "engagement")
let code = ShareCrypto.code(pcPublic: b("pcPublic"), devicePublic: b("devicePublic"), pcNonce: b("pcNonce"), deviceNonce: b("deviceNonce"))
require(code == json["code"] as! Int, "code à comparer")
require(ShareCrypto.codeText(code) == json["codeText"] as! String, "code affiché")
require(ShareCrypto.codeText(42) == "000 042", "code affiché avec zéros")

let keyDevice = try ShareCrypto.pairingKey(privateKey: devPriv, peerPublic: b("pcPublic"), pcNonce: b("pcNonce"), deviceNonce: b("deviceNonce"))
let keyPC = try ShareCrypto.pairingKey(privateKey: pcPriv, peerPublic: b("devicePublic"), pcNonce: b("pcNonce"), deviceNonce: b("deviceNonce"))
require(keyDevice == b("pairingKey") && keyPC == keyDevice, "clé de jumelage identique des deux côtés")
require(ShareCrypto.deviceProof(keyDevice) == b("deviceProof"), "preuve de l'appareil")
require(ShareCrypto.pcProof(keyDevice) == b("pcProof"), "preuve du PC")
require(ShareCrypto.same(b("pcProof"), b("pcProof")) && !ShareCrypto.same(b("pcProof"), b("deviceProof")), "comparaison des preuves")
require((try? ShareCrypto.pairingKey(privateKey: devPriv, peerPublic: Data([4, 1, 2]), pcNonce: b("pcNonce"), deviceNonce: b("deviceNonce"))) == nil, "clé publique invalide refusée")

let sk = ShareCrypto.sessionKey(pairingKey: keyDevice, pcNonce: b("sessionPcNonce"), deviceNonce: b("sessionDeviceNonce"))
require(sk == b("sessionKey"), "clé de session")
let sealed = try ShareCrypto.seal(b("requestPlain"), key: sk, direction: ShareCrypto.fromPC, counter: 0)
require(sealed == b("requestFrame"), "trame chiffrée du PC")
let request = try ShareCrypto.open(b("requestFrame"), key: sk, direction: ShareCrypto.fromPC, counter: 0)
require(request == b("requestPlain"), "trame du PC relue")
let response = try ShareCrypto.open(b("responseFrame"), key: sk, direction: ShareCrypto.fromDevice, counter: 5)
require(response == b("responsePlain"), "trame de l'appareil relue")
require((try? ShareCrypto.open(b("requestFrame"), key: sk, direction: ShareCrypto.fromPC, counter: 1)) == nil, "rejeu refusé")
require((try? ShareCrypto.open(b("requestFrame"), key: sk, direction: ShareCrypto.fromDevice, counter: 0)) == nil, "mauvais sens refusé")
var tampered = b("requestFrame"); tampered[20] ^= 1
require((try? ShareCrypto.open(tampered, key: sk, direction: ShareCrypto.fromPC, counter: 0)) == nil, "trame modifiée refusée")
require(ShareCrypto.framed(Data([1, 2, 3])) == Data([0, 0, 0, 3, 1, 2, 3]), "longueur de trame")

print("PASS: share protocol v1 (keys, commitment, code, pairing key, proofs, session, frames)")

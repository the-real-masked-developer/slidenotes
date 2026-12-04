import Foundation
import Network
import CryptoKit
import Observation
import UIKit

/// PC jumelé : sa clé est dans le trousseau (`share.pc.<id>`), le reste dans les préférences.
struct PairedPC: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var pairedAt: Date
    var lastSeen: Date?
}

/// Partage avec le PC (docs/design/PARTAGE_PC.md) : l'appareil se rend visible sur le Wi-Fi (Bonjour) seulement
/// si l'option est activée ET que l'app est ouverte. Un PC inconnu ne peut que demander un jumelage, que
/// l'utilisateur accepte en comparant un code ; ensuite tout est chiffré.
@MainActor @Observable
final class LocalShareServer {
    static let shared = LocalShareServer()
    static let enabledKey = "share.enabled"
    static let nameKey = "share.deviceName"
    static let pairedKey = "share.pairedPCs"
    static let serviceType = "_sidenotes._tcp"

    enum Status: Equatable { case off, starting, visible, failed(String) }

    private(set) var enabled: Bool
    private(set) var deviceName: String
    private(set) var paired: [PairedPC] = []
    private(set) var status: Status = .off

    @ObservationIgnored weak var store: LibraryStore?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var sessions: [ObjectIdentifier: ShareSession] = [:]
    @ObservationIgnored private var foreground = false
    @ObservationIgnored private var promptAlert: UIAlertController?
    /// Vérification automatique (CI, app Mac lancée avec `-SidenotesShareTest`) : port prêt, jumelage accepté sans question.
    @ObservationIgnored var onReady: ((UInt16) -> Void)?
    @ObservationIgnored var acceptPairingWithoutAsking = false

    private init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: Self.enabledKey)
        let name = (d.string(forKey: Self.nameKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        deviceName = name.isEmpty ? NotebookEditorModel.deviceLabel : name
        let stored = d.data(forKey: Self.pairedKey).flatMap { try? JSONDecoder().decode([PairedPC].self, from: $0) } ?? []
        // Mac sans trousseau : la clé n'a pas survécu à la fermeture, le PC devra se rejumeler.
        paired = stored.filter { Keychain.data(Self.keyName($0.id)) != nil }
    }

    static func keyName(_ pcID: String) -> String { "share.pc." + pcID }

    // MARK: Réglages

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        refresh()
    }

    func rename(_ text: String) {
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !name.isEmpty, name != deviceName else { return }
        deviceName = name
        UserDefaults.standard.set(name, forKey: Self.nameKey)
        if listener != nil { stop(); refresh() }      // nouveau nom annoncé sur le Wi-Fi
    }

    func forget(_ pc: PairedPC) {
        Keychain.setData(nil, for: Self.keyName(pc.id))
        paired.removeAll { $0.id == pc.id }
        savePaired()
    }

    /// Appelé quand l'app passe au premier plan ou en arrière-plan.
    func setForeground(_ on: Bool) {
        foreground = on
        refresh()
    }

    private func refresh() {
        if enabled && foreground { start() } else { stop() }
    }

    // MARK: Écoute

    private func start() {
        guard listener == nil else { return }
        status = .starting
        do {
            let l = try NWListener(using: .tcp)
            let txt = Self.txtRecord([("id", SyncIO.deviceID), ("v", "1"), ("kind", NotebookEditorModel.deviceLabel)])
            l.service = NWListener.Service(name: deviceName, type: Self.serviceType, domain: nil, txtRecord: txt)
            l.stateUpdateHandler = { [weak self] state in MainActor.assumeIsolated { self?.listenerChanged(state) } }
            l.newConnectionHandler = { [weak self] connection in MainActor.assumeIsolated { self?.accept(connection) } }
            l.start(queue: .main)
            listener = l
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        for session in sessions.values { session.close() }
        sessions = [:]
        cancelPrompt()
        status = .off
    }

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            status = .visible
            if let port = listener?.port?.rawValue { onReady?(port) }
        case .waiting(let error), .failed(let error):
            if case .dns(let code) = error, code == -65570 {   // kDNSServiceErr_PolicyDenied : réseau local refusé
                status = .failed("autorise « Réseau local » pour Sidenotes dans les Réglages de l'appareil")
            } else {
                status = .failed(error.localizedDescription)
            }
            if case .failed = state { listener?.cancel(); listener = nil }
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard sessions.count < 4 else { connection.cancel(); return }
        let session = ShareSession(connection: connection, server: self)
        sessions[ObjectIdentifier(session)] = session
        session.start()
    }

    func ended(_ session: ShareSession) {
        sessions.removeValue(forKey: ObjectIdentifier(session))
    }

    /// Enregistrement TXT de Bonjour : chaînes « clé=valeur » précédées de leur longueur.
    static func txtRecord(_ pairs: [(String, String)]) -> Data {
        var data = Data()
        for (key, value) in pairs {
            let entry = Data("\(key)=\(value)".utf8).prefix(255)
            data.append(UInt8(entry.count))
            data.append(entry)
        }
        return data
    }

    // MARK: Jumelage

    /// Demande à l'utilisateur. Faux si une demande est déjà affichée (une seule à la fois).
    func askPairing(pcName: String, code: String, answer: @escaping (Bool) -> Void) -> Bool {
        if acceptPairingWithoutAsking { answer(true); return true }
        guard promptAlert == nil, let top = Self.topController() else { return false }
        let alert = UIAlertController(
            title: "Jumeler « \(pcName) » ?",
            message: "Ce PC veut copier tes carnets (PDF et sauvegardes). Accepte seulement s'il affiche le même code :\n\n\(code)",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Refuser", style: .cancel) { [weak self] _ in
            self?.promptAlert = nil
            answer(false)
        })
        alert.addAction(UIAlertAction(title: "Le code est le même", style: .default) { [weak self] _ in
            self?.promptAlert = nil
            answer(true)
        })
        promptAlert = alert
        top.present(alert, animated: true)
        return true
    }

    func cancelPrompt() {
        promptAlert?.dismiss(animated: true)
        promptAlert = nil
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    @discardableResult
    func completePairing(pcID: String, name: String, key: Data) -> Bool {
        guard Keychain.setData(key, for: Self.keyName(pcID)) else { return false }
        paired.removeAll { $0.id == pcID }
        paired.append(PairedPC(id: pcID, name: name, pairedAt: .now, lastSeen: nil))
        savePaired()
        return true
    }

    func key(for pcID: String) -> Data? {
        guard paired.contains(where: { $0.id == pcID }) else { return nil }
        return Keychain.data(Self.keyName(pcID))
    }

    func touched(_ pcID: String) {
        guard let i = paired.firstIndex(where: { $0.id == pcID }) else { return }
        paired[i].lastSeen = .now
        savePaired()
    }

    private func savePaired() {
        if let data = try? JSONEncoder().encode(paired) { UserDefaults.standard.set(data, forKey: Self.pairedKey) }
    }

    // MARK: Carnets

    func notebookList() -> [[String: Any]] {
        (store?.documents ?? []).filter { $0.deletedAt == nil }.map { doc -> [String: Any] in
            ["id": doc.id.uuidString, "title": doc.title, "updated": doc.updatedAt.timeIntervalSince1970, "pages": doc.slides.count]
        }
    }

    func exportFile(_ id: UUID, pdf: Bool) async throws -> URL {
        guard let store, store.documents.contains(where: { $0.id == id && $0.deletedAt == nil }) else { throw CocoaError(.fileNoSuchFile) }
        guard let url = try await store.export(id, as: pdf ? .pdf : .native).first else { throw CocoaError(.fileNoSuchFile) }
        return url
    }
}

/// Une connexion d'un PC : jumelage (en clair, puis code à comparer) ou session chiffrée.
@MainActor
final class ShareSession {
    private enum Step { case hello, awaitNonce, awaitUser, awaitAck, session }
    private struct Pairing {
        let pcPublic: Data
        let privateKey: P256.KeyAgreement.PrivateKey
        let devicePublic: Data
        let deviceNonce: Data
    }

    private let connection: NWConnection
    private weak var server: LocalShareServer?
    private var buffer = Data()
    private var step: Step = .hello
    private var closed = false
    private var idle: Task<Void, Never>?
    private var pcID: String?
    private var pcName = "PC"
    private var pairing: Pairing?
    private var pairingKey: Data?
    private var sessionKey: Data?
    private var rx: UInt64 = 0
    private var tx: UInt64 = 0

    init(connection: NWConnection, server: LocalShareServer) {
        self.connection = connection
        self.server = server
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        resetIdle()
        receive()
    }

    func close() {
        guard !closed else { return }
        closed = true
        idle?.cancel()
        if step == .awaitUser { server?.cancelPrompt() }
        connection.cancel()
        server?.ended(self)
    }

    private func resetIdle() {
        idle?.cancel()
        let seconds: UInt64 = step == .awaitUser ? 120 : 60
        idle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            if !Task.isCancelled { self?.close() }
        }
    }

    // MARK: Réception

    private func receive() {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let data { self.buffer.append(data) }
                let more = !complete && error == nil
                Task { await self.process(thenReceive: more) }
            }
        }
    }

    private func process(thenReceive: Bool) async {
        while !closed, let frame = nextFrame() {
            await handle(frame)
        }
        if closed { return }
        if thenReceive { receive() } else { close() }
    }

    private func nextFrame() -> Data? {
        guard buffer.count >= 4 else { return nil }
        let length = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard length <= ShareCrypto.maxFrame else { close(); return nil }
        guard buffer.count >= 4 + length else { return nil }
        let frame = Data(buffer.dropFirst(4).prefix(length))
        buffer = Data(buffer.dropFirst(4 + length))
        return frame
    }

    private func handle(_ frame: Data) async {
        resetIdle()
        if let key = sessionKey {
            guard let plain = try? ShareCrypto.open(frame, key: key, direction: ShareCrypto.fromPC, counter: rx),
                  plain.first == 0, let message = Self.json(plain.dropFirst()) else { close(); return }
            rx += 1
            await request(message)
            return
        }
        guard let message = Self.json(frame), let type = message["t"] as? String else { close(); return }
        switch (type, step) {
        case ("hello", .hello): await hello(message)
        case ("nonce", .awaitNonce): await nonce(message)
        case ("ack", .awaitAck): ack(message)
        default: close()
        }
    }

    // MARK: Jumelage et ouverture de session

    private func hello(_ message: [String: Any]) async {
        guard let server, (message["v"] as? Int) == 1,
              let pc = message["pc"] as? String, !pc.isEmpty, pc.count <= 100 else { close(); return }
        pcID = pc
        pcName = String(((message["name"] as? String) ?? "PC").prefix(60))
        switch message["mode"] as? String {
        case "pair":
            guard let pcPublic = Self.data(message["pub"]),
                  (try? P256.KeyAgreement.PublicKey(x963Representation: pcPublic)) != nil else { close(); return }
            let key = P256.KeyAgreement.PrivateKey()
            let devicePublic = key.publicKey.x963Representation
            let deviceNonce = Self.random()
            pairing = Pairing(pcPublic: pcPublic, privateKey: key, devicePublic: devicePublic, deviceNonce: deviceNonce)
            step = .awaitNonce
            let commit = ShareCrypto.commitment(devicePublic: devicePublic, pcPublic: pcPublic, deviceNonce: deviceNonce)
            _ = await sendJSON(["t": "commit", "dev": SyncIO.deviceID, "name": server.deviceName,
                                "pub": devicePublic.base64EncodedString(), "c": commit.base64EncodedString()])
        case "session":
            guard let pcNonce = Self.data(message["n"]), pcNonce.count == 32 else { close(); return }
            guard let key = server.key(for: pc) else {
                _ = await sendJSON(["t": "unknown"])
                close()
                return
            }
            let deviceNonce = Self.random()
            guard await sendJSON(["t": "welcome", "dev": SyncIO.deviceID, "n": deviceNonce.base64EncodedString()]) else { close(); return }
            sessionKey = ShareCrypto.sessionKey(pairingKey: key, pcNonce: pcNonce, deviceNonce: deviceNonce)
            step = .session
        default:
            close()
        }
    }

    private func nonce(_ message: [String: Any]) async {
        guard let server, let p = pairing, let pcNonce = Self.data(message["n"]), pcNonce.count == 32,
              let key = try? ShareCrypto.pairingKey(privateKey: p.privateKey, peerPublic: p.pcPublic, pcNonce: pcNonce, deviceNonce: p.deviceNonce)
        else { close(); return }
        let code = ShareCrypto.code(pcPublic: p.pcPublic, devicePublic: p.devicePublic, pcNonce: pcNonce, deviceNonce: p.deviceNonce)
        guard await sendJSON(["t": "reveal", "n": p.deviceNonce.base64EncodedString()]) else { close(); return }
        step = .awaitUser
        resetIdle()
        let asked = server.askPairing(pcName: pcName, code: ShareCrypto.codeText(code)) { [weak self] accepted in
            Task { await self?.answered(accepted, key: key) }
        }
        if !asked {
            _ = await sendJSON(["t": "refused", "reason": "busy"])
            close()
        }
    }

    private func answered(_ accepted: Bool, key: Data) async {
        guard !closed, step == .awaitUser else { return }
        guard accepted else {
            _ = await sendJSON(["t": "refused"])
            close()
            return
        }
        pairingKey = key
        step = .awaitAck
        resetIdle()
        _ = await sendJSON(["t": "paired", "proof": ShareCrypto.deviceProof(key).base64EncodedString()])
    }

    private func ack(_ message: [String: Any]) {
        guard let key = pairingKey, let pc = pcID, let proof = Self.data(message["proof"]),
              ShareCrypto.same(proof, ShareCrypto.pcProof(key)) else { close(); return }
        server?.completePairing(pcID: pc, name: pcName, key: key)
        close()
    }

    // MARK: Requêtes chiffrées

    private func request(_ message: [String: Any]) async {
        guard let server, let pc = pcID else { close(); return }
        server.touched(pc)
        switch message["t"] as? String {
        case "list":
            _ = await sendSealedJSON(["t": "list", "notebooks": server.notebookList()])
        case "get":
            guard let text = message["id"] as? String, let id = UUID(uuidString: text) else {
                _ = await sendSealedJSON(["t": "error", "message": "Carnet inconnu"])
                return
            }
            do {
                let url = try await server.exportFile(id, pdf: (message["format"] as? String) != "sidenotes")
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                try await stream(url)
            } catch {
                _ = await sendSealedJSON(["t": "error", "message": error.localizedDescription])
            }
        case "bye":
            close()
        default:
            _ = await sendSealedJSON(["t": "error", "message": "Demande inconnue"])
        }
    }

    private func stream(_ url: URL) async throws {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard await sendSealedJSON(["t": "file", "name": url.lastPathComponent, "size": size]) else { return }
        var hasher = SHA256()
        var sent = 0
        while sent < size, !closed {
            guard let chunk = try handle.read(upToCount: 512 * 1024), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            guard await sendSealed(kind: 1, chunk) else { return }
            sent += chunk.count
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        _ = await sendSealedJSON(["t": "end", "sha256": digest])
    }

    // MARK: Envoi

    private func send(_ body: Data) async -> Bool {
        guard !closed else { return false }
        return await withCheckedContinuation { continuation in
            connection.send(content: ShareCrypto.framed(body), completion: .contentProcessed { error in
                continuation.resume(returning: error == nil)
            })
        }
    }

    private func sendJSON(_ object: [String: Any]) async -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return await send(data)
    }

    private func sendSealedJSON(_ object: [String: Any]) async -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return await sendSealed(kind: 0, data)
    }

    private func sendSealed(kind: UInt8, _ payload: Data) async -> Bool {
        guard let key = sessionKey else { return false }
        var plain = Data([kind])
        plain.append(payload)
        guard let frame = try? ShareCrypto.seal(plain, key: key, direction: ShareCrypto.fromDevice, counter: tx) else { return false }
        tx += 1
        return await send(frame)
    }

    // MARK: Outils

    private static func json(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func data(_ value: Any?) -> Data? {
        (value as? String).flatMap { Data(base64Encoded: $0) }
    }

    private static func random() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}

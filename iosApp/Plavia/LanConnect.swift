import Foundation
import Network
import Combine
import UIKit

/// Plavia Connect en el teléfono: escucha WebSocket LAN + mDNS (clon Android `LanConnect.kt`).
/// Puerto 47231, ruta `/connect`, servicio `_plavia._tcp`.
@MainActor
final class LanConnect: ObservableObject {
    static let shared = LanConnect()

    struct Peer: Identifiable, Equatable {
        let id: String
        var name: String
        var platform: String
        var form: String
    }

    struct PairingRequest: Equatable {
        let name: String
        let platform: String
        let form: String
        let code: String
        let connectionId: ObjectIdentifier
    }

    struct PairedDevice: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        var platform: String
        var pairingKeyBase64: String
    }

    @Published private(set) var enabled: Bool
    @Published var deviceName: String
    @Published private(set) var peers: [Peer] = []
    @Published private(set) var paired: [PairedDevice] = []
    @Published private(set) var pairing: PairingRequest?
    @Published private(set) var listeningPort: UInt16 = 0
    @Published private(set) var statusLine: String = "Apagado"

    private var listener: NWListener?
    private var bonjour: NetService?
    private let deviceId: String
    private var connections: [ObjectIdentifier: ConnectSession] = [:]

    private enum Keys {
        static let enabled = "plavia.connect.enabled"
        static let name = "plavia.connect.name"
        static let paired = "plavia.connect.paired"
        static let deviceId = "plavia.connect.deviceId"
    }

    private init() {
        let defaults = UserDefaults.standard
        if let existing = defaults.string(forKey: Keys.deviceId), !existing.isEmpty {
            deviceId = existing
        } else {
            let id = ConnectCrypto.randomId()
            defaults.set(id, forKey: Keys.deviceId)
            deviceId = id
        }
        enabled = defaults.bool(forKey: Keys.enabled)
        let storedName = defaults.string(forKey: Keys.name) ?? ""
        deviceName = storedName.isEmpty ? UIDevice.current.name : storedName
        if let data = defaults.data(forKey: Keys.paired),
           let list = try? JSONDecoder().decode([PairedDevice].self, from: data) {
            paired = list
        }
        if enabled {
            start()
        }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: Keys.enabled)
        if on { start() } else { stop() }
    }

    func setDeviceName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        deviceName = trimmed.isEmpty ? UIDevice.current.name : trimmed
        UserDefaults.standard.set(deviceName, forKey: Keys.name)
        if enabled {
            stopBonjour()
            startBonjour()
        }
    }

    func acceptPairing() {
        guard let req = pairing, let session = connections[req.connectionId] else { return }
        session.acceptPairing()
        pairing = nil
    }

    func declinePairing() {
        guard let req = pairing, let session = connections[req.connectionId] else {
            pairing = nil
            return
        }
        session.declinePairing()
        connections.removeValue(forKey: req.connectionId)
        pairing = nil
    }

    func forgetPaired(_ id: String) {
        paired.removeAll { $0.id == id }
        persistPaired()
    }

    // MARK: - Listener

    private func start() {
        stop()
        do {
            let params = NWParameters.tcp
            let ws = NWProtocolWebSocket.Options()
            ws.autoReplyPing = true
            params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: ConnectProtocol.defaultPort)!)
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.listeningPort = listener.port?.rawValue ?? ConnectProtocol.defaultPort
                        self.statusLine = "Visible en LAN · puerto \(self.listeningPort)"
                        self.startBonjour()
                    case .failed(let err):
                        self.statusLine = "Error: \(err.localizedDescription)"
                        self.stop()
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                Task { @MainActor in
                    self?.handle(connection: conn)
                }
            }
            listener.start(queue: .global(qos: .userInitiated))
            self.listener = listener
            statusLine = "Arrancando…"
        } catch {
            statusLine = "No se pudo abrir el puerto \(ConnectProtocol.defaultPort)"
            enabled = false
            UserDefaults.standard.set(false, forKey: Keys.enabled)
        }
    }

    private func stop() {
        stopBonjour()
        listener?.cancel()
        listener = nil
        for (_, session) in connections { session.close() }
        connections.removeAll()
        peers = []
        pairing = nil
        listeningPort = 0
        statusLine = "Apagado"
    }

    private func startBonjour() {
        stopBonjour()
        let port = Int32(listeningPort == 0 ? ConnectProtocol.defaultPort : listeningPort)
        let service = NetService(
            domain: "local.",
            type: ConnectProtocol.serviceType,
            name: deviceName,
            port: port
        )
        let txt: [String: Data] = [
            "path": Data(ConnectProtocol.path.utf8),
            "app": Data(ConnectProtocol.appName.utf8),
            "v": Data("\(ConnectProtocol.version)".utf8)
        ]
        service.setTXTRecord(NetService.data(fromTXTRecord: txt))
        service.publish()
        bonjour = service
    }

    private func stopBonjour() {
        bonjour?.stop()
        bonjour = nil
    }

    private func handle(connection: NWConnection) {
        let session = ConnectSession(
            connection: connection,
            deviceId: deviceId,
            deviceName: deviceName,
            pairedKey: { [weak self] peerId in
                self?.paired.first { $0.id == peerId }.flatMap { Data(base64Encoded: $0.pairingKeyBase64) }
            },
            onPeer: { [weak self] peer in
                guard let self else { return }
                if let i = self.peers.firstIndex(where: { $0.id == peer.id }) {
                    self.peers[i] = peer
                } else {
                    self.peers.append(peer)
                }
            },
            onGone: { [weak self] id in
                self?.peers.removeAll { $0.id == id }
            },
            onPairing: { [weak self] req in
                self?.pairing = req
            },
            onPaired: { [weak self] device in
                guard let self else { return }
                self.paired.removeAll { $0.id == device.id }
                self.paired.append(device)
                self.persistPaired()
            }
        )
        connections[ObjectIdentifier(session)] = session
        session.start()
    }

    private func persistPaired() {
        if let data = try? JSONEncoder().encode(paired) {
            UserDefaults.standard.set(data, forKey: Keys.paired)
        }
    }
}

// MARK: - Sesión WebSocket

private final class ConnectSession {
    let connection: NWConnection
    private let deviceId: String
    private let deviceName: String
    private let pairedKey: (String) -> Data?
    private let onPeer: (LanConnect.Peer) -> Void
    private let onGone: (String) -> Void
    private let onPairing: (LanConnect.PairingRequest) -> Void
    private let onPaired: (LanConnect.PairedDevice) -> Void

    private var peerId: String?
    private var peerHello: ConnectTextMessage.Hello?
    private var ownNonce = ConnectCrypto.nonce()
    private var ownKey = ConnectCrypto.generateKeyPair()
    private var pendingPeerPub: Data?
    private var channel: ConnectCrypto.Channel?

    init(
        connection: NWConnection,
        deviceId: String,
        deviceName: String,
        pairedKey: @escaping (String) -> Data?,
        onPeer: @escaping (LanConnect.Peer) -> Void,
        onGone: @escaping (String) -> Void,
        onPairing: @escaping (LanConnect.PairingRequest) -> Void,
        onPaired: @escaping (LanConnect.PairedDevice) -> Void
    ) {
        self.connection = connection
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.pairedKey = pairedKey
        self.onPeer = onPeer
        self.onGone = onGone
        self.onPairing = onPairing
        self.onPaired = onPaired
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.tearDown() }
            if case .cancelled = state { self?.tearDown() }
        }
        connection.start(queue: .global(qos: .userInitiated))
        receive()
    }

    func close() {
        connection.cancel()
    }

    func acceptPairing() {
        guard let peer = peerHello, let peerPub = pendingPeerPub else { return }
        do {
            let remote = try ConnectCrypto.decodePublic(peerPub)
            let shared = try ConnectCrypto.agree(own: ownKey, peer: remote)
            let clientPub = peerPub
            let serverPub = ConnectCrypto.encodePublic(ownKey.publicKey)
            let clientNonce = Data(base64Encoded: peer.nonce) ?? Data()
            let tr = ConnectCrypto.transcript(
                clientId: peer.id,
                serverId: deviceId,
                clientNonce: clientNonce,
                serverNonce: ownNonce,
                clientPub: clientPub,
                serverPub: serverPub
            )
            let key = ConnectCrypto.pairingKey(shared: shared, transcript: tr)
            let (clientSend, serverSend) = ConnectCrypto.sessionKeys(
                pairingKey: key,
                clientNonce: clientNonce,
                serverNonce: ownNonce
            )
            // Listener sends with serverSend, receives clientSend
            channel = ConnectCrypto.Channel(sendKey: serverSend, receiveKey: clientSend)
            onPaired(LanConnect.PairedDevice(
                id: peer.id,
                name: peer.name,
                platform: peer.platform,
                pairingKeyBase64: key.base64EncodedString()
            ))
            sendText(ConnectTextMessage.ready(.init(name: deviceName)))
            Task { @MainActor in
                onPeer(LanConnect.Peer(id: peer.id, name: peer.name, platform: peer.platform, form: peer.form))
            }
        } catch {
            sendText(ConnectTextMessage.error(.init(code: "unpaired", message: error.localizedDescription)))
            connection.cancel()
        }
    }

    func declinePairing() {
        sendText(ConnectTextMessage.error(.init(code: "declined", message: nil)))
        connection.cancel()
    }

    private func tearDown() {
        if let id = peerId {
            Task { @MainActor in onGone(id) }
        }
    }

    private func receive() {
        connection.receiveMessage { [weak self] content, context, _, error in
            guard let self else { return }
            if let error {
                self.connection.cancel()
                _ = error
                return
            }
            if let data = content, !data.isEmpty {
                if let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata,
                   meta.opcode == .text,
                   let text = String(data: data, encoding: .utf8) {
                    self.handleText(text)
                } else if let text = String(data: data, encoding: .utf8), text.first == "{" {
                    self.handleText(text)
                } else if let channel = self.channel {
                    if let plain = try? channel.open(data),
                       let text = String(data: plain, encoding: .utf8) {
                        self.handleSealedText(text)
                    }
                }
            }
            self.receive()
        }
    }

    private func handleText(_ text: String) {
        guard let msg = ConnectTextMessage.parse(text) else { return }
        switch msg {
        case .hello(let hello):
            peerHello = hello
            peerId = hello.id
            let known = pairedKey(hello.id) != nil
            let reply = ConnectTextMessage.Hello(
                id: deviceId,
                name: deviceName,
                platform: "ios",
                form: UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone",
                app: ConnectProtocol.appName,
                nonce: ownNonce.base64EncodedString(),
                known: known
            )
            sendText(ConnectTextMessage.hello(reply))
            if known, let key = pairedKey(hello.id),
               let clientNonce = Data(base64Encoded: hello.nonce) {
                let (clientSend, serverSend) = ConnectCrypto.sessionKeys(
                    pairingKey: key,
                    clientNonce: clientNonce,
                    serverNonce: ownNonce
                )
                channel = ConnectCrypto.Channel(sendKey: serverSend, receiveKey: clientSend)
                sendText(ConnectTextMessage.ready(.init(name: deviceName)))
                Task { @MainActor in
                    onPeer(LanConnect.Peer(id: hello.id, name: hello.name, platform: hello.platform, form: hello.form))
                }
            }
        case .pair(let offer):
            guard let peer = peerHello, let pub = Data(base64Encoded: offer.pub) else { return }
            pendingPeerPub = pub
            // Enviar nuestra clave pública
            let ownPub = ConnectCrypto.encodePublic(ownKey.publicKey).base64EncodedString()
            sendText(ConnectTextMessage.pair(.init(pub: ownPub)))
            do {
                let remote = try ConnectCrypto.decodePublic(pub)
                let shared = try ConnectCrypto.agree(own: ownKey, peer: remote)
                let clientNonce = Data(base64Encoded: peer.nonce) ?? Data()
                let tr = ConnectCrypto.transcript(
                    clientId: peer.id,
                    serverId: deviceId,
                    clientNonce: clientNonce,
                    serverNonce: ownNonce,
                    clientPub: pub,
                    serverPub: ConnectCrypto.encodePublic(ownKey.publicKey)
                )
                let code = ConnectCrypto.pairingCode(shared: shared, transcript: tr)
                Task { @MainActor in
                    onPairing(LanConnect.PairingRequest(
                        name: peer.name,
                        platform: peer.platform,
                        form: peer.form,
                        code: code,
                        connectionId: ObjectIdentifier(self)
                    ))
                }
            } catch {
                sendText(ConnectTextMessage.error(.init(code: "unpaired", message: error.localizedDescription)))
            }
        case .ready:
            if let peer = peerHello {
                Task { @MainActor in
                    onPeer(LanConnect.Peer(id: peer.id, name: peer.name, platform: peer.platform, form: peer.form))
                }
            }
        case .ping(let p):
            sendText(ConnectTextMessage.pong(.init(at: p.at)))
        case .pong, .error:
            break
        }
    }

    private func handleSealedText(_ text: String) {
        // Controles sellados: el espejo completo del reproductor llega en una
        // pasada posterior; por ahora respondemos pings si vienen en claro JSON.
        if let msg = ConnectTextMessage.parse(text), case .ping(let p) = msg {
            if let channel, let data = try? ConnectTextMessage.pong(.init(at: p.at)).jsonData(),
               let sealed = try? channel.seal(data) {
                sendBinary(sealed)
            }
        }
    }

    private func sendText(_ message: ConnectTextMessage) {
        guard let data = try? message.jsonData() else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }

    private func sendBinary(_ data: Data) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
        let context = NWConnection.ContentContext(identifier: "bin", metadata: [meta])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    }
}


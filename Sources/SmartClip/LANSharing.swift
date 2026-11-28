import Combine
import CryptoKit
import Foundation
import Network

struct LANSharePeer: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

enum LANPairingDirection: Sendable {
    case sending
    case receiving
}

struct LANPairingPrompt: Identifiable, Sendable {
    let id: UUID
    let peerName: String
    let verificationCode: String
    let direction: LANPairingDirection
}

struct LANReceivedClip: Sendable {
    let sessionID: UUID
    let peerName: String
    let payload: ClipPayload
    let sensitive: Bool
}

enum LANShareError: LocalizedError {
    case invalidMessage
    case messageTooLarge
    case peerUnavailable
    case unsupportedFiles

    var errorDescription: String? {
        switch self {
        case .invalidMessage: L10n.text("The nearby transfer could not be verified.")
        case .messageTooLarge: L10n.text("The nearby transfer is larger than 30 MB.")
        case .peerUnavailable: L10n.text("The nearby Mac is no longer available.")
        case .unsupportedFiles: L10n.text("File references cannot be sent to another Mac yet.")
        }
    }
}

struct LANSessionSecrets: Sendable {
    let key: SymmetricKey
    let verificationCode: String
}

enum LANShareCrypto {
    private static let protocolLabel = Data("SmartClip-LAN-v1".utf8)

    static func derive(
        localPrivateKey: Curve25519.KeyAgreement.PrivateKey,
        remotePublicKeyData: Data,
        requestID: UUID
    ) throws -> LANSessionSecrets {
        let remotePublicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: remotePublicKeyData)
        let localPublicKey = localPrivateKey.publicKey.rawRepresentation
        let orderedKeys = [localPublicKey, remotePublicKeyData].sorted { $0.lexicographicallyPrecedes($1) }
        var transcript = protocolLabel
        transcript.append(Data(requestID.uuidString.lowercased().utf8))
        transcript.append(orderedKeys[0])
        transcript.append(orderedKeys[1])
        let digest = Data(SHA256.hash(data: transcript))
        let sharedSecret = try localPrivateKey.sharedSecretFromKeyAgreement(with: remotePublicKey)
        let key = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: digest,
            sharedInfo: protocolLabel,
            outputByteCount: 32
        )
        let number = digest.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000
        return LANSessionSecrets(key: key, verificationCode: String(format: "%06u", number))
    }

    static func seal(_ message: LANSecureMessage, using key: SymmetricKey, requestID: UUID) throws -> Data {
        let plaintext = try propertyListEncoder.encode(message)
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: associatedData(requestID))
        guard let combined = box.combined else { throw LANShareError.invalidMessage }
        return combined
    }

    static func open(_ data: Data, using key: SymmetricKey, requestID: UUID) throws -> LANSecureMessage {
        let box = try AES.GCM.SealedBox(combined: data)
        let plaintext = try AES.GCM.open(box, using: key, authenticating: associatedData(requestID))
        return try PropertyListDecoder().decode(LANSecureMessage.self, from: plaintext)
    }

    private static func associatedData(_ requestID: UUID) -> Data {
        protocolLabel + Data(requestID.uuidString.lowercased().utf8)
    }

    fileprivate static var propertyListEncoder: PropertyListEncoder {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }
}

struct LANClipEnvelope: Codable, Sendable {
    let payload: ClipPayload
    let sensitive: Bool
    let sentAt: Date
}

enum LANSecureMessage: Codable, Sendable {
    case accept
    case reject
    case clip(LANClipEnvelope)
    case receipt(success: Bool, detail: String?)
}

fileprivate enum LANWireMessage: Codable, Sendable {
    case hello(requestID: UUID, deviceName: String, publicKey: Data)
    case helloAck(requestID: UUID, deviceName: String, publicKey: Data)
    case encrypted(requestID: UUID, data: Data)
    case reject(requestID: UUID)
}

enum LANTransportEvent: Sendable {
    case peers([LANSharePeer])
    case pairing(LANPairingPrompt)
    case received(LANReceivedClip)
    case completed(String)
    case failed(String)
}

@MainActor
final class LANSharingService: ObservableObject {
    @Published private(set) var peers: [LANSharePeer] = []
    @Published private(set) var pendingPairing: LANPairingPrompt?
    @Published private(set) var statusMessage = ""
    @Published private(set) var isRunning = false

    var onReceive: (@MainActor (LANReceivedClip) async -> Bool)?
    private let transport: LANSharingTransport
    private var eventTask: Task<Void, Never>?

    init(transport: LANSharingTransport = LANSharingTransport()) {
        self.transport = transport
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        statusMessage = L10n.text("Looking for nearby Macs…")
        eventTask?.cancel()
        eventTask = Task { [weak self, transport] in
            let events = await transport.start()
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                await self.handle(event)
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        peers = []
        pendingPairing = nil
        statusMessage = L10n.text("Nearby sharing is off.")
        eventTask?.cancel()
        eventTask = nil
        Task { [transport] in await transport.stop() }
    }

    func send(_ payload: ClipPayload, sensitive: Bool, to peer: LANSharePeer) async throws {
        guard payload.kind != .files else { throw LANShareError.unsupportedFiles }
        statusMessage = L10n.text("Connecting to %@…", peer.name)
        try await transport.send(payload, sensitive: sensitive, to: peer.id)
    }

    func respond(to prompt: LANPairingPrompt, accepted: Bool) {
        if pendingPairing?.id == prompt.id { pendingPairing = nil }
        statusMessage = accepted
            ? L10n.text("Waiting for %@ to confirm code %@…", prompt.peerName, prompt.verificationCode)
            : L10n.text("Nearby transfer cancelled.")
        Task { [transport] in await transport.respond(sessionID: prompt.id, accepted: accepted) }
    }

    private func handle(_ event: LANTransportEvent) async {
        switch event {
        case .peers(let peers):
            self.peers = peers
            if pendingPairing == nil {
                statusMessage = peers.isEmpty
                    ? L10n.text("No nearby Macs found.")
                    : L10n.text("%@ nearby Macs available.", String(peers.count))
            }
        case .pairing(let prompt):
            if let current = pendingPairing, current.id != prompt.id {
                await transport.respond(sessionID: prompt.id, accepted: false)
                return
            }
            pendingPairing = prompt
            statusMessage = L10n.text("Confirm code %@ on both Macs.", prompt.verificationCode)
        case .received(let clip):
            let success = await onReceive?(clip) ?? false
            await transport.finishReceive(
                sessionID: clip.sessionID,
                success: success,
                detail: success ? nil : L10n.text("The receiving Mac could not store the entry.")
            )
        case .completed(let message):
            pendingPairing = nil
            statusMessage = message
        case .failed(let message):
            pendingPairing = nil
            statusMessage = message
        }
    }
}

actor LANSharingTransport {
    private enum Role: Sendable { case sender, receiver }

    private struct Session {
        let id: UUID
        let role: Role
        let connection: NWConnection
        let privateKey: Curve25519.KeyAgreement.PrivateKey
        var requestID: UUID?
        var peerName: String
        var secrets: LANSessionSecrets?
        var localAccepted = false
        var remoteAccepted = false
        var sentClip = false
        var outboundEnvelope: LANClipEnvelope?
        var receiveBuffer = Data()
    }

    private static let serviceType = "_smartclip._tcp"
    private static let serviceNameSeparator = " · SmartClip "
    private static let maximumFrameBytes = 30 * 1_024 * 1_024
    private let queue = DispatchQueue(label: "dev.smartclip.lan-sharing", qos: .utility)
    private let deviceName: String
    private let serviceName: String
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var endpoints: [String: NWEndpoint] = [:]
    private var sessions: [UUID: Session] = [:]
    private var continuation: AsyncStream<LANTransportEvent>.Continuation?

    init(deviceName: String = Host.current().localizedName ?? "Mac") {
        self.deviceName = deviceName
        self.serviceName = "\(deviceName)\(Self.serviceNameSeparator)\(UUID().uuidString.prefix(8))"
    }

    func start() -> AsyncStream<LANTransportEvent> {
        stopNetworkObjects()
        let stream = AsyncStream<LANTransportEvent> { continuation in
            self.continuation = continuation
        }
        do {
            let listener = try NWListener(using: .tcp)
            listener.service = NWListener.Service(name: serviceName, type: Self.serviceType)
            listener.newConnectionHandler = { [weak self] connection in
                Task { await self?.accept(connection) }
            }
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state {
                    Task { await self?.emit(.failed(L10n.text("Nearby sharing failed: %@", error.localizedDescription))) }
                }
            }
            listener.start(queue: queue)
            self.listener = listener

            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = false
            let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: parameters)
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                Task { await self?.update(results) }
            }
            browser.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state {
                    Task { await self?.emit(.failed(L10n.text("Nearby discovery failed: %@", error.localizedDescription))) }
                }
            }
            browser.start(queue: queue)
            self.browser = browser
        } catch {
            emit(.failed(L10n.text("Nearby sharing failed: %@", error.localizedDescription)))
        }
        return stream
    }

    func stop() {
        stopNetworkObjects()
        continuation?.finish()
        continuation = nil
    }

    func send(_ payload: ClipPayload, sensitive: Bool, to peerID: String) throws {
        guard let endpoint = endpoints[peerID] else { throw LANShareError.peerUnavailable }
        let connection = NWConnection(to: endpoint, using: .tcp)
        let sessionID = UUID()
        let requestID = UUID()
        sessions[sessionID] = Session(
            id: sessionID,
            role: .sender,
            connection: connection,
            privateKey: Curve25519.KeyAgreement.PrivateKey(),
            requestID: requestID,
            peerName: peerID,
            outboundEnvelope: LANClipEnvelope(payload: payload, sensitive: sensitive, sentAt: .now)
        )
        configure(connection, sessionID: sessionID)
        connection.stateUpdateHandler = { [weak self] state in
            Task { await self?.connectionStateChanged(state, sessionID: sessionID) }
        }
        connection.start(queue: queue)
    }

    func respond(sessionID: UUID, accepted: Bool) {
        guard var session = sessions[sessionID] else { return }
        guard accepted else {
            if session.secrets != nil { try? sendSecure(.reject, session: session) }
            else if let requestID = session.requestID { try? sendWire(.reject(requestID: requestID), on: session.connection) }
            session.connection.cancel()
            sessions.removeValue(forKey: sessionID)
            return
        }
        guard session.secrets != nil else { return }
        session.localAccepted = true
        sessions[sessionID] = session
        do {
            try sendSecure(.accept, session: session)
            try maybeSendClip(sessionID: sessionID)
        } catch {
            fail(sessionID, error: error)
        }
    }

    func finishReceive(sessionID: UUID, success: Bool, detail: String?) {
        guard let session = sessions[sessionID] else { return }
        do { try sendSecure(.receipt(success: success, detail: detail), session: session) }
        catch { emit(.failed(error.localizedDescription)) }
        session.connection.cancel()
        sessions.removeValue(forKey: sessionID)
    }

    private func accept(_ connection: NWConnection) {
        let sessionID = UUID()
        sessions[sessionID] = Session(
            id: sessionID,
            role: .receiver,
            connection: connection,
            privateKey: Curve25519.KeyAgreement.PrivateKey(),
            requestID: nil,
            peerName: L10n.text("Nearby Mac")
        )
        configure(connection, sessionID: sessionID)
        connection.stateUpdateHandler = { [weak self] state in
            Task { await self?.connectionStateChanged(state, sessionID: sessionID) }
        }
        connection.start(queue: queue)
    }

    private func configure(_ connection: NWConnection, sessionID: UUID) {
        receiveNext(on: connection, sessionID: sessionID)
    }

    private func connectionStateChanged(_ state: NWConnection.State, sessionID: UUID) {
        guard let session = sessions[sessionID] else { return }
        switch state {
        case .ready where session.role == .sender:
            guard let requestID = session.requestID else { return }
            do {
                try sendWire(.hello(
                    requestID: requestID,
                    deviceName: deviceName,
                    publicKey: session.privateKey.publicKey.rawRepresentation
                ), on: session.connection)
            } catch { fail(sessionID, error: error) }
        case .failed(let error):
            fail(sessionID, error: error)
        case .cancelled:
            sessions.removeValue(forKey: sessionID)
        default:
            break
        }
    }

    private func receiveNext(on connection: NWConnection, sessionID: UUID) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1_024) { [weak self] data, _, complete, error in
            Task {
                await self?.received(data, complete: complete, error: error, sessionID: sessionID)
            }
        }
    }

    private func received(_ data: Data?, complete: Bool, error: NWError?, sessionID: UUID) {
        guard var session = sessions[sessionID] else { return }
        if let data { session.receiveBuffer.append(data) }
        sessions[sessionID] = session
        do { try parseFrames(sessionID: sessionID) }
        catch { fail(sessionID, error: error); return }
        if let error { fail(sessionID, error: error); return }
        if complete { sessions.removeValue(forKey: sessionID); return }
        if let connection = sessions[sessionID]?.connection { receiveNext(on: connection, sessionID: sessionID) }
    }

    private func parseFrames(sessionID: UUID) throws {
        while var session = sessions[sessionID], session.receiveBuffer.count >= 4 {
            let length = session.receiveBuffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard length <= Self.maximumFrameBytes else { throw LANShareError.messageTooLarge }
            let total = 4 + Int(length)
            guard session.receiveBuffer.count >= total else { return }
            let frame = session.receiveBuffer.subdata(in: 4..<total)
            session.receiveBuffer.removeSubrange(0..<total)
            sessions[sessionID] = session
            let message = try PropertyListDecoder().decode(LANWireMessage.self, from: frame)
            try handle(message, sessionID: sessionID)
        }
    }

    private func handle(_ message: LANWireMessage, sessionID: UUID) throws {
        guard var session = sessions[sessionID] else { return }
        switch message {
        case .hello(let requestID, let peerName, let publicKey):
            guard session.role == .receiver else { throw LANShareError.invalidMessage }
            let secrets = try LANShareCrypto.derive(
                localPrivateKey: session.privateKey,
                remotePublicKeyData: publicKey,
                requestID: requestID
            )
            session.requestID = requestID
            session.peerName = peerName
            session.secrets = secrets
            sessions[sessionID] = session
            try sendWire(.helloAck(
                requestID: requestID,
                deviceName: deviceName,
                publicKey: session.privateKey.publicKey.rawRepresentation
            ), on: session.connection)
            emit(.pairing(LANPairingPrompt(
                id: sessionID,
                peerName: peerName,
                verificationCode: secrets.verificationCode,
                direction: .receiving
            )))
        case .helloAck(let requestID, let peerName, let publicKey):
            guard session.role == .sender, session.requestID == requestID else { throw LANShareError.invalidMessage }
            let secrets = try LANShareCrypto.derive(
                localPrivateKey: session.privateKey,
                remotePublicKeyData: publicKey,
                requestID: requestID
            )
            session.peerName = peerName
            session.secrets = secrets
            sessions[sessionID] = session
            emit(.pairing(LANPairingPrompt(
                id: sessionID,
                peerName: peerName,
                verificationCode: secrets.verificationCode,
                direction: .sending
            )))
        case .encrypted(let requestID, let data):
            guard session.requestID == requestID, let secrets = session.secrets else {
                throw LANShareError.invalidMessage
            }
            let secure = try LANShareCrypto.open(data, using: secrets.key, requestID: requestID)
            switch secure {
            case .accept:
                session.remoteAccepted = true
                sessions[sessionID] = session
                try maybeSendClip(sessionID: sessionID)
            case .reject:
                emit(.failed(L10n.text("%@ declined the nearby transfer.", session.peerName)))
                session.connection.cancel()
                sessions.removeValue(forKey: sessionID)
            case .clip(let envelope):
                guard session.role == .receiver, session.localAccepted, session.remoteAccepted else {
                    throw LANShareError.invalidMessage
                }
                guard envelope.payload.kind != .files else { throw LANShareError.unsupportedFiles }
                emit(.received(LANReceivedClip(
                    sessionID: sessionID,
                    peerName: session.peerName,
                    payload: envelope.payload,
                    sensitive: envelope.sensitive
                )))
            case .receipt(let success, let detail):
                guard session.role == .sender else { throw LANShareError.invalidMessage }
                emit(success
                    ? .completed(L10n.text("Sent securely to %@.", session.peerName))
                    : .failed(detail ?? L10n.text("%@ could not store the entry.", session.peerName)))
                session.connection.cancel()
                sessions.removeValue(forKey: sessionID)
            }
        case .reject(let requestID):
            guard session.requestID == requestID else { throw LANShareError.invalidMessage }
            emit(.failed(L10n.text("%@ declined the nearby transfer.", session.peerName)))
            session.connection.cancel()
            sessions.removeValue(forKey: sessionID)
        }
    }

    private func maybeSendClip(sessionID: UUID) throws {
        guard var session = sessions[sessionID], session.role == .sender,
              session.localAccepted, session.remoteAccepted, !session.sentClip,
              let envelope = session.outboundEnvelope else { return }
        session.sentClip = true
        sessions[sessionID] = session
        try sendSecure(.clip(envelope), session: session)
    }

    private func sendSecure(_ message: LANSecureMessage, session: Session) throws {
        guard let requestID = session.requestID, let secrets = session.secrets else {
            throw LANShareError.invalidMessage
        }
        let data = try LANShareCrypto.seal(message, using: secrets.key, requestID: requestID)
        try sendWire(.encrypted(requestID: requestID, data: data), on: session.connection)
    }

    private func sendWire(_ message: LANWireMessage, on connection: NWConnection) throws {
        let encoded = try LANShareCrypto.propertyListEncoder.encode(message)
        guard encoded.count <= Self.maximumFrameBytes else { throw LANShareError.messageTooLarge }
        var length = UInt32(encoded.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(encoded)
        connection.send(content: frame, completion: .contentProcessed { _ in })
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        var endpoints: [String: NWEndpoint] = [:]
        var peers: [LANSharePeer] = []
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint, name != serviceName else { continue }
            let id = result.endpoint.debugDescription
            endpoints[id] = result.endpoint
            let displayName = name.components(separatedBy: Self.serviceNameSeparator).first ?? name
            peers.append(LANSharePeer(id: id, name: displayName))
        }
        self.endpoints = endpoints
        emit(.peers(peers.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }))
    }

    private func fail(_ sessionID: UUID, error: Error) {
        if let session = sessions.removeValue(forKey: sessionID) { session.connection.cancel() }
        emit(.failed(L10n.text("Nearby transfer failed: %@", error.localizedDescription)))
    }

    private func emit(_ event: LANTransportEvent) {
        continuation?.yield(event)
    }

    private func stopNetworkObjects() {
        listener?.cancel()
        browser?.cancel()
        sessions.values.forEach { $0.connection.cancel() }
        listener = nil
        browser = nil
        endpoints = [:]
        sessions = [:]
    }
}

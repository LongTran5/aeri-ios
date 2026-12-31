import Foundation
import Network
import UIKit

enum AeriLinkError: LocalizedError {
    case invalidCode
    case notAeri
    case wrongCode
    case refused(String)
    case disconnected
    case timeout
    case badResponse
    case emptyQueue

    var errorDescription: String? {
        switch self {
        case .invalidCode: return "Mã ghép đôi phải gồm đúng 6 chữ số."
        case .notAeri: return "Thiết bị tại địa chỉ này không phải Aeri Desktop."
        case .wrongCode: return "Sai mã 6 số. Vui lòng kiểm tra lại trên Aeri Desktop."
        case .refused(let code):
            switch code {
            case "closed": return "Hộp thoại mã 6 số trên Aeri đã đóng hoặc hết hạn. Hãy bấm Pair phone lại trên PC."
            case "tries": return "Đã thử sai quá 5 lần. Hãy tạo mã mới trên Aeri Desktop."
            case "unpaired": return "Aeri trên máy tính đã quên iPhone này. Hãy ghép đôi lại bằng mã 6 số."
            case "busy": return "Aeri Desktop đang có quá nhiều kết nối."
            default: return "Aeri Desktop từ chối: \(code)"
            }
        case .disconnected: return "Chưa kết nối được với Aeri trên máy tính."
        case .timeout: return "Hết thời gian kết nối tới máy tính (kiểm tra cùng Wi-Fi & đã bật Aeri Link)."
        case .badResponse: return "Phản hồi từ Aeri Desktop không hợp lệ."
        case .emptyQueue: return "Không có bài hát hợp lệ để chuyển thiết bị."
        }
    }
}

/// Low-level buffered TCP stream wrapper over Network.framework `NWConnection`.
private final class TCPStream: @unchecked Sendable {
    let connection: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private var isClosed = false
    private var closeError: Error?

    init(host: String, port: UInt16) {
        self.queue = DispatchQueue(label: "app.aerimusic.ios.link.tcp.\(UUID().uuidString)")
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        let nwHost = NWEndpoint.Host(host)
        let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: AeriLinkWire.defaultPort)
        self.connection = NWConnection(host: nwHost, port: nwPort, using: params)
    }

    init(endpoint: NWEndpoint) {
        self.queue = DispatchQueue(label: "app.aerimusic.ios.link.tcp.\(UUID().uuidString)")
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        self.connection = NWConnection(to: endpoint, using: params)
    }

    func connect(timeoutSeconds: Double = 6.0) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var settled = false
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler {
                guard !settled else { return }
                settled = true
                self.connection.cancel()
                cont.resume(throwing: AeriLinkError.timeout)
            }
            timer.resume()

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard !settled else { return }
                    settled = true
                    timer.cancel()
                    cont.resume(returning: ())
                case .failed(let err):
                    guard !settled else { return }
                    settled = true
                    timer.cancel()
                    cont.resume(throwing: err)
                case .cancelled:
                    guard !settled else { return }
                    settled = true
                    timer.cancel()
                    cont.resume(throwing: AeriLinkError.disconnected)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) }
                else { cont.resume(returning: ()) }
            })
        }
    }

    func readExact(_ count: Int) async throws -> Data {
        while buffer.count < count {
            if isClosed {
                throw closeError ?? AeriLinkError.disconnected
            }
            let chunk: Data = try await withCheckedThrowingContinuation { cont in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
                    if let err {
                        self.isClosed = true
                        self.closeError = err
                        cont.resume(throwing: err)
                    } else if let data, !data.isEmpty {
                        cont.resume(returning: data)
                    } else if isComplete {
                        self.isClosed = true
                        cont.resume(throwing: AeriLinkError.disconnected)
                    } else {
                        cont.resume(returning: Data())
                    }
                }
            }
            if !chunk.isEmpty {
                buffer.append(chunk)
            }
        }
        let out = buffer.prefix(count)
        buffer.removeFirst(count)
        return Data(out)
    }

    func close() {
        isClosed = true
        connection.cancel()
    }
}

/// Native iOS Aeri Link client:
/// - Automatically discovers PCs running Aeri Desktop via Bonjour (`_aeri._tcp.`)
/// - Pairs securely with 6-digit SRP-6a code and saves pair key in iOS Keychain
/// - Maintains encrypted ChaCha20-Poly1305 session with auto-reconnect
/// - Supports full bidirectional Spotify Connect control & device handoff
@MainActor
final class AeriLinkClient: ObservableObject {
    private static let pairingKeychainKey = "aeri_link_paired_desktop_v1"

    @Published private(set) var pairedDesktop: PairedDesktop?
    @Published private(set) var discoveredDesktops: [DiscoveredDesktop] = []
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var desktopState: DesktopState?
    @Published private(set) var desktopQueue: [QueueEntry] = []
    @Published private(set) var desktopWatching: Bool = false
    @Published private(set) var statusMessage: String?

    // Callbacks wired by AppCoordinator for bidirectional Spotify Connect
    var onDesktopCome: (() -> Void)?
    var onDesktopGiveToPhone: ((Int64, LinkQueueTransfer) -> Void)?
    var onDesktopTakeFromPhone: ((Int64) -> Void)?
    var onDesktopCommandToPhone: (([String: Any]) -> Void)?
    var onAskPhoneQueue: (() -> Void)?

    private var browser: NWBrowser?
    private let browserQueue = DispatchQueue(label: "app.aerimusic.ios.mdns")
    private var endpointById: [String: NWEndpoint] = [:]

    private var sessionTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var activeStream: TCPStream?
    private var writeCipher: AeriBlockCipher?
    private var readCipher: AeriBlockCipher?
    private var plainBuffer = Data()
    private var seq: Int64 = 0
    private var lastDesktopCmd: Int64 = 0
    private var pendingReplies: [Int64: CheckedContinuation<[String: Any], Error>] = [:]
    private var isStopped = false

    init() {
        self.pairedDesktop = KeychainStore.loadCodable(PairedDesktop.self, forKey: Self.pairingKeychainKey)
    }

    func start() {
        isStopped = false
        startDiscovery()
        if pairedDesktop != nil {
            startSessionLoop()
        }
    }

    func stop() {
        isStopped = true
        browser?.cancel()
        browser = nil
        disconnectCurrentSession()
        sessionTask?.cancel()
        sessionTask = nil
    }

    // MARK: - Bonjour mDNS Discovery (`_aeri._tcp.`)

    func startDiscovery() {
        browser?.cancel()
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: AeriLinkWire.serviceType, domain: "local.")
        let params = NWParameters()
        params.includePeerToPeer = true
        let b = NWBrowser(for: descriptor, using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            var found: [DiscoveredDesktop] = []
            var endpoints: [String: NWEndpoint] = [:]
            for res in results {
                guard case let .service(name, _, _, _) = res.endpoint else { continue }
                var id = name
                var host = ""
                if case let .bonjour(txt) = res.metadata {
                    if let txtId = txt["id"], !txtId.isEmpty { id = txtId }
                    if let addrs = txt["a"], let first = addrs.split(separator: ",").first {
                        host = String(first)
                    }
                }
                endpoints[id] = res.endpoint
                found.append(DiscoveredDesktop(id: id, name: name, host: host, port: AeriLinkWire.defaultPort))
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.endpointById = endpoints
                self.discoveredDesktops = found
                // If paired desktop just appeared on Wi-Fi and we're disconnected, trigger immediate reconnect
                if let paired = self.pairedDesktop,
                   let match = found.first(where: { $0.id == paired.desktopId }) {
                    if !match.host.isEmpty && match.host != paired.lastHost {
                        var updated = paired
                        updated.lastHost = match.host
                        self.pairedDesktop = updated
                        _ = KeychainStore.saveCodable(updated, forKey: Self.pairingKeychainKey)
                    }
                    if !self.isConnected {
                        self.reconnectNow()
                    }
                } else if self.pairedDesktop != nil && !self.isConnected && self.sessionTask == nil {
                    self.startSessionLoop()
                }
            }
        }
        b.start(queue: browserQueue)
        self.browser = b
    }

    // MARK: - 6-Digit SRP-6a Pairing

    func pair(code: String, host: String, port: UInt16 = AeriLinkWire.defaultPort, endpointId: String? = nil) async throws -> PairedDesktop {
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else { throw AeriLinkError.invalidCode }

        let phoneId = pairedDesktop?.phoneId ?? AeriLinkCrypto.newDeviceId()
        let phoneName = UIDevice.current.name.isEmpty ? "iPhone" : UIDevice.current.name

        // Perform 3072-bit SRP server math off the MainActor so UI stays 60fps smooth
        let srpServer = await Task.detached(priority: .userInitiated) {
            AeriPairServer(code: digits)
        }.value

        let stream: TCPStream
        if let eid = endpointId, let ep = endpointById[eid] {
            stream = TCPStream(endpoint: ep)
        } else {
            let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHost.isEmpty else { throw AeriLinkError.timeout }
            stream = TCPStream(host: trimmedHost, port: port)
        }

        defer { stream.close() }
        try await stream.connect(timeoutSeconds: 6.0)

        try await stream.send(AeriLinkCrypto.magic)
        let theirs = try await stream.readExact(AeriLinkCrypto.magic.count)
        guard theirs == AeriLinkCrypto.magic else { throw AeriLinkError.notAeri }

        let helloPair: [String: Any] = [
            "t": "pair",
            "v": AeriLinkWire.version,
            "id": phoneId,
            "name": String(phoneName.prefix(40)),
            "salt": srpServer.salt.base64EncodedString(),
            "B": srpServer.publicBytes.base64EncodedString(),
        ]
        try await stream.send(try AeriLinkWire.frame(helloPair))

        let ans = try await readPlainFrame(stream, expectedType: "pair")
        guard (ans["v"] as? NSNumber)?.intValue == AeriLinkWire.version,
              let desktopId = ans["id"] as? String,
              AeriLinkCrypto.isValidDeviceId(desktopId),
              let aStr = ans["A"] as? String, let aData = Data(base64Encoded: aStr),
              let m1Str = ans["M1"] as? String, let m1Data = Data(base64Encoded: m1Str) else {
            throw AeriLinkError.badResponse
        }

        let proven = await Task.detached(priority: .userInitiated) {
            srpServer.prove(desktopA: aData, desktopM1: m1Data)
        }.value
        guard let proven else { throw AeriLinkError.wrongCode }

        try await stream.send(try AeriLinkWire.frame([
            "t": "pair",
            "M2": proven.answerM2.base64EncodedString(),
        ]))

        let confirm = try await readPlainFrame(stream, expectedType: "pair")
        guard (confirm["ok"] as? Bool) == true else { throw AeriLinkError.badResponse }

        let pKey = AeriLinkCrypto.pairKey(srpKey: proven.key, phoneId: phoneId, desktopId: desktopId)
        let desktopName = (ans["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "PC (Aeri)"

        let saved = PairedDesktop(
            phoneId: phoneId,
            phoneName: String(phoneName.prefix(40)),
            desktopId: desktopId,
            desktopName: desktopName,
            pairKeyBase64: pKey.base64EncodedString(),
            lastHost: host.trimmingCharacters(in: .whitespacesAndNewlines),
            lastPort: port
        )
        self.pairedDesktop = saved
        _ = KeychainStore.saveCodable(saved, forKey: Self.pairingKeychainKey)
        self.statusMessage = nil

        // Immediately start live encrypted session!
        startSessionLoop()
        return saved
    }

    func forgetPairing() {
        sessionTask?.cancel()
        sessionTask = nil
        disconnectCurrentSession()
        pairedDesktop = nil
        desktopState = nil
        desktopQueue = []
        statusMessage = nil
        KeychainStore.delete(forKey: Self.pairingKeychainKey)
    }

    // MARK: - Encrypted Session Lifecycle

    func reconnectNow() {
        guard pairedDesktop != nil else { return }
        disconnectCurrentSession()
        sessionTask?.cancel()
        sessionTask = nil
        startSessionLoop()
    }

    private func startSessionLoop() {
        sessionTask?.cancel()
        sessionTask = Task { [weak self] in
            var delaySec: UInt64 = 2
            while !Task.isCancelled {
                guard let self, !self.isStopped, let paired = self.pairedDesktop else { return }
                do {
                    try await self.runOneSession(with: paired)
                    delaySec = 2
                } catch is CancellationError {
                    return
                } catch {
                    self.statusMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
                self.disconnectCurrentSession()
                try? await Task.sleep(nanoseconds: delaySec * 1_000_000_000)
                delaySec = min(12, delaySec + 2)
            }
        }
    }

    private func runOneSession(with paired: PairedDesktop) async throws {
        guard let pairKeyData = Data(base64Encoded: paired.pairKeyBase64) else {
            throw AeriLinkError.badResponse
        }

        let stream: TCPStream
        if let ep = endpointById[paired.desktopId] {
            stream = TCPStream(endpoint: ep)
        } else if !paired.lastHost.isEmpty {
            stream = TCPStream(host: paired.lastHost, port: paired.lastPort)
        } else {
            throw AeriLinkError.disconnected
        }

        self.activeStream = stream
        try await stream.connect(timeoutSeconds: 5.0)

        try await stream.send(AeriLinkCrypto.magic)
        let theirs = try await stream.readExact(AeriLinkCrypto.magic.count)
        guard theirs == AeriLinkCrypto.magic else { throw AeriLinkError.notAeri }

        let phoneNonce = AeriLinkCrypto.randomBytes(32)
        let dh = await Task.detached(priority: .userInitiated) { AeriOneTimeDH() }.value

        try await stream.send(try AeriLinkWire.frame([
            "t": "open",
            "v": AeriLinkWire.version,
            "id": paired.phoneId,
            "n": phoneNonce.base64EncodedString(),
            "e": dh.publicBytes.base64EncodedString(),
        ]))

        let ans = try await readPlainFrame(stream, expectedType: "open")
        guard (ans["v"] as? NSNumber)?.intValue == AeriLinkWire.version,
              (ans["id"] as? String) == paired.desktopId,
              let dnStr = ans["n"] as? String, let desktopNonce = Data(base64Encoded: dnStr), desktopNonce.count == 32,
              let deStr = ans["e"] as? String, let desktopPub = Data(base64Encoded: deStr) else {
            throw AeriLinkError.badResponse
        }

        let sharedDh = await Task.detached(priority: .userInitiated) { dh.agree(theirs: desktopPub) }.value
        guard let sharedDh else { throw AeriLinkError.badResponse }

        let keys = AeriLinkCrypto.sessionKeys(
            pairKey: pairKeyData,
            dh: sharedDh,
            phoneNonce: phoneNonce,
            desktopNonce: desktopNonce,
            phonePublic: dh.publicBytes,
            desktopPublic: desktopPub
        )

        self.writeCipher = AeriBlockCipher(keyData: keys.toDesktop)
        self.readCipher = AeriBlockCipher(keyData: keys.toPhone)
        self.plainBuffer = Data()

        // Encrypted hello exchange
        try await sendEncrypted(AeriLinkWire.helloMessage(phoneName: paired.phoneName))
        let desktopHello = try await readEncryptedMessage(stream)
        guard (desktopHello["t"] as? String) == "hello" else { throw AeriLinkError.badResponse }

        if let name = desktopHello["name"] as? String, !name.isEmpty, name != paired.desktopName {
            var updated = paired
            updated.desktopName = name
            self.pairedDesktop = updated
            _ = KeychainStore.saveCodable(updated, forKey: Self.pairingKeychainKey)
        }

        self.isConnected = true
        self.statusMessage = nil

        // Request initial PC queue
        sendFireAndForget(["t": "queue"])

        // Keepalive ping every 18s (Desktop disconnects after 45s silence)
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 18_000_000_000)
                guard let self, self.isConnected else { return }
                self.sendFireAndForget(["t": "ping"])
            }
        }

        // Main receive loop
        while !Task.isCancelled && isConnected {
            let msg = try await readEncryptedMessage(stream)
            handleIncoming(msg)
        }
    }

    private func disconnectCurrentSession() {
        pingTask?.cancel()
        pingTask = nil
        activeStream?.close()
        activeStream = nil
        writeCipher = nil
        readCipher = nil
        plainBuffer.removeAll()
        isConnected = false
        desktopWatching = false

        let pending = pendingReplies
        pendingReplies.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: AeriLinkError.disconnected)
        }
    }

    private func readPlainFrame(_ stream: TCPStream, expectedType: String) async throws -> [String: Any] {
        let lenData = try await stream.readExact(4)
        let len = (UInt32(lenData[0]) << 24) | (UInt32(lenData[1]) << 16) | (UInt32(lenData[2]) << 8) | UInt32(lenData[3])
        guard len >= 2, len <= UInt32(AeriLinkWire.plainMax) else { throw AeriLinkError.badResponse }
        let raw = try await stream.readExact(Int(len))
        guard let obj = AeriLinkWire.parseObject(raw), let t = obj["t"] as? String else {
            throw AeriLinkError.badResponse
        }
        if t == "no" {
            throw AeriLinkError.refused((obj["code"] as? String) ?? "unknown")
        }
        guard t == expectedType else { throw AeriLinkError.badResponse }
        return obj
    }

    private func readEncryptedBytes(_ stream: TCPStream, count: Int) async throws -> Data {
        guard let cipher = readCipher else { throw AeriLinkError.disconnected }
        while plainBuffer.count < count {
            let header = try await stream.readExact(2)
            let size = Int(header[0]) | (Int(header[1]) << 8)
            guard size >= 1, size <= AeriBlockCipher.blockSize else { throw AeriLinkError.badResponse }
            let sealed = try await stream.readExact(size + AeriBlockCipher.tagSize)
            guard let plain = cipher.openBlock(header: header, sealedWithTag: sealed) else {
                throw AeriLinkError.badResponse
            }
            plainBuffer.append(plain)
        }
        let out = plainBuffer.prefix(count)
        plainBuffer.removeFirst(count)
        return Data(out)
    }

    private func readEncryptedMessage(_ stream: TCPStream) async throws -> [String: Any] {
        let lenData = try await readEncryptedBytes(stream, count: 4)
        let len = (UInt32(lenData[0]) << 24) | (UInt32(lenData[1]) << 16) | (UInt32(lenData[2]) << 8) | UInt32(lenData[3])
        guard len >= 2, len <= UInt32(AeriLinkWire.maxMessage) else { throw AeriLinkError.badResponse }
        let body = try await readEncryptedBytes(stream, count: Int(len))
        guard let obj = AeriLinkWire.parseObject(body) else { throw AeriLinkError.badResponse }
        return obj
    }

    private func sendEncrypted(_ dict: [String: Any]) async throws {
        guard let stream = activeStream, let cipher = writeCipher else {
            throw AeriLinkError.disconnected
        }
        let framed = try AeriLinkWire.frame(dict)
        let sealed = try cipher.seal(framed)
        try await stream.send(sealed)
    }

    private func sendFireAndForget(_ dict: [String: Any]) {
        Task { [weak self] in
            try? await self?.sendEncrypted(dict)
        }
    }

    // MARK: - Incoming Message Dispatch

    private func handleIncoming(_ msg: [String: Any]) {
        guard let t = msg["t"] as? String else { return }
        switch t {
        case "ping":
            return
        case "state":
            if let state = AeriLinkWire.decodeDesktopState(msg) {
                let prevQueue = desktopState?.queueVersion
                desktopState = state
                if state.queueVersion != 0 && state.queueVersion != prevQueue {
                    sendFireAndForget(["t": "queue"])
                }
            }
        case "tick":
            if var state = desktopState, let pos = (msg["pos"] as? NSNumber)?.int64Value {
                state.posMs = pos
                state.receivedAt = Date()
                desktopState = state
            }
        case "queue":
            if let rawItems = msg["items"] as? [Any] {
                let first = (msg["first"] as? NSNumber)?.intValue ?? 0
                var entries: [QueueEntry] = []
                for (i, item) in rawItems.enumerated() {
                    if let track = AeriLinkWire.decodeTrack(item) {
                        entries.append(QueueEntry(index: first + i, track: track))
                    }
                }
                desktopQueue = entries
            } else {
                onAskPhoneQueue?()
            }
        case "ok":
            if let n = (msg["n"] as? NSNumber)?.int64Value, let cont = pendingReplies.removeValue(forKey: n) {
                cont.resume(returning: msg)
            }
        case "no":
            if let n = (msg["n"] as? NSNumber)?.int64Value, let cont = pendingReplies.removeValue(forKey: n) {
                cont.resume(throwing: AeriLinkError.refused((msg["code"] as? String) ?? "unknown"))
            }
        case "give":
            if let re = (msg["re"] as? NSNumber)?.int64Value, let cont = pendingReplies.removeValue(forKey: re) {
                cont.resume(returning: msg)
            } else if let n = (msg["n"] as? NSNumber)?.int64Value, let transfer = AeriLinkWire.decodeGive(msg) {
                sendOk(n)
                onDesktopGiveToPhone?(n, transfer)
            }
        case "come":
            onDesktopCome?()
        case "watch":
            desktopWatching = (msg["on"] as? Bool) ?? false
        case "take":
            if let n = (msg["n"] as? NSNumber)?.int64Value {
                onDesktopTakeFromPhone?(n)
            }
        case "cmd":
            if let n = (msg["n"] as? NSNumber)?.int64Value {
                if (msg["k"] as? String) == "here" {
                    sendNo(n, code: "bad")
                    return
                }
                lastDesktopCmd = max(lastDesktopCmd, n)
                sendOk(n)
                onDesktopCommandToPhone?(msg)
            }
        default:
            break
        }
    }

    // MARK: - Outgoing Commands (iPhone -> PC Aeri Desktop)

    private func nextSeq() -> Int64 {
        seq += 1
        return seq
    }

    private func sendAndAwait(n: Int64, payload: [String: Any], timeoutSeconds: Double = 6.0) async throws -> [String: Any] {
        guard isConnected else { throw AeriLinkError.disconnected }
        try await sendEncrypted(payload)
        return try await withCheckedThrowingContinuation { cont in
            pendingReplies[n] = cont
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                if let waiting = self?.pendingReplies.removeValue(forKey: n) {
                    waiting.resume(throwing: AeriLinkError.timeout)
                }
            }
        }
    }

    func sendCommand(_ k: String, params: [String: Any] = [:]) async throws {
        let n = nextSeq()
        var msg: [String: Any] = ["t": "cmd", "n": n, "k": k]
        for (key, value) in params { msg[key] = value }
        _ = try await sendAndAwait(n: n, payload: msg, timeoutSeconds: 5.0)
    }

    func sendAddTrack(_ track: Track, playNext: Bool) async throws {
        guard let encoded = AeriLinkWire.encodeTrack(track) else { throw AeriLinkError.emptyQueue }
        try await sendCommand("add", params: ["track": encoded, "next": playNext])
    }

    func takeFromDesktop() async throws -> LinkQueueTransfer {
        let n = nextSeq()
        let reply = try await sendAndAwait(n: n, payload: ["t": "take", "n": n], timeoutSeconds: 6.0)
        guard let transfer = AeriLinkWire.decodeGive(reply) else { throw AeriLinkError.emptyQueue }
        return transfer
    }

    func notifyMovedToPhone() {
        Task { [weak self] in
            try? await self?.sendCommand("pause", params: ["moved": true])
        }
    }

    func giveToDesktop(_ transfer: LinkQueueTransfer) async throws {
        let n = nextSeq()
        guard let msg = AeriLinkWire.giveMessage(keyField: "n", n: n, transfer: transfer) else {
            throw AeriLinkError.emptyQueue
        }
        _ = try await sendAndAwait(n: n, payload: msg, timeoutSeconds: 8.0)
    }

    func answerDesktopTake(re: Int64, transfer: LinkQueueTransfer) {
        guard let msg = AeriLinkWire.giveMessage(keyField: "re", n: re, transfer: transfer) else {
            sendNo(re, code: "empty")
            return
        }
        sendFireAndForget(msg)
    }

    func sendPhoneState(
        track: Track?,
        index: Int,
        count: Int,
        playing: Bool,
        loading: Bool,
        posMs: Int64,
        durMs: Int64,
        liked: Bool,
        disliked: Bool,
        repeatMode: RepeatMode,
        shuffle: Bool,
        volume: Double,
        speed: Double,
        queueVersion: Int64
    ) {
        guard isConnected else { return }
        let msg = AeriLinkWire.phoneStateMessage(
            track: track,
            index: index,
            count: count,
            playing: playing,
            loading: loading,
            posMs: posMs,
            durMs: durMs,
            liked: liked,
            disliked: disliked,
            repeatMode: repeatMode,
            shuffle: shuffle,
            volume: volume,
            speed: speed,
            queueVersion: queueVersion,
            lastCmd: lastDesktopCmd
        )
        sendFireAndForget(msg)
    }

    func sendPhoneTick(_ posMs: Int64) {
        guard isConnected else { return }
        sendFireAndForget(["t": "tick", "pos": max(0, posMs)])
    }

    func sendPhoneQueue(version: Int64, tracks: [Track]) {
        guard isConnected else { return }
        let encoded = tracks.prefix(500).compactMap { AeriLinkWire.encodeTrack($0) }
        sendFireAndForget(["t": "queue", "queue": version, "first": 0, "items": encoded])
    }

    func sendOk(_ n: Int64) {
        sendFireAndForget(["t": "ok", "n": n])
    }

    func sendNo(_ n: Int64, code: String) {
        sendFireAndForget(["t": "no", "n": n, "code": code])
    }
}

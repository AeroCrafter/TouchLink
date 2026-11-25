import Combine
import CryptoKit
import Foundation
import Network
import Security

struct TrustedMac: Codable {
    let serverID: String
    let certificate: String
    let token: String
}

private enum PairingKeychain {
    static let service = "io.github.aerocrafter.touchlink.remote.pairing"
    static let account = "trusted-mac"
    static func load() -> TrustedMac? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(TrustedMac.self, from: data)
    }
    static func save(_ value: TrustedMac) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }
    static func clear() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}

protocol TrustStore {
    func load() -> TrustedMac?
    func save(_ value: TrustedMac) -> Bool
    func clear()
}

struct KeychainTrustStore: TrustStore {
    func load() -> TrustedMac? { PairingKeychain.load() }
    func save(_ value: TrustedMac) -> Bool { PairingKeychain.save(value) }
    func clear() { PairingKeychain.clear() }
}

private final class Peer {
    let id = UUID()
    let connection: NWConnection
    let transport: TransportChoice
    var buffer = Data()
    var fingerprint: String?
    var hello: [String: Any]?
    var authenticated = false
    var pairingSent = false
    init(_ connection: NWConnection, transport: TransportChoice) {
        self.connection = connection; self.transport = transport
    }
}

final class ConnectionManager: ObservableObject {
    @Published private(set) var connection: TransportChoice = .none
    @Published private(set) var latency: Int?
    @Published private(set) var needsPairing = false
    @Published private(set) var accessibility = true
    @Published private(set) var message = "正在寻找 Mac…"
    @Published private(set) var macName = "Mac"

    private let queue = DispatchQueue(label: "io.github.aerocrafter.touchlink.network", qos: .userInteractive)
    private var browser: NWBrowser?
    private var listener: NWListener?
    private var wifiEndpoints: [NWEndpoint] = []
    private var endpointIndex = 0
    private var wifi: Peer?
    private var usb: Peer?
    private var dragPeer: Peer?
    private let trustStore: TrustStore
    private var trusted: TrustedMac?
    private var timer: DispatchSourceTimer?
    private let deviceID: String
    private var autoPairSent = false
    private var usbAutoPairSent = false
    /// UI tests pair without typing; normal launches leave this nil.
    private static var automaticPairingCode: String? {
        #if DEBUG
        let value = ProcessInfo.processInfo.environment["TOUCHLINK_PAIR_CODE"] ?? ""
        return value.count == 8 && value.allSatisfy(\.isNumber) ? value : nil
        #else
        return nil
        #endif
    }

    init(trustStore: TrustStore = KeychainTrustStore(), deviceID: String? = nil) {
        self.trustStore = trustStore
        self.trusted = trustStore.load()
        if let deviceID = deviceID {
            self.deviceID = deviceID
        } else if let existing = UserDefaults.standard.string(forKey: "touchlink.deviceID") {
            self.deviceID = existing
        } else {
            let value = UUID().uuidString
            UserDefaults.standard.set(value, forKey: "touchlink.deviceID")
            self.deviceID = value
        }
        queue.async { [weak self] in self?.start() }
    }

    private func debug(_ value: String) {
        if ProcessInfo.processInfo.environment["TOUCHLINK_DEBUG"] == "1" {
            fputs("TouchLink: \(value)\n", stderr)
        }
    }

    private func start() {
        startBrowser()
        startUSBListener()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in self?.heartbeat() }
        timer.resume()
        self.timer = timer
    }

    private func startBrowser() {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: "_touchlink._tcp", domain: "local."), using: parameters)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self = self else { return }
            let expected = self.trusted.map { "TouchLink-" + String($0.serverID.prefix(8)) }
            let services = results.compactMap { result -> (String, NWEndpoint)? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return (name, result.endpoint)
            }.sorted { $0.0 < $1.0 }
            // Prefer the Mac this device already knows. If that Mac is gone (for
            // example its pairing data was reset), still offer other TouchLink
            // Macs so the user can pair again instead of being stuck searching.
            let preferred = expected.map { prefix in services.filter { $0.0.hasPrefix(prefix) } } ?? services
            self.debug("Bonjour found \(services.count) service(s)")
            self.wifiEndpoints = (preferred.isEmpty ? services : preferred).map { $0.1 }
            if self.wifi == nil { self.connectWiFi() }
        }
        browser.stateUpdateHandler = { [weak self] state in
            self?.debug("Bonjour state: \(state)")
            if case .waiting = state { self?.publishMessage("请在 iPhone / iPad 设置中允许访问本地网络。") }
            if case .failed = state { self?.publishMessage("无法搜索 Mac，请检查本地网络权限。") }
        }
        browser.start(queue: queue)
    }

    private func connectWiFi() {
        guard wifi == nil, !wifiEndpoints.isEmpty else { return }
        let endpoint = wifiEndpoints[endpointIndex % wifiEndpoints.count]
        endpointIndex += 1
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let tls = NWProtocolTLS.Options()
        let expected = trusted?.certificate
        weak var peer: Peer?
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
                  let certificate = chain.first else { complete(false); return }
            let data = SecCertificateCopyData(certificate) as Data
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            // Let the handshake finish even when the pinned certificate changed:
            // the server identity is compared in the "hello" message, which can
            // then clear the stale pairing and ask the user to pair again instead
            // of silently retrying a pinned failure forever.
            peer?.fingerprint = digest
            self.debug("TLS certificate received (pinned: \(expected != nil))")
            complete(true)
        }, queue)
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        let connection = NWConnection(to: endpoint, using: parameters)
        let created = Peer(connection, transport: .wifi)
        peer = created
        wifi = created
        startPeer(created)
    }

    private func startUSBListener() {
        do {
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let parameters = NWParameters(tls: nil, tcp: tcp)
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 28766)
            let listener = try NWListener(using: parameters)
            self.listener = listener
            listener.newConnectionHandler = { [weak self] connection in
                guard let self = self else { connection.cancel(); return }
                // Keep the previous authenticated USB session until it closes.
                if self.usb != nil { connection.cancel(); return }
                let peer = Peer(connection, transport: .usb)
                self.usb = peer
                self.startPeer(peer)
            }
            listener.stateUpdateHandler = { [weak self] state in
                if case .failed = state { self?.publishMessage("USB 通道不可用，仍可使用 Wi-Fi。") }
            }
            listener.start(queue: queue)
        } catch {
            publishMessage("USB 通道不可用，仍可使用 Wi-Fi。")
        }
    }

    private func startPeer(_ peer: Peer) {
        peer.connection.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self = self, let peer = peer else { return }
            self.debug("\(peer.transport.rawValue) state: \(state)")
            switch state {
            case .ready: self.receive(peer)
            case .failed, .cancelled:
                self.remove(peer)
            default: break
            }
        }
        peer.connection.start(queue: queue)
    }

    private func receive(_ peer: Peer) {
        peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak peer] data, _, complete, error in
            guard let self = self, let peer = peer else { return }
            if let data = data { peer.buffer.append(data) }
            if peer.buffer.count > 65536 { peer.connection.cancel(); return }
            while let newline = peer.buffer.firstIndex(of: 10) {
                let frame = peer.buffer.prefix(upTo: newline)
                peer.buffer.removeSubrange(...newline)
                if let object = try? JSONSerialization.jsonObject(with: Data(frame)) as? [String: Any] {
                    self.handle(object, from: peer)
                } else {
                    peer.connection.cancel(); return
                }
            }
            if complete || error != nil { peer.connection.cancel(); self.remove(peer) }
            else { self.receive(peer) }
        }
    }

    private func handle(_ object: [String: Any], from peer: Peer) {
        guard let type = object["type"] as? String else { return }
        debug("\(peer.transport.rawValue) received: \(type)")
        switch type {
        case "hello":
            guard let id = object["serverID"] as? String,
                  let fingerprint = object["certificate"] as? String,
                  let nonce = object["nonce"] as? String,
                  fingerprint.count == 64, nonce.count == 64 else { peer.connection.cancel(); return }
            if peer.transport == .wifi && peer.fingerprint != fingerprint { peer.connection.cancel(); return }
            if let trusted = trusted, trusted.serverID == id && trusted.certificate != fingerprint {
                peer.connection.cancel()
                resetPairing(keepMessage: true)
                return
            }
            peer.hello = object
            if let name = object["name"] as? String { DispatchQueue.main.async { self.macName = name } }
            authenticate(peer)
        case "paired":
            guard let token = object["token"] as? String,
                  let hello = peer.hello, let id = hello["serverID"] as? String,
                  let fingerprint = hello["certificate"] as? String else { peer.connection.cancel(); return }
            let record = TrustedMac(serverID: id, certificate: fingerprint, token: token)
            guard trustStore.save(record) else { publishMessage("无法安全保存配对信息。"); peer.connection.cancel(); return }
            trusted = record
            peer.authenticated = true
            updateAccessibility(object)
            refreshState()
            if let other = peer.transport == .usb ? wifi : usb { authenticate(other) }
        case "authenticated":
            peer.authenticated = true
            updateAccessibility(object)
            refreshState()
        case "pong":
            guard let id = object["id"] as? Int, selectedPeer()?.id == peer.id else { return }
            let current = Int(Date().timeIntervalSince1970 * 1000)
            DispatchQueue.main.async { self.latency = max(0, current - id) }
        case "status": updateAccessibility(object)
        case "unpaired": resetPairing()
        case "error":
            peer.pairingSent = false
            if let message = object["message"] as? String { publishMessage(message) }
            refreshState()
        default: break
        }
    }

    private func updateAccessibility(_ object: [String: Any]) {
        if let allowed = object["accessibility"] as? Bool { DispatchQueue.main.async { self.accessibility = allowed } }
    }

    private func authenticate(_ peer: Peer) {
        guard !peer.authenticated, !peer.pairingSent, let hello = peer.hello,
              let serverID = hello["serverID"] as? String, let fingerprint = hello["certificate"] as? String,
              let nonce = hello["nonce"] as? String else { return }
        if let trusted = trusted, trusted.serverID == serverID, trusted.certificate == fingerprint,
           let proof = AuthProof.make(token: trusted.token, nonceHex: nonce) {
            peer.pairingSent = true
            send(["type": "auth", "deviceID": deviceID, "proof": proof], to: peer)
        }
        refreshState()
    }

    func pair(code: String) {
        queue.async {
            guard code.count == 8, code.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                self.publishMessage("请输入 Mac 上显示的 8 位配对码。"); return
            }
            guard let peer = self.pairingCandidate() else { self.publishMessage("请先启动 Mac 端。"); return }
            peer.pairingSent = true
            self.send(["type": "pair", "deviceID": self.deviceID, "code": code], to: peer)
        }
    }

    private func pairingCandidate() -> Peer? {
        if let usb = usb, usb.hello != nil, !usb.authenticated { return usb }
        if let wifi = wifi, wifi.hello != nil, !wifi.authenticated { return wifi }
        return nil
    }
    private func selectedPeer() -> Peer? {
        if let usb = usb, usb.authenticated { return usb }
        if let wifi = wifi, wifi.authenticated { return wifi }
        return nil
    }

    func sendInput(_ event: InputEvent) {
        queue.async {
            if event.type == "drag_start" { self.dragPeer = self.selectedPeer() }
            let peer = (event.type == "move" || event.type == "drag_end") ? (self.dragPeer ?? self.selectedPeer()) : self.selectedPeer()
            guard let peer = peer,
                  let encoded = try? JSONEncoder().encode(event),
                  let object = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { return }
            self.send(["type": "event", "event": object], to: peer)
            if event.type == "drag_end" { self.dragPeer = nil }
        }
    }

    func forgetMac() {
        queue.async {
            if let peer = self.selectedPeer() { self.send(["type": "unpair"], to: peer) }
            else { self.resetPairing() }
        }
    }

    private func resetPairing(keepMessage: Bool = false) {
        trustStore.clear()
        trusted = nil
        autoPairSent = false
        usbAutoPairSent = false
        dragPeer = nil
        wifi?.connection.cancel()
        usb?.connection.cancel()
        wifi = nil; usb = nil; wifiEndpoints = []; endpointIndex = 0
        browser?.cancel()
        startBrowser()
        refreshState()
        if keepMessage { publishMessage("Mac 的身份已改变，请重新配对。") }
    }

    private func send(_ value: [String: Any], to peer: Peer) {
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return }
        var frame = data; frame.append(10)
        peer.connection.send(content: frame, completion: .contentProcessed { [weak peer] error in
            if error != nil { peer?.connection.cancel() }
        })
    }

    private func heartbeat() {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        for peer in [usb, wifi].compactMap({ $0 }) where peer.authenticated {
            send(["type": "ping", "id": now], to: peer)
            send(["type": "status"], to: peer)
        }
        if let peer = dragPeer { send(["type": "event", "event": ["type": "drag_keepalive"]], to: peer) }
        if wifi == nil { connectWiFi() }
    }

    private func remove(_ peer: Peer) {
        if dragPeer?.id == peer.id { dragPeer = nil }
        if wifi?.id == peer.id { wifi = nil }
        if usb?.id == peer.id { usb = nil }
        refreshState()
    }

    private func refreshState() {
        let choice = TransportChoice.select(wifi: wifi?.authenticated == true, usb: usb?.authenticated == true)
        let needs = choice == .none && pairingCandidate() != nil
        if needs, !autoPairSent, let automatic = Self.automaticPairingCode, pairingCandidate() != nil {
            autoPairSent = true
            pair(code: automatic)
        }
        if needs, !usbAutoPairSent, trusted == nil, let usbPeer = usb, usbPeer.hello != nil, !usbPeer.authenticated {
            // A cable between this device and the Mac is a trusted physical
            // pairing: first use over USB needs no code typing.
            usbAutoPairSent = true
            usbPeer.pairingSent = true
            send(["type": "pair", "deviceID": deviceID, "code": ""], to: usbPeer)
        }
        DispatchQueue.main.async {
            self.connection = choice
            self.needsPairing = needs
            if choice == .none {
                self.latency = nil
                self.message = needs ? "发现 Mac，请输入配对码" : "正在寻找 Mac…"
            } else {
                self.message = choice == .usb ? "USB 已连接" : "Wi-Fi 已连接"
            }
        }
    }

    private func publishMessage(_ message: String) {
        DispatchQueue.main.async { self.message = message }
    }
}

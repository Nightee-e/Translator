import Foundation
import Network
import Combine

private struct WebResponse: Encodable { let translation: String?; let provider: String?; let error: String? }

@MainActor final class BrowserBridge: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var status = "未启动"
    @Published private(set) var token = ""
    @Published private(set) var boundPort: UInt16?
    private var listener: NWListener?
    private var peers: [UUID: HTTPPeer] = [:]
    private let engine: Engine
    private let requestedPort: UInt16
    private let queue = DispatchQueue(label: "translator.browser")
    init(engine: Engine, port: UInt16 = 18765) { self.engine = engine; self.requestedPort = port }
    func start() {
        guard listener == nil else { return }
        do {
            let p = NWParameters.tcp
            p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: requestedPort)!)
            let listener = try NWListener(using: p)
            self.listener = listener
            token = UUID().uuidString + UUID().uuidString
            let current = token
            status = "正在启动本地监听…"
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.token == current else { return }
                    switch state {
                    case .ready:
                        guard let port = self.listener?.port?.rawValue, port > 0 else {
                            self.stop(); self.status = "启动失败：本地端口不可用"; return
                        }
                        self.boundPort = port; self.enabled = true; self.status = "仅监听 127.0.0.1:\(port)"
                    case .waiting(let error): self.status = "等待本地监听：\(error.localizedDescription)"
                    case .failed(let error): self.stop(); self.status = "启动失败：\(error.localizedDescription)"
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, self.token == current, let port = self.boundPort, self.peers.count < 8 else { connection.cancel(); return }
                    let id = UUID()
                    let peer = HTTPPeer(connection: connection, queue: self.queue, token: current, expectedHost: "127.0.0.1:\(port)",
                                        translate: { [weak self] request in
                        guard let self, self.token == current else { throw CancellationError() }
                        return try await self.engine.translate(request.text, direction: request.direction)
                    }, closed: { [weak self] in self?.peers[id] = nil })
                    self.peers[id] = peer; peer.start()
                }
            }
            listener.start(queue: queue)
        } catch { status = error.localizedDescription }
    }
    func stop() {
        token = ""; enabled = false; boundPort = nil; listener?.cancel(); listener = nil
        for peer in Array(peers.values) { peer.close() }
        peers.removeAll(); status = "未启动"
    }
}

@MainActor private final class HTTPPeer {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let token: String
    private let expectedHost: String
    private let translate: (WebRequest) async throws -> TranslationResult
    private let closed: () -> Void
    private var data = Data()
    private var work: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var finished = false
    init(connection: NWConnection, queue: DispatchQueue, token: String, expectedHost: String, translate: @escaping (WebRequest) async throws -> TranslationResult, closed: @escaping () -> Void) {
        self.connection = connection; self.queue = queue; self.token = token; self.expectedHost = expectedHost
        self.translate = translate; self.closed = closed
    }
    func start() {
        connection.start(queue: queue)
        timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(45))
            if !Task.isCancelled { self?.close() }
        }
        receive()
    }
    func close() {
        guard !finished else { return }
        finished = true; timeout?.cancel(); work?.cancel(); connection.cancel(); closed()
    }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] bytes, _, complete, error in
            Task { @MainActor in
                guard let self, !self.finished else { return }
                if let bytes { self.data.append(bytes) }
                if self.data.count > 65_536 { self.respond(413, error: "请求过大"); return }
                if self.parse() { return }
                if complete || error != nil { self.close() } else { self.receive() }
            }
        }
    }
    private func parse() -> Bool {
        let request: WebRequest
        switch BridgeRequestParser.parse(data, token: token, expectedHost: expectedHost) {
        case .incomplete: return false
        case .rejection(let code, let error): respond(code, error: error); return true
        case .request(let value): request = value
        }
        work = Task { @MainActor in
            do {
                let result = try await translate(request)
                guard !Task.isCancelled else { return }
                respond(200, value: result)
            } catch { if !Task.isCancelled { respond(422, error: error.localizedDescription) } }
        }
        return true
    }
    private func respond(_ code: Int, value: TranslationResult? = nil, error: String? = nil) {
        guard !finished else { return }
        let payload = (try? JSONEncoder().encode(WebResponse(translation: value?.text, provider: value?.provider, error: error))) ?? Data()
        let header = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(payload.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8); response.append(payload)
        connection.send(content: response, completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.close() }
        })
    }
}

import Foundation
import Network

/// A chat-completions stand-in on 127.0.0.1. It answers requests from a script and
/// holds any request without a scripted reply, which keeps a real run in progress.
final class LoopbackProvider: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LoopbackProvider")
    private let lock = NSLock()
    private var replies: [String] = []
    private var held: [NWConnection] = []
    private var bodies: [String] = []

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.read(connection, buffer: Data())
        }
    }

    /// Starts listening and returns a base URL for `Settings.baseURL`.
    func start() async throws -> String {
        let ready = AsyncStream<UInt16?> { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: continuation.yield(listener.port?.rawValue); continuation.finish()
                case .failed, .cancelled: continuation.yield(nil); continuation.finish()
                default: break
                }
            }
        }
        listener.start(queue: queue)
        for await port in ready {
            guard let port else { break }
            return "http://127.0.0.1:\(port)/v1"
        }
        throw URLError(.cannotConnectToHost)
    }

    func stop() { listener.cancel() }

    var requests: [String] { lock.withLock { bodies } }

    /// Answers the oldest held request, or the next request to arrive.
    func reply(_ body: String) {
        let connection: NWConnection? = lock.withLock {
            if held.isEmpty { replies.append(body); return nil }
            return held.removeFirst()
        }
        if let connection { send(body, on: connection) }
    }

    static func call(_ name: String, _ arguments: String, id: String) -> String {
        let escaped = arguments.replacingOccurrences(of: "\"", with: "\\\"")
        return #"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","tool_calls":[{"id":"\#(id)","type":"function","function":{"name":"\#(name)","arguments":"\#(escaped)"}}]}}]}"#
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            guard let self else { return }
            var buffer = buffer + (data ?? Data())
            while let request = Self.take(&buffer) { self.handle(request, on: connection) }
            if !complete && error == nil { self.read(connection, buffer: buffer) }
        }
    }

    private func handle(_ body: String, on connection: NWConnection) {
        let reply: String? = lock.withLock {
            bodies.append(body)
            if replies.isEmpty { held.append(connection); return nil }
            return replies.removeFirst()
        }
        if let reply { send(reply, on: connection) }
    }

    private func send(_ body: String, on connection: NWConnection) {
        let data = Data(body.utf8)
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(data.count)\r\n\r\n"
        connection.send(content: Data(head.utf8) + data, completion: .idempotent)
    }

    /// Removes one complete request from the buffer and returns its body.
    private static func take(_ buffer: inout Data) -> String? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
        let length = head.split(separator: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        guard buffer.count - end.upperBound >= length else { return nil }
        let body = buffer[end.upperBound..<end.upperBound + length]
        buffer = Data(buffer[(end.upperBound + length)...])
        return String(decoding: body, as: UTF8.self)
    }
}

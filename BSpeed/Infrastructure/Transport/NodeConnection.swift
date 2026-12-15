import Foundation
import Network
import Security

extension NWError {
    var isTransferInterruption: Bool {
        switch self {
        case .posix(.ECONNRESET), .posix(.ECONNABORTED), .posix(.ENETDOWN),
             .posix(.EPIPE), .posix(.ENETUNREACH), .posix(.ETIMEDOUT), .posix(.ENOTCONN),
             .tls(errSSLClosedAbort), .tls(errSSLClosedNoNotify): return true
        default: return false
        }
    }
}

extension SpeedNode {
    var authority: String { family == .ipv6 ? "[\(host)]:\(port)" : "\(host):\(port)" }

    func request(_ method: String, path: String, headers: [String] = []) -> Data {
        let lines = ["\(method) \(path) HTTP/1.1", "Host: \(authority)", "Connection: close"] + headers
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }
}

struct NodeConnection: Sendable {
    private let socket: NWConnection

    init(_ node: SpeedNode, tlsHost: String? = nil) throws {
        guard let port = NWEndpoint.Port(rawValue: node.port), node.port > 0 else {
            throw SpeedTestError.invalidResponse
        }
        let parameters: NWParameters
        if let tlsHost {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, tlsHost)
            sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
            parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else { parameters = .tcp }
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = node.family == .ipv6 ? .v6 : .v4
        }
        socket = NWConnection(host: NWEndpoint.Host(node.host), port: port, using: parameters)
    }

    func close() { socket.cancel() }

    var peerIP: String? { address(socket.currentPath?.remoteEndpoint) }

    private func address(_ endpoint: NWEndpoint?) -> String? {
        guard case let .hostPort(host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let address): return "\(address)"
        case .ipv6(let address): return "\(address)"
        default: return nil
        }
    }

    func connect() async throws {
        let (ready, signal) = AsyncThrowingStream<Void, Error>.makeStream()
        socket.stateUpdateHandler = { state in
            switch state {
            case .ready: signal.yield(()); signal.finish()
            case .failed(let error), .waiting(let error): signal.finish(throwing: error)
            case .cancelled: signal.finish(throwing: CancellationError())
            default: break
            }
        }
        try Task.checkCancellation()
        socket.start(queue: .global(qos: .userInitiated))
        var iterator = ready.makeAsyncIterator()
        guard try await iterator.next() != nil else { throw CancellationError() }
    }

    func send(_ data: Data) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            socket.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            })
        }
    }

    func read(maximumLength: Int = 65536) async throws -> Data? {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
            socket.receive(minimumIncompleteLength: 1, maximumLength: maximumLength) { data, _, _, error in
                if let data, !data.isEmpty { continuation.resume(returning: data) }
                else if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: nil) }
            }
        }
    }

    func run<T: Sendable>(_ operation: @Sendable (NodeConnection) async throws -> T) async throws -> T {
        defer { close() }
        return try await withTaskCancellationHandler {
            try await connect()
            return try await operation(self)
        } onCancel: { close() }
    }

    static func timed<T: Sendable>(_ node: SpeedNode, seconds: Int, tlsHost: String? = nil,
                                    _ operation: @escaping @Sendable (NodeConnection) async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await NodeConnection(node, tlsHost: tlsHost).run(operation) }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw SpeedTestError.nodeTimeout
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }
}

struct NodeResponse {
    private var buffer = Data()
    private(set) var statusCode: Int?
    var hasHeader: Bool { statusCode != nil }
    private(set) var length: Int?
    private var chunks: ChunkDecoder?
    private var received = 0
    private(set) var isHTML = false
    private(set) var edgeCode: String?
    private(set) var publicIP: String?

    var isComplete: Bool {
        hasHeader && (chunks?.isComplete ?? (length == received))
    }

    func validateEnd() throws {
        guard hasHeader, isComplete || (length == nil && chunks == nil) else {
            throw SpeedTestError.invalidResponse
        }
    }

    mutating func consume(_ data: Data) throws -> Data {
        let body = hasHeader ? data : try consumeHeader(data)
        if let decoded = try chunks?.consume(body) { return decoded }
        if let length {
            guard body.count <= length - received else { throw SpeedTestError.invalidResponse }
            received += body.count
        }
        return body
    }

    private mutating func consumeHeader(_ data: Data) throws -> Data {
        buffer.append(data)
        let delimiter = Data("\r\n\r\n".utf8)
        guard let end = buffer.range(of: delimiter) else {
            guard buffer.count <= 65536 else { throw SpeedTestError.invalidResponse }
            return Data()
        }
        guard end.lowerBound <= 65536 else { throw SpeedTestError.invalidResponse }
        let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let status = lines[0].split(separator: " ")
        guard status.count >= 2, status[0].hasPrefix("HTTP/1."), let code = Int(status[1]) else {
            throw SpeedTestError.invalidResponse
        }
        guard (200...299).contains(code) else { throw SpeedTestError.transport("测速节点返回 HTTP \(code)") }
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let value = pair[1].trimmingCharacters(in: .whitespaces).lowercased()
            switch pair[0].lowercased() {
            case "cf-meta-ip":
                if IPv4Address(value) != nil || IPv6Address(value) != nil { publicIP = value }
            case "colo", "cf-meta-colo":
                if value.count == 3 && value.allSatisfy({ $0.isASCII && $0.isLetter }) { edgeCode = value.uppercased() }
            case "content-length":
                guard length == nil, let size = Int(value), size >= 0 else { throw SpeedTestError.invalidResponse }
                length = size
            case "transfer-encoding":
                guard chunks == nil, value == "chunked" else { throw SpeedTestError.invalidResponse }
                chunks = ChunkDecoder()
            case "content-type": isHTML = isHTML || value.contains("text/html")
            default: break
            }
        }
        guard chunks == nil || length == nil else { throw SpeedTestError.invalidResponse }
        statusCode = code
        defer { buffer = Data() }
        return Data(buffer[end.upperBound...])
    }

    static func readStatus(_ connection: NodeConnection) async throws -> Int {
        var response = NodeResponse()
        while let block = try await connection.read() {
            _ = try response.consume(block)
            if let code = response.statusCode { return code }
        }
        throw SpeedTestError.invalidResponse
    }

    // Node session replies are small; never buffer a speed-test file here.
    static func readSession(_ connection: NodeConnection) async throws -> String {
        var response = NodeResponse()
        var body = Data()
        while let block = try await connection.read() {
            body.append(try response.consume(block))
            guard body.count <= 16384 else { throw SpeedTestError.invalidResponse }
            if response.isComplete { break }
        }
        try response.validateEnd()
        return String(decoding: body, as: UTF8.self)
    }
}

// Retain only partial framing lines across reads, even for very large chunks.
private struct ChunkDecoder {
    private enum State: Equatable { case size, payload(Int), cr, lf, trailers, done }
    private var state = State.size
    private var line = [UInt8]()
    private var trailerBytes = 0
    var isComplete: Bool { state == .done }

    mutating func consume(_ input: Data) throws -> Data {
        var index = input.startIndex
        var body = Data()
        while index < input.endIndex {
            switch state {
            case .payload(let remaining):
                let count = min(remaining, input.endIndex - index)
                body.append(input[index..<(index + count)])
                index += count
                state = count == remaining ? .cr : .payload(remaining - count)
            case .cr, .lf:
                guard input[index] == (state == .cr ? 13 : 10) else { throw SpeedTestError.invalidResponse }
                state = state == .cr ? .lf : .size
                index += 1
            case .size, .trailers:
                let byte = input[index]
                index += 1
                guard line.count < 8192 else { throw SpeedTestError.invalidResponse }
                if byte != 10 {
                    guard line.last != 13 else { throw SpeedTestError.invalidResponse }
                    line.append(byte)
                    continue
                }
                guard line.popLast() == 13 else { throw SpeedTestError.invalidResponse }
                if state == .size {
                    let digits = line.prefix { $0 != 59 }
                    guard digits.allSatisfy({ $0.isHexDigitASCII }),
                          let size = Int(String(decoding: digits, as: UTF8.self), radix: 16) else {
                        throw SpeedTestError.invalidResponse
                    }
                    state = size == 0 ? .trailers : .payload(size)
                } else {
                    trailerBytes += line.count + 2
                    guard trailerBytes <= 16384 else { throw SpeedTestError.invalidResponse }
                    if line.isEmpty { state = .done }
                    else if !line.contains(58) { throw SpeedTestError.invalidResponse }
                }
                line.removeAll(keepingCapacity: true)
            case .done:
                throw SpeedTestError.invalidResponse
            }
        }
        return body
    }
}

private extension UInt8 {
    var isHexDigitASCII: Bool { (48...57).contains(self) || (65...70).contains(self) || (97...102).contains(self) }
}

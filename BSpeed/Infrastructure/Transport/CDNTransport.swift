import Foundation
import Network
import Security
import Darwin

extension IPFamily {
    func normalizedIP(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("%"), !text.utf8.contains(0) else { return nil }
        switch self {
        case .ipv4: return IPv4Address(text).map { "\($0)" }
        case .ipv6:
            guard let ip = IPv6Address(text), !ip.isIPv4Mapped else { return nil }
            return "\(ip)"
        }
    }
}

enum DNSOverHTTPS {
    private struct DNSResponse: Decodable {
        struct Record: Decodable { let type: Int; let data: String }
        let Status: Int
        let Answer: [Record]?
    }

    static func answers(_ data: Data, family: IPFamily) throws -> [String] {
        let result = try JSONDecoder().decode(DNSResponse.self, from: data)
        guard result.Status == 0 else { throw SpeedTestError.invalidResponse }
        let type = family == .ipv4 ? 1 : 28
        return candidates((result.Answer ?? []).filter { $0.type == type }.map(\.data), family: family)
    }

    static func candidates(_ records: [String], family: IPFamily) -> [String] {
        var seen = Set<String>()
        return records.compactMap(family.normalizedIP).filter { seen.insert($0).inserted }
    }

    static func query(_ host: String, family: IPFamily, provider: String = "https://dns.alidns.com/resolve") async throws -> [String] {
        try Task.checkCancellation()
        let type = family == .ipv4 ? "A" : "AAAA"
        guard let url = URL(string: "\(provider)?name=\(host)&type=\(type)") else {
            throw SpeedTestError.invalidResponse
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw SpeedTestError.invalidResponse }
        return try answers(data, family: family)
    }
}

enum AppleDiscovery {
    enum Resolver { case aliDoH, system, cloudflare }
    enum Update {
        case candidates([String])
        case measured(String, Double?)
    }

    static func addresses(for family: IPFamily, via resolver: Resolver) async throws -> [String] {
        try Task.checkCancellation()
        let host = CDNEndpoint.apple.host
        switch resolver {
        case .system: return try await systemAddresses(for: family)
        case .aliDoH: return try await DNSOverHTTPS.query(host, family: family)
        case .cloudflare: return try await DNSOverHTTPS.query(host, family: family, provider: "https://cloudflare-dns.com/dns-query")
        }
    }

    // The picker needs every timing. Automatic tests only need the first verified peer.
    static func discover(for family: IPFamily,
                         lookup: @Sendable (IPFamily, Resolver) async throws -> [String] = addresses,
                         probe: @escaping @Sendable (SpeedNode) async throws -> CDNEndpoint.Probe = {
                             try await CDNEndpoint.apple.probeNode($0, timeout: 3)
                         },
                         report: (@MainActor @Sendable (Update) -> Void)? = nil) async throws -> CDNEndpoint.Probe {
        for resolver in [Resolver.aliDoH, .system] {
            try Task.checkCancellation()
            let ips: [String]
            do {
                ips = DNSOverHTTPS.candidates(try await lookup(family, resolver), family: family)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || resolver == .system { throw error }
                continue
            }
            try Task.checkCancellation()
            guard !ips.isEmpty else { continue }
            await report?(.candidates(ips))
            let first: CDNEndpoint.Probe? = try await withThrowingTaskGroup(of: (String, CDNEndpoint.Probe?).self) { group in
                defer { group.cancelAll() }
                var winner: CDNEndpoint.Probe?
                var pending = ips.makeIterator()
                var slots = 6
                // Refill a bounded set as probes finish, even if a few addresses time out.
                while true {
                    try Task.checkCancellation()
                    while slots > 0, let ip = pending.next() {
                        let node = try CDNEndpoint.apple.target(family: family, ip: ip)
                        group.addTask {
                            try Task.checkCancellation()
                            return (ip, try? await probe(node))
                        }
                        slots -= 1
                    }
                    guard let (ip, result) = try await group.next() else { break }
                    slots += 1
                    try Task.checkCancellation()
                    await report?(.measured(ip, result?.ms))
                    if let result, winner == nil {
                        if report == nil { return result }
                        winner = result
                    }
                }
                return winner
            }
            try Task.checkCancellation()
            if let first { return first }
        }
        throw SpeedTestError.transport("没有可用的 \(family.rawValue) 节点")
    }

    private static func systemAddresses(for family: IPFamily) async throws -> [String] {
        // getaddrinfo blocks; keep it off both the main actor and Swift's cooperative pool.
        let records: [String] = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo()
                hints.ai_family = family == .ipv4 ? AF_INET : AF_INET6
                hints.ai_socktype = SOCK_STREAM
                var head: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(CDNEndpoint.apple.host, nil, &hints, &head) == 0, let head else {
                    continuation.resume(returning: [])
                    return
                }
                defer { freeaddrinfo(head) }
                var result = [String]()
                var current: UnsafeMutablePointer<addrinfo>? = head
                while let entry = current?.pointee {
                    var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(entry.ai_addr, entry.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                        result.append(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
                    }
                    current = entry.ai_next
                }
                continuation.resume(returning: result)
            }
        }
        try Task.checkCancellation()
        let list = DNSOverHTTPS.candidates(records, family: family)
        guard !list.isEmpty else { throw SpeedTestError.transport("未解析到 \(family.rawValue) 节点") }
        return list
    }
}

enum CDNEndpoint: Sendable {
    case apple, cloudflare

    init?(_ service: TestService) {
        switch service {
        case .apple: self = .apple
        case .cloudflare: self = .cloudflare
        default: return nil
        }
    }

    var host: String { self == .apple ? "mensura.cdn-apple.com" : "speed.cloudflare.com" }
    var probe: String { self == .apple ? "/api/v1/gm/small" : "/__down?bytes=0" }
    var download: String { self == .apple ? "/api/v1/gm/large" : "/__down?bytes=10000000" }
    var upload: String { self == .apple ? "/api/v1/gm/slurp" : "/__up" }
    var uploadBytes: Int { (self == .apple ? 32 : 8) * 1024 * 1024 }

    func request(_ path: String, uploadBytes: Int? = nil) -> Data {
        let method = uploadBytes == nil ? "GET" : "POST"
        var lines = ["\(method) \(path) HTTP/1.1", "Host: \(host)", "User-Agent: curl/8.5.0", "Accept: */*"]
        if let uploadBytes {
            lines += ["Content-Type: application/octet-stream", "Content-Length: \(uploadBytes)"]
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    func target(family: IPFamily, configuration: SpeedTestConfiguration) throws -> SpeedNode {
        try target(family: family, ip: self == .apple ? configuration.appleNodes?[family.rawValue] : nil)
    }

    func target(family: IPFamily, ip: String?) throws -> SpeedNode {
        var address = host
        if let pin = ip {
            guard let ip = family.normalizedIP(pin) else { throw SpeedTestError.transport("请重新选择 Apple CDN 节点") }
            address = ip
        }
        return SpeedNode(id: UUID(), name: host, host: address, port: 443, region: "", operatorName: "", family: family)
    }

    typealias Probe = (peer: String, response: NodeResponse, ms: Double)

    func probeNode(_ node: SpeedNode, timeout: Int = 8) async throws -> Probe {
        let start = ContinuousClock.now
        return try await NodeConnection.timed(node, seconds: timeout, tlsHost: host) { connection in
            try await connection.send(request(probe))
            var response = NodeResponse()
            while !response.hasHeader, let block = try await connection.read() { _ = try response.consume(block) }
            guard response.hasHeader else { throw NWError.posix(.ECONNRESET) }
            guard !response.isHTML, let ip = connection.peerIP,
                  let peer = node.family.normalizedIP(ip), node.host == host || peer == node.host else {
                throw SpeedTestError.invalidResponse
            }
            let elapsed = start.duration(to: .now).components
            return (peer, response, Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
        }
    }

    func withProbeRetry<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        do { return try await operation() }
        catch {
            try Task.checkCancellation()
            guard self == .cloudflare else { throw error }
            if case SpeedTestError.nodeTimeout = error {
                // The socket deadline already provided a backoff.
            } else if (error as? NWError)?.isTransferInterruption == true {
                try await Task.sleep(for: .milliseconds(200))
            } else { throw error }
            return try await operation()
        }
    }

    func resolve(family: IPFamily, configuration: SpeedTestConfiguration) async throws -> CDNTransport {
        let initial = try target(family: family, configuration: configuration)
        let first: Probe
        if self == .apple && initial.host == host {
            first = try await AppleDiscovery.discover(for: family)
        } else {
            first = try await withProbeRetry { try await probeNode(initial) }
        }
        let location = self == .apple ? NodeLocation.lookup(first.peer) : nil
        let target = SpeedNode(id: initial.id, name: host, host: first.peer, port: 443,
                               region: location?.region ?? first.response.edgeCode ?? "",
                               operatorName: location?.carrier ?? "", family: family)
        var publicIP = family.publicIP(first.response.publicIP)
        if configuration.latencyMethod != .https {
            let readings = try await NodeLatency.measure(configuration.latencyMethod, on: target)
            return CDNTransport(endpoint: self, node: target, publicIP: publicIP, latency: readings)
        }
        var latency = [Double]()
        for _ in 0..<3 {
            let sample = try await withProbeRetry { try await probeNode(target) }
            latency.append(sample.ms)
            publicIP = publicIP ?? family.publicIP(sample.response.publicIP)
        }
        return CDNTransport(endpoint: self, node: target, publicIP: publicIP, latency: .init(milliseconds: latency, method: .https))
    }
}

struct CDNTransport: Sendable {
    let endpoint: CDNEndpoint
    let node: SpeedNode
    let publicIP: String?
    let latency: LatencyReadings

    func run(configuration: SpeedTestConfiguration, download: Bool, threads: Int,
             onSample: @escaping @MainActor @Sendable (SpeedSample) -> Void) async throws -> [SpeedSample] {
        var buffer = Data(count: download ? 0 : 65536)
        if !download {
            let status = buffer.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
            guard status == errSecSuccess else { throw SpeedTestError.transport("无法生成上传数据") }
            // Validate the POST before counting sends on connections that may outlast the phase.
            try await endpoint.withProbeRetry {
                try await NodeConnection.timed(node, seconds: 8, tlsHost: endpoint.host) { connection in
                    try await connection.send(endpoint.request(endpoint.upload, uploadBytes: 1) + Data([0]))
                    try await Self.checkUpload(connection)
                }
            }
        }
        let payload = buffer
        return try await TransferClock.run(configuration: configuration, threads: threads, onSample: onSample) { counter in
            if !download {
                try await CDNUpload(endpoint: endpoint, payload: payload, counter: counter).run {
                    try NodeConnection(node, tlsHost: endpoint.host)
                }
                return
            }
            // Retry only transient socket errors, within the original sampling window.
            for attempt in 0...2 {
                do {
                    try await NodeConnection(node, tlsHost: endpoint.host).run { connection in
                        try await self.download(connection, counter: counter)
                    }
                    return
                } catch let error as NWError where error.isTransferInterruption && attempt < 2 {
                    try await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
                }
            }
        }
    }

    static func checkUpload(_ connection: NodeConnection) async throws {
        var response = NodeResponse()
        while !response.hasHeader, let block = try await connection.read() {
            _ = try response.consume(block)
        }
        guard response.hasHeader else { throw NWError.posix(.ECONNRESET) }
        guard !response.isHTML else { throw SpeedTestError.invalidResponse }
    }

    private func download(_ connection: NodeConnection, counter: ByteCounter) async throws {
        try await connection.send(endpoint.request(endpoint.download))
        var response = NodeResponse()
        var received = 0
        while let block = try await connection.read() {
            let body = try response.consume(block)
            guard !response.isHTML else { throw SpeedTestError.invalidResponse }
            received += body.count
            if !body.isEmpty { await counter.add(body.count) }
            if response.isComplete { break }
        }
        try response.validateEnd()
        guard received >= 1_000_000 else { throw SpeedTestError.invalidResponse }
    }
}

// One lane has one writer. The previous response and the next handshake may
// overlap it, but a slow endpoint cannot build up an unbounded queue of POSTs.
struct CDNUpload: Sendable {
    let endpoint: CDNEndpoint
    let payload: Data
    let counter: ByteCounter
    var idleTimeout: Duration = .seconds(3)

    private actor Progress {
        private var lastWrite = ContinuousClock.now
        func wrote() { lastWrite = .now }

        func watch(timeout: Duration) async throws -> Never {
            while true {
                let deadline = lastWrite.advanced(by: timeout)
                guard deadline > .now else { throw NWError.posix(.ETIMEDOUT) }
                try await Task.sleep(until: deadline, clock: .continuous)
            }
        }
    }

    private enum Event { case ready, accepted(Int) }

    func run(makeConnection: @Sendable () throws -> NodeConnection) async throws {
        var failures = 0
        while true {
            try Task.checkCancellation()
            do {
                try await pipeline(makeConnection: makeConnection, failures: &failures)
                return
            } catch let error as NWError where error.isTransferInterruption && failures < 2 {
                failures += 1
                try await Task.sleep(for: .milliseconds(250 * failures))
            }
        }
    }

    private func pipeline(makeConnection: @Sendable () throws -> NodeConnection, failures: inout Int) async throws {
        let progress = Progress()
        try await withThrowingTaskGroup(of: Event.self) { group in
            var next = try makeConnection()
            var pending: [Int: NodeConnection] = [:]
            var sequence = 0
            var ready = false
            defer {
                group.cancelAll()
                next.close()
                for socket in pending.values { socket.close() }
            }
            group.addTask { [next] in try await next.connect(); return .ready }
            group.addTask { try await progress.watch(timeout: idleTimeout) }

            while let event = try await group.next() {
                try Task.checkCancellation()
                switch event {
                case .ready: ready = true
                case .accepted(let id):
                    pending.removeValue(forKey: id)?.close()
                    failures = 0
                }
                guard ready, pending.count < 2 else { continue }
                let current = next
                next = try makeConnection()
                sequence += 1
                pending[sequence] = current
                ready = false
                group.addTask { [sequence] in
                    try await CDNTransport.checkUpload(current)
                    return .accepted(sequence)
                }
                group.addTask { [next] in
                    try await send(on: current, preparing: next, progress: progress)
                    return .ready
                }
            }
        }
    }

    private func send(on current: NodeConnection, preparing next: NodeConnection, progress: Progress) async throws {
        let length = endpoint.uploadBytes
        try await current.send(endpoint.request(endpoint.upload, uploadBytes: length))
        let tail = min(length, 512 * 1024)
        try await sendBody(length - tail, on: current, progress: progress)
        async let handshake: Void = next.connect()
        try await sendBody(tail, on: current, progress: progress)
        try await handshake
    }

    private func sendBody(_ bytes: Int, on connection: NodeConnection, progress: Progress) async throws {
        var remaining = bytes
        while remaining > 0 {
            let block = remaining >= payload.count ? payload : payload.prefix(remaining)
            try await connection.send(block)
            await counter.add(block.count)
            await progress.wrote()
            remaining -= block.count
        }
    }
}

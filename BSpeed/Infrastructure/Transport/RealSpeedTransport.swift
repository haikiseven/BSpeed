import Foundation
import Security

actor ByteCounter {
    private var bytes: Int64 = 0
    func add(_ count: Int) { bytes += Int64(count) }
    func take() -> Int64 {
        defer { bytes = 0 }
        return bytes
    }
}

struct RealSpeedTransport: Sendable {
    let node: SpeedNode
    let grant: SessionGrant

    func latency(_ method: LatencyMethod = .http) async throws -> LatencyReadings {
        if method != .http { return try await NodeLatency.measure(method, on: node) }
        var readings = [Double]()
        for index in 0..<5 {
            if index > 0 { try await Task.sleep(for: .milliseconds(50)) }
            let start = ContinuousClock.now
            do {
                let elapsed = try await NodeConnection.timed(node, seconds: 2) { connection in
                    try await connection.send(node.request("GET", path: "/"))
                    guard try await connection.read() != nil else { throw SpeedTestError.invalidResponse }
                    return start.duration(to: .now).components
                }
                readings.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            } catch { try Task.checkCancellation() }
        }
        if readings.count > 1 { readings.removeFirst() }
        return LatencyReadings(milliseconds: readings, method: .http)
    }

    func downloadRequest(range: Range<Int>? = nil) -> Data {
        let path = ControlAPIClient.path("/speed/File(1G).dl", [("r", String(Int64(Date().timeIntervalSince1970))), ("key", grant.key)])
        var headers = ["Accept: */*", "User-Agent: \(ControlAPIClient.agent)"]
        if let range, !range.isEmpty { headers.append("Range: bytes=\(range.lowerBound)-\(range.upperBound - 1)") }
        return node.request("GET", path: path, headers: headers)
    }

    private func download(_ connection: NodeConnection, counter: ByteCounter) async throws {
        try await connection.send(downloadRequest())
        var response = NodeResponse()
        var received = 0
        while let block = try await connection.read() {
            let body = try response.consume(block)
            guard !response.isHTML else { throw SpeedTestError.invalidResponse }
            received += body.count
            if response.isComplete && received < 1_000_000 { throw SpeedTestError.invalidResponse }
            if !body.isEmpty { await counter.add(body.count) }
            if response.isComplete { return }
        }
        throw SpeedTestError.transport("下载连接提前关闭")
    }

    static let boundary = "00content0boundary00"

    func uploadPrefix() -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss.SSS"
        let file = "SPEED_" + formatter.string(from: Date())
        return Data("--\(Self.boundary)\r\nContent-Disposition: form-data; name=\"upload\";filename=\"\(file)\"\r\n\r\n".utf8)
    }

    func uploadHeader(length: Int) -> Data {
        node.request("POST", path: "/speed/doAnalsLoad.do", headers: [
            "Cache-Control: no-cache", "Charset: UTF-8", "Key: \(grant.key)",
            "Content-Type: multipart/form-data;boundary=\(Self.boundary)", "User-Agent: \(ControlAPIClient.agent)",
            "Accept-Encoding: gzip", "Content-Length: \(length)"
        ])
    }

    private func upload(_ connection: NodeConnection, counter: ByteCounter) async throws {
        let length = 900_000_000
        let prefix = uploadPrefix()
        let header = uploadHeader(length: length)
        var buffer = Data(count: 16384)
        let status = buffer.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw SpeedTestError.transport("无法生成上传数据") }
        let payload = buffer
        try await connection.send(header + prefix)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var response = NodeResponse()
                while let data = try await connection.read() {
                    _ = try response.consume(data)
                    if response.hasHeader { throw SpeedTestError.transport("节点提前结束上传") }
                }
                throw SpeedTestError.transport("上传连接提前关闭")
            }
            group.addTask {
                var remaining = length - prefix.count
                while remaining > 0 {
                    let block = remaining >= payload.count ? payload : payload.prefix(remaining)
                    try await connection.send(block)
                    await counter.add(block.count)
                    remaining -= block.count
                }
            }
            // Unblock a pending receive even when the writer finishes first.
            defer { group.cancelAll(); connection.close() }
            try await group.next()
        }
    }

    func run(configuration: SpeedTestConfiguration, download: Bool, threads: Int,
             onSample: @escaping @MainActor @Sendable (SpeedSample) -> Void) async throws -> [SpeedSample] {
        try await TransferClock.run(configuration: configuration, threads: threads, onSample: onSample) { counter in
            try await NodeConnection(node).run { connection in
                if download { try await self.download(connection, counter: counter) }
                else { try await upload(connection, counter: counter) }
            }
        }
    }
}

enum TransferClock {
    static func run(configuration: SpeedTestConfiguration, threads: Int,
                    onSample: @escaping @MainActor @Sendable (SpeedSample) -> Void,
                    transfer: @escaping @Sendable (ByteCounter) async throws -> Void) async throws -> [SpeedSample] {
        let counter = ByteCounter()
        let interval = configuration.sampleIntervalMilliseconds
        let count = configuration.phaseSeconds * 1000 / interval
        let samples = try await withThrowingTaskGroup(of: [SpeedSample].self) { group in
            for index in 0..<threads {
                group.addTask {
                    try await Task.sleep(for: .milliseconds(index * 40))
                    while true {
                        try Task.checkCancellation()
                        try await transfer(counter)
                    }
                }
            }
            // Only the clock completes normally. A worker error fails the phase immediately.
            group.addTask {
                let start = ContinuousClock.now
                var points: [SpeedSample] = []
                for index in 1...count {
                    let elapsed = index * interval
                    try await Task.sleep(until: start.advanced(by: .milliseconds(elapsed)), clock: .continuous)
                    let sample = SpeedSampler.sample(elapsedMilliseconds: elapsed, bytes: await counter.take(),
                                                     intervalMilliseconds: interval, previousBytes: points.last?.bytes ?? 0)
                    points.append(sample)
                    await onSample(sample)
                }
                return points
            }
            defer { group.cancelAll() }
            guard let points = try await group.next() else { throw CancellationError() }
            return points
        }
        try Task.checkCancellation()
        guard samples.contains(where: { $0.elapsedMilliseconds > configuration.warmupSeconds * 1000 && $0.bytes > 0 }) else {
            throw SpeedTestError.transport("正式采样期间没有传输数据")
        }
        return samples
    }
}

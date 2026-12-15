import Foundation
import Network
import Security

extension SpeedTestConfiguration {
    func iperfNode(family: IPFamily? = nil) throws -> SpeedNode {
        var host = iperfHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty, !host.contains(where: { $0.isWhitespace || "/?#@[]".contains($0) }),
              !host.contains(":") || IPv6Address(host) != nil else {
            throw SpeedTestError.transport("请输入服务器 IP 或域名")
        }
        guard let port = UInt16(iperfPort), port > 0 else { throw SpeedTestError.transport("端口范围为 1 至 65535") }
        return SpeedNode(id: UUID(), name: host, host: host, port: port,
                         region: iperfRegion.trimmingCharacters(in: .whitespacesAndNewlines),
                         operatorName: "", family: fixedFamily ?? family ?? families[0])
    }
}

private extension NodeConnection {
    func readExactly(_ count: Int) async throws -> Data {
        var data = Data()
        while data.count < count {
            guard let block = try await read(maximumLength: count - data.count) else {
                throw SpeedTestError.transport("iperf3 控制连接已断开")
            }
            data.append(block)
        }
        return data
    }

    func expect(_ state: UInt8) async throws {
        let code = try await readExactly(1)[0]
        if code == 255 { throw SpeedTestError.serverBusy }
        if code == 254 { throw SpeedTestError.protocolError("iperf3 服务端拒绝测试参数") }
        guard code == state else { throw SpeedTestError.protocolError("iperf3 协议状态异常 (\(code))") }
    }

    func sendJSON(_ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        var size = UInt32(data.count).bigEndian
        let frame = withUnsafeBytes(of: &size) { Data($0) } + data
        try await send(frame)
    }

    func receiveResults(streams: Int) async throws {
        let size = try await readExactly(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...1_048_576).contains(size) else { throw SpeedTestError.invalidResponse }
        let data = try await readExactly(size)
        struct Reply: Decodable {
            struct Stream: Decodable { let id: Int; let bytes: Double }
            let streams: [Stream]
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              Set(reply.streams.map(\.id)) == Set((0..<streams).map(IperfTransport.streamID)),
              reply.streams.contains(where: { $0.bytes > 0 }) else {
            throw SpeedTestError.protocolError("iperf3 未返回有效传输结果")
        }
    }
}

private actor StreamTotals {
    private var bytes: [Int64]
    init(count: Int) { bytes = Array(repeating: 0, count: count) }
    func add(_ size: Int, index: Int) { bytes[index] += Int64(size) }
    func snapshot() -> [Int64] { bytes }
}

struct IperfTransport: Sendable {
    let node: SpeedNode

    // iperf3 retains its original stream numbering for compatibility: 1, 3, 4, ...
    static func streamID(_ index: Int) -> Int { index == 0 ? 1 : index + 2 }

    func run(configuration: SpeedTestConfiguration, download: Bool, threads: Int,
             connected: @escaping @MainActor @Sendable (SpeedNode, Double) async throws -> Void,
             onSample: @escaping @MainActor @Sendable (SpeedSample) -> Void) async throws -> [SpeedSample] {
        let start = ContinuousClock.now
        return try await NodeConnection.timed(node, seconds: configuration.phaseSeconds + 20) { control in
            let elapsed = start.duration(to: .now).components
            guard let ip = control.peerIP else { throw SpeedTestError.transport("无法确定 iperf3 节点 IP") }
            let peer = SpeedNode(id: node.id, name: node.name, host: ip, port: node.port,
                                 region: node.region, operatorName: node.operatorName, family: ip.contains(":") ? .ipv6 : .ipv4)
            let cookie = Data(UUID().uuidString.lowercased().utf8) + Data([0])
            try await control.send(cookie)
            try await control.expect(9) // PARAM_EXCHANGE
            try await connected(peer, Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15)
            var parameters: [String: Any] = ["tcp": true, "time": configuration.durationSeconds,
                "omit": configuration.warmupSeconds, "parallel": threads, "len": 131072, "num": 0, "blockcount": 0]
            if download { parameters["reverse"] = true }
            try await control.sendJSON(parameters)
            try await control.expect(10) // CREATE_STREAMS
            let streams = try (0..<threads).map { _ in try NodeConnection(peer) }
            defer { streams.forEach { $0.close() } }
            for stream in streams {
                try await stream.connect()
                try await stream.send(cookie)
            }
            try await control.expect(1) // TEST_START
            try await control.expect(2) // TEST_RUNNING
            let (samples, counts) = try await transfer(streams, download: download, config: configuration,
                                                       control: control, onSample: onSample)
            let results = counts.enumerated().map { index, bytes -> [String: Any] in
                ["id": Self.streamID(index), "bytes": bytes, "retransmits": -1, "jitter": 0, "errors": 0,
                 "packets": 0, "start_time": 0, "end_time": configuration.durationSeconds]
            }
            try await control.sendJSON(["cpu_util_total": 0, "cpu_util_user": 0, "cpu_util_system": 0,
                                        "sender_has_retransmits": download ? -1 : 0, "streams": results])
            try await control.receiveResults(streams: threads)
            try await control.expect(14) // DISPLAY_RESULTS
            try await control.send(Data([16])) // IPERF_DONE
            guard counts.contains(where: { $0 > 0 }) else { throw SpeedTestError.transport("iperf3 未收到有效数据") }
            return samples
        }
    }

    private func transfer(_ streams: [NodeConnection], download: Bool, config: SpeedTestConfiguration,
                          control: NodeConnection, onSample: @escaping @MainActor @Sendable (SpeedSample) -> Void)
        async throws -> ([SpeedSample], [Int64]) {
        let totals = StreamTotals(count: streams.count)
        let interval = config.sampleIntervalMilliseconds
        var buffer = Data(count: download ? 0 : 131072)
        if !download {
            let status = buffer.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
            guard status == errSecSuccess else { throw SpeedTestError.transport("无法生成上传数据") }
        }
        let payload = buffer
        return try await withThrowingTaskGroup(of: ([SpeedSample], [Int64]).self) { group in
            let start = ContinuousClock.now
            let finish = start.advanced(by: .seconds(config.phaseSeconds))
            for (index, stream) in streams.enumerated() {
                group.addTask {
                    do {
                        while !Task.isCancelled {
                            if download {
                                guard let block = try await stream.read(maximumLength: 131072) else { break }
                                await totals.add(block.count, index: index)
                            } else {
                                try await stream.send(payload)
                                await totals.add(payload.count, index: index)
                            }
                        }
                    } catch { if ContinuousClock.now < finish { throw error } }
                    if ContinuousClock.now < finish { throw SpeedTestError.transport("iperf3 数据流提前关闭") }
                    return ([], [])
                }
            }
            group.addTask {
                var samples = [SpeedSample]()
                var previous: Int64 = 0
                var omitted = [Int64](repeating: 0, count: streams.count)
                var snapshot = omitted
                for elapsed in stride(from: interval, through: config.phaseSeconds * 1000, by: interval) {
                    try await Task.sleep(until: start.advanced(by: .milliseconds(elapsed)), clock: .continuous)
                    snapshot = await totals.snapshot()
                    if elapsed <= config.warmupSeconds * 1000 { omitted = snapshot }
                    let bytes = snapshot.reduce(0, +)
                    let sample = SpeedSampler.sample(elapsedMilliseconds: elapsed, bytes: bytes - previous,
                        intervalMilliseconds: interval, previousBytes: samples.last?.bytes ?? 0)
                    previous = bytes
                    samples.append(sample)
                    await onSample(sample)
                }
                try await control.send(Data([4])) // TEST_END, keep receivers draining until the server stops
                try await control.expect(13) // EXCHANGE_RESULTS
                return (samples, zip(snapshot, omitted).map { $0 - $1 })
            }
            defer { group.cancelAll(); streams.forEach { $0.close() } }
            return try await withTaskCancellationHandler {
                while let result = try await group.next() {
                    if !result.0.isEmpty { return result }
                }
                throw CancellationError()
            } onCancel: { streams.forEach { $0.close() } }
        }
    }
}

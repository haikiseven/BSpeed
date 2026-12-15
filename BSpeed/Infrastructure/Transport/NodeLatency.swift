import Darwin
import Foundation

enum NodeLatency {
    static func measure(_ method: LatencyMethod, on node: SpeedNode) async throws -> LatencyReadings {
        var readings = [Double]()
        for index in 0..<3 {
            try Task.checkCancellation()
            if index > 0 { try await Task.sleep(for: .milliseconds(50)) }
            do {
                let elapsed: Duration
                switch method {
                case .tcp:
                    let start = ContinuousClock.now
                    elapsed = try await NodeConnection.timed(node, seconds: 1) { _ in start.duration(to: .now) }
                case .icmp:
                    elapsed = try await ICMP.echo(node, sequence: UInt8(index))
                case .https, .http:
                    // Application-level probes require the transport's own protocol and endpoint.
                    throw SpeedTestError.invalidResponse
                }
                let parts = elapsed.components
                readings.append(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                if case SpeedTestError.invalidResponse = error { throw error }
                // A failed probe isn't a zero-ms sample and must not abort the transfer.
            }
        }
        try Task.checkCancellation()
        return LatencyReadings(milliseconds: readings, method: method)
    }
}

private enum ICMP {
    static func echo(_ node: SpeedNode, sequence: UInt8) async throws -> Duration {
        let v4 = node.family == .ipv4
        var hints = addrinfo()
        hints.ai_family = v4 ? AF_INET : AF_INET6
        hints.ai_flags = AI_NUMERICHOST
        hints.ai_socktype = SOCK_DGRAM
        var address: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(node.host, nil, &hints, &address) == 0, let address else {
            throw POSIXError(.EADDRNOTAVAIL)
        }
        defer { freeaddrinfo(address) }
        let fd = socket(hints.ai_family, SOCK_DGRAM, v4 ? IPPROTO_ICMP : IPPROTO_ICMPV6)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        guard Darwin.connect(fd, address.pointee.ai_addr, address.pointee.ai_addrlen) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EHOSTUNREACH)
        }

        let packet = request(v4: v4, sequence: sequence)
        let (replies, sink) = AsyncThrowingStream<ContinuousClock.Instant, Error>.makeStream()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global(qos: .userInitiated))
        source.setCancelHandler { Darwin.close(fd) }
        source.setEventHandler {
            var bytes = [UInt8](repeating: 0, count: 256)
            let count = recv(fd, &bytes, bytes.count, MSG_DONTWAIT)
            let now = ContinuousClock.now
            guard count >= packet.count else { return }
            // Darwin delivers the IPv4 header, but ICMPv6 begins with the echo header.
            let offset = v4 && bytes[0] >> 4 == 4 ? Int(bytes[0] & 15) * 4 : 0
            guard count == offset + packet.count, bytes[offset] == (v4 ? 0 : 129), bytes[offset + 1] == 0,
                  bytes[(offset + 4)..<count].elementsEqual(packet.dropFirst(4)) else { return }
            sink.yield(now)
            sink.finish()
        }
        source.activate()
        defer { source.cancel() }
        try Task.checkCancellation()
        let start = ContinuousClock.now
        guard packet.withUnsafeBytes({ Darwin.send(fd, $0.baseAddress, $0.count, 0) }) == packet.count else {
            throw POSIXError(.EIO)
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(1))
            sink.finish(throwing: SpeedTestError.nodeTimeout)
        }
        defer { timeout.cancel() }
        var iterator = replies.makeAsyncIterator()
        guard let received = try await iterator.next() else { throw CancellationError() }
        return start.duration(to: received)
    }

    private static func request(v4: Bool, sequence: UInt8) -> [UInt8] {
        let id = UInt16.random(in: 1 ... .max)
        var bytes: [UInt8] = [v4 ? 8 : 128, 0, 0, 0, UInt8(id >> 8), UInt8(truncatingIfNeeded: id), 0, sequence]
        var nonce = UUID().uuid
        withUnsafeBytes(of: &nonce) { bytes.append(contentsOf: $0) }
        // The kernel adds the ICMPv6 checksum including its pseudo-header.
        if v4 {
            var sum = 0
            for i in stride(from: 0, to: bytes.count, by: 2) {
                sum += Int(bytes[i]) << 8 | Int(bytes[i + 1])
            }
            while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
            bytes[2] = UInt8(truncatingIfNeeded: ~sum >> 8)
            bytes[3] = UInt8(truncatingIfNeeded: ~sum)
        }
        return bytes
    }
}

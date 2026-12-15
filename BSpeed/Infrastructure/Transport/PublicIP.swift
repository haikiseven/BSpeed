import Foundation
import Network

extension IPFamily {
    func publicIP(_ input: String?) -> String? {
        guard let input, let text = normalizedIP(input) else { return nil }
        switch self {
        case .ipv4:
            guard let bytes = IPv4Address(text)?.rawValue else { return nil }
            switch (bytes[0], bytes[1], bytes[2]) {
            case (0, _, _), (10, _, _), (100, 64...127, _), (127, _, _),
                 (169, 254, _), (172, 16...31, _), (192, 0, 0), (192, 0, 2),
                 (192, 88, 99), (192, 168, _), (198, 18...19, _), (198, 51, 100),
                 (203, 0, 113), (224...255, _, _): return nil
            default: return text
            }
        case .ipv6:
            // Global unicast only, excluding special-purpose and documentation prefixes.
            guard let bytes = IPv6Address(text)?.rawValue, bytes[0] & 0xe0 == 0x20,
                  !bytes.starts(with: [0x20, 0x01, 0x0d, 0xb8]),
                  !bytes.starts(with: [0x20, 0x01, 0x00]),
                  !bytes.starts(with: [0x20, 0x02]),
                  !(bytes.starts(with: [0x3f, 0xff]) && bytes[2] < 0x10) else { return nil }
            return text
        }
    }
}

enum PublicIP {
    typealias Lookup = @Sendable (IPFamily) async throws -> String

    static func lookup(_ family: IPFamily) async throws -> String {
        let host = family == .ipv4 ? "api.ipify.org" : "api6.ipify.org"
        do { return try await query(host, address: host, family: family) }
        catch NWError.dns {
            let records = try await DNSOverHTTPS.query(host, family: family)
            guard let ip = records.first(where: { family.publicIP($0) != nil }) else { throw SpeedTestError.invalidResponse }
            return try await query(host, address: ip, family: family)
        }
    }

    private static func query(_ host: String, address: String, family: IPFamily) async throws -> String {
        let node = SpeedNode(id: UUID(), name: host, host: address, port: 443,
                             region: "", operatorName: "", family: family)
        return try await NodeConnection.timed(node, seconds: 4, tlsHost: host) { connection in
            let request = "GET / HTTP/1.1\r\nHost: \(host)\r\nAccept: text/plain\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n"
            try await connection.send(Data(request.utf8))
            return try await NodeResponse.readSession(connection)
        }
    }
}

import Foundation
import CryptoKit

struct ClientIdentity: Codable, Sendable {
    let ipAddress: String
    let region: String
    let operatorName: String
    var province: String = ""
}

struct SessionGrant: Sendable {
    let key: String

    init(response: String) throws {
        let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("0") { throw SpeedTestError.serverBusy }
        if text.hasPrefix("2") { throw SpeedTestError.retrySession }
        if text.hasPrefix("-1") { throw SpeedTestError.protocolError("测速会话参数错误") }
        let value = text.dropFirst(2)
        guard text.utf8.first.map({ (48...57).contains($0) }) == true, (1...256).contains(value.utf8.count),
              value.utf8.allSatisfy({ (33...126).contains($0) }), !value.contains("<") else {
            throw SpeedTestError.invalidResponse
        }
        key = String(value)
    }
}

enum ProtocolToken {
    static func make(imei: String, timestamp: Int64, bandwidth: Int) -> String {
        let first = md5("model=iOS&imei=\(imei)")
        let second = md5("stime=\(timestamp)&band=\(bandwidth)&rand=12345555")
        return md5(first + second)
    }

    static func makeInstallIdentifier() -> String {
        let alphabet = Array("0123456789ABCDEF")
        let suffix = (0..<16).map { _ in alphabet.randomElement()! }
        return "TS" + String(suffix)
    }

    private static func md5(_ value: String) -> String {
        let data = Data(value.utf8)
        return Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

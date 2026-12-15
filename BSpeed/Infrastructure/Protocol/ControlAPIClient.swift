import Foundation
import Network

struct ControlAPIClient: Sendable {
    private static let servers = ["https://dlcv2.cnspeedtest.cn:8443", "http://dlc.duoweisoft.com:8096",
                                  "http://dlcv2.duoweisoft.com:8088"]
    private static let package = Bundle.main.bundleIdentifier ?? "com.bspeed.personal"
    static let agent = "BSpeed/1.0 (iOS)"

    // The two discovery GETs use the reference CLI's public wire format only.
    private static let discoveryAgent = "Dalvik/2.1.0 (Linux; U; Android 14; NE2210 Build/TP1A.220624.014)"

    static func identity(_ data: Data) throws -> ClientIdentity {
        let fields = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "|")
        guard let ip = fields.first, IPv4Address(ip) != nil || IPv6Address(ip) != nil else {
            throw SpeedTestError.invalidResponse
        }
        let location = fields.count > 1 ? (try? JSONDecoder().decode([String].self, from: Data(fields[1].utf8))) ?? [] : []
        func part(_ index: Int) -> String { location.indices.contains(index) ? location[index] : "" }
        let carrier = part(4).isEmpty && fields.count > 3 ? fields[3] : part(4)
        return ClientIdentity(ipAddress: ip, region: part(2), operatorName: carrier, province: part(1))
    }

    static func path(_ route: String, _ items: [(String, String)]) -> String {
        var parts = URLComponents()
        parts.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        return route + "?" + (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    static func matchPath(_ client: ClientIdentity, _ family: IPFamily) -> String {
        // Go url.Values.Encode sorts keys and uses form encoding, including '+' for spaces.
        let fields = ["ip": client.ipAddress, "network": "4", "province": client.province,
                      "city": client.region, "wifioper": client.operatorName, "mobileoperid": "",
                      "ipv6": family == .ipv6 ? "1" : "0", "model": "Android", "pkg": "com.cnspeedtest.globalspeed"]
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let query = fields.sorted { $0.key < $1.key }.map { key, value in
            let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            return key + "=" + encoded.replacingOccurrences(of: "%20", with: "+")
        }.joined(separator: "&")
        return "/dataServer/mobilematch_many.php?" + query
    }

    // The fallback controllers use HTTP. Never let a match redirect the test to a LAN address.
    private static func isPublic(_ host: String, _ family: IPFamily) -> Bool {
        guard !host.contains("%"), !host.contains("\0") else { return false }
        if family == .ipv6 {
            guard let ip = IPv6Address(host) else { return false }
            return ip.rawValue[0] & 0xe0 == 0x20
        }
        guard let ip = IPv4Address(host) else { return false }
        let a = ip.rawValue[0], b = ip.rawValue[1]
        return a > 0 && a < 224 && a != 10 && a != 127 && !(a == 169 && b == 254)
            && !(a == 192 && b == 168) && !(a == 172 && (16...31).contains(b))
            && !(a == 100 && (64...127).contains(b)) && !(a == 198 && (18...19).contains(b))
    }

    static func candidates(_ data: Data, client: ClientIdentity, family: IPFamily) throws -> [SpeedNode] {
        // The controller sometimes prepends a PHP deprecation notice to a valid array.
        var payload = data
        if data.starts(with: Data("<br />".utf8)),
           let start = data.prefix(4096).firstIndex(of: 0x5b) {
            let prefix = String(decoding: data[..<start], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let notice = prefix.dropFirst("<br />".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard notice.hasPrefix("<b>Deprecated</b>:"), notice.hasSuffix("<br />") else {
                throw SpeedTestError.invalidResponse
            }
            payload = Data(data[start...])
        }
        guard let rows = (try? JSONSerialization.jsonObject(with: payload)) as? [[String: Any]] else {
            throw SpeedTestError.invalidResponse
        }
        var matches: [(score: Int, node: SpeedNode)] = []
        var seen = Set<String>()
        for row in rows {
            guard var host = row["hostip"] as? String, let field = row["port"] else { continue }
            if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
            guard isPublic(host, family), let port = UInt16(String(describing: field)), port > 0,
                  !(field is NSNumber && CFGetTypeID(field as CFTypeRef) == CFBooleanGetTypeID()),
                  seen.insert("\(host):\(port)").inserted else { continue }
            func text(_ keys: String...) -> String {
                for key in keys {
                    if let s = (row[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !s.isEmpty, s != "null", Int(s) == nil { return s }
                }
                return ""
            }
            let city = text("city", "cname", "cityname")
            let reportedProvince = text("pname", "province")
            let name = text("hostname")
            let reportedCarrier = text("isp", "operator", "oper", "operatorname", "opername")
            let namedCarrier = CNSpeedSelection.carrierName(in: name)
            let location = reportedProvince.isEmpty || (reportedCarrier.isEmpty && namedCarrier == nil)
                ? NodeLocation.lookup(host) : nil
            let province = reportedProvince.isEmpty
                ? (CNSpeedSelection.provinceName(in: city) ?? CNSpeedSelection.provinceName(in: name)
                   ?? CNSpeedSelection.provinceName(in: location?.region ?? "") ?? "") : reportedProvince
            let isp = reportedCarrier.isEmpty ? (namedCarrier ?? location?.carrier ?? "") : reportedCarrier
            let nodeCarrier = CNSpeedSelection.carrierName(in: isp) ?? isp
            let region: String
            if reportedProvince.isEmpty && city.isEmpty && CNSpeedSelection.provinceName(in: name) == nil {
                region = location?.region ?? ""
            } else if province.isEmpty || city.hasPrefix(province) { region = city }
            else if city.isEmpty || province.hasPrefix(city) { region = province }
            else { region = province + " " + city }
            let local = !client.region.isEmpty && (city == client.region || name.contains(client.region))
            let nearby = !client.province.isEmpty && province == client.province
            let carrier = !client.operatorName.isEmpty && nodeCarrier == (CNSpeedSelection.carrierName(in: client.operatorName) ?? client.operatorName)
            let node = SpeedNode(id: UUID(), name: name.isEmpty ? (city.isEmpty ? "测速节点" : city) : name,
                                 host: host, port: port, region: region, operatorName: nodeCarrier, family: family)
            matches.append(((carrier ? 3 : 0) + (local ? 2 : nearby ? 1 : 0), node))
        }
        guard !matches.isEmpty else { throw SpeedTestError.transport("没有匹配到可用的测速节点") }
        return matches.sorted { $0.score > $1.score }.map(\.node)
    }

    private static func session(timeout: TimeInterval) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = timeout
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }
    private static let lookupSession = session(timeout: 6)
    private static let matchSession = session(timeout: 10)

    private func get(_ endpoint: String, timeout: TimeInterval) async throws -> Data {
        try Task.checkCancellation()
        guard let url = URL(string: endpoint) else { throw SpeedTestError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(Self.discoveryAgent, forHTTPHeaderField: "User-Agent")
        return try await Self.load(request)
    }

    private static func load(_ request: URLRequest) async throws -> Data {
        let session = request.timeoutInterval == 6 ? lookupSession : matchSession
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw SpeedTestError.invalidResponse }
        guard http.statusCode == 200 else { throw SpeedTestError.transport("控制服务返回 HTTP \(http.statusCode)") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 1_048_576 else { throw SpeedTestError.invalidResponse }
            data.append(byte)
        }
        return data
    }

    func discover(_ family: IPFamily, selection: CNSpeedSelection? = nil,
                  progress: (@MainActor @Sendable (String) -> Void)? = nil) async throws -> (ClientIdentity, [SpeedNode]) {
        try Task.checkCancellation()
        await progress?("连接控制服务")
        typealias Lookup = (String, Result<ClientIdentity, Error>)
        let (server, info) = try await withThrowingTaskGroup(of: Lookup.self) { group in
            defer { group.cancelAll() }
            for server in Self.servers {
                group.addTask {
                    do {
                        let data = try await get(server + "/dataServer/getIpLocSP.php", timeout: 6)
                        return (server, .success(try Self.identity(data)))
                    } catch {
                        try Task.checkCancellation()
                        return (server, .failure(error))
                    }
                }
            }
            var lookupFailure: SpeedTestError?
            for try await (server, result) in group {
                try Task.checkCancellation()
                switch result {
                case .success(let info):
                    return (server, info)
                case .failure(let error):
                    let failure = Self.failure(error, stage: "获取出口信息")
                    if (error as? URLError)?.code != .timedOut { lookupFailure = failure }
                }
            }
            try Task.checkCancellation()
            if let lookupFailure { throw lookupFailure }
            throw SpeedTestError.transport("CNSpeed 主控和两个备用服务均超时（-1001）")
        }
        // Only the winning controller receives the matching parameters.
        try Task.checkCancellation()
        await progress?("匹配节点")
        do {
            let target = selection?.target(for: info) ?? info
            let data = try await get(server + Self.matchPath(target, family), timeout: 10)
            try Task.checkCancellation()
            let nodes = try Self.candidates(data, client: target, family: family)
            return (info, nodes)
        } catch {
            try Task.checkCancellation()
            throw Self.failure(error, stage: "匹配节点")
        }
    }

    private static func failure(_ error: Error, stage: String) -> SpeedTestError {
        if let reason = error as? SpeedTestError { return reason }
        guard let urlError = error as? URLError else { return .transport("\(stage)失败") }
        let reason = urlError.code == .timedOut ? "超时" : "连接失败"
        return .transport("\(stage)\(reason)（\(urlError.code.rawValue)）")
    }

    func acquire(_ nodes: [SpeedNode], identifier: String) async throws -> (SpeedNode, SessionGrant) {
        var failure = SpeedTestError.transport("无法连接测速节点")
        for node in nodes {
            let time = Int64(Date().timeIntervalSince1970)
            let token = ProtocolToken.make(imei: identifier, timestamp: time, bandwidth: 200)
            let path = Self.path("/speed/dovalid", [("key", ""), ("flag", "true"), ("bandwidth", "200"),
                ("model", "iOS"), ("imei", identifier), ("time", String(time)), ("app", "BSpeed"),
                ("token", token), ("pkg", Self.package)])
            for attempt in 0..<3 {
                try Task.checkCancellation()
                do {
                    let grant = try await NodeConnection.timed(node, seconds: 5) { connection in
                        try await connection.send(node.request("GET", path: path, headers: ["User-Agent: \(Self.agent)"]))
                        return try SessionGrant(response: await NodeResponse.readSession(connection))
                    }
                    return (node, grant)
                } catch {
                    try Task.checkCancellation()
                    failure = error as? SpeedTestError ?? .transport("无法连接测速节点")
                    switch failure {
                    case .serverBusy, .invalidResponse: break
                    case .protocolError: throw failure
                    default:
                        if attempt < 2 { try await Task.sleep(for: .milliseconds(400)) }
                        continue
                    }
                    break
                }
            }
        }
        throw failure
    }

    @discardableResult
    func release(_ node: SpeedNode, grant: SessionGrant) async -> Int? {
        // The parent may have been cancelled. Wait for this independent, bounded cleanup.
        await Task.detached {
            let path = Self.path("/speed/dovalid", [("key", grant.key)])
            let request = node.request("POST", path: path, headers: ["Content-Length: 0", "User-Agent: \(Self.agent)",
                "Charset: utf-8", "Content-Type: application/x-www-form-urlencoded"])
            return try? await NodeConnection.timed(node, seconds: 2) { connection in
                try await connection.send(request)
                return try await NodeResponse.readStatus(connection)
            }
        }.value
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

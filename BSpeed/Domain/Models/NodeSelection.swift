import Foundation
import Network

struct CNSpeedSelection: Codable, Equatable, Sendable {
    var province = ""
    var carrier = ""

    static let carriers = ["电信", "联通", "移动"]
    static let capitals = [
        "北京": "北京", "天津": "天津", "上海": "上海", "重庆": "重庆",
        "河北": "石家庄", "山西": "太原", "内蒙古": "呼和浩特", "辽宁": "沈阳",
        "吉林": "长春", "黑龙江": "哈尔滨", "江苏": "南京", "浙江": "杭州",
        "安徽": "合肥", "福建": "福州", "江西": "南昌", "山东": "济南",
        "河南": "郑州", "湖北": "武汉", "湖南": "长沙", "广东": "广州",
        "广西": "南宁", "海南": "海口", "四川": "成都", "贵州": "贵阳",
        "云南": "昆明", "西藏": "拉萨", "陕西": "西安", "甘肃": "兰州",
        "青海": "西宁", "宁夏": "银川", "新疆": "乌鲁木齐", "香港": "香港",
        "澳门": "澳门", "台湾": "台北"
    ]
    static let provinces = capitals.keys.sorted {
        $0.compare($1, locale: Locale(identifier: "zh_Hans_CN")) == .orderedAscending
    }

    var label: String { NodeLocation.label(region: province, carrier: carrier) }

    func target(for client: ClientIdentity) -> ClientIdentity {
        ClientIdentity(ipAddress: client.ipAddress, region: Self.capitals[province] ?? client.region,
                       operatorName: carrier.isEmpty ? client.operatorName : carrier,
                       province: province.isEmpty ? client.province : province)
    }

    static func provinceName(in region: String) -> String? {
        provinces.first { region.hasPrefix($0) } ?? capitals.first { region.hasPrefix($0.value) }?.key
    }

    static func carrierName(in text: String) -> String? {
        let matches = carriers.filter { text.contains($0) }
        return matches.count == 1 ? matches.first : nil
    }

    func matching(_ nodes: [SpeedNode]) throws -> [SpeedNode] {
        guard !label.isEmpty else { return nodes }
        let matches = nodes.filter { node in
            (province.isEmpty || Self.provinceName(in: node.region) == province) &&
            (carrier.isEmpty || node.operatorName == carrier)
        }
        guard !matches.isEmpty else { throw SpeedTestError.transport("未找到符合「\(label)」的节点，请调整地区或运营商") }
        return matches
    }
}

struct IperfTarget: Codable, Equatable, Identifiable {
    let host: String
    let port: UInt16
    var region = ""

    var address: String { host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)" }
    var id: String { address.lowercased() }

    func applying(to base: SpeedTestConfiguration) -> SpeedTestConfiguration {
        var config = base
        config.service = .iperf
        config.iperfHost = host
        config.iperfPort = String(port)
        config.iperfRegion = region
        return config
    }
}

struct IperfInput: Equatable {
    var target: IperfTarget
    var singleDirection: TestDirection?
    var singleFamily = IPFamily.ipv4

    func applying(to base: SpeedTestConfiguration) -> SpeedTestConfiguration {
        var config = target.applying(to: base)
        if let singleDirection {
            config.mode = .quick
            config.direction = singleDirection
            // A one-off server exits after its first control session.
            if config.selectedMode == .both { config.addressMode = singleFamily == .ipv4 ? .ipv4 : .ipv6 }
        }
        return config
    }

    init(_ input: String) throws {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalid = SpeedTestError.transport("请输入 IP、域名或 iperf3 链接")
        let badPort = SpeedTestError.transport("端口范围为 1 至 65535")
        guard !text.isEmpty, text.utf8.count <= 1024, !text.contains(where: { $0.isNewline }) else { throw invalid }
        var address = text
        var port: String?
        var words = text.split(whereSeparator: \.isWhitespace)[...]
        if words.first == "iperf3", words.count > 1 {
            words.removeFirst()
            var client: String?
            singleDirection = .upload
            while let flag = words.popFirst() {
                switch flag {
                case "-c", "--client":
                    guard client == nil, let value = words.popFirst() else { throw invalid }
                    client = String(value)
                case "-p", "--port":
                    guard port == nil, let value = words.popFirst() else { throw badPort }
                    port = String(value)
                case "-R", "--reverse": singleDirection = .download
                default: throw SpeedTestError.transport("仅支持 -c、-p 和 -R 参数")
                }
            }
            guard let client else { throw invalid }
            address = client
        }
        let isLink = address.lowercased().hasPrefix("iperf3://")
        if isLink {
            address.removeFirst("iperf3://".count)
            if address.hasSuffix("/") { address.removeLast() }
        }
        guard !address.contains(where: { $0.isWhitespace || "/?#@\\".contains($0) || $0.isNewline }) else { throw invalid }
        let host: String
        if address.hasPrefix("[") {
            guard let end = address.firstIndex(of: "]") else { throw invalid }
            host = String(address[address.index(after: address.startIndex)..<end])
            guard IPv6Address(host) != nil else { throw invalid }
            let suffix = address[address.index(after: end)...]
            if !suffix.isEmpty {
                guard suffix.first == ":", port == nil else { throw badPort }
                port = String(suffix.dropFirst())
            }
        } else if address.contains(":"), IPv6Address(address) != nil {
            host = address
        } else {
            let parts = address.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            host = String(parts[0])
            if parts.count == 2 {
                guard port == nil else { throw badPort }
                port = String(parts[1])
            }
            let name = host.hasSuffix(".") ? String(host.dropLast()) : host
            guard !name.isEmpty, name.utf8.count <= 253,
                  IPv4Address(host) != nil || !name.allSatisfy({ $0.isNumber || $0 == "." }),
                  name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                      (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                      label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
                  }) else { throw invalid }
        }
        let digits = port ?? "5201"
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }), let number = UInt16(digits), number > 0 else { throw badPort }
        target = IperfTarget(host: host, port: number)
    }
}

extension SpeedTestConfiguration {
    var cnSummary: String? {
        let pins = networkFamilies.compactMap { cnNodes?[$0.rawValue] }
        let preference = cnSelection?.label ?? ""
        if !preference.isEmpty { return preference }
        return pins.isEmpty ? nil : pins.joined(separator: " / ")
    }

    func selectingCNSpeed(_ selection: CNSpeedSelection) -> SpeedTestConfiguration {
        var updated = self
        updated.service = .cnSpeed
        if selection != (cnSelection ?? CNSpeedSelection()) { updated.cnNodes = nil }
        updated.cnSelection = selection.label.isEmpty ? nil : selection
        return updated
    }

    func selectingApple(_ pins: [String: String]) -> SpeedTestConfiguration {
        var updated = self
        updated.service = .apple
        updated.appleNodes = pins.isEmpty ? nil : pins
        return updated
    }

    var iperfTarget: IperfTarget? {
        guard let node = try? iperfNode() else { return nil }
        return IperfTarget(host: node.host, port: node.port, region: node.region)
    }

    func candidates(for family: IPFamily, from matches: [SpeedNode]) throws -> [SpeedNode] {
        let available = matches.filter { $0.family == family }
        let nodes = try cnSelection?.matching(available) ?? available
        guard let address = cnNodes?[family.rawValue] else { return Array(nodes.prefix(3)) }
        guard let node = nodes.first(where: { $0.authority == address }) else {
            throw SpeedTestError.transport("所选节点已不在列表中，请重新选择或切回自动匹配")
        }
        return [node]
    }
}

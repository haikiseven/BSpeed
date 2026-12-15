import Foundation
import Network

enum IPFamily: String, Codable, CaseIterable, Identifiable {
    case ipv4 = "IPv4"
    case ipv6 = "IPv6"

    var id: String { rawValue }
}

enum NetworkKind: String, Codable {
    case wifi = "Wi-Fi"
    case cellular = "蜂窝网络"
    case unknown = "未知网络"
}

enum TestService: String, Codable, CaseIterable {
    case cnSpeed = "CNSpeed"
    case apple = "Apple CDN"
    case cloudflare = "Cloudflare"
    case iperf = "iperf3"

    var defaultLatency: LatencyMethod {
        switch self {
        case .apple, .cloudflare: return .https
        case .cnSpeed: return .http
        case .iperf: return .tcp
        }
    }

    var latencyMethods: [LatencyMethod] {
        self == .iperf ? [.tcp, .icmp] : [defaultLatency, .tcp, .icmp]
    }
}

enum LatencyMethod: String, Codable, Sendable {
    case https = "HTTPS", http = "HTTP", tcp = "TCP", icmp = "ICMP"
}

enum AddressMode: String, Codable, CaseIterable {
    case ipv4 = "IPv4", ipv6 = "IPv6", both = "双栈"
}

enum TestDirection: String, Codable, CaseIterable {
    case both = "双向", download = "仅下载", upload = "仅上传"
}

enum TestMode: String, CaseIterable, Identifiable, Codable {
    case quick = "快速测速"
    case comparison = "单线程 + 多线程"

    var id: String { rawValue }
}

enum MeasurementPhase: String, Codable {
    case idle
    case discovering = "匹配节点"
    case connecting = "连接节点"
    case latency = "测试延迟"
    case singleDownload = "单线程下载"
    case singleUpload = "单线程上传"
    case multiDownload = "多线程下载"
    case multiUpload = "多线程上传"
    case completed = "完成"

    var title: String { rawValue }
}

struct SpeedTestConfiguration: Codable, Equatable {
    var durationSeconds: Int = 5
    var sampleIntervalMilliseconds: Int = 500
    var warmupSeconds: Int = 2
    var downloadThreads: Int = 8
    var uploadThreads: Int = 4
    var mode: TestMode = .comparison
    var includeIPv6: Bool = false
    var service: TestService = .cnSpeed
    var iperfHost = ""
    var iperfPort = "5201"
    var iperfRegion = ""
    // Missing keys preserve 1.1 settings, including the old dual-stack switch.
    var addressMode: AddressMode?
    var direction: TestDirection?
    var autoSave: Bool?
    var cnSelection: CNSpeedSelection?
    var cnNodes: [String: String]?
    var appleNodes: [String: String]?
    private(set) var latencyMethods: [String: LatencyMethod]?
    static let durationRange = 1...86400

    var latencyMethod: LatencyMethod {
        guard let method = latencyMethods?[service.rawValue], service.latencyMethods.contains(method) else {
            return service.defaultLatency
        }
        return method
    }

    mutating func setLatency(_ method: LatencyMethod, for service: TestService) {
        guard service.latencyMethods.contains(method) else { return }
        if latencyMethods == nil { latencyMethods = [:] }
        latencyMethods?[service.rawValue] = method
    }

    var fixedFamily: IPFamily? {
        guard service == .iperf else { return nil }
        let host = iperfHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.contains(":") { return .ipv6 }
        return IPv4Address(host) == nil ? nil : .ipv4
    }
    var selectedMode: AddressMode { addressMode ?? (includeIPv6 ? .both : .ipv4) }

    var families: [IPFamily] {
        if let fixedFamily { return [fixedFamily] }
        return networkFamilies
    }

    var networkFamilies: [IPFamily] {
        switch selectedMode {
        case .ipv4: return [.ipv4]
        case .ipv6: return [.ipv6]
        case .both: return [.ipv4, .ipv6]
        }
    }

    var phaseSeconds: Int { durationSeconds + warmupSeconds }
    var phases: [MeasurementPhase] {
        let all: [MeasurementPhase] = mode == .comparison ? [.singleDownload, .singleUpload, .multiDownload, .multiUpload] : [.multiDownload, .multiUpload]
        switch direction ?? .both {
        case .both: return all
        case .download: return all.filter { $0 == .singleDownload || $0 == .multiDownload }
        case .upload: return all.filter { $0 == .singleUpload || $0 == .multiUpload }
        }
    }
}

struct SpeedSample: Codable, Identifiable, Sendable {
    let id: UUID
    let elapsedMilliseconds: Int
    let bytes: Int64
    let megabitsPerSecond: Double

    init(elapsedMilliseconds: Int, bytes: Int64, megabitsPerSecond: Double) {
        self.id = UUID()
        self.elapsedMilliseconds = elapsedMilliseconds
        self.bytes = bytes
        self.megabitsPerSecond = megabitsPerSecond
    }
}

struct LatencyReadings: Codable, Sendable {
    let milliseconds: [Double]
    var method: LatencyMethod?

    var mean: Double? {
        milliseconds.isEmpty ? nil : milliseconds.reduce(0, +) / Double(milliseconds.count)
    }

    var differences: [Double] {
        zip(milliseconds, milliseconds.dropFirst()).map { abs($1 - $0) }
    }

    var jitter: Double? {
        let changes = differences
        return changes.isEmpty ? nil : changes.reduce(0, +) / Double(changes.count)
    }
}

struct SpeedTestResult: Codable, Identifiable {
    let id: UUID
    let isMock: Bool
    let startedAt: Date
    let finishedAt: Date
    let family: IPFamily
    let network: NetworkKind
    let requestedRegion: String
    let requestedOperator: String
    let nodeName: String
    let nodeHost: String
    let latencyMilliseconds: Double?
    let singleDownloadMbps: Double?
    let singleUploadMbps: Double?
    let multiDownloadMbps: Double?
    let multiUploadMbps: Double?
    let singleDownloadSamples: [SpeedSample]
    let singleUploadSamples: [SpeedSample]
    let downloadSamples: [SpeedSample]
    let uploadSamples: [SpeedSample]
    var latencyReadings: LatencyReadings?
    // Optional for records saved by version 1.0.
    var service: TestService?
    var nodeRegion: String?
    var nodeOperator: String?
    var nodePort: UInt16?
    var warmupMilliseconds: Int?
    var interrupted: Bool?
    var percentiles: [String: Double]?

    var hasSingle: Bool { singleDownloadMbps != nil || singleUploadMbps != nil }
    var hasMulti: Bool { multiDownloadMbps != nil || multiUploadMbps != nil }

    var source: TestService { service ?? .cnSpeed }
    var latencyMethod: LatencyMethod { latencyReadings?.method ?? source.defaultLatency }
    var nodeLabel: String {
        let label = NodeLocation.label(region: nodeRegion, carrier: nodeOperator)
        if !label.isEmpty { return label }
        return nodeHost == nodeName ? "iperf3" : nodeName
    }

    var duration: TimeInterval { finishedAt.timeIntervalSince(startedAt) }
}

struct SpeedTestProgress: Sendable {
    let phase: MeasurementPhase
    let progress: Double
    let downloadMbps: Double
    let uploadMbps: Double
    let message: String
}

struct SpeedNode: Codable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let host: String
    let port: UInt16
    let region: String
    let operatorName: String
    let family: IPFamily

    func withIperfLocation() -> Self {
        guard region.isEmpty, let location = NodeLocation.lookup(host) else { return self }
        return Self(id: id, name: name, host: host, port: port, region: location.region,
                    operatorName: location.carrier, family: family)
    }

    func nodeOperator(for service: TestService) -> String? {
        guard service != .cloudflare, !operatorName.isEmpty else { return nil }
        return operatorName
    }

    func nodeLabel(for service: TestService) -> String {
        let label = NodeLocation.label(region: region, carrier: nodeOperator(for: service))
        return label.isEmpty ? (host == name ? "iperf3" : name) : label
    }
}

enum SpeedTestError: LocalizedError {
    case alreadyRunning
    case cancelled
    case nodeTimeout
    case invalidResponse
    case serverBusy
    case retrySession
    case transport(String)
    case protocolError(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRunning: return "测速已经在进行中"
        case .cancelled: return "测速已取消"
        case .nodeTimeout: return "连接测速节点超时"
        case .invalidResponse: return "服务端返回格式无法识别"
        case .serverBusy: return "测速服务繁忙，请稍后重试"
        case .retrySession: return "节点暂时无法分配会话，请稍后重试"
        case let .transport(message): return message
        case let .protocolError(message): return message
        }
    }
}

import Foundation
import Combine
import Network

enum SpeedTestState: Equatable {
    case idle, discovering, connecting, measuring, stopping, cancelled, completed, failed
}

@MainActor
final class SpeedTestEngine: ObservableObject {
    @Published private(set) var state = SpeedTestState.idle
    @Published private(set) var progress = SpeedTestProgress(phase: .idle, progress: 0, downloadMbps: 0, uploadMbps: 0, message: "")
    @Published private(set) var latestResults: [SpeedTestResult] = []
    @Published private(set) var lastError: String?
    @Published private(set) var liveSamples: [MeasurementPhase: [SpeedSample]] = [:]
    @Published private(set) var liveLatency: LatencyReadings?
    @Published private(set) var liveNode: SpeedNode?
    @Published private(set) var currentFamily: IPFamily = .ipv4
    // Keep client addresses outside the saved and shared measurement results.
    @Published private(set) var publicIPs: [IPFamily: String] = [:]
    private let lookupIP: PublicIP.Lookup
    private var ipTasks: [IPFamily: Task<Void, Never>] = [:]
    private var points = [MeasurementPhase: [SpeedSample]]()
    @Published var configuration = SpeedTestConfiguration()
    let networkMonitor = NetworkMonitor()
    private let api = ControlAPIClient()
    @Published private var task: Task<Void, Never>?
    var isRunning: Bool { task != nil }

    init(lookupIP: @escaping PublicIP.Lookup = PublicIP.lookup) {
        self.lookupIP = lookupIP
    }

    @discardableResult
    func resolvePublicIP(for family: IPFamily, reported: String? = nil) -> Task<Void, Never>? {
        guard !Task.isCancelled else { return nil }
        if let ip = family.publicIP(reported) {
            ipTasks.removeValue(forKey: family)?.cancel()
            publicIPs[family] = ip
            return nil
        }
        // A short test can finish before the lookup; never delay the measurement for it.
        guard publicIPs[family] == nil, ipTasks[family] == nil else { return nil }
        let lookup = Task { [weak self, lookupIP] in
            guard !Task.isCancelled, let reply = try? await lookupIP(family),
                  !Task.isCancelled, let ip = family.publicIP(reply) else { return }
            self?.publicIPs[family] = ip
        }
        ipTasks[family] = lookup
        return lookup
    }

    private func cancelLookups() {
        for lookup in ipTasks.values { lookup.cancel() }
        ipTasks.removeAll()
    }

    func clearDisplay() {
        guard !isRunning else { return }
        latestResults = []
        lastError = nil
        liveNode = nil
        cancelLookups()
        publicIPs = [:]
        state = .idle
    }

    func start(history: ResultHistory? = nil, temporary: IperfInput? = nil) {
        guard task == nil else { return }
        let config = temporary?.applying(to: configuration) ?? configuration
        clearDisplay()
        guard SpeedTestConfiguration.durationRange.contains(config.durationSeconds) else {
            lastError = "每阶段时长应为 1 至 86400 秒"
            return
        }
        liveSamples = [:]
        liveLatency = nil
        currentFamily = config.families[0]
        state = .discovering
        progress = SpeedTestProgress(phase: .discovering, progress: 0, downloadMbps: 0, uploadMbps: 0, message: "准备测速")
        task = Task {
            defer { points = [:]; task = nil }
            let families = config.families
            var failures = [String]()
            for (index, family) in families.enumerated() {
                do {
                    try Task.checkCancellation()
                    let result = try await measure(config, family: family, index: index, total: families.count)
                    latestResults.append(result)
                    if config.autoSave != false { history?.save(result) }
                    try Task.checkCancellation()
                } catch {
                    ipTasks.removeValue(forKey: family)?.cancel()
                    if Task.isCancelled { state = .cancelled; return }
                    failures.append(failureMessage(error, family: family))
                    lastError = failures.joined(separator: "\n")
                }
            }
            if latestResults.isEmpty { state = .failed; return }
            progress = SpeedTestProgress(phase: .completed, progress: 1, downloadMbps: progress.downloadMbps,
                                         uploadMbps: progress.uploadMbps, message: "完成")
            state = .completed
        }
    }

    func cancel() {
        guard let task else { return }
        state = .stopping
        task.cancel()
        cancelLookups()
    }

    private static func reason(_ error: Error) -> String {
        if let network = error as? NWError {
            if case .dns = network { return "无法解析此地址族的节点，请检查网络和 DNS" }
            if network.isTransferInterruption { return "与测速节点的连接中断" }
        }
        return error.localizedDescription
    }

    private func failureMessage(_ error: Error, family: IPFamily) -> String {
        let stage = progress.phase == .discovering ? progress.message : progress.phase.title
        return "\(family.rawValue) \(stage)：\(Self.reason(error))"
    }

    private func measure(_ config: SpeedTestConfiguration, family: IPFamily, index: Int, total: Int) async throws -> SpeedTestResult {
        let start = Date()
        currentFamily = family
        points = [:]
        liveNode = nil
        liveSamples = [:]
        liveLatency = nil
        let network = networkMonitor.networkKind
        let label = family.rawValue + " "
        let base = Double(index) / Double(total)
        func prepare(_ phase: MeasurementPhase, state: SpeedTestState) {
            self.state = state
            progress = SpeedTestProgress(phase: phase, progress: base, downloadMbps: 0, uploadMbps: 0, message: label + phase.title)
        }
        let transport: RealSpeedTransport?
        var cdn: CDNTransport?
        let node: SpeedNode
        let client: ClientIdentity
        if let endpoint = CDNEndpoint(config.service) {
            prepare(.latency, state: .connecting)
            let resolved = try await endpoint.resolve(family: family, configuration: config)
            cdn = resolved
            node = resolved.node
            liveNode = node
            liveLatency = resolved.latency
            resolvePublicIP(for: family, reported: resolved.publicIP)
            client = ClientIdentity(ipAddress: "", region: "", operatorName: "")
            transport = nil
            state = .measuring
        } else if config.service == .iperf {
            prepare(.connecting, state: .connecting)
            node = try config.iperfNode(family: family)
            client = ClientIdentity(ipAddress: "", region: "", operatorName: "")
            transport = nil
        } else {
            prepare(.discovering, state: .discovering)
            let (identity, matches) = try await api.discover(family, selection: config.cnSelection,
                progress: { [weak self] stage in
                    guard let self, self.state == .discovering, !Task.isCancelled else { return }
                    self.progress = SpeedTestProgress(phase: .discovering, progress: base, downloadMbps: 0,
                                                      uploadMbps: 0, message: stage)
                })
            try Task.checkCancellation()
            resolvePublicIP(for: family, reported: identity.ipAddress)
            let candidates = try config.candidates(for: family, from: matches)
            prepare(.connecting, state: .connecting)
            let (selected, grant) = try await api.acquire(candidates, identifier: installIdentifier())
            client = config.cnSelection?.target(for: identity) ?? identity
            node = selected
            transport = RealSpeedTransport(node: selected, grant: grant)
        }
        func runMeasurements() async throws {
            try Task.checkCancellation()
            if let transport {
                liveNode = node
                prepare(.latency, state: .measuring)
                liveLatency = try await transport.latency(config.latencyMethod)
            }
            for (offset, phase) in config.phases.enumerated() {
                try Task.checkCancellation()
                let download = phase == .singleDownload || phase == .multiDownload
                let threads = phase == .multiDownload ? config.downloadThreads : phase == .multiUpload ? config.uploadThreads : 1
                let down = download ? 0 : progress.downloadMbps
                let up = download ? progress.uploadMbps : 0
                let message = label + phase.title + " " + node.name
                let step = Double(total * config.phases.count)
                let position = base + Double(offset) / step
                liveSamples[phase] = []
                progress = SpeedTestProgress(phase: phase, progress: position, downloadMbps: down, uploadMbps: up, message: message)
                let update: @MainActor @Sendable (SpeedSample) -> Void = { [weak self] sample in
                    guard let self, self.state == .measuring else { return }
                    let fraction = Double(sample.elapsedMilliseconds) / Double(config.phaseSeconds * 1000)
                    self.points[phase, default: []].append(sample)
                    self.liveSamples[phase] = Array(self.points[phase, default: []].suffix(240))
                    self.progress = SpeedTestProgress(phase: phase, progress: min(1, position + fraction / step),
                        downloadMbps: download ? sample.megabitsPerSecond : down,
                        uploadMbps: download ? up : sample.megabitsPerSecond, message: message)
                }
                if config.service == .iperf {
                    state = .connecting
                    // The server reopens its listener between independent tests.
                    if offset > 0 { try await Task.sleep(for: .milliseconds(200)) }
                    let iperf = IperfTransport(node: liveNode ?? node)
                    _ = try await iperf.run(configuration: config, download: download, threads: threads,
                        connected: { [weak self] peer, milliseconds in
                            guard let self, self.state == .connecting else { return }
                            self.liveNode = peer.withIperfLocation()
                            if offset == 0, peer.family.publicIP(peer.host) != nil {
                                self.resolvePublicIP(for: peer.family)
                            }
                            self.currentFamily = peer.family
                            if config.latencyMethod == .tcp {
                                let samples = (self.liveLatency?.milliseconds ?? []) + [milliseconds]
                                self.liveLatency = LatencyReadings(milliseconds: samples, method: .tcp)
                            } else if offset == 0 {
                                let transfer = self.progress
                                self.progress = SpeedTestProgress(phase: .latency, progress: position, downloadMbps: 0,
                                                                  uploadMbps: 0, message: MeasurementPhase.latency.title)
                                self.liveLatency = try await NodeLatency.measure(.icmp, on: peer)
                                self.progress = transfer
                            }
                            try Task.checkCancellation()
                            self.state = .measuring
                        }, onSample: update)
                } else if let cdn {
                    _ = try await cdn.run(configuration: config, download: download, threads: threads, onSample: update)
                } else if let transport {
                    _ = try await transport.run(configuration: config, download: download, threads: threads, onSample: update)
                }
            }
        }
        func result(interrupted: Bool) throws -> SpeedTestResult {
            let warmup = config.warmupSeconds * 1000
            let valid = points.filter { $0.value.contains { $0.elapsedMilliseconds > warmup && $0.bytes > 0 } }
            guard !valid.isEmpty else { throw SpeedTestError.transport("没有有效的正式采样") }
            var percentiles = [String: Double]()
            for (phase, samples) in valid {
                percentiles[phase.rawValue] = SpeedSampler.p90(samples, warmupMilliseconds: warmup)
            }
            let traces = valid.mapValues(SpeedSampler.compact)
            func speed(_ phase: MeasurementPhase) -> Double? {
                SpeedSampler.topThreeAverage(valid[phase] ?? [], warmupMilliseconds: warmup)
            }
            guard let selected = liveNode else { throw SpeedTestError.invalidResponse }
            return SpeedTestResult(id: UUID(), isMock: false, startedAt: start, finishedAt: Date(),
                family: selected.family, network: network, requestedRegion: client.region, requestedOperator: client.operatorName,
                nodeName: selected.name, nodeHost: selected.host, latencyMilliseconds: liveLatency?.mean,
                singleDownloadMbps: speed(.singleDownload), singleUploadMbps: speed(.singleUpload),
                multiDownloadMbps: speed(.multiDownload), multiUploadMbps: speed(.multiUpload),
                singleDownloadSamples: traces[.singleDownload] ?? [], singleUploadSamples: traces[.singleUpload] ?? [],
                downloadSamples: traces[.multiDownload] ?? [], uploadSamples: traces[.multiUpload] ?? [],
                latencyReadings: liveLatency, service: config.service, nodeRegion: selected.region,
                nodeOperator: selected.nodeOperator(for: config.service),
                nodePort: selected.port, warmupMilliseconds: warmup, interrupted: interrupted, percentiles: percentiles)
        }
        do {
            try await runMeasurements()
        } catch {
            if let transport { await api.release(node, grant: transport.grant) }
            if !Task.isCancelled && (error as? NWError)?.isTransferInterruption != true {
                // Do not turn a rejected transfer into a successful measurement.
                points.removeValue(forKey: progress.phase)
            }
            if let partial = try? result(interrupted: true) {
                if !Task.isCancelled { lastError = failureMessage(error, family: family) }
                return partial
            }
            throw error
        }
        if let transport { await api.release(node, grant: transport.grant) }
        return try result(interrupted: false)
    }

    private func installIdentifier() -> String {
        let defaults = UserDefaults.standard
        let key = "BSpeed.installIdentifier"
        if let identifier = defaults.string(forKey: key) { return identifier }
        let identifier = ProtocolToken.makeInstallIdentifier()
        defaults.set(identifier, forKey: key)
        return identifier
    }
}

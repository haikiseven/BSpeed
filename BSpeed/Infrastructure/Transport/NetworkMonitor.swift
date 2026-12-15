import Foundation
import Network
import Combine

@MainActor
final class NetworkMonitor: ObservableObject {
    @Published private(set) var networkKind: NetworkKind = .unknown
    @Published private(set) var supportsIPv4 = false
    @Published private(set) var supportsIPv6 = false

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.bspeed.network-monitor")

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.networkKind = Self.kind(for: path)
                self?.supportsIPv4 = path.supportsIPv4
                self?.supportsIPv6 = path.supportsIPv6
            }
        }
        monitor.start(queue: queue)
    }

    deinit { monitor.cancel() }

    private static func kind(for path: NWPath) -> NetworkKind {
        if path.usesInterfaceType(.wifi) { return .wifi }
        if path.usesInterfaceType(.cellular) { return .cellular }
        return .unknown
    }
}

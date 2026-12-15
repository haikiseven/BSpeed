import Foundation
import Network
import os

struct NodeLocation: Equatable, Sendable {
    let region: String
    let carrier: String
    private let domestic: Bool

    var label: String { Self.label(region: region, carrier: carrier) }

    static func label(region: String?, carrier: String?) -> String {
        [region, carrier].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ")
    }

    init?(record: String, xdb: Bool = false) {
        let fields = record.components(separatedBy: xdb ? "|" : "\t").map { part in
            let value = part.trimmingCharacters(in: .whitespacesAndNewlines)
            return ["0", "reserved", "unknown", "null"].contains(value.lowercased()) ? "" : value
        }
        guard fields.count == (xdb ? 5 : QQWry.fields.count),
              !["", "IANA", "保留地址", "未分配地址", "纯真网络", "zz"].contains(fields[0]) else { return nil }
        let code = fields[xdb ? 4 : 6]
        let domestic = code == "CN" || fields[0] == "中国"
        self.domestic = domestic
        func shortName(_ name: String) -> String {
            if domestic, name.count > 2, name.hasSuffix("省") || name.hasSuffix("市") {
                return String(name.dropLast())
            }
            return name
        }
        let localized = xdb && !domestic && !code.isEmpty ? Locale(identifier: "zh_Hans").localizedString(forRegionCode: code) : nil
        var parts = domestic ? [] : [localized ?? fields[0]]
        for name in [shortName(fields[1]), shortName(fields[2])] where !name.isEmpty && !parts.contains(name) {
            parts.append(name)
        }
        region = parts.isEmpty ? fields[0] : parts.joined(separator: " ")
        let isp = fields[xdb ? 3 : 5]
        switch isp {
        case "中国电信", "中国移动", "中国联通": carrier = String(isp.dropFirst(2))
        default: carrier = isp
        }
    }

    private static let v4 = XDB(version: 4)
    private static let v6 = XDB(version: 6)

    static func lookup(_ ip: String) -> Self? {
        guard !ip.contains("%"), !ip.utf8.contains(0) else { return nil }
        let bytes: Data
        if let address = IPv4Address(ip) {
            bytes = address.rawValue
        } else if let address = IPv6Address(ip), !address.isIPv4Mapped {
            bytes = address.rawValue
        } else { return nil }
        let primary = GeoIPStore.shared.current?.find(bytes)
        if let primary, primary.domestic { return primary }
        return (bytes.count == 4 ? v4 : v6)?.find(bytes) ?? primary
    }
}

actor GeoIPStore {
    static let shared = GeoIPStore(directory: URL.applicationSupportDirectory.appending(path: "BSpeed/GeoIP"))
    private let file: URL
    private nonisolated let imported: OSAllocatedUnfairLock<QQWry?>
    private static let bundled = QQWry.bundled()

    nonisolated var current: QQWry? { imported.withLock { $0 } ?? Self.bundled }
    nonisolated var hasImport: Bool { imported.withLock { $0 != nil } }

    init(directory: URL) {
        let url = directory.appending(path: "qqwry.ipdb")
        file = url
        let saved = try? Data(contentsOf: url, options: .alwaysMapped)
        imported = OSAllocatedUnfairLock(initialState: saved.flatMap(QQWry.init(data:)))
    }

    enum ImportError: LocalizedError {
        case invalid
        var errorDescription: String? { "请选择有效的 QQWry 标准版 .ipdb 文件（不超过 128 MB）。" }
    }

    func install(from source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard source.pathExtension.lowercased() == "ipdb", values.isRegularFile == true,
              values.isSymbolicLink != true, let size = values.fileSize, (4...134_217_728).contains(size)
        else { throw ImportError.invalid }

        let manager = FileManager.default
        var folder = file.deletingLastPathComponent()
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let temporary = folder.appending(path: UUID().uuidString)
        defer { try? manager.removeItem(at: temporary) }
        try manager.copyItem(at: source, to: temporary)
        let data = try Data(contentsOf: temporary, options: .alwaysMapped)
        guard data.count == size, let database = QQWry(data: data),
              database.find(Data([1, 1, 1, 1])) != nil || database.find(Data([223, 5, 5, 5])) != nil
        else { throw ImportError.invalid }
        // The mapped copy stays valid after rename, including for concurrent readers of the old file.
        if manager.fileExists(atPath: file.path) {
            _ = try manager.replaceItemAt(file, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: file)
        }
        imported.withLock { $0 = database }
    }

    func remove() throws {
        if FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
        imported.withLock { $0 = nil }
    }
}

private func mappedResource(_ name: String, extension ext: String) -> Data? {
    guard let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "GeoIP") else { return nil }
    return try? Data(contentsOf: url, options: .alwaysMapped)
}

// QQWry standard IPDB: a big-endian binary trie followed by UTF-8 records.
struct QQWry: Sendable {
    static let fields = ["country_name", "region_name", "city_name", "district_name",
                         "owner_domain", "isp_domain", "country_code", "continent_code"]
    private struct Header: Decodable {
        let nodeCount, totalSize, ipVersion, v4node: Int
        let languages: [String: Int]
        let fields: [String]
    }
    private let data: Data
    private let tree: Int
    private let header: Header

    static func bundled() -> Self? {
        guard let data = mappedResource("qqwry", extension: "ipdb") else { return nil }
        return Self(data: data)
    }

    init?(data: Data) {
        guard data.count >= 4 else { return nil }
        let length = data.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard length <= data.count - 4 else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let json = data.dropFirst(4).prefix(length)
        guard let header = try? decoder.decode(Header.self, from: json),
              header.ipVersion == 3, header.languages["CN"] == 0, header.fields == Self.fields,
              header.totalSize == data.count - 4 - length,
              header.nodeCount > 0, header.nodeCount <= header.totalSize / 8,
              (0..<header.nodeCount).contains(header.v4node) else { return nil }
        self.data = data
        self.header = header
        tree = 4 + length
    }

    func find(_ address: Data) -> NodeLocation? {
        guard address.count == 4 || address.count == 16 else { return nil }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> NodeLocation? in
            let count = header.nodeCount
            var node = address.count == 4 ? header.v4node : 0
            for byte in address {
                for bit in (0..<8).reversed() {
                    let branch = Int((byte >> bit) & 1)
                    let offset = tree + node * 8 + branch * 4
                    node = Int(UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                    if node < count { continue }
                    // Leaf values are byte offsets relative to the end of the trie, biased by node count.
                    let pos = tree + count * 8 + (node - count)
                    guard node > count, pos <= bytes.count - 2 else { return nil }
                    let size = Int(UInt16(bigEndian: bytes.loadUnaligned(fromByteOffset: pos, as: UInt16.self)))
                    guard size > 0, pos + 2 + size <= bytes.count,
                          let text = String(bytes: bytes[(pos + 2)..<(pos + 2 + size)], encoding: .utf8) else { return nil }
                    return NodeLocation(record: text)
                }
            }
            return nil
        }
    }
}

// ip2region XDB v3: a /16 directory points to inclusive ranges of fixed-size records.
private struct XDB: Sendable {
    private let data: Data
    private let width: Int
    private static let directoryEnd = 256 + 65536 * 8

    init?(version: Int) {
        guard let data = mappedResource("ip2region_v\(version)", extension: "xdb"),
              data.count >= Self.directoryEnd, data[0] == 3, data[16] == version, data[18] == 4 else { return nil }
        self.data = data
        width = version == 4 ? 4 : 16
    }

    func find(_ address: Data) -> NodeLocation? {
        guard address.count == width else { return nil }
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> NodeLocation? in
            func pointer(_ offset: Int) -> Int {
                Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
            }
            // IPv4 bounds are little-endian, IPv6 bounds are in network order.
            func compare(_ offset: Int) -> Int {
                for i in 0..<width {
                    let delta = Int(address[i]) - Int(bytes[offset + (width == 4 ? 3 - i : i)])
                    if delta != 0 { return delta }
                }
                return 0
            }
            let entry = 256 + (Int(address[0]) * 256 + Int(address[1])) * 8
            let start = pointer(entry), end = pointer(entry + 4), stride = width * 2 + 6
            guard start >= Self.directoryEnd, start <= end, end <= bytes.count - stride,
                  (end - start).isMultiple(of: stride) else { return nil }
            var lo = 0, hi = (end - start) / stride
            while lo <= hi {
                let mid = (lo + hi) / 2
                let offset = start + mid * stride
                if compare(offset) < 0 { hi = mid - 1; continue }
                if compare(offset + width) > 0 { lo = mid + 1; continue }
                let record = offset + width * 2
                let size = Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: record, as: UInt16.self)))
                let pos = pointer(record + 2)
                guard size > 0, pos + size <= bytes.count,
                      let text = String(bytes: bytes[pos..<(pos + size)], encoding: .utf8) else { return nil }
                return NodeLocation(record: text, xdb: true)
            }
            return nil
        }
    }
}

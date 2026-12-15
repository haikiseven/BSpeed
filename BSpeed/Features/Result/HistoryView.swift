import SwiftUI

@MainActor
final class ResultHistory: ObservableObject {
    @Published private(set) var results: [SpeedTestResult] = []
    @Published var error: String?
    private let file: URL
    private var readable = true

    init(file: URL = URL.applicationSupportDirectory.appending(path: "BSpeed/history.json")) {
        self.file = file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do { results = try JSONDecoder().decode([SpeedTestResult].self, from: Data(contentsOf: file)) }
        catch {
            readable = false
            self.error = "无法读取历史记录，原文件已保留。"
        }
    }

    func save(_ result: SpeedTestResult) {
        let others = results.filter { $0.id != result.id }
        write([result] + others.prefix(49))
    }

    func delete(_ indices: IndexSet) {
        var updated = results
        updated.remove(atOffsets: indices)
        write(updated)
    }

    private func write(_ updated: [SpeedTestResult]) {
        guard readable else { error = "无法读取原有记录，已停止写入。"; return }
        do {
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var settings = URLResourceValues()
            settings.isExcludedFromBackup = true
            try directory.setResourceValues(settings)
            var options: Data.WritingOptions = .atomic
            #if os(iOS)
            options.insert(.completeFileProtection)
            #endif
            try JSONEncoder().encode(updated).write(to: file, options: options)
            results = updated
        } catch {
            self.error = "无法保存更改，请检查本机存储空间。"
        }
    }
}

struct HistoryView: View {
    @Environment(\.dashboard) private var palette
    @EnvironmentObject private var history: ResultHistory
    @State private var confirmDelete = false

    var body: some View {
        List {
            ForEach(history.results) { result in
                NavigationLink {
                    ResultView(result: result)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(result.startedAt, format: .dateTime.year().month().day().hour().minute())
                        Text(result.summary).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }.onDelete(perform: history.delete).listRowBackground(palette.panel)
        }
        .scrollContentBackground(.hidden).background(palette.canvas.ignoresSafeArea())
        .overlay {
            if history.results.isEmpty { ContentUnavailableView("暂无保存的测速结果", systemImage: "clock") }
        }
        .navigationTitle("历史记录")
        .toolbar {
            Button("全部删除", systemImage: "trash", role: .destructive) { confirmDelete = true }
                .disabled(history.results.isEmpty)
        }
        .confirmationDialog("删除全部历史记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("全部删除", role: .destructive) { history.delete(IndexSet(history.results.indices)) }
        }
    }
}

import SwiftUI

extension SpeedTestResult {
    var summary: String {
        func number(_ value: Double?) -> String { value?.formatted(.number.precision(.fractionLength(1))) ?? "–" }
        let label = isMock ? "模拟" : source.rawValue
        let timing = isMock ? "延迟" : latencyMethod.rawValue
        let status = interrupted == true ? "  部分结果" : ""
        let down = hasMulti ? multiDownloadMbps : singleDownloadMbps
        let up = hasMulti ? multiUploadMbps : singleUploadMbps
        let mode = !hasMulti && hasSingle ? "  单线程" : ""
        return "\(label)  \(family.rawValue)  \(network.rawValue)\(mode)\(status)\n↓ \(number(down)) Mbps   ↑ \(number(up)) Mbps   \(timing) \(number(latencyMilliseconds)) ms"
    }
}

struct ResultActions: View {
    @EnvironmentObject private var history: ResultHistory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let result: SpeedTestResult

    var body: some View {
        let saved = history.results.contains { $0.id == result.id }
        HStack(spacing: 4) {
            Button { history.save(result) } label: {
                Image(systemName: saved ? "bookmark.fill" : "bookmark").frame(width: 44, height: 44)
                    .symbolEffect(.bounce, value: saved && !reduceMotion)
            }.accessibilityLabel(saved ? "已保存" : "保存到本机").disabled(saved)
            ShareLink(item: "BSpeed  \(result.startedAt.formatted())\n\(result.summary)") {
                Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
            }.accessibilityLabel("分享测速结果")
        }.font(.system(size: 18)).buttonStyle(.plain)
    }
}

struct ResultView: View {
    @Environment(\.dashboard) private var palette
    let result: SpeedTestResult
    @State private var single = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 14) {
                    HStack {
                        Text("\(result.source.rawValue)  \(result.family.rawValue)  \(result.network.rawValue)")
                        Spacer()
                        ResultActions(result: result)
                    }
                    if result.interrupted == true { Text("部分结果").foregroundStyle(.secondary) }
                    if result.hasSingle && result.hasMulti {
                        Picker("连接模式", selection: $single) {
                            Text("单线程").tag(true)
                            Text("多线程").tag(false)
                        }.pickerStyle(.segmented)
                    }
                    SpeedDashboard(result: result, wide: proxy.size.width >= 680, single: single, showVolume: true)
                    LabeledContent("节点", value: result.nodeName).textSelection(.enabled)
                    if !result.isMock {
                        LabeledContent("地区", value: result.nodeRegion.flatMap { $0.isEmpty ? nil : $0 } ?? "未知")
                        if let carrier = result.nodeOperator, !carrier.isEmpty {
                            LabeledContent("节点运营商", value: carrier)
                        }
                        LabeledContent("节点 IP", value: result.nodeHost).textSelection(.enabled)
                        if let port = result.nodePort { LabeledContent("端口", value: String(port)) }
                    }
                    LabeledContent("测试时间", value: result.startedAt.formatted())
                    LabeledContent("测试时长", value: result.duration.formatted(.number.precision(.fractionLength(1))) + " 秒")
                }
                .font(.subheadline).padding(16).frame(maxWidth: 1050)
                .frame(maxWidth: .infinity)
            }
        }
        .background(palette.canvas.ignoresSafeArea())
        .navigationTitle(result.isMock ? "模拟结果" : "测速结果")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

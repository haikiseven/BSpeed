import SwiftUI

struct AboutView: View {
    @Environment(\.dashboard) private var palette

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }

    private var versionLabel: String {
        guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            return Self.version
        }
        return "\(Self.version) (\(build))"
    }

    var body: some View {
        List {
            VStack(spacing: 5) {
                Image("AboutIcon").resizable().frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityHidden(true).padding(.bottom, 7)
                Text("BSpeed").font(.title2.bold())
                Text(versionLabel).font(.subheadline.monospacedDigit()).foregroundStyle(palette.muted)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .listRowBackground(Color.clear)

            Section("参考项目") {
                source("MiaM1ku/taierspeedtest")
                source("nxtrace/iNetSpeed-CLI")
            }.listRowBackground(palette.panel)

            Section("IP 归属地数据") {
                source("nmgliangwei/qqwry.ipdb")
                source("lionsoul2014/ip2region")
                NavigationLink("ip2region 许可") { DataLicenseView() }
            }.listRowBackground(palette.panel)
        }
        .listSectionSpacing(20)
        .scrollContentBackground(.hidden).background(palette.canvas)
        .navigationTitle("关于 BSpeed").navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func source(_ repository: String) -> some View {
        if let url = URL(string: "https://github.com/\(repository)") {
            Link(destination: url) {
                HStack {
                    Text(verbatim: repository).foregroundStyle(palette.text).multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(palette.muted)
                        .accessibilityHidden(true)
                }.contentShape(Rectangle())
            }.accessibilityHint("GitHub")
        }
    }
}

private struct DataLicenseView: View {
    @Environment(\.dashboard) private var palette
    private var license: String? {
        guard let url = Bundle.main.url(forResource: "ip2region-LICENSE", withExtension: "txt") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    var body: some View {
        ScrollView {
            Text(verbatim: license ?? "未能读取许可文件").font(.footnote).textSelection(.enabled)
                .frame(maxWidth: 680, alignment: .leading).padding(20)
        }
        .frame(maxWidth: .infinity).background(palette.canvas)
        .navigationTitle("ip2region 许可").navigationBarTitleDisplayMode(.inline)
    }
}

struct MeasurementGuideView: View {
    @Environment(\.dashboard) private var palette

    var body: some View {
        List {
            Section("带宽") {
                term("下载与上传", "每 0.5 秒采样一次。去掉每阶段前 2 秒的预热数据后，取最高三个样本的平均值。样本不足三个时，取已有样本的平均值。")
                term("P90", "把正式样本从低到高排列，取排在 90% 位置的值，序号向上取整。例如有 10 个样本，P90 是第 9 个值，最高三点均值则取第 8、9、10 个值计算。")
                term("Mbps 与 MB/s", "8 比特等于 1 字节。100 Mbps 相当于 12.5 MB/s。")
            }.listRowBackground(palette.panel)

            Section("延迟与抖动") {
                term("ICMP", "回显请求从发出到收到应答的往返时间。节点不回应 ICMP 时，仍可能正常传输数据。")
                term("TCP", "建立 TCP 连接所需的时间。iperf3 取各阶段的控制连接耗时。")
                term("HTTP 与 HTTPS", "HTTP 从连接开始计时，到收到首批响应为止。HTTPS 还包括 TLS 握手，计时到收到完整响应头为止。")
                term("抖动", "相邻成功测量的延迟差取绝对值，再求平均。例如 10、16、12 毫秒的抖动为 5 毫秒。")
            }.listRowBackground(palette.panel)
        }
        .listSectionSpacing(20)
        .scrollContentBackground(.hidden).background(palette.canvas)
        .navigationTitle("测速说明").navigationBarTitleDisplayMode(.inline)
    }

    private func term(_ name: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.body.weight(.medium))
            Text(detail).font(.subheadline).foregroundStyle(.secondary).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}

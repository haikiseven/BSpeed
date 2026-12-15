import SwiftUI

struct Dashboard {
    let canvas: Color
    let panel: Color
    let text: Color
    let muted: Color
    let down: Color
    let up: Color

    init(_ scheme: ColorScheme) {
        func rgb(_ hex: Int) -> Color {
            Color(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255)
        }
        let dark = scheme == .dark
        canvas = rgb(dark ? 0x121318 : 0xF8F9FB)
        panel = rgb(dark ? 0x1C1E25 : 0xFFFFFF)
        text = rgb(dark ? 0xF2F3F7 : 0x15171C)
        muted = rgb(dark ? 0x9298A6 : 0x626875)
        down = rgb(dark ? 0x639AFF : 0x1A62DC)
        up = rgb(dark ? 0xF5A34B : 0xBD570B)
    }
}

extension EnvironmentValues {
    var dashboard: Dashboard { Dashboard(colorScheme) }
}

struct RunningTestView: View {
    @EnvironmentObject private var engine: SpeedTestEngine
    let result: SpeedTestResult?
    let size: CGSize

    var body: SpeedDashboard {
        let wide = size.width >= 680
        let height = min(112, max(58, wide ? size.height - 350 : (size.height - 568) / 2))
        if let result {
            return SpeedDashboard(result: result, wide: wide, height: height)
        }
        let readings = engine.isRunning ? engine.liveLatency : nil
        return SpeedDashboard(download: trace(download: true), upload: trace(download: false),
                              latency: readings?.mean, readings: readings, method: readings?.method, wide: wide, height: height)
    }

    private func trace(download: Bool) -> SpeedTrace {
        let end = engine.configuration.phaseSeconds * 1000
        guard engine.isRunning else { return SpeedTrace(samples: [], speed: nil, end: end) }
        let single: MeasurementPhase = download ? .singleDownload : .singleUpload
        let multi: MeasurementPhase = download ? .multiDownload : .multiUpload
        let phase = engine.liveSamples[multi] == nil ? single : multi
        let samples = engine.liveSamples[phase] ?? []
        let active = phase == engine.progress.phase
        let value = active ? samples.last?.megabitsPerSecond : SpeedSampler.topThreeAverage(
            samples, warmupMilliseconds: engine.configuration.warmupSeconds * 1000)
        let window = 240 * engine.configuration.sampleIntervalMilliseconds
        let origin = max(0, (samples.last?.elapsedMilliseconds ?? 0) - window)
        return SpeedTrace(samples: samples, speed: value, end: min(window, end), active: active,
                          warmup: engine.configuration.warmupSeconds * 1000, origin: origin)
    }
}

struct SpeedTrace {
    let samples: [SpeedSample]
    let speed: Double?
    let end: Int
    var active = false
    var warmup = 2000
    var origin = 0
    var recordedP90: Double?

    var p90: Double? { recordedP90 ?? SpeedSampler.p90(samples, warmupMilliseconds: warmup) }

    var volume: String {
        let mib = Double(samples.reduce(Int64.zero) { $0 + $1.bytes }) / 1_048_576
        let number = mib >= 1024 ? mib / 1024 : mib
        return number.formatted(.number.precision(.fractionLength(1))) + (mib >= 1024 ? " GiB" : " MiB")
    }
}

struct SpeedDashboard: View {
    @Environment(\.dashboard) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let download: SpeedTrace
    let upload: SpeedTrace
    let latency: Double?
    let readings: LatencyReadings?
    let method: LatencyMethod?
    let wide: Bool
    let height: CGFloat
    var showVolume = false

    var body: some View {
        let spacing: CGFloat = height < 80 ? 18 : 26
        let layout = wide ? AnyLayout(HStackLayout(spacing: 32)) : AnyLayout(VStackLayout(spacing: spacing))
        VStack(spacing: spacing) {
            layout {
                reading(download, down: true)
                reading(upload, down: false)
            }
            HStack(spacing: 32) {
                timing(method.map { "\($0.rawValue) 延迟" } ?? "延迟", value: latency)
                timing("抖动", value: readings?.jitter)
            }
        }
        .foregroundStyle(palette.text)
    }

    private func reading(_ trace: SpeedTrace, down: Bool) -> some View {
        let tint = down ? palette.down : palette.up
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: down ? "arrow.down" : "arrow.up")
                    .font(.footnote.weight(.semibold)).foregroundStyle(tint).accessibilityHidden(true)
                    .symbolEffect(.bounce, value: !reduceMotion && trace.active)
                Text(down ? "下载" : "上传").font(.subheadline.weight(.medium))
                    .foregroundStyle(trace.active ? tint : palette.muted)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: trace.active)
                if showVolume && !trace.samples.isEmpty {
                    Spacer()
                    Text(trace.volume).font(.footnote.monospacedDigit())
                }
            }.foregroundStyle(palette.muted)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(trace.speed?.formatted(.number.grouping(.never).precision(.fractionLength(2))) ?? "–")
                    .font(.system(size: 49, weight: .medium, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: trace.speed ?? 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: trace.speed)
                Text("Mbps").font(.subheadline).foregroundStyle(palette.muted)
            }.lineLimit(1).minimumScaleFactor(0.52)
            SpeedGraph(trace: trace, tint: tint, replay: showVolume)
                .id(showVolume ? trace.samples.first?.id : nil)
                .frame(height: height).padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func timing(_ label: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.subheadline).foregroundStyle(palette.muted)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value?.formatted(.number.precision(.fractionLength(1))) ?? "–")
                    .font(.system(size: 26, weight: .medium).monospacedDigit())
                    .contentTransition(.numericText(value: value ?? 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.26), value: value)
                Text("ms").font(.footnote).foregroundStyle(palette.muted)
            }
        }.lineLimit(1).minimumScaleFactor(0.65).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

extension SpeedDashboard {
    init(result: SpeedTestResult, wide: Bool, height: CGFloat = 104, single: Bool = false, showVolume: Bool = false) {
        let single = single || !result.hasMulti
        let downPhase: MeasurementPhase = single ? .singleDownload : .multiDownload
        let upPhase: MeasurementPhase = single ? .singleUpload : .multiUpload
        let down = single ? result.singleDownloadSamples : result.downloadSamples
        let up = single ? result.singleUploadSamples : result.uploadSamples
        self.init(download: SpeedTrace(samples: down, speed: single ? result.singleDownloadMbps : result.multiDownloadMbps,
                                       end: down.last?.elapsedMilliseconds ?? 1, warmup: result.warmupMilliseconds ?? 2000,
                                       recordedP90: result.percentiles?[downPhase.rawValue]),
                  upload: SpeedTrace(samples: up, speed: single ? result.singleUploadMbps : result.multiUploadMbps,
                                     end: up.last?.elapsedMilliseconds ?? 1, warmup: result.warmupMilliseconds ?? 2000,
                                     recordedP90: result.percentiles?[upPhase.rawValue]),
                  latency: result.latencyMilliseconds, readings: result.latencyReadings,
                  method: result.isMock ? nil : result.latencyMethod, wide: wide, height: height,
                  showVolume: showVolume)
    }
}

private struct SpeedGraph: View {
    @Environment(\.dashboard) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    let trace: SpeedTrace
    let tint: Color
    let replay: Bool

    var body: some View {
        let percentile = trace.p90
        return ZStack(alignment: .topTrailing) {
            TracePlot(trace: trace, tint: tint, percentile: percentile ?? 0, lineOpacity: percentile == nil ? 0 : 1,
                      position: Double(trace.samples.count), motion: !reduceMotion)
                .animation(!reduceMotion && !trace.samples.isEmpty ? .linear(duration: 0.46) : nil,
                           value: trace.samples.count)
                .mask(alignment: .leading) {
                    Rectangle().padding(-10).scaleEffect(x: !replay || reduceMotion || revealed ? 1 : 0, anchor: .leading)
                }
                .onAppear {
                    guard replay, !reduceMotion else { return }
                    withAnimation(.easeOut(duration: 0.65)) { revealed = true }
                }
                .accessibilityHidden(true)
            if let percentile {
                HStack(spacing: 5) {
                    Text(trace.origin > 0 ? "近 2 分钟 P90" : "P90").fontWeight(.semibold).foregroundStyle(tint)
                    Text(percentile, format: .number.grouping(.never).precision(.fractionLength(2)))
                        .fontWeight(.medium).foregroundStyle(palette.text)
                        .contentTransition(.numericText(value: percentile))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: percentile)
                    Text("Mbps").foregroundStyle(palette.muted)
                }.font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: percentile != nil)
    }
}

private struct TracePlot: View, Animatable {
    @Environment(\.dashboard) private var palette
    let trace: SpeedTrace
    let tint: Color
    nonisolated var percentile: Double
    nonisolated var lineOpacity: Double
    nonisolated var position: Double
    let motion: Bool

    nonisolated var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { .init(position, .init(percentile, lineOpacity)) }
        set {
            position = newValue.first
            percentile = newValue.second.first
            lineOpacity = newValue.second.second
        }
    }

    var body: some View {
        Canvas { [palette] context, size in
            let baseline = size.height - 6
            let top: CGFloat = 23
            guard size.width > 0, baseline > top else { return }
            func horizontal(_ y: CGFloat) -> Path {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: y))
                    p.addLine(to: CGPoint(x: size.width, y: y))
                }
            }
            let duration = CGFloat(max(1, trace.end, (trace.samples.last?.elapsedMilliseconds ?? 0) - trace.origin))
            // Only interpolate between received samples. Keep the plot and P90 on one scale.
            let cursor = min(max(position, 0), Double(trace.samples.count))
            let count = Int(ceil(cursor))
            let fraction = cursor - Double(count - 1)
            let visible = trace.samples.prefix(count)
            let previousPeak = visible.dropLast().map(\.megabitsPerSecond).max() ?? 0
            let latest = visible.last?.megabitsPerSecond ?? 0
            let peak = max(0.001, previousPeak == 0 ? latest : previousPeak + max(0, latest - previousPeak) * fraction)
            func y(_ rate: Double) -> CGFloat { baseline - (baseline - top) * rate / peak }
            var ticks = Path()
            let step = max(500, Int(duration / 30000) * 1000)
            for ms in stride(from: 0, through: Int(duration), by: step) {
                let x = size.width * CGFloat(ms) / duration
                let major = ms.isMultiple(of: step * 2)
                ticks.move(to: CGPoint(x: x, y: baseline))
                ticks.addLine(to: CGPoint(x: x, y: baseline + (major ? 5 : 2)))
            }
            context.stroke(ticks, with: .color(palette.muted.opacity(0.4)), lineWidth: 1)
            context.stroke(horizontal(baseline), with: .color(palette.muted.opacity(0.22)), lineWidth: 0.8)
            context.stroke(horizontal((baseline + top) / 2), with: .color(palette.muted.opacity(0.15)),
                           style: StrokeStyle(lineWidth: 1, dash: [1, 5]))
            guard !visible.isEmpty else { return }
            let initial = trace.origin > 0 ? y(visible.first?.megabitsPerSecond ?? 0) : baseline
            var points = [CGPoint(x: 0, y: initial)] + visible.dropLast().map {
                CGPoint(x: size.width * CGFloat($0.elapsedMilliseconds - trace.origin) / duration, y: y($0.megabitsPerSecond))
            }
            guard let start = points.last, let sample = visible.last else { return }
            let x = size.width * CGFloat(sample.elapsedMilliseconds - trace.origin) / duration
            let end = CGPoint(x: start.x + (x - start.x) * fraction,
                              y: start.y + (y(latest) - start.y) * fraction)
            points.append(end)
            let line = Self.curve(points)
            var area = line
            area.addLine(to: CGPoint(x: end.x, y: baseline))
            area.addLine(to: CGPoint(x: 0, y: baseline))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.30), tint.opacity(0.025)]),
                startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: baseline)))
            if lineOpacity > 0 {
                // Fade the first P90 in at its actual height, without a sweep from zero.
                let rate = min(peak, percentile / lineOpacity)
                context.stroke(horizontal(y(rate)), with: .color(palette.text.opacity(0.48 * lineOpacity)),
                               style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [4, 4]))
            }
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            if trace.active {
                let halo = CGFloat(motion ? 6 + 3 * sin(.pi * fraction) : 7)
                for r: CGFloat in [halo, 3] {
                    let dot = CGRect(x: end.x - r, y: end.y - r, width: 2 * r, height: 2 * r)
                    context.fill(Path(ellipseIn: dot), with: .color(tint.opacity(r == 3 ? 1 : 0.2)))
                }
            }
        }
    }

    // Keep each segment within its measured range, including at local extrema.
    nonisolated private static func curve(_ points: [CGPoint]) -> Path {
        func tangent(_ index: Int) -> CGFloat {
            guard index > 0, index < points.count - 1 else { return 0 }
            let left = points[index].y - points[index - 1].y
            let right = points[index + 1].y - points[index].y
            return left * right > 0 ? 2 * left * right / (left + right) : 0
        }
        var path = Path()
        path.move(to: points[0])
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i], dx = (b.x - a.x) / 3
            path.addCurve(to: b, control1: CGPoint(x: a.x + dx, y: a.y + tangent(i - 1) / 3),
                          control2: CGPoint(x: b.x - dx, y: b.y - tangent(i) / 3))
        }
        return path
    }
}

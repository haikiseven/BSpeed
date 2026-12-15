import Foundation

enum SpeedSampler {
    // Archive a bounded trace, conserving volume and local extrema. Compute statistics before compaction.
    static func compact(_ samples: [SpeedSample]) -> [SpeedSample] {
        guard samples.count > 600 else { return samples }
        let width = (samples.count + 299) / 300
        var output = [SpeedSample]()
        for start in stride(from: 0, to: samples.count, by: width) {
            let end = min(start + width, samples.count)
            let part = samples[start..<end]
            var low = start, high = start
            for i in part.indices {
                if samples[i].megabitsPerSecond < samples[low].megabitsPerSecond { low = i }
                if samples[i].megabitsPerSecond > samples[high].megabitsPerSecond { high = i }
            }
            let bytes = part.reduce(Int64.zero) { $0 + $1.bytes }
            if low != high {
                let first = samples[min(low, high)]
                output.append(.init(elapsedMilliseconds: first.elapsedMilliseconds, bytes: 0,
                                    megabitsPerSecond: first.megabitsPerSecond))
            }
            output.append(.init(elapsedMilliseconds: samples[end - 1].elapsedMilliseconds, bytes: bytes,
                                megabitsPerSecond: samples[max(low, high)].megabitsPerSecond))
        }
        return output
    }

    // Nearest rank: the smallest measured value covering at least 90% of the samples.
    static func p90(_ samples: [SpeedSample], warmupMilliseconds: Int) -> Double? {
        let rates = samples.filter { $0.elapsedMilliseconds > warmupMilliseconds }
            .map(\.megabitsPerSecond).filter { $0.isFinite && $0 >= 0 }.sorted()
        guard !rates.isEmpty else { return nil }
        return rates[rates.count - 1 - rates.count / 10]
    }

    static func topThreeAverage(_ samples: [SpeedSample], warmupMilliseconds: Int) -> Double? {
        let eligible = samples
            .filter { $0.elapsedMilliseconds > warmupMilliseconds }
            .map(\.megabitsPerSecond)
            .sorted(by: >)
            .prefix(3)
        guard !eligible.isEmpty else { return nil }
        return eligible.reduce(0, +) / Double(eligible.count)
    }

    static func sample(elapsedMilliseconds: Int, bytes: Int64, intervalMilliseconds: Int,
                       previousBytes: Int64 = 0) -> SpeedSample {
        let window = previousBytes > 0 ? 2.0 : 1.0
        let seconds = max(Double(intervalMilliseconds) / 1000, 0.001) * window
        let mbps = Double(bytes + previousBytes) * 8 / 1_000_000 / seconds
        return SpeedSample(elapsedMilliseconds: elapsedMilliseconds, bytes: bytes, megabitsPerSecond: mbps)
    }
}

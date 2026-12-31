#if !os(tvOS)
    import Foundation
    import MetricKit

    struct MetricKitSample: Equatable, Sendable {
        let name: String
        let value: Double
        let unit: String
    }

    extension MXMetricPayload {
        /// The values reported to telemetry, in fixed units. The JSON form of a
        /// payload is not used because it holds localized strings with units.
        var telemetrySamples: [MetricKitSample] {
            var samples: [MetricKitSample] = []
            if let launch = applicationLaunchMetrics?.histogrammedTimeToFirstDraw.approximateAverage {
                samples.append(.init(name: "app.launch.time_to_first_draw", value: launch, unit: "ms"))
            }
            if let memory = memoryMetrics?.peakMemoryUsage.converted(to: .bytes).value {
                samples.append(.init(name: "app.memory.peak_usage", value: memory, unit: "bytes"))
            }
            if let cpu = cpuMetrics?.cumulativeCPUTime.converted(to: .milliseconds).value {
                samples.append(.init(name: "app.cpu.cumulative_time", value: cpu, unit: "ms"))
            }
            return samples
        }
    }

    extension MXHistogram<UnitDuration> {
        /// Average in milliseconds, or nil without samples. MetricKit reports
        /// only counts per range, so each sample counts as its range's midpoint.
        var approximateAverage: Double? {
            var total = 0.0
            var count = 0
            for case let bucket as MXHistogramBucket<UnitDuration> in bucketEnumerator {
                let start = bucket.bucketStart.converted(to: .milliseconds).value
                let end = bucket.bucketEnd.converted(to: .milliseconds).value
                total += (start + end) / 2 * Double(bucket.bucketCount)
                count += bucket.bucketCount
            }
            return count > 0 ? total / Double(count) : nil
        }
    }
#endif

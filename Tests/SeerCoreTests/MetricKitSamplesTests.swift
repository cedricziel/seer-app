#if !os(tvOS)
    import MetricKit
    @testable import SeerCore
    import XCTest

    final class MetricKitSamplesTests: XCTestCase {
        func testPayloadProducesMetricsInFixedUnits() {
            let payload = FixturePayload(
                launch: FixtureLaunch(buckets: [
                    FixtureBucket(from: 0.2, to: 0.4, unit: .seconds, count: 3),
                    FixtureBucket(from: 600, to: 800, unit: .milliseconds, count: 1)
                ]),
                memory: FixtureMemory(peak: .init(value: 200, unit: .megabytes)),
                cpu: FixtureCPU(time: .init(value: 12, unit: .seconds))
            )

            let samples = payload.telemetrySamples

            XCTAssertEqual(samples.map(\.name), [
                "app.launch.time_to_first_draw", "app.memory.peak_usage", "app.cpu.cumulative_time"
            ])
            XCTAssertEqual(samples.map(\.unit), ["ms", "bytes", "ms"])
            for (sample, expected) in zip(samples, [400, 200_000_000, 12000]) {
                XCTAssertEqual(sample.value, Double(expected), accuracy: 0.001)
            }
        }

        func testMissingMetricsAndEmptyHistogramsProduceNothing() {
            XCTAssertEqual(FixturePayload().telemetrySamples, [])
            XCTAssertEqual(FixturePayload(launch: FixtureLaunch(buckets: [])).telemetrySamples, [])
        }
    }

    private final class FixturePayload: MXMetricPayload {
        private let launch: MXAppLaunchMetric?
        private let memory: MXMemoryMetric?
        private let cpu: MXCPUMetric?

        init(launch: MXAppLaunchMetric? = nil, memory: MXMemoryMetric? = nil, cpu: MXCPUMetric? = nil) {
            self.launch = launch
            self.memory = memory
            self.cpu = cpu
            super.init()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("Not used")
        }

        override var applicationLaunchMetrics: MXAppLaunchMetric? {
            launch
        }

        override var memoryMetrics: MXMemoryMetric? {
            memory
        }

        override var cpuMetrics: MXCPUMetric? {
            cpu
        }
    }

    private final class FixtureLaunch: MXAppLaunchMetric {
        private let histogram: FixtureHistogram

        init(buckets: [FixtureBucket]) {
            histogram = FixtureHistogram(buckets: buckets)
            super.init()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("Not used")
        }

        override var histogrammedTimeToFirstDraw: MXHistogram<UnitDuration> {
            histogram
        }
    }

    private final class FixtureHistogram: MXHistogram<UnitDuration> {
        private let buckets: NSArray

        init(buckets: [FixtureBucket]) {
            self.buckets = buckets as NSArray
            super.init()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("Not used")
        }

        override var bucketEnumerator: NSEnumerator {
            buckets.objectEnumerator()
        }
    }

    private final class FixtureBucket: MXHistogramBucket<UnitDuration> {
        private let start: Measurement<UnitDuration>
        private let end: Measurement<UnitDuration>
        private let count: Int

        init(from start: Double, to end: Double, unit: UnitDuration, count: Int) {
            self.start = Measurement(value: start, unit: unit)
            self.end = Measurement(value: end, unit: unit)
            self.count = count
            super.init()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("Not used")
        }

        override var bucketStart: Measurement<UnitDuration> {
            start
        }

        override var bucketEnd: Measurement<UnitDuration> {
            end
        }

        override var bucketCount: Int {
            count
        }
    }

    private final class FixtureMemory: MXMemoryMetric {
        private let peak: Measurement<UnitInformationStorage>

        init(peak: Measurement<UnitInformationStorage>) {
            self.peak = peak
            super.init()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("Not used")
        }

        override var peakMemoryUsage: Measurement<UnitInformationStorage> {
            peak
        }
    }

    private final class FixtureCPU: MXCPUMetric {
        private let time: Measurement<UnitDuration>

        init(time: Measurement<UnitDuration>) {
            self.time = time
            super.init()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("Not used")
        }

        override var cumulativeCPUTime: Measurement<UnitDuration> {
            time
        }
    }
#endif

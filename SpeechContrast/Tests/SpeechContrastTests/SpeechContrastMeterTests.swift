import SpeechContrast
import XCTest

final class SpeechContrastMeterTests: XCTestCase {
    func testCalibrationTakesTwoSecondsAndRejectsShortSpikes() {
        var meter = SpeechContrastMeter()

        for time in stride(from: 0, to: 2_000, by: 100) {
            let level = [600, 700].contains(time) ? -35.0 : -62.0
            let reading = meter.process(levelDBFS: level, at: .milliseconds(time))
            XCTAssertEqual(reading.state, .calibrating)
            XCTAssertNil(reading.ambientDBFS)
        }

        let reading = meter.process(levelDBFS: -62, at: .seconds(2))
        XCTAssertEqual(reading.state, .noActivity)
        XCTAssertEqual(reading.ambientDBFS, -62)
        XCTAssertEqual(reading.inputDBFS, -62)
        XCTAssertEqual(reading.contrastDB, 0)
    }

    func testBurstCannotFinishCalibrationEarlyOrDominateItsMedian() {
        var meter = SpeechContrastMeter()
        _ = meter.process(levelDBFS: -60, at: .zero)
        for time in 1..<100 {
            XCTAssertEqual(meter.process(levelDBFS: -20, at: .milliseconds(time)).state, .calibrating)
        }
        for time in stride(from: 100, to: 2_000, by: 100) {
            XCTAssertEqual(meter.process(levelDBFS: -60, at: .milliseconds(time)).state, .calibrating)
        }
        XCTAssertEqual(meter.process(levelDBFS: -60, at: .seconds(2)).ambientDBFS, -60)
    }

    func testSparseSamplesCannotFinishCalibrationOnElapsedTimeAlone() {
        var meter = SpeechContrastMeter()
        for time in stride(from: 0, through: 2_400, by: 400) {
            XCTAssertEqual(meter.process(levelDBFS: -60, at: .milliseconds(time)).state, .calibrating)
        }
        for time in stride(from: 2_500, to: 3_600, by: 100) {
            _ = meter.process(levelDBFS: -60, at: .milliseconds(time))
        }
        XCTAssertEqual(meter.process(levelDBFS: -60, at: .milliseconds(3_600)).ambientDBFS, -60)
    }

    func testActivityAndReleaseRequireContinuousTime() {
        var meter = SpeechContrastMeter()
        calibrate(&meter, at: -60)

        XCTAssertEqual(meter.process(levelDBFS: -35, at: .milliseconds(2_100)).state, .noActivity)
        XCTAssertEqual(meter.process(levelDBFS: -60, at: .milliseconds(2_200)).state, .noActivity)
        XCTAssertEqual(meter.process(levelDBFS: -55, at: .milliseconds(2_400)).state, .noActivity)
        XCTAssertEqual(meter.process(levelDBFS: -55, at: .milliseconds(2_549)).state, .noActivity)
        XCTAssertEqual(meter.process(levelDBFS: -55, at: .milliseconds(2_550)).state, .belowRange)
        XCTAssertEqual(meter.process(levelDBFS: -57, at: .milliseconds(2_600)).state, .belowRange)
        XCTAssertEqual(meter.process(levelDBFS: -59, at: .milliseconds(2_700)).state, .belowRange)
        XCTAssertEqual(meter.process(levelDBFS: -57, at: .milliseconds(2_800)).state, .belowRange)
        XCTAssertEqual(meter.process(levelDBFS: -59, at: .milliseconds(2_900)).state, .belowRange)
        XCTAssertEqual(meter.process(levelDBFS: -59, at: .milliseconds(3_149)).state, .belowRange)
        XCTAssertEqual(meter.process(levelDBFS: -59, at: .milliseconds(3_150)).state, .noActivity)
    }

    func testTargetRangeIncludesBothEdgesAndDebouncesBriefCrossings() throws {
        for ambientDBFS in [-70.0, -50.0] {
            var meter = try SpeechContrastMeter(targetContrastDB: 6...18)
            calibrate(&meter, at: ambientDBFS)

            _ = meter.process(levelDBFS: ambientDBFS + 6, at: .milliseconds(2_100))
            XCTAssertEqual(meter.process(levelDBFS: ambientDBFS + 6, at: .milliseconds(2_250)).state, .inRange)
            XCTAssertEqual(meter.process(levelDBFS: ambientDBFS + 19, at: .milliseconds(2_300)).state, .inRange)
            XCTAssertEqual(meter.process(levelDBFS: ambientDBFS + 18, at: .milliseconds(2_450)).state, .inRange)
            XCTAssertEqual(meter.process(levelDBFS: ambientDBFS + 19, at: .milliseconds(2_550)).state, .inRange)
            XCTAssertEqual(meter.process(levelDBFS: ambientDBFS + 19, at: .milliseconds(2_749)).state, .inRange)
            XCTAssertEqual(meter.process(levelDBFS: ambientDBFS + 19, at: .milliseconds(2_750)).state, .aboveRange)
        }
    }

    func testTransitionsStayComparableAcrossCadencesAndJitter() {
        let cadences = [[50], [100], [200], [70, 130, 80, 120]]
        let expected: [SpeechContrastMeter.State] = [.belowRange, .inRange, .aboveRange, .noActivity]

        let traces = cadences.map { cadence in
            var meter = SpeechContrastMeter()
            var transitions: [(state: SpeechContrastMeter.State, time: Int)] = []
            var currentTime = 0
            var index = 0
            var previousState: SpeechContrastMeter.State = .noActivity

            while currentTime <= 6_800 {
                let level: Double
                switch currentTime {
                case 2_400..<3_600: level = -54
                case 3_600..<4_800: level = -46
                case 4_800..<6_000: level = -34
                default: level = -60
                }
                let reading = meter.process(levelDBFS: level, at: .milliseconds(currentTime))
                if currentTime >= 2_400, reading.state != previousState {
                    transitions.append((reading.state, currentTime))
                    previousState = reading.state
                }
                currentTime += cadence[index % cadence.count]
                index += 1
            }

            return transitions
        }

        for trace in traces {
            XCTAssertEqual(trace.map(\.state), expected)
            for (actual, reference) in zip(trace, traces[0]) {
                XCTAssertLessThanOrEqual(abs(actual.time - reference.time), 200)
            }
        }
    }

    func testAmbientFollowsSlowRiseAndFallWithoutReportingActivity() throws {
        var meter = SpeechContrastMeter()
        calibrate(&meter, at: -60)

        for time in stride(from: 2_100, through: 15_000, by: 100) {
            let level = min(-55, -60 + Double(time - 2_000) * 0.0005)
            XCTAssertEqual(meter.process(levelDBFS: level, at: .milliseconds(time)).state, .noActivity)
        }
        let afterRise = meter.process(levelDBFS: -55, at: .milliseconds(15_100))
        XCTAssertEqual(try XCTUnwrap(afterRise.ambientDBFS), -55, accuracy: 1)

        for time in stride(from: 15_200, through: 17_900, by: 100) {
            XCTAssertEqual(meter.process(levelDBFS: -63, at: .milliseconds(time)).state, .noActivity)
        }
        let afterFall = meter.process(levelDBFS: -63, at: .seconds(18))
        XCTAssertEqual(try XCTUnwrap(afterFall.ambientDBFS), -63, accuracy: 1)
    }

    func testStableElevatedInputSuggestsRecalibrationWithoutChangingBaseline() {
        var meter = SpeechContrastMeter()
        calibrate(&meter, at: -60)

        for time in stride(from: 2_100, to: 5_100, by: 100) {
            let reading = meter.process(levelDBFS: -48, at: .milliseconds(time))
            XCTAssertNotEqual(reading.state, .recalibrationSuggested)
            XCTAssertEqual(reading.ambientDBFS, -60)
        }

        let suggested = meter.process(levelDBFS: -48, at: .milliseconds(5_100))
        XCTAssertEqual(suggested.state, .recalibrationSuggested)
        XCTAssertEqual(suggested.ambientDBFS, -60)

        meter.reset()
        calibrate(&meter, at: -48)
        let reading = meter.process(levelDBFS: -48, at: .milliseconds(2_100))
        XCTAssertEqual(reading.state, .noActivity)
        XCTAssertEqual(reading.ambientDBFS, -48)
    }

    func testRecalibrationSuggestionClearsWhenQuietReturns() {
        var meter = SpeechContrastMeter()
        calibrate(&meter, at: -60)

        for time in stride(from: 2_100, to: 5_100, by: 100) {
            _ = meter.process(levelDBFS: -48, at: .milliseconds(time))
        }
        XCTAssertEqual(meter.process(levelDBFS: -48, at: .milliseconds(5_100)).state, .recalibrationSuggested)
        for time in stride(from: 5_200, to: 5_600, by: 100) {
            XCTAssertEqual(meter.process(levelDBFS: -60, at: .milliseconds(time)).state, .recalibrationSuggested)
        }
        XCTAssertEqual(meter.process(levelDBFS: -60, at: .milliseconds(5_600)).state, .noActivity)
    }

    func testInvalidInputClearsActivityAndRetainsBaselineAcrossAShortGap() {
        for invalid in [Double.nan, .infinity, -.infinity, -161, 1] {
            var meter = SpeechContrastMeter()
            calibrate(&meter, at: -60)
            _ = meter.process(levelDBFS: -45, at: .milliseconds(2_100))
            XCTAssertEqual(meter.process(levelDBFS: -45, at: .milliseconds(2_250)).state, .inRange)

            let reading = meter.process(levelDBFS: invalid, at: .milliseconds(2_300))
            XCTAssertEqual(reading.state, .unavailable)
            XCTAssertEqual(reading.ambientDBFS, -60)
            XCTAssertNil(reading.inputDBFS)
            XCTAssertNil(reading.contrastDB)
            XCTAssertEqual(meter.process(levelDBFS: -45, at: .milliseconds(2_400)).state, .noActivity)
        }
    }

    func testNegativeDuplicateAndOutOfOrderTimestampsDoNotMutateTracking() {
        var meter = SpeechContrastMeter()
        XCTAssertEqual(meter.process(levelDBFS: -60, at: .milliseconds(-1)).state, .unavailable)
        calibrate(&meter, at: -60)

        _ = meter.process(levelDBFS: -45, at: .milliseconds(2_100))
        XCTAssertEqual(meter.process(levelDBFS: -70, at: .milliseconds(2_100)).state, .unavailable)
        XCTAssertEqual(meter.process(levelDBFS: -70, at: .milliseconds(2_050)).state, .unavailable)
        XCTAssertEqual(meter.process(levelDBFS: -45, at: .milliseconds(2_250)).state, .inRange)
    }

    func testSilenceAndFullScaleAreValidButLongGapsStartFreshCalibration() {
        var meter = SpeechContrastMeter()
        calibrate(&meter, at: -160)
        let fullScale = meter.process(levelDBFS: 0, at: .milliseconds(2_400))
        XCTAssertEqual(fullScale.contrastDB, 160)

        let next = meter.process(levelDBFS: -50, at: .milliseconds(2_801))
        XCTAssertEqual(next.state, .calibrating)
        XCTAssertNil(next.ambientDBFS)
    }

    func testRejectsInvalidTargetRanges() {
        for range in [2.0...6, 6.0...6, 6.0...161, 6.0...Double.infinity] {
            XCTAssertThrowsError(try SpeechContrastMeter(targetContrastDB: range)) { error in
                XCTAssertEqual(error as? SpeechContrastMeter.ConfigurationError, .invalidTargetContrast)
            }
        }
    }

    private func calibrate(
        _ meter: inout SpeechContrastMeter,
        at ambientDBFS: Double,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for time in stride(from: 0, to: 2_000, by: 100) {
            let reading = meter.process(levelDBFS: ambientDBFS, at: .milliseconds(time))
            XCTAssertEqual(reading.state, .calibrating, file: file, line: line)
        }
        let ready = meter.process(levelDBFS: ambientDBFS, at: .seconds(2))
        XCTAssertEqual(ready.state, .noActivity, file: file, line: line)
        XCTAssertEqual(ready.ambientDBFS, ambientDBFS, file: file, line: line)
    }
}

/// Estimates the difference between a microphone's input level and a background reference.
public struct SpeechContrastMeter: Sendable {
    public enum State: Equatable, Sendable {
        case calibrating
        case unavailable
        case noActivity
        case belowRange
        case inRange
        case aboveRange
        case recalibrationSuggested
    }

    public struct Reading: Equatable, Sendable {
        public let state: State
        public let inputDBFS: Double?
        public let ambientDBFS: Double?
        public let contrastDB: Double?
    }

    public enum ConfigurationError: Error, Equatable, Sendable {
        case invalidTargetContrast
    }

    private static let inputRange = -160.0...0.0
    private static let maximumGap: Duration = .milliseconds(400)
    private static let activationMarginDB = 4.0
    private static let releaseMarginDB = 2.0

    private let targetContrastDB: ClosedRange<Double>
    private var calibration = Calibration()
    private var ambientDBFS: Double?
    private var lastTimestamp: Duration?
    private var lastValidTimestamp: Duration?

    private var feedback: State = .noActivity
    private var activityTransitionSince: Duration?
    private var pendingRange: (state: State, since: Duration)?
    private var quietSince: Duration?
    private var elevatedLevel: (referenceDBFS: Double, since: Duration)?

    public init() {
        targetContrastDB = 8...20
    }

    /// Sets the inclusive target contrast in dB. The lower bound must be at least 4 dB.
    public init(targetContrastDB: ClosedRange<Double>) throws {
        guard targetContrastDB.lowerBound >= Self.activationMarginDB,
              targetContrastDB.upperBound <= Self.inputRange.upperBound - Self.inputRange.lowerBound,
              targetContrastDB.lowerBound < targetContrastDB.upperBound else {
            throw ConfigurationError.invalidTargetContrast
        }
        self.targetContrastDB = targetContrastDB
    }

    /// Accepts one finite level in -160...0 dBFS and a strictly increasing elapsed time.
    /// Use the same source and level calculation throughout a session.
    public mutating func process(levelDBFS: Double, at elapsed: Duration) -> Reading {
        guard elapsed >= .zero, lastTimestamp.map({ elapsed > $0 }) ?? true else {
            return reading(.unavailable)
        }

        let gap = lastValidTimestamp.map { elapsed - $0 } ?? .zero
        if gap > Self.maximumGap {
            reset()
        }

        lastTimestamp = elapsed
        guard levelDBFS.isFinite, Self.inputRange.contains(levelDBFS) else {
            clearFeedback()
            return reading(.unavailable)
        }
        lastValidTimestamp = elapsed

        guard let ambientDBFS else {
            return calibrate(levelDBFS, at: elapsed)
        }

        let contrastDB = levelDBFS - ambientDBFS
        updateFeedback(levelDBFS: levelDBFS, contrastDB: contrastDB, at: elapsed)

        if feedback == .noActivity || feedback == .recalibrationSuggested,
           contrastDB < Self.releaseMarginDB {
            let quietStart = quietSince ?? elapsed
            quietSince = quietStart

            if elapsed - quietStart >= .milliseconds(400) {
                let seconds = gap / .seconds(1)
                let adjustment = min(max(contrastDB, -3 * seconds), seconds)
                self.ambientDBFS = ambientDBFS + adjustment
                if feedback == .recalibrationSuggested {
                    clearFeedback()
                }
            }
        } else {
            quietSince = nil
        }

        return reading(feedback, inputDBFS: levelDBFS)
    }

    /// Discards the background reference and allows a new elapsed-time origin.
    public mutating func reset() {
        calibration = Calibration()
        ambientDBFS = nil
        lastTimestamp = nil
        lastValidTimestamp = nil
        clearFeedback()
    }

    private mutating func calibrate(_ levelDBFS: Double, at elapsed: Duration) -> Reading {
        if let baseline = calibration.append(levelDBFS, at: elapsed) {
            ambientDBFS = baseline
            calibration = Calibration()
            return reading(.noActivity, inputDBFS: levelDBFS)
        }
        return reading(.calibrating, inputDBFS: levelDBFS)
    }

    private mutating func updateFeedback(
        levelDBFS: Double, contrastDB: Double, at elapsed: Duration
    ) {
        guard feedback != .recalibrationSuggested else { return }

        // shortcut: a stable elevated level can also be a sustained voice. Ask for a quiet
        // recalibration rather than teaching the baseline from an ambiguous signal.
        if contrastDB >= 6 {
            if let elevatedLevel, abs(levelDBFS - elevatedLevel.referenceDBFS) <= 2 {
                if elapsed - elevatedLevel.since >= .seconds(3) {
                    clearFeedback()
                    feedback = .recalibrationSuggested
                    return
                }
            } else {
                elevatedLevel = (levelDBFS, elapsed)
            }
        } else {
            elevatedLevel = nil
        }

        let isActive = feedback != .noActivity
        let margin = isActive ? Self.releaseMarginDB : Self.activationMarginDB
        let hasActivityEvidence = contrastDB >= margin

        if hasActivityEvidence != isActive {
            pendingRange = nil
            let transitionStart = activityTransitionSince ?? elapsed
            activityTransitionSince = transitionStart
            let hold: Duration = isActive ? .milliseconds(250) : .milliseconds(150)
            if elapsed - transitionStart >= hold {
                feedback = isActive ? .noActivity : rangeState(for: contrastDB)
                activityTransitionSince = nil
            }
            return
        }

        activityTransitionSince = nil
        guard isActive else { return }

        let candidate = rangeState(for: contrastDB)
        if candidate == feedback {
            pendingRange = nil
        } else if let pendingRange, pendingRange.state == candidate {
            if elapsed - pendingRange.since >= .milliseconds(200) {
                feedback = candidate
                self.pendingRange = nil
            }
        } else {
            pendingRange = (candidate, elapsed)
        }
    }

    private mutating func clearFeedback() {
        feedback = .noActivity
        activityTransitionSince = nil
        pendingRange = nil
        quietSince = nil
        elevatedLevel = nil
    }

    private func rangeState(for contrastDB: Double) -> State {
        if contrastDB < targetContrastDB.lowerBound { return .belowRange }
        if contrastDB > targetContrastDB.upperBound { return .aboveRange }
        return .inRange
    }

    private func reading(_ state: State, inputDBFS: Double? = nil) -> Reading {
        let contrastDB: Double?
        if let inputDBFS, let ambientDBFS {
            contrastDB = inputDBFS - ambientDBFS
        } else {
            contrastDB = nil
        }
        return Reading(
            state: state, inputDBFS: inputDBFS, ambientDBFS: ambientDBFS, contrastDB: contrastDB
        )
    }

    private struct Calibration: Sendable {
        private var startedAt: Duration?
        private var samples: [(level: Double, time: Duration)] = []

        mutating func append(_ level: Double, at time: Duration) -> Double? {
            let start = startedAt ?? time
            startedAt = start

            // Use one representative per 100 ms of coverage so bursts cannot dominate the median.
            if samples.last.map({ time - $0.time >= .milliseconds(100) }) ?? true {
                samples.append((level, time))
            }
            samples.removeAll { time - $0.time > .seconds(2) }

            guard time - start >= .seconds(2), samples.count >= 8 else { return nil }
            let levels = samples.map(\.level).sorted()
            return levels[(levels.count - 1) / 2]
        }
    }
}

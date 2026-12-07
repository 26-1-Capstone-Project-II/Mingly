import AVFoundation
import Foundation

struct LevelSample: Sendable {
    let levelDBFS: Double
    let time: ContinuousClock.Instant
}

@MainActor
final class MicrophoneLevels {
    enum Failure: LocalizedError {
        case permissionDenied
        case inputUnavailable
        case interrupted
        case routeChanged

        var errorDescription: String? {
            switch self {
            case .permissionDenied:
                "Microphone access is off. Allow it in Settings or try the demo signal."
            case .inputUnavailable:
                "The microphone input is unavailable. Try the demo signal or restart measurement."
            case .interrupted:
                "Audio was interrupted. Start again when ready."
            case .routeChanged:
                "The audio input changed. Start again to measure the new background."
            }
        }
    }

    private var engine: AVAudioEngine?
    private var activeSession: AVAudioSession?
    private var continuation: AsyncThrowingStream<LevelSample, Error>.Continuation?
    private var observers: [NSObjectProtocol] = []

    func start() throws -> AsyncThrowingStream<LevelSample, Error> {
        stop()

        let session = AVAudioSession.sharedInstance()
        let engine = AVAudioEngine()
        let (stream, continuation) = AsyncThrowingStream<LevelSample, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        self.continuation = continuation

        do {
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
            activeSession = session

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            let sampleRate = format.sampleRate
            guard sampleRate.isFinite, sampleRate > 0,
                  format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else {
                throw Failure.inputUnavailable
            }

            let window = RMSWindow(sampleRate: sampleRate)
            let clock = ContinuousClock()
            // This tap overload supports the examples' iOS 17 and watchOS 10 deployment targets.
            input.installTap(
                onBus: 0, bufferSize: AVAudioFrameCount(window.frameCount), format: nil
            ) { @Sendable buffer, _ in
                guard let channel = buffer.floatChannelData?.pointee,
                      buffer.format.sampleRate == sampleRate,
                      buffer.frameLength > 0, buffer.stride > 0 else {
                    continuation.finish(throwing: Failure.inputUnavailable)
                    return
                }

                let end = clock.now
                window.consume(
                    channel, stride: buffer.stride, count: Int(buffer.frameLength), endingAt: end
                ) { continuation.yield($0) }
            }

            self.engine = engine
            try engine.start()
            observeAudioChanges(engine: engine, session: session, continuation: continuation)
            return stream
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()

        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        continuation?.finish()
        continuation = nil

        if let activeSession {
            try? activeSession.setActive(false, options: .notifyOthersOnDeactivation)
            self.activeSession = nil
        }
    }

    private func observeAudioChanges(
        engine: AVAudioEngine,
        session: AVAudioSession,
        continuation: AsyncThrowingStream<LevelSample, Error>.Continuation
    ) {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: AVAudioSession.interruptionNotification, object: session, queue: nil
            ) { notification in
                if notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    == AVAudioSession.InterruptionType.began.rawValue {
                    continuation.finish(throwing: Failure.interrupted)
                }
            },
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: session, queue: nil
            ) { notification in
                guard let rawValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: rawValue) else { return }
                switch reason {
                case .newDeviceAvailable, .oldDeviceUnavailable, .override,
                     .noSuitableRouteForCategory, .routeConfigurationChange:
                    continuation.finish(throwing: Failure.routeChanged)
                default:
                    break
                }
            },
            center.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { _ in
                continuation.finish(throwing: Failure.routeChanged)
            }
        ]
    }
}

// Only the single installed tap accesses this accumulator's mutable state.
private final class RMSWindow: @unchecked Sendable {
    let frameCount: Int
    private let sampleRate: Double
    private var frames = 0
    private var sumOfSquares = 0.0

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        frameCount = max(1, Int((sampleRate * 0.1).rounded()))
    }

    func consume(
        _ samples: UnsafePointer<Float>,
        stride: Int,
        count: Int,
        endingAt end: ContinuousClock.Instant,
        yield: (LevelSample) -> Void
    ) {
        for index in 0..<count {
            let sample = Double(samples[index * stride])
            sumOfSquares += sample * sample
            frames += 1

            if frames == frameCount {
                let meanSquare = sumOfSquares / Double(frameCount)
                let levelDBFS = meanSquare.isFinite
                    ? min(0, 10 * log10(max(meanSquare, 1e-16)))
                    : Double.nan
                let frameOffset = Double(count - index - 1) / sampleRate
                yield(LevelSample(levelDBFS: levelDBFS, time: end - .seconds(frameOffset)))
                frames = 0
                sumOfSquares = 0
            }
        }
    }
}

import AVFoundation
import SpeechContrast
import SwiftUI
#if os(watchOS)
import WatchKit
#endif

@main
struct SpeechContrastDemo: App {
    var body: some Scene {
        WindowGroup {
            MeterScreen()
        }
    }
}

private struct MeterScreen: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var demo = MeterDemo()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Speech Contrast")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                if let source = demo.source {
                    Text(source.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text(demo.reading?.state.title ?? (demo.source == nil ? "Ready" : "Keep quiet to calibrate"))
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                if let contrast = demo.reading?.contrastDB {
                    ProgressView(value: min(max(contrast, 0), 32), total: 32)
                        .accessibilityHidden(true)
                    Text("**\(contrast, format: .number.precision(.fractionLength(0...1))) dB** relative to background")
                        .font(.caption)
                }

                if let errorMessage = demo.errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if demo.source == nil {
                    Button("Start microphone", systemImage: "mic") { demo.start(.microphone) }
                        .buttonStyle(.borderedProminent)
                    Button("Try demo signal", systemImage: "waveform") { demo.start(.synthetic) }
                } else {
                    Button("Recalibrate", systemImage: "arrow.counterclockwise") { demo.recalibrate() }
                    Button("Stop", systemImage: "stop.fill") { demo.stop() }
                }

                #if os(watchOS)
                Toggle("Haptic feedback", isOn: $demo.hapticsEnabled)
                #endif
            }
            .frame(maxWidth: 380, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                demo.stop()
            }
        }
        .onDisappear { demo.stop() }
    }
}

@MainActor
@Observable
private final class MeterDemo {
    enum Source {
        case microphone
        case synthetic

        var title: String {
            switch self {
            case .microphone: "Live microphone"
            case .synthetic: "Synthetic input"
            }
        }
    }

    private(set) var source: Source?
    private(set) var reading: SpeechContrastMeter.Reading?
    private(set) var errorMessage: String?
    #if os(watchOS)
    var hapticsEnabled = false
    private var lastHapticAt: ContinuousClock.Instant?
    #endif

    private let microphone = MicrophoneLevels()
    private var meter = SpeechContrastMeter()
    private var firstSampleAt: ContinuousClock.Instant?
    private var task: Task<Void, Never>?

    func start(_ source: Source) {
        guard task == nil else { return }
        self.source = source
        errorMessage = nil
        recalibrate()

        task = Task { [weak self, microphone] in
            do {
                switch source {
                case .microphone:
                    let granted = await AVAudioApplication.requestRecordPermission()
                    try Task.checkCancellation()
                    guard granted else { throw MicrophoneLevels.Failure.permissionDenied }

                    for try await sample in try microphone.start() {
                        try Task.checkCancellation()
                        self?.accept(sample)
                    }
                    if !Task.isCancelled {
                        self?.stop()
                    }
                case .synthetic:
                    let clock = ContinuousClock()
                    let start = clock.now
                    while !Task.isCancelled {
                        let now = clock.now
                        let elapsed = start.duration(to: now)
                        self?.accept(LevelSample(levelDBFS: Self.demoLevel(at: elapsed), time: now))
                        try await clock.sleep(for: .milliseconds(100))
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.stop()
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        microphone.stop()
        source = nil
        recalibrate()
    }

    func recalibrate() {
        meter.reset()
        firstSampleAt = nil
        reading = nil
    }

    private func accept(_ sample: LevelSample) {
        #if os(watchOS)
        if source == .microphone, let lastHapticAt,
           sample.time < lastHapticAt + .milliseconds(250) {
            return
        }
        #endif

        let start = firstSampleAt ?? sample.time
        firstSampleAt = start
        let next = meter.process(levelDBFS: sample.levelDBFS, at: start.duration(to: sample.time))

        #if os(watchOS)
        if next.state != reading?.state {
            playHaptic(for: next.state)
        }
        #endif
        reading = next
    }

    #if os(watchOS)
    private func playHaptic(for state: SpeechContrastMeter.State) {
        guard hapticsEnabled, WKApplication.shared().applicationState == .active else { return }

        let type: WKHapticType
        switch state {
        case .belowRange: type = .directionUp
        case .aboveRange: type = .directionDown
        default: return
        }

        let now = ContinuousClock().now
        if let lastHapticAt, lastHapticAt.duration(to: now) < .seconds(1) { return }

        lastHapticAt = now
        WKInterfaceDevice.current().play(type)
    }
    #endif

    private static func demoLevel(at elapsed: Duration) -> Double {
        switch (elapsed / .seconds(1)).truncatingRemainder(dividingBy: 15) {
        case 2.5..<4: -54
        case 4..<5.5: -46
        case 5.5..<7: -34
        case 8..<12: -48
        default: -60
        }
    }
}

private extension SpeechContrastMeter.State {
    var title: String {
        switch self {
        case .calibrating: "Keep quiet to calibrate"
        case .unavailable: "Measurement unavailable"
        case .noActivity: "Listening"
        case .belowRange: "Below target"
        case .inRange: "In range"
        case .aboveRange: "Above target"
        case .recalibrationSuggested: "Background changed? Recalibrate"
        }
    }
}

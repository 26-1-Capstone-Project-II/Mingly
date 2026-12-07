# SpeechContrast

SpeechContrast provides relative speech-volume feedback for Swift apps.
Feed it timestamped microphone levels and it estimates a background reference,
then reports whether a sustained input is below, within, or above a target
range. The library processes numbers in memory and has no external packages.

This source is a local release candidate. The distribution URL, release tag,
and license require the project's release approval.

## Requirements and installation

The library uses Swift 6 and declares iOS 17, watchOS 10, and macOS 14.
Its core also builds on Linux. The examples require Xcode and use Apple audio APIs.

For an approved local checkout, use **File → Add Package Dependencies → Add Local**
in Xcode, choose the directory that contains this `Package.swift`, and add the
`SpeechContrast` library to your target. In another Swift package, add
`.package(path: "../SpeechContrast")` to its dependencies and
`.product(name: "SpeechContrast", package: "SpeechContrast")` to the target's
dependencies. Adjust the folder path and package identity to match your checkout.

After the approved v0.1.0 tag exists, use that standalone repository URL in Xcode
or SwiftPM. The sample Xcode project already references the adjacent package.

## Try it without a microphone

```swift
import SpeechContrast

var meter = SpeechContrastMeter()

for tick in 0...20 {
    _ = meter.process(levelDBFS: -60, at: .milliseconds(tick * 100))
}

for tick in 21...23 {
    let reading = meter.process(levelDBFS: -46, at: .milliseconds(tick * 100))
    print(reading.state, reading.contrastDB ?? 0)
}
// The last reading is .inRange with a 14 dB contrast.
```

The default target is an inclusive 8–20 dB above background. This range is an
example setting for practice. To change it, use
`try SpeechContrastMeter(targetContrastDB: 6...18)`.

## Feed your own levels

- Send finite levels in **−160…0 dBFS** from one input route and one level
  calculation per session. A consistent 100 ms RMS window is a practical
  starting point. Send strictly increasing elapsed times from a monotonic
  clock such as `ContinuousClock`.
- Keep quiet for the first two seconds. The meter needs at least eight valid
  measurements spread across that window. While calibrating, the background
  and contrast are unavailable. The completion sample reports `.noActivity`.
- `ambientDBFS` is the background reference. `contrastDB` is the input level
  minus that reference in dB. The activity and range states can lag the
  instantaneous level so brief changes do not flicker the feedback.
- The reference adapts during quiet input and holds during activity. A
  sustained, substantially louder input can trigger `.recalibrationSuggested`.
  Ask the user to pause and call `reset()` in the new environment. A return
  to the previous quiet conditions can also clear the suggestion.
- Invalid levels clear pending feedback. Duplicate or out-of-order timestamps
  return `.unavailable` without changing tracking. A gap over 400 ms between
  valid samples starts a new calibration. Reset on audio interruptions,
  input route changes, and new sessions. Feed each meter from one ordered
  execution context.

## Try an example

Open `Examples/SpeechContrastDemo.xcodeproj` and select
`SpeechContrastDemo-iOS` or `SpeechContrastDemo-Watch`.

- **Try demo signal** exercises the states without microphone access.
- **Start microphone** uses the device's microphone. Use an iPhone or
  Apple Watch to check the live experience. Select your own signing team
  and a registered bundle identifier for device installation.
- The Watch example offers optional foreground haptics. The examples stop
  on backgrounding, interruptions, and applicable route changes. Start a
  new measurement after the input becomes available again.

The microphone adapter reduces the input to RMS levels in memory. The examples
leave audio files, upload, and telemetry out of the measurement path.

## Measurement limits

A loud sound, nearby speaker, or steady vocalization can be indistinguishable
from the intended input at the level of this signal. Very quiet speech can
blend into the background. Use the feedback for practice and interaction.
Use calibrated equipment to assess sound pressure or noise exposure.

## Development

Run `swift test` from this directory. See [CONTRIBUTING.md](CONTRIBUTING.md)
for example build commands and the release checklist.

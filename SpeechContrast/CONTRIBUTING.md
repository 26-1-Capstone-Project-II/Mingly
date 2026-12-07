# Contributing to SpeechContrast

Work from the standalone package directory. Scope changes to timestamped
level processing, the example integrations, or their documentation.

## Reproduce an issue

Use synthetic dBFS levels and elapsed times. Include the expected and observed
state transitions. For a device case, include the platform, device model, OS
version, input route, and reproduction steps. Use numeric traces and synthetic
fixtures in shared reports. Keep recordings, transcripts, identifiers, and
private app details out of them.

Run `swift test` before sharing a change. Add a regression case for changes
to timing, calibration, or feedback policy. When changing a public contract,
update the examples and README together.

Build the examples without signing from the package directory:

```sh
xcodebuild -project Examples/SpeechContrastDemo.xcodeproj \
  -scheme SpeechContrastDemo-iOS -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Examples/SpeechContrastDemo.xcodeproj \
  -scheme SpeechContrastDemo-Watch -destination 'generic/platform=watchOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

The included workflow runs in GitHub when the package directory is the root of
its own repository. Use the commands above and `swift test` from a nested
checkout.

## v0.1.0 release checklist

- Run core tests on macOS and Linux and build both examples without signing.
- On an iPhone, verify permission grant and denial, stop and restart, audio
  interruption, and changing input routes. Verify the background reference
  starts fresh when switching routes.
- On an Apple Watch, verify standalone microphone input, the haptic toggle,
  no feedback loop between haptics and audio, and no haptics after stop.
- On both devices, check VoiceOver, larger text, and the text alternatives
  to the gauge. Record device and OS details in the release review.
- Install the release candidate in a clean consumer project and run the README
  example. Repeat against the published tag after approval.
- Review file provenance and the release contents with the project team.
  Obtain distribution and license approval from the appropriate rights
  holders. The proposed license is Apache-2.0. Add the approved license
  text and notices once that decision is recorded.
- Check that the standalone snapshot contains only approved package code,
  synthetic tests, examples, docs, and workflow files. Use a fresh Git
  history and obtain approval for the repository, push, and release.

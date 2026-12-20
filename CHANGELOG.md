# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0]

First release.

### Added

- `ResilientRecorder` actor: chunked AAC recording with `AVAudioEngine`, with start, pause, resume and stop, an `events` stream and a `levels` stream.
- Session manifest written atomically after every chunk, with file names relative to the session folder.
- `RecoveryManager`: finds sessions left unfinished by a crash, adds back finished chunks that missed the manifest, deletes the unfinished chunk, and recovers or discards sessions.
- Interruption handling for phone calls, Siri and other apps, route changes, hardware changes and media services resets.
- `SessionExporter`: joins a session into one `.m4a`, with optional progress.
- `ResilientRecorderUpload`: `ChunkUploader` protocol and `UploadQueue` with exponential backoff, network-aware retry and a persistent queue.
- SHA-256 checksum for every chunk, verified during recovery.
- Session metadata, maximum duration and size limits, and a low disk space guard.
- Microphone permission helpers and `RecorderModel` for SwiftUI.
- DocC documentation, a SwiftUI example app, and CI on macOS and the iOS Simulator.

[Unreleased]: https://github.com/ShubhamShrivastava26/ResilientRecorder/compare/0.1.0...HEAD
[0.1.0]: https://github.com/ShubhamShrivastava26/ResilientRecorder/releases/tag/0.1.0

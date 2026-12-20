# ResilientRecorder

[![CI](https://github.com/ShubhamShrivastava26/ResilientRecorder/actions/workflows/ci.yml/badge.svg)](https://github.com/ShubhamShrivastava26/ResilientRecorder/actions/workflows/ci.yml)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)
![Platforms](https://img.shields.io/badge/platforms-iOS%2017%20%7C%20macOS%2014-blue)
![SwiftPM](https://img.shields.io/badge/SwiftPM-compatible-brightgreen)
![License](https://img.shields.io/badge/license-MIT-lightgrey)

Crash-safe, chunked audio recording for iOS and macOS. A session survives app crashes,
memory terminations and power loss, losing at most the chunk being written.

## Why it exists

An app records an hour-long interview into one `.m4a` file. Fifty minutes in, the app crashes,
iOS kills it to free memory, or the battery dies. The file is unplayable, because an `.m4a` only
gets its index when it's closed. Fifty minutes are gone.

ResilientRecorder records into short chunks instead and saves a session manifest after every
one. A crash costs at most the chunk in progress, and the next launch finds the session so the
app can keep it.

## Quick look

```swift
import ResilientRecorder

let recorder = ResilientRecorder(configuration: .init(chunkDuration: 15))

Task {
    for await event in recorder.events {
        switch event {
        case .chunkSaved(let chunk): print("Saved chunk \(chunk.index)")
        case .interrupted(let reason): print("Interrupted: \(reason)")
        case .error(let error): print(error.localizedDescription)
        default: break
        }
    }
}

try await recorder.start(metadata: ["title": "Interview"])
// ...
let session = try await recorder.stop()

// Next launch, after a crash:
let pending = try await RecoveryManager().incompleteSessions()
```

## Features

- **Chunked AAC recording** with `AVAudioEngine`. Chunk length, sample rate, channels and bit rate are configurable.
- **Atomic session manifest** saved after every chunk. A crash loses at most the chunk in progress.
- **Crash recovery**: find unfinished sessions on launch, then recover or discard them. Finished chunks that missed the manifest are added back, and damaged ones are dropped using their SHA-256.
- **Interruptions handled**: phone calls, Siri, other apps, AirPods connecting or disconnecting, and media services resets. The chunk in progress is saved, and recording continues in a new chunk.
- **Background recording** on iOS, with file protection that keeps working while the device is locked.
- **Optional upload module**: a `ChunkUploader` protocol you implement, plus a queue with exponential backoff and jitter, network-aware retry, and resume after relaunch.
- **Export** a session to one `.m4a`, with progress.
- **Live levels** through an `AsyncStream` that keeps only the newest value, for meters and waveforms.
- **Safeguards**: a low disk space guard, a maximum duration or size, and per-session metadata.
- **SwiftUI ready**: `RecorderModel` is an `@Observable` wrapper a view can bind to.
- **Modern Swift**: Swift 6 strict concurrency, actors, `async`/`await`, `Sendable` throughout, and no dependencies.

## Requirements

- iOS 17 or later, macOS 14 or later
- Swift 6 (Xcode 16 or later)
- No third-party dependencies

## Installation

Add the package with Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/ShubhamShrivastava26/ResilientRecorder.git", from: "0.1.0"),
]
```

Then add `ResilientRecorder`, and optionally `ResilientRecorderUpload`, to your target. In
Xcode, use **File > Add Package Dependencies** with the same URL.

### App configuration

- `NSMicrophoneUsageDescription` in the app's Info.plist
- On macOS, a sandboxed app needs the Audio Input capability (`com.apple.security.device.audio-input`)
- For background recording on iOS: the **Audio** background mode (`UIBackgroundModes` → `audio`). Start recording while the app is in the foreground.

## Architecture

### How crash safety works

```mermaid
flowchart LR
    A[Microphone buffers] --> B["chunk-0004.partial.m4a<br/>(being written)"]
    B -- chunk length reached --> C[Close file]
    C --> D["Rename to<br/>chunk-0004.m4a"]
    D --> E["Write session.json.tmp,<br/>flush, rename over<br/>session.json"]
    E --> F[chunkSaved event]
```

- **The manifest only lists finished files.** A chunk is closed and renamed before it's added, and the manifest is replaced with an atomic rename. A crash leaves either the old manifest or the new one, never half of one.
- **A crash costs at most one chunk.** The chunk in progress isn't playable yet, because its index is written when it's closed. Everything before it is already finished and listed.
- **Recovery tidies up.** On the next launch, `RecoveryManager` adds back any chunk that was closed but missed the manifest, deletes the unfinished chunk, and drops any chunk whose file no longer matches its SHA-256.
- **Pause, stop and interruptions are safe points.** Each one closes and saves the chunk in progress first.

More detail is in the [How Crash Safety Works](Sources/ResilientRecorder/Documentation.docc/HowCrashSafetyWorks.md) article.

## Uploading chunks

```swift
import ResilientRecorderUpload

struct MyUploader: ChunkUploader {
    func upload(_ chunk: Chunk, session: RecordingSession.ID) async throws {
        var request = URLRequest(url: URL(string: "https://example.com/sessions/\(session)/chunks/\(chunk.index)")!)
        request.httpMethod = "PUT"
        request.setValue(chunk.sha256, forHTTPHeaderField: "X-Checksum-SHA256")
        let (_, response) = try await URLSession.shared.upload(for: request, fromFile: chunk.fileURL)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (400..<500).contains(status) { throw ChunkUploadError.permanent("Rejected with \(status)") }
        guard (200..<300).contains(status) else { throw URLError(.badServerResponse) }  // retried
    }
}

let queue = UploadQueue(uploader: MyUploader(), policy: .exponential(base: .seconds(2), max: .seconds(300)))
await queue.attach(to: recorder)
try await queue.resumePending()
```

## Documentation

The package includes DocC documentation with a getting-started guide. In Xcode, choose
**Product > Build Documentation**. The articles are also readable on GitHub:

- [Getting Started](Sources/ResilientRecorder/Documentation.docc/GettingStarted.md)
- [How Crash Safety Works](Sources/ResilientRecorder/Documentation.docc/HowCrashSafetyWorks.md)
- [Background Recording and Interruptions](Sources/ResilientRecorder/Documentation.docc/BackgroundRecordingAndInterruptions.md)

## Example app

`Examples/ResilientRecorderExample` is a SwiftUI app for iOS and macOS. It shows recording with
a live level meter, pause and resume, interruptions in an event log, a **Simulate crash** button
followed by recovery on the next launch, uploads to a simulated flaky server, and export. Open
`Examples/ResilientRecorderExample/ResilientRecorderExample.xcodeproj` and run it on a device to
use the real microphone.

## Testing

```sh
swift test
```

Most tests run without a microphone. The audio engine, file system, audio session and network
sit behind internal protocols with fakes, so crash recovery, manifest writing, interruptions and
the retry queue are all tested directly. One test records part of a session, abandons it
without stopping (a simulated crash), and checks that recovery finds every saved chunk. A few
tests use the real AAC encoder to check that chunk files play. CI runs the suite on macOS and
the iOS Simulator.

## Status and roadmap

ResilientRecorder is at **0.1.0**. The public API is small and documented, but it may still
change before 1.0 based on real-world use. Changes are recorded in the [CHANGELOG](CHANGELOG.md).

Current limitations:

- Chunks are recorded as AAC in `.m4a` containers. Other codecs are not supported yet.
- iOS and macOS only. watchOS, tvOS and visionOS are not targeted.
- Export joins chunks into a single `.m4a`; there is no streaming export.

Planned for 1.0:

- API review and stabilisation, informed by feedback from real apps
- Optional lossless chunks (ALAC) alongside AAC

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how to build,
test and propose changes.

## License

Released under the MIT License. See [LICENSE](LICENSE). Copyright (c) 2026 Kumar Shubham.

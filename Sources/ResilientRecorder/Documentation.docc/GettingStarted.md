# Getting Started

Add the package, set up the app for recording, record a session and recover one after a crash.

## Add the package

In Xcode, choose **File > Add Package Dependencies** and enter the repository URL, or add it to
`Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/ShubhamShrivastava26/ResilientRecorder.git", from: "0.1.0"),
],
targets: [
    .target(
        name: "MyApp",
        dependencies: [
            .product(name: "ResilientRecorder", package: "ResilientRecorder"),
            // Optional:
            .product(name: "ResilientRecorderUpload", package: "ResilientRecorder"),
        ]
    ),
]
```

## Set up the app

Add `NSMicrophoneUsageDescription` to the app's Info.plist with a sentence explaining why the
app records. On macOS, a sandboxed app also needs the **Audio Input** capability
(`com.apple.security.device.audio-input`).

To keep recording when the app goes to the background on iOS, see
<doc:BackgroundRecordingAndInterruptions>.

## Ask for the microphone

``ResilientRecorder/ResilientRecorder/start(metadata:)`` asks for access by itself if the user
hasn't decided yet. To choose the moment yourself, for example after explaining why the app
records, ask first:

```swift
if ResilientRecorder.microphonePermission == .undetermined {
    let granted = await ResilientRecorder.requestMicrophonePermission()
}
```

## Record a session

```swift
let recorder = ResilientRecorder(configuration: .init(chunkDuration: 15))

let events = Task {
    for await event in recorder.events {
        switch event {
        case .chunkSaved(let chunk):
            print("Chunk \(chunk.index) saved at \(chunk.fileURL)")
        case .interrupted(let reason):
            print("Interrupted: \(reason)")
        case .error(let error):
            print("Error: \(error.localizedDescription)")
        default:
            break
        }
    }
}

try await recorder.start(metadata: ["title": "Interview"])
try await recorder.pause()
try await recorder.resume()
let session = try await recorder.stop()
```

``ResilientRecorder/ResilientRecorder/events`` never drops an event.
``ResilientRecorder/ResilientRecorder/levels`` keeps only the newest value, so a meter that
falls behind never builds up a backlog:

```swift
for await level in recorder.levels {
    meter.value = level.normalized
}
```

In SwiftUI, ``RecorderModel`` does this for you:

```swift
@State private var model = RecorderModel(recorder: ResilientRecorder())

// model.state, model.elapsed, model.level, model.chunks, model.lastError
```

## Recover after a crash

Check for unfinished sessions early in the app's launch:

```swift
let recovery = RecoveryManager()
for session in try await recovery.incompleteSessions() {
    let kept = try await recovery.recover(session)  // or: try await recovery.discard(session)
}
```

## Export one file

```swift
let url = FileManager.default.temporaryDirectory.appending(path: "interview.m4a")
try await SessionExporter().export(session, to: url) { progress in
    print("Export \(Int(progress * 100))%")
}
```

## Upload chunks

Implement `ChunkUploader` from `ResilientRecorderUpload` and attach an `UploadQueue` to the
recorder. Chunks are uploaded in order as they're saved, retried with backoff, and resumed after
a relaunch:

```swift
import ResilientRecorderUpload

let queue = UploadQueue(uploader: MyUploader())
await queue.attach(to: recorder)
try await queue.resumePending()
```

## Set limits

```swift
var configuration = RecorderConfiguration(chunkDuration: 15)
configuration.maximumDuration = 2 * 60 * 60        // stop after two hours
configuration.maximumSize = 500_000_000            // or after 500 MB of chunks
configuration.minimumFreeDiskSpace = 200_000_000   // keep 200 MB free
```

When a limit is reached the recorder sends ``RecorderEvent/limitReached(_:)`` followed by
``RecorderEvent/stopped(_:)``.

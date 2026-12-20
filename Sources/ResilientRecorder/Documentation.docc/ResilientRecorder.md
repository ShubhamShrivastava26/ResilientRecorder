# ``ResilientRecorder``

Crash-safe, chunked audio recording for iOS and macOS.

## Overview

Long recordings are fragile. If an app crashes, is killed by the system or loses power while
recording into one big file, the whole recording is usually gone, because an `.m4a` file only
becomes playable once it's closed.

ResilientRecorder records into short chunk files instead, and saves a session manifest after
every chunk. A crash costs at most the chunk in progress. On the next launch,
``RecoveryManager`` finds the unfinished session so the app can keep or discard it.

```swift
let recorder = ResilientRecorder(configuration: .init(chunkDuration: 15))

Task {
    for await event in recorder.events {
        if case .chunkSaved(let chunk) = event {
            print("Saved", chunk.fileURL.lastPathComponent)
        }
    }
}

try await recorder.start(metadata: ["title": "Standup"])
// ...
let session = try await recorder.stop()
```

Uploading chunks with retry is in the optional `ResilientRecorderUpload` module.

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:HowCrashSafetyWorks>
- <doc:BackgroundRecordingAndInterruptions>

### Recording

- ``ResilientRecorder/ResilientRecorder``
- ``RecorderConfiguration``
- ``AudioFormat``
- ``FileProtection``
- ``RecorderState``
- ``MicrophonePermissionStatus``

### Events and levels

- ``RecorderEvent``
- ``InterruptionReason``
- ``RouteChange``
- ``RecordingLimit``
- ``AudioLevel``

### Sessions

- ``RecordingSession``
- ``Chunk``
- ``RecoveryManager``
- ``SessionExporter``

### SwiftUI

- ``RecorderModel``

### Errors

- ``RecorderError``

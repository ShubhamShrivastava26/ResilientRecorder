# ``ResilientRecorderUpload``

Upload recorded chunks in order, with retry, backoff and resume after relaunch.

## Overview

Implement ``ChunkUploader`` to send one chunk to your server, then let an ``UploadQueue`` call
it for every chunk the recorder saves:

```swift
import ResilientRecorder
import ResilientRecorderUpload

let queue = UploadQueue(uploader: MyUploader(), policy: .exponential())
await queue.attach(to: recorder)
try await queue.resumePending()   // carry on with uploads left from the last run
```

The queue:

- uploads one chunk at a time, oldest first,
- retries failures with exponential backoff and jitter (``RetryPolicy``),
- waits while there's no suitable network, without counting those failures as attempts,
- drops a chunk when the uploader throws ``ChunkUploadError/permanent(_:)``, and
- saves its list to disk after every change, so it resumes after a crash or relaunch.

A chunk can be uploaded more than once, for example when the app is killed just after an upload
finished but before the queue saved that. Make the server idempotent, keyed by session ID and
chunk index, and use the chunk's `sha256` to check what arrived.

## Topics

### Uploading

- ``ChunkUploader``
- ``ChunkUploadError``
- ``UploadQueue``
- ``RetryPolicy``
- ``UploadEvent``

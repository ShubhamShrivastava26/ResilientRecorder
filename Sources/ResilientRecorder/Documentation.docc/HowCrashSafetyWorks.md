# How Crash Safety Works

What's on disk at every moment, and what recovery does with it.

## Overview

Each session is a folder:

```
<storage>/Sessions/<session ID>/
    session.json                 manifest
    chunk-000001.m4a             finished chunks
    chunk-000002.m4a
    chunk-000003.partial.m4a     the chunk being recorded
```

### The life of a chunk

1. Audio is encoded to AAC and written to `chunk-NNNNNN.partial.m4a`.
2. When the chunk reaches ``RecorderConfiguration/chunkDuration``, the file is closed. Only now
   is it playable, because an `.m4a` file's index is written last.
3. The file is renamed to `chunk-NNNNNN.m4a`.
4. Its SHA-256 is computed and it's added to the manifest.
5. The manifest is written to `session.json.tmp`, flushed to storage, then renamed over
   `session.json`. A rename is atomic, so a reader always sees a complete manifest, old or new.
6. ``RecorderEvent/chunkSaved(_:)`` is sent.

The manifest only ever lists files that are complete. Pausing, stopping and interruptions
close the chunk in progress the same way, so they're safe points too.

### What a crash leaves behind

| Crash during | On disk | Recovery |
| --- | --- | --- |
| step 1 | an unplayable `.partial.m4a` | deletes it |
| steps 2 to 3 | a closed `.partial.m4a` | adds it back if it plays |
| step 4 or 5 | a finished chunk not in the manifest | adds it back if it plays |
| step 5, mid-write | a leftover `session.json.tmp` | deletes it; the old manifest is intact |

So a crash costs at most the chunk being recorded: at most
``RecorderConfiguration/chunkDuration`` seconds of audio.

### Recovery

On launch, ``RecoveryManager/incompleteSessions()`` looks for manifests still marked
``RecordingSession/Status/recording``. For each one it:

- deletes a leftover temporary manifest,
- drops chunks whose files are missing or no longer match their checksum,
- adds back finished chunks the manifest missed, and
- deletes the unfinished chunk.

``RecoveryManager/recover(_:)`` then marks the session
``RecordingSession/Status/recovered``, and ``RecoveryManager/discard(_:)`` deletes it.
Sessions that a recorder in the same process is still writing are never touched.

### Paths

The manifest stores file names relative to the session folder, and sessions are looked up by
ID. An iOS app's container path changes between installs and updates, so absolute paths saved
in one run can be wrong in the next.

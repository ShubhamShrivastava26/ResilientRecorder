# Background Recording and Interruptions

Keep recording with the screen off, and what happens when something else needs the audio.

## Background recording on iOS

1. In the target's **Signing & Capabilities**, add **Background Modes** and tick **Audio, AirPlay,
   and Picture in Picture**. This adds `audio` to `UIBackgroundModes` in the Info.plist.
2. Start recording while the app is in the foreground. iOS doesn't let an app start using the
   microphone from the background.
3. Keep ``RecorderConfiguration/fileProtection`` at its default,
   ``FileProtection/completeUntilFirstUserAuthentication``. With
   ``FileProtection/complete``, files can't be written while the device is locked, and
   recording stops when the screen locks.

The recorder sets the shared `AVAudioSession` to `.playAndRecord` with `.allowBluetooth`
(so AirPods can be the microphone) and `.defaultToSpeaker`. To configure the session yourself,
set ``RecorderConfiguration/managesAudioSession`` to `false`.

## Interruptions

A phone call, Siri, an alarm or another app can take the audio session. When that happens:

1. The chunk in progress is closed and saved.
2. The state becomes ``RecorderState/interrupted`` and
   ``RecorderEvent/interrupted(_:)`` is sent.
3. When the interruption ends and the system says recording may resume, recording continues in
   a new chunk and ``RecorderEvent/resumed`` is sent. If the system says not to resume, or
   ``RecorderConfiguration/resumesAfterInterruption`` is `false`, the recorder stays
   interrupted until you call ``ResilientRecorder/ResilientRecorder/resume()``.

## Route and hardware changes

When AirPods or another headset connect or disconnect, ``RecorderEvent/routeChanged(_:)`` is
sent. The audio engine stops itself when the hardware changes, and the input format can
change, so the recorder closes the chunk in progress and starts capture again in a new chunk.
Every chunk in a session keeps the session's sample rate; audio is converted if the new input
differs.

On macOS there's no audio session. A change of the default input device arrives as a hardware
change and is handled the same way.

If no input is left, for example the only microphone was unplugged, the recorder sends an error
and stays interrupted until you call ``ResilientRecorder/ResilientRecorder/resume()``.

## Media services reset

Rarely, iOS resets its media services and every audio object becomes invalid. The recorder
saves the chunk in progress, sends ``RecorderEvent/interrupted(_:)`` with
``InterruptionReason/mediaServicesReset``, and rebuilds its audio engine.

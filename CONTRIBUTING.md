# Contributing to ResilientRecorder

Thanks for taking the time to contribute. Bug reports, documentation fixes and focused pull
requests are all welcome.

## Reporting a bug

Open an issue with:

- The ResilientRecorder version, Xcode version and OS (iOS or macOS, with version)
- What you expected and what happened instead
- Steps or a small code sample that reproduces it
- For recording or recovery problems, the session's `session.json` manifest if you can share it

## Development setup

Requirements: Xcode 16 or later (Swift 6), macOS 14 or later.

```sh
git clone https://github.com/ShubhamShrivastava26/ResilientRecorder.git
cd ResilientRecorder
swift build
swift test
```

The example app lives in `Examples/ResilientRecorderExample`. Run it on a device to exercise
the real microphone, interruptions and route changes.

## Pull requests

- Keep each pull request to one change, and describe the problem it solves.
- Add or update tests. The audio engine, file system, audio session and network sit behind
  internal protocols with fakes in `Tests/*/Support`, so most behaviour can be tested without
  a microphone.
- Keep the public API documented with DocC comments, and update the articles in
  `Documentation.docc` when behaviour changes.
- Add a line under **Unreleased** in [CHANGELOG.md](CHANGELOG.md) for user-visible changes.
- The code builds with Swift 6 strict concurrency and no warnings. CI runs the tests on macOS
  and the iOS Simulator and must pass before merging.

## License

By contributing, you agree that your contributions are licensed under the project's
[MIT License](LICENSE).

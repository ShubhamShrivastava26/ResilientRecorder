import ResilientRecorder
import SwiftUI

struct ContentView: View {
    @Environment(ExampleModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                if !model.incompleteSessions.isEmpty {
                    RecoverySection()
                }
                RecorderSection()
                UploadSection()
                if model.lastSession != nil {
                    ExportSection()
                }
                LogSection()
            }
            .navigationTitle("ResilientRecorder")
        }
    }
}

private struct RecorderSection: View {
    @Environment(ExampleModel.self) private var model

    var body: some View {
        let recorder = model.recorder
        Section("Recorder") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(ExampleModel.format(recorder.elapsed))
                        .font(.system(.largeTitle, design: .monospaced))
                    Spacer()
                    Text(label(for: recorder.state))
                        .font(.headline)
                        .foregroundStyle(recorder.state == .recording ? .red : .secondary)
                }
                LevelMeter(value: Double(recorder.level?.normalized ?? 0))
                HStack {
                    Button(recorder.state == .idle ? "Record" : "Stop") {
                        Task { await model.toggleRecording() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(recorder.state == .idle ? .red : .gray)

                    Button(recorder.state == .recording ? "Pause" : "Resume") {
                        Task { await model.togglePause() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(recorder.state == .idle)

                    Spacer()

                    Button("Simulate crash", role: .destructive) {
                        model.simulateCrash()
                    }
                    .buttonStyle(.bordered)
                    .disabled(recorder.state != .recording)
                }
                Text("\(recorder.chunks.count) chunk(s) saved")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let error = recorder.lastError {
                    Text(error.localizedDescription)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .padding(.vertical, 4)
            Text("While recording, start Siri, take a call or connect AirPods to see interruptions and route changes in the log. \"Simulate crash\" quits the app mid-recording; open it again to recover the session.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func label(for state: RecorderState) -> String {
        switch state {
        case .idle: "Ready"
        case .recording: "Recording"
        case .paused: "Paused"
        case .interrupted: "Interrupted"
        }
    }
}

private struct LevelMeter: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(.green.gradient)
                    .frame(width: proxy.size.width * value)
                    .animation(.linear(duration: 0.05), value: value)
            }
        }
        .frame(height: 8)
        .accessibilityLabel("Input level")
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}

private struct RecoverySection: View {
    @Environment(ExampleModel.self) private var model

    var body: some View {
        Section("Unfinished sessions") {
            ForEach(model.incompleteSessions) { session in
                HStack {
                    VStack(alignment: .leading) {
                        Text(session.metadata["title"] ?? "Untitled")
                        Text("\(session.chunks.count) chunk(s), \(ExampleModel.format(session.duration))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Recover") { Task { await model.recover(session) } }
                        .buttonStyle(.borderedProminent)
                    Button("Discard", role: .destructive) { Task { await model.discard(session) } }
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}

private struct UploadSection: View {
    @Environment(ExampleModel.self) private var model

    var body: some View {
        Section("Upload") {
            Toggle("Upload chunks as they're saved", isOn: Binding(
                get: { model.uploadsEnabled },
                set: { model.setUploadsEnabled($0) }
            ))
            Toggle("Simulate a flaky network", isOn: Binding(
                get: { model.simulatesFlakyNetwork },
                set: { model.setSimulatesFlakyNetwork($0) }
            ))
            .disabled(!model.uploadsEnabled)
            Text("Uploads go to a simulated server that fails about a third of the time, so you can watch the retries. Once a chunk is queued it's uploaded even after a relaunch.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ExportSection: View {
    @Environment(ExampleModel.self) private var model

    var body: some View {
        Section("Last session") {
            if let progress = model.exportProgress {
                ProgressView("Exporting", value: progress)
            } else {
                Button("Export as one file") { Task { await model.exportLastSession() } }
            }
            if let file = model.exportedFile {
                ShareLink(item: file) {
                    Label("Share \(file.lastPathComponent)", systemImage: "square.and.arrow.up")
                }
            }
        }
    }
}

private struct LogSection: View {
    @Environment(ExampleModel.self) private var model

    var body: some View {
        Section("Events") {
            if model.log.isEmpty {
                Text("Nothing yet.").foregroundStyle(.secondary)
            }
            ForEach(model.log) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.text)
                    Text(entry.date.formatted(date: .omitted, time: .standard))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

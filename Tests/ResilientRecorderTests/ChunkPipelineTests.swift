@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import ResilientRecorder

/// Records what a pipeline reports.
final class PipelineOutputLog: @unchecked Sendable {
    private let lock = NSLock()
    private var closed: [ClosedChunk] = []
    private var levelValues: [AudioLevel] = []
    private var failureValues: [RecorderError] = []
    private var limitCount = 0

    var chunks: [ClosedChunk] { lock.withLock { closed } }
    var levels: [AudioLevel] { lock.withLock { levelValues } }
    var failures: [RecorderError] { lock.withLock { failureValues } }
    var limitsReached: Int { lock.withLock { limitCount } }

    var output: ChunkPipeline.Output {
        ChunkPipeline.Output(
            chunkClosed: { chunk in self.lock.withLock { self.closed.append(chunk) } },
            level: { level in self.lock.withLock { self.levelValues.append(level) } },
            failure: { error in self.lock.withLock { self.failureValues.append(error) } },
            durationLimitReached: { self.lock.withLock { self.limitCount += 1 } }
        )
    }
}

@Suite("Chunk pipeline")
struct ChunkPipelineTests {
    let directory = TemporaryDirectory()
    let log = PipelineOutputLog()

    func makePipeline(
        sampleRate: Double = 48_000,
        channels: AVAudioChannelCount = 1,
        chunkDuration: TimeInterval = 1,
        firstChunkIndex: Int = 1,
        startOffset: TimeInterval = 0,
        failures: WriteFailureSchedule? = nil
    ) -> ChunkPipeline {
        ChunkPipeline(
            directory: directory.url,
            processingFormat: AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!,
            bitRate: 64_000,
            chunkDuration: chunkDuration,
            levelInterval: 0.05,
            firstChunkIndex: firstChunkIndex,
            startOffset: startOffset,
            writerFactory: FakeChunkWriterFactory(failures: failures),
            fileSystem: LocalFileSystem(),
            output: log.output
        )
    }

    func feed(_ pipeline: ChunkPipeline, seconds: Double, format: AVAudioFormat, bufferFrames: Int = 4_800) {
        var remaining = Int((seconds * format.sampleRate).rounded())
        while remaining > 0 {
            let frames = min(remaining, bufferFrames)
            pipeline.process(makeBuffer(format: format, frames: frames, amplitude: 0.5))
            remaining -= frames
        }
    }

    func fileNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.url.path(percentEncoded: false)).sorted()
    }

    @Test func closesAChunkEachTimeItReachesTheChunkLength() throws {
        let pipeline = makePipeline()
        feed(pipeline, seconds: 2.5, format: pipeline.processingFormat)

        #expect(log.chunks.map(\.index) == [1, 2])
        #expect(log.chunks.map(\.frameCount) == [48_000, 48_000])
        #expect(try fileNames() == ["chunk-000001.m4a", "chunk-000002.m4a", "chunk-000003.partial.m4a"])

        let last = try #require(try pipeline.finish())
        #expect(last.index == 3)
        #expect(last.duration == 0.5)
        #expect(try fileNames() == ["chunk-000001.m4a", "chunk-000002.m4a", "chunk-000003.m4a"])
        #expect(FakeAudioFile.read(directory.url.appending(path: "chunk-000003.m4a"))?.frames == 24_000)
    }

    @Test func finishingWithoutAudioCreatesNoFile() throws {
        let pipeline = makePipeline()
        #expect(try pipeline.finish() == nil)
        #expect(try fileNames().isEmpty)
    }

    @Test func ignoresBuffersAfterFinishing() throws {
        let pipeline = makePipeline()
        feed(pipeline, seconds: 0.5, format: pipeline.processingFormat)
        _ = try pipeline.finish()
        feed(pipeline, seconds: 2, format: pipeline.processingFormat)
        #expect(log.chunks.isEmpty)
        #expect(try fileNames() == ["chunk-000001.m4a"])
    }

    @Test func continuesNumberingAndTimingFromWhereTheSessionLeftOff() throws {
        let pipeline = makePipeline(firstChunkIndex: 4, startOffset: 30)
        feed(pipeline, seconds: 1, format: pipeline.processingFormat)
        #expect(log.chunks.map(\.index) == [4])
        #expect(log.chunks.first?.fileName == "chunk-000004.m4a")
        let lastLevel = try #require(log.levels.last)
        #expect(abs(lastLevel.time - 31) < 0.001)
    }

    @Test func convertsSampleRateAndMixesDownChannels() throws {
        let pipeline = makePipeline(sampleRate: 44_100, channels: 1, chunkDuration: 10)
        let input = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        feed(pipeline, seconds: 1, format: input)

        let chunk = try #require(try pipeline.finish())
        #expect(chunk.sampleRate == 44_100)
        // The resampler holds back a few frames of history; everything else comes through.
        #expect(abs(chunk.frameCount - 44_100) < 512)
        #expect(log.failures.isEmpty)
    }

    @Test func reportsLevelsAtTheConfiguredInterval() throws {
        let pipeline = makePipeline(chunkDuration: 10)
        // 0.05 s at 48 kHz is 2,400 frames, so each 2,400-frame buffer completes one window.
        feed(pipeline, seconds: 1, format: pipeline.processingFormat, bufferFrames: 2_400)

        #expect(log.levels.count == 20)
        let level = try #require(log.levels.last)
        #expect(abs(level.rms - 0.5) < 0.001)
        #expect(abs(level.peak - 0.5) < 0.001)
        #expect(abs(level.time - 1) < 0.001)
    }

    @Test func aWriteFailureIsReportedOnceAndStopsTheChunk() throws {
        let pipeline = makePipeline(failures: WriteFailureSchedule(failAfter: 3))
        feed(pipeline, seconds: 2, format: pipeline.processingFormat)

        #expect(log.failures.count == 1)
        #expect(log.chunks.isEmpty)
        #expect(try pipeline.finish() == nil)
    }
}

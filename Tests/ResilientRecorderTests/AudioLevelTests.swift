import Foundation
import Testing
@testable import ResilientRecorder

@Suite("Audio level")
struct AudioLevelTests {
    @Test func fullScaleIsZeroDecibels() {
        let level = AudioLevel(rms: 1, peak: 1, time: 0)
        #expect(abs(level.decibels) < 0.0001)
        #expect(level.normalized == 1)
    }

    @Test func silenceIsClampedToTheBottomOfTheRange() {
        let level = AudioLevel(rms: 0, peak: 0, time: 0)
        #expect(level.decibels < -100)
        #expect(level.normalized == 0)
    }

    @Test func halfwayOnTheMeterIsMinusThirtyDecibels() {
        let rms = Float(pow(10.0, -30.0 / 20.0))
        let level = AudioLevel(rms: rms, peak: rms, time: 0)
        #expect(abs(level.normalized - 0.5) < 0.001)
    }
}

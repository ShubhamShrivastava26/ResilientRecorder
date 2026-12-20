import Testing
@testable import ResilientRecorder

@Suite("Broadcaster")
struct BroadcasterTests {
    @Test func everySubscriberGetsEveryValue() async {
        let hub = Broadcaster<Int>(bufferingPolicy: .unbounded)
        let first = hub.stream()
        let second = hub.stream()
        for value in 1...3 { hub.yield(value) }
        hub.finish()

        var firstValues: [Int] = []
        for await value in first { firstValues.append(value) }
        var secondValues: [Int] = []
        for await value in second { secondValues.append(value) }

        #expect(firstValues == [1, 2, 3])
        #expect(secondValues == [1, 2, 3])
    }

    @Test func newestOnlyPolicyDropsStaleValues() async {
        let hub = Broadcaster<Int>(bufferingPolicy: .bufferingNewest(1))
        let stream = hub.stream()
        for value in 1...100 { hub.yield(value) }
        hub.finish()

        var values: [Int] = []
        for await value in stream { values.append(value) }
        #expect(values == [100])
    }

    @Test func streamsCreatedAfterFinishEndImmediately() async {
        let hub = Broadcaster<Int>(bufferingPolicy: .unbounded)
        hub.finish()
        var count = 0
        for await _ in hub.stream() { count += 1 }
        #expect(count == 0)
    }

    @Test func cancelledListenersAreRemoved() async throws {
        let hub = Broadcaster<Int>(bufferingPolicy: .unbounded)
        let stream = hub.stream()
        let listener = Task {
            for await _ in stream {}
        }
        #expect(hub.subscriberCount == 1)
        listener.cancel()
        try await eventually("listener removed") { hub.subscriberCount == 0 }
    }
}

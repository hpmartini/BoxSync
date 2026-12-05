import Foundation
import Testing
@testable import BoxSyncCore

/// The full refresh must never run twice at once: overlapping runs queue their listings ahead of the folder the user opens.
struct SingleRunTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock(); private var t = Date(timeIntervalSince1970: 0)
        var now: Date { lock.withLock { t } }
        func advance(_ s: TimeInterval) { lock.withLock { t += s } }
    }

    /// Holds the running job until the test opens it; counts how often a job body started.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Void, Never>?
        private var opened = false
        private var count = 0
        var runs: Int { lock.withLock { count } }
        func enter() async {
            await withCheckedContinuation { c in
                lock.withLock { count += 1; if opened { c.resume() } else { waiting = c } }
            }
        }
        func open() { lock.withLock { opened = true; waiting?.resume(); waiting = nil } }
    }

    @Test func oneRunAtATime() async throws {
        let clock = Clock()
        let job = SingleRun(minInterval: 20, now: { clock.now })
        let gate = Gate()

        let first = try #require(job.start { await gate.enter() })
        // Change enumerations keep coming while the run lists (the system times them out after 30 s).
        for _ in 0..<5 {
            clock.advance(30)
            #expect(job.start { await gate.enter() } == nil)
            #expect(job.start(force: true) { await gate.enter() } == nil)
        }
        gate.open()
        await first.value
        #expect(gate.runs == 1)
    }

    @Test func intervalCountsFromTheEndOfTheLastRun() async throws {
        let clock = Clock()
        let job = SingleRun(minInterval: 20, now: { clock.now })
        let run = try #require(job.start { clock.advance(100) })   // a run that takes longer than the interval
        await run.value
        #expect(job.start {} == nil)
        clock.advance(19)
        #expect(job.start {} == nil)
        clock.advance(2)
        #expect(job.start {} != nil)
    }
}

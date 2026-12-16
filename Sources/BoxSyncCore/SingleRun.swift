import Foundation
import os

/// Runs a background job at most once at a time, and not again until `minInterval` after the last run ended.
/// Callers never wait for the job: a call while it runs, or too soon after, is dropped.
///
/// The full refresh uses this. It lists every folder macOS has seen (over a thousand on a real Box), which takes far
/// longer than the 30 s the system gives a change enumeration. Started from there, each timed-out call left its
/// refresh running (listings can't be cancelled) and the next call started another one; their listings queued on the
/// one listing channel ahead of the folder the user opened.
public final class SingleRun: @unchecked Sendable {
    private let mutex = NSLock()
    private var running = false
    private var lastEnd = Date.distantPast
    private let minInterval: TimeInterval
    private let now: @Sendable () -> Date

    public init(minInterval: TimeInterval, now: @escaping @Sendable () -> Date = { Date() }) {
        self.minInterval = minInterval; self.now = now
    }

    /// Starts `body` in a new task unless a run is in progress or ended less than `minInterval` ago (ignored with
    /// `force`). Returns the run, nil when none started.
    @discardableResult
    public func start(force: Bool = false, _ body: @escaping @Sendable () async -> Void) -> Task<Void, Never>? {
        let claimed = mutex.withLock {
            guard !running, force || now().timeIntervalSince(lastEnd) >= minInterval else { return false }
            running = true
            return true
        }
        guard claimed else { return nil }
        return Task {
            await body()
            mutex.withLock { running = false; lastEnd = now() }
        }
    }
}

/// Timing of Box listings and refreshes, for `log show --predicate 'subsystem == "de.martini-labs.BoxSync"'`.
public let listingLog = Logger(subsystem: "de.martini-labs.BoxSync", category: "listing")

import Foundation

// Tells when a link has died without a word: a router that restarts, a hub
// that loses its power. Its socket looks open for many minutes after.

/// How long a link may be quiet before it is pinged, and how long the hub then
/// has to send anything at all; the Python SDK's times.
struct PingTimes: Sendable {
    var quiet: TimeInterval = 20
    var answer: TimeInterval = 10
}

/// When a connection was last heard from, on the monotonic clock.
final class Hearing: @unchecked Sendable {
    private let lock = NSLock()
    private let now: @Sendable () -> TimeInterval
    private var last: TimeInterval
    /// How often something came in. An answer can come within the tick of the
    /// clock its ping went out in, so the times do not tell the two apart.
    private var count = 0
    private var busy = false, unsent = false

    init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        last = now()
    }

    /// Something came in: a frame, or the answer to a ping.
    func heard() { lock.locked { last = now(); count += 1 } }
    /// The reader has a frame in hand, and an application's handler can keep it
    /// there. Nobody can call the hub silent until the reader `listens` again:
    /// what it sends waits behind that frame.
    func reads() { lock.locked { busy = true } }
    func listens() { lock.locked { busy = false; last = now(); count += 1 } }

    /// Returns once nothing came in for `times.quiet`, nor for `times.answer`
    /// after a ping; throws when its task is cancelled.
    ///
    /// The answer gets its time in short waits. One that lasted much longer
    /// than asked was held up: the program or the whole computer stood still,
    /// and what the hub sent meanwhile may still be unread. The hub is then
    /// pinged again and has its whole time again.
    func waitForSilence(_ times: PingTimes, ping: (_ done: @escaping @Sendable (Error?) -> Void) -> Void) async throws {
        while true {
            let (quiet, before) = lock.locked { (busy ? 0 : now() - last, count) }
            if quiet < times.quiet {
                try await Self.sleep(times.quiet - quiet)
                continue
            }
            var waits = 0, sends = true
            while lock.locked({ !busy && count == before }) {
                guard waits < Self.waits else { return }
                if sends { ping { [weak self] in self?.pinged($0) } }
                let began = now(), wait = times.answer / Double(Self.waits)
                try await Self.sleep(wait)
                let heldUp = now() - began > wait + Self.margin
                waits = heldUp ? 0 : waits + 1
                sends = lock.locked { defer { unsent = false }; return unsent } || heldUp
            }
        }
    }

    /// A ping that could not be sent is no answer, and is sent again.
    private func pinged(_ error: Error?) {
        if error == nil { heard() } else { lock.locked { unsent = true } }
    }

    private static let waits = 10, margin: TimeInterval = 0.5
    private static func sleep(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

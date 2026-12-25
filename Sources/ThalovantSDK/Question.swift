import Foundation

// How long one question waits for a hub link that dropped.
//
// A question asked while the link is down, or whose link goes before the first
// byte of it is written, waits for the link and is then sent. Once any of it
// has been handed to the socket it is never sent again: nothing says whether
// the hub has it, and a second copy would turn a light off twice or set two
// timers. The numbers are the Python SDK's (`thalovant/_question.py`).

/// Whether `error` is a link that may come back. A refusal, or another key, is not.
func questionWorthWaitingFor(_ error: Error) -> Bool {
    if let error = error as? ThalovantConnectionError { return error.kind == .other }
    if let error = error as? ThalovantTimeoutError { return error.kind == .other }
    return false
}

/// The clock every question deadline is on, in seconds.
func questionClock() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

/// The failure of a question whose link did not come back inside its window.
func questionNotBackInTime() -> ThalovantTimeoutError {
    ThalovantTimeoutError("The hub link was not back in time; the question was not sent.")
}

/// A session's question ran out of time before it was handed to the client.
struct QuestionHeldBack: Error {}

/// One question's wait, opened by its first failure.
struct QuestionWait: Sendable {
    /// From the first failure: after this, the question is not sent any more.
    static let window: TimeInterval = 6
    /// The pause before each new look for the link; the last one repeats.
    static let pauses: [TimeInterval] = [0.25, 0.5, 1, 1.5, 2]
    /// How long before the window ends the last look is made, so a link back
    /// late in the window is still used and there is time left to send.
    static let lastLook: TimeInterval = 0.25

    /// Nothing of the question is written at or after this.
    let sendBy: TimeInterval
    /// Whether the whole window is this wait's: only then does running out say
    /// anything about the link.
    let whole: Bool
    private var looks = 0

    /// A wait that opens at `now` and never outlasts the caller's `deadline`.
    init(deadline: TimeInterval, now: TimeInterval = questionClock()) {
        let end = now + Self.window
        self.sendBy = min(end, deadline)
        self.whole = end <= deadline
    }

    /// Seconds left to get the question out.
    func remaining(now: TimeInterval = questionClock()) -> TimeInterval {
        max(0, sendBy - now)
    }

    /// How long to wait before looking again, or nil once the window is spent.
    mutating func nextPause(now: TimeInterval = questionClock()) -> TimeInterval? {
        let latest = remaining(now: now) - Self.lastLook
        guard latest > 0.01 else { return nil }
        let pause = Self.pauses[min(looks, Self.pauses.count - 1)]
        looks += 1
        return min(pause, latest)
    }
}

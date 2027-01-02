import Foundation

// How long one question waits for a hub link that dropped.
//
// A question asked while the link is down, or whose link goes before the first
// byte of it is written, waits for the link and is then sent. Once any of it
// has been handed to the socket it is never sent again: nothing says whether
// the hub has it, and a second copy would turn a light off twice or set two
// timers. The numbers are the Python SDK's (`thalovant/_question.py`).

/// Whether `error` is a link that may come back. A refusal, another key, or a
/// `ws://` hub the SDK will not dial, is not.
func questionWorthWaitingFor(_ error: Error) -> Bool {
    if let error = error as? ThalovantConnectionError { return error.kind == .other && !error.cleartextRefused }
    if let error = error as? ThalovantTimeoutError { return error.kind == .other }
    return false
}

/// The clock every question deadline is on, in seconds.
func questionClock() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

/// The failure of a question whose timeout passed before it was written.
func questionNotSentInTime() -> ThalovantTimeoutError {
    ThalovantTimeoutError("The question's timeout passed before it could be sent; it was not sent.")
}

/// One question's time: its deadline, and the one window it may spend getting
/// its link back. A session hands this to its client, so neither starts again
/// there.
final class QuestionBudget: @unchecked Sendable {
    let deadline: TimeInterval
    private let lock = NSLock()
    private var wait: QuestionWait?
    private var place: SendPlace?
    private var held = false, ranOut = false, left = false

    init(deadline: TimeInterval) { self.deadline = deadline }

    /// The window, once the link has failed this question.
    var window: QuestionWait? { lock.locked { wait } }

    /// Nothing of the question is written at or after this: its window's end
    /// when one is open, else its deadline.
    var sendBy: TimeInterval { window?.sendBy ?? deadline }

    /// Whether a whole window was spent in vain: the link is gone, and the next
    /// question does not wait for it.
    var spentWindow: QuestionWait? { lock.locked { ranOut ? wait : nil } }

    /// Its time passed, or it was given up, before any of it was written; that
    /// says nothing against the link.
    var heldBack: Bool { lock.locked { held } }
    func holdBack() { lock.locked { held = true } }

    /// Why it is too late to write the question.
    func tooLate() -> Error {
        if sendBy < deadline {
            return ThalovantConnectionError("The link to the hub did not come back in time to send the question.")
        }
        return questionNotSentInTime()
    }

    /// What a question that stopped waiting for the link fails with: `error`,
    /// or that it is too late, once it is.
    func failure(after error: Error) -> Error { questionClock() < sendBy ? error : tooLate() }

    /// The pause before the next look for the link, opening the window on the
    /// first; nil once it is spent, which puts the link in doubt when the
    /// window was a whole one.
    func nextPause(doubting proof: LinkProof) -> TimeInterval? {
        let (pause, window) = lock.locked { () -> (TimeInterval?, QuestionWait) in
            var open = wait ?? QuestionWait(deadline: deadline)
            let pause = open.nextPause()
            wait = open
            ranOut = ranOut || (pause == nil && open.whole)
            return (pause, open)
        }
        if pause == nil { proof.spent(window) }
        return pause
    }

    /// A new place in line for the connection's writer, for one attempt at sending.
    /// `gated` when the transport asks the place before it writes. Throws when
    /// the caller has stopped waiting.
    func standInLine(gated: Bool = false) throws -> SendPlace {
        let place = SendPlace(self, waiting: gated)
        try lock.locked {
            if left { throw CancellationError() }
            self.place = place
        }
        return place
    }

    /// That attempt wrote nothing, and the question has no place until the next.
    func stepOut() { lock.locked { place = nil } }

    /// The caller stopped waiting: a question still in line, or not in it yet,
    /// is never written, and its link is left alone.
    func leaveLine() {
        let place = lock.locked { () -> SendPlace? in
            left = true
            if self.place == nil { held = true }
            // The place holds this question: kept, neither would be freed.
            defer { self.place = nil }
            return self.place
        }
        place?.withdraw()
    }
}

/// Why a question in line for the writer was not written.
struct QuestionTooLate: Error { let reason: Error }

/// One question's place in line for the connection's writer. The time is asked
/// again when its turn comes, before the message is sealed: a sealed message
/// that is not sent would leave a hole in the session's nonces.
final class SendPlace: @unchecked Sendable {
    /// The place of the question being sent here. Not an argument, so that a
    /// transport of the caller's own keeps its signatures.
    @TaskLocal static var current: SendPlace?

    private let question: QuestionBudget
    private let lock = NSLock()
    private var waiting: Bool, begun = false, withdrawn = false

    init(_ question: QuestionBudget, waiting: Bool = false) {
        self.question = question
        self.waiting = waiting
    }

    var left: TimeInterval { max(0, question.sendBy - questionClock()) }

    func wait() { lock.locked { waiting = true } }

    /// The question's turn, with nothing sealed yet. Throws when it may not be
    /// written any more.
    func admit() throws {
        let admitted = lock.locked { () -> Bool in
            begun = !withdrawn && questionClock() < question.sendBy
            return begun
        }
        if !admitted { throw late() }
    }

    /// Leaves the line, unless the writing has begun; says whether it did.
    @discardableResult func withdraw() -> Bool {
        lock.locked {
            guard waiting, !begun else { return false }
            withdrawn = true
            question.holdBack()
            return true
        }
    }

    func late() -> QuestionTooLate {
        withdraw()
        return QuestionTooLate(reason: question.tooLate())
    }
}

/// Whether a link has come up lately enough for a question to wait for the next one.
final class LinkProof: @unchecked Sendable {
    private let lock = NSLock()
    private var at: TimeInterval?

    var holds: Bool { lock.locked { at != nil } }
    func cameUp() { lock.locked { at = questionClock() } }

    /// A window ended in vain. Only a whole one says anything about the link,
    /// and a link that came up after it opened is newer proof, and stands.
    func spent(_ window: QuestionWait) {
        lock.locked {
            if window.whole, let at, at <= window.opened { self.at = nil }
        }
    }
}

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
    let opened: TimeInterval
    private var looks = 0

    /// A wait that opens at `now` and never outlasts the caller's `deadline`.
    init(deadline: TimeInterval, now: TimeInterval = questionClock()) {
        let end = now + Self.window
        self.opened = now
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

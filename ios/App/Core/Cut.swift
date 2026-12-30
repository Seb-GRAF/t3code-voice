import Foundation

/// The user cut the assistant. No event of the voice engine stops a voice: asked to stop, the voice
/// model says 1 to 3 s more, and it can start again later by itself. So the iPhone plays nothing
/// until the next answer starts. The numbers come from real calls (2026-12-30).
struct Cut {
    let time: Date
    /// Where the assistant's last word ends on the call's clock, in milliseconds.
    var lastWordEnd: Int
    /// The turn of the answer that was cut comes after the cut.
    var isTurnComing: Bool
    private var isTurnOver = false
    private var isAnswerDue = false

    init(time: Date, lastWordEnd: Int, isTurnComing: Bool) {
        (self.time, self.lastWordEnd, self.isTurnComing) = (time, lastWordEnd, isTurnComing)
    }

    /// Whether the next answer starts with this event.
    mutating func ends(with event: VoiceCallEvent, at now: Date) -> Bool {
        switch event {
        case .word(.user, _, _, _):
            isAnswerDue = true
        case .assistantLearns:
            // The companion gives nothing to say for 3 s after a cut. What comes sooner is its
            // request to stop.
            if now.timeIntervalSince(time) > 2.5 { isAnswerDue = true }
        case let .word(.assistant, _, start, end):
            defer { lastWordEnd = end }
            // Two words of an answer are 0.6 s apart at most, and two answers 0.6 s at least,
            // unless the turn ends between them.
            return isAnswerDue && (isTurnOver || start - lastWordEnd >= 600)
        case .transcript(.started(_, .assistant, _)):
            if !isTurnComing { return isAnswerDue }
            isTurnComing = false
        case .transcript(.done(_, .assistant, _)):
            // The end of an earlier answer comes before the turn of this one.
            isTurnOver = !isTurnComing
        default:
            break
        }
        return false
    }
}

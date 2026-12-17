import Foundation

public enum TalkGestureState: Equatable, Sendable {
    case idle
    case holding(startedAt: TimeInterval)
    case awaitingSecondTap(releasedAt: TimeInterval)
    case handsFree
}

public enum TalkGestureAction: Equatable, Sendable {
    case none
    case startRecording(handsFree: Bool)
    case lockHandsFree
    case stopAndTranscribe
    case cancelRecording
}

/// Pure, deterministic state machine for push-to-talk and double-tap hands-free dictation.
/// Ignores key chords (e.g. Fn+Delete) and recovers cleanly on Escape or sleep/lock.
public struct TalkGestureStateMachine: Sendable {
    public private(set) var state: TalkGestureState = .idle

    /// Maximum press duration (seconds) considered a "tap" rather than a hold.
    public let tapThreshold: TimeInterval
    /// Maximum gap (seconds) between first tap release and second tap press to lock hands-free.
    public let doubleTapWindow: TimeInterval

    private var chordCancelledDuringHold = false

    public init(
        tapThreshold: TimeInterval = 0.25,
        doubleTapWindow: TimeInterval = 0.35
    ) {
        self.tapThreshold = tapThreshold
        self.doubleTapWindow = doubleTapWindow
    }

    public mutating func handleTalkKeyDown(at timestamp: TimeInterval) -> TalkGestureAction {
        chordCancelledDuringHold = false

        switch state {
        case .idle:
            state = .holding(startedAt: timestamp)
            return .startRecording(handsFree: false)

        case .holding:
            // Key repeat while holding — ignore.
            return .none

        case .awaitingSecondTap(let releasedAt):
            if timestamp - releasedAt <= doubleTapWindow {
                state = .handsFree
                return .lockHandsFree
            } else {
                state = .holding(startedAt: timestamp)
                return .startRecording(handsFree: false)
            }

        case .handsFree:
            state = .idle
            return .stopAndTranscribe
        }
    }

    public mutating func handleTalkKeyUp(at timestamp: TimeInterval) -> TalkGestureAction {
        if chordCancelledDuringHold {
            chordCancelledDuringHold = false
            state = .idle
            return .none
        }

        switch state {
        case .holding(let startedAt):
            let heldDuration = timestamp - startedAt
            if heldDuration < tapThreshold {
                // Short tap: stay in awaitingSecondTap briefly; if no second tap arrives,
                // caller can cancel the short recording on timeout.
                state = .awaitingSecondTap(releasedAt: timestamp)
                return .none
            } else {
                state = .idle
                return .stopAndTranscribe
            }

        case .idle, .awaitingSecondTap, .handsFree:
            return .none
        }
    }

    /// Called when the double-tap window expires after a single short tap.
    public mutating func handleDoubleTapTimeout(at timestamp: TimeInterval) -> TalkGestureAction {
        guard case .awaitingSecondTap(let releasedAt) = state else {
            return .none
        }
        if timestamp - releasedAt >= doubleTapWindow {
            state = .idle
            return .cancelRecording
        }
        return .none
    }

    /// Called when another key is pressed while the talk key is held (e.g., Fn+Delete).
    public mutating func handleOtherKeyDown() -> TalkGestureAction {
        guard case .holding = state else {
            return .none
        }
        chordCancelledDuringHold = true
        state = .idle
        return .cancelRecording
    }

    /// Called when Escape is pressed to abort recording.
    public mutating func handleEscape() -> TalkGestureAction {
        chordCancelledDuringHold = false
        switch state {
        case .idle:
            return .none
        case .holding, .awaitingSecondTap, .handsFree:
            state = .idle
            return .cancelRecording
        }
    }

    /// Called on system sleep, screen lock, or tap timeout.
    public mutating func reset() -> TalkGestureAction {
        chordCancelledDuringHold = false
        let wasActive = state != .idle
        state = .idle
        return wasActive ? .cancelRecording : .none
    }
}

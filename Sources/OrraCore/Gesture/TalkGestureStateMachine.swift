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
    /// Expired awaiting-second-tap followed immediately by a new press: discard old buffer and start fresh.
    case restartRecording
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
                // Window expired before timer fired: discard the old tap recording and start a fresh hold.
                state = .holding(startedAt: timestamp)
                return .restartRecording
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
                // caller cancels the short recording on timeout.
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
        if timestamp - releasedAt + 1e-9 >= doubleTapWindow {
            state = .idle
            return .cancelRecording
        }
        return .none
    }

    /// Called when another key is pressed while the talk key is held (e.g., Fn+Delete).
    /// Typing while in `.handsFree` does NOT cancel recording.
    public mutating func handleOtherKeyDown() -> TalkGestureAction {
        switch state {
        case .holding:
            chordCancelledDuringHold = true
            state = .idle
            return .cancelRecording
        case .awaitingSecondTap:
            // User started typing immediately after a short tap -> cancel pending tap.
            state = .idle
            return .cancelRecording
        case .idle, .handsFree:
            return .none
        }
    }

    /// Enters hands-free state from an external/manual trigger (e.g., Menu Bar button)
    /// so Escape and sleep/lock cancel manual recordings consistently.
    public mutating func enterManualHandsFree() {
        chordCancelledDuringHold = false
        state = .handsFree
    }

    /// Called when the hands-free chord (e.g. Ctrl + Fn) is pressed.
    /// Starts hands-free directly from `.idle`, or locks an in-progress hold/tap into `.handsFree`.
    public mutating func handleHandsFreeChordDown() -> TalkGestureAction {
        chordCancelledDuringHold = false
        switch state {
        case .idle:
            state = .handsFree
            return .startRecording(handsFree: true)
        case .holding, .awaitingSecondTap:
            state = .handsFree
            return .lockHandsFree
        case .handsFree:
            return .none
        }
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

    /// Called on system sleep, screen lock, or tap disablement.
    public mutating func reset() -> TalkGestureAction {
        chordCancelledDuringHold = false
        let wasActive = state != .idle
        state = .idle
        return wasActive ? .cancelRecording : .none
    }
}

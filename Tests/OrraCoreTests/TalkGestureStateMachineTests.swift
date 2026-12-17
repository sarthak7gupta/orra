import Foundation
import OrraCore
import Testing

@Suite("TalkGestureStateMachine")
struct TalkGestureStateMachineTests {
    @Test("Hold past tap threshold starts and stops cleanly")
    func holdToTalk() {
        var sm = TalkGestureStateMachine(tapThreshold: 0.25, doubleTapWindow: 0.35)
        #expect(sm.handleTalkKeyDown(at: 1.0) == .startRecording(handsFree: false))
        #expect(sm.handleTalkKeyDown(at: 1.1) == .none)
        #expect(sm.handleTalkKeyUp(at: 1.6) == .stopAndTranscribe)
        #expect(sm.state == .idle)
    }

    @Test("Exact tapThreshold boundary stops and transcribes")
    func exactTapThresholdBoundary() {
        var sm = TalkGestureStateMachine(tapThreshold: 0.25, doubleTapWindow: 0.35)
        #expect(sm.handleTalkKeyDown(at: 1.00) == .startRecording(handsFree: false))
        #expect(sm.handleTalkKeyUp(at: 1.25) == .stopAndTranscribe)
        #expect(sm.state == .idle)
    }

    @Test("Double-tap locks hands-free at exact window boundary and single tap stops")
    func doubleTapHandsFree() {
        var sm = TalkGestureStateMachine(tapThreshold: 0.25, doubleTapWindow: 0.35)
        #expect(sm.handleTalkKeyDown(at: 1.00) == .startRecording(handsFree: false))
        #expect(sm.handleTalkKeyUp(at: 1.10) == .none)
        // Timeout before window elapses does nothing
        #expect(sm.handleDoubleTapTimeout(at: 1.30) == .none)
        #expect(sm.handleTalkKeyDown(at: 1.45) == .lockHandsFree)
        #expect(sm.state == .handsFree)
        #expect(sm.handleTalkKeyUp(at: 1.55) == .none)
        // Typing while in hands-free does NOT cancel recording
        #expect(sm.handleOtherKeyDown() == .none)
        #expect(sm.state == .handsFree)
        // Next tap stops and transcribes
        #expect(sm.handleTalkKeyDown(at: 4.00) == .stopAndTranscribe)
        #expect(sm.state == .idle)
    }

    @Test("Single short tap cancels when double-tap window expires")
    func singleTapTimeoutCancels() {
        var sm = TalkGestureStateMachine(tapThreshold: 0.25, doubleTapWindow: 0.35)
        #expect(sm.handleTalkKeyDown(at: 1.00) == .startRecording(handsFree: false))
        #expect(sm.handleTalkKeyUp(at: 1.08) == .none)
        #expect(sm.handleDoubleTapTimeout(at: 1.43) == .cancelRecording)
        #expect(sm.state == .idle)
    }

    @Test("Second tap after expired window emits restartRecording without orphaning")
    func expiredSecondTapRestarts() {
        var sm = TalkGestureStateMachine(tapThreshold: 0.25, doubleTapWindow: 0.35)
        #expect(sm.handleTalkKeyDown(at: 1.00) == .startRecording(handsFree: false))
        #expect(sm.handleTalkKeyUp(at: 1.10) == .none)
        #expect(sm.handleTalkKeyDown(at: 1.50) == .restartRecording)
        #expect(sm.state == .holding(startedAt: 1.50))
        #expect(sm.handleTalkKeyUp(at: 2.00) == .stopAndTranscribe)
        #expect(sm.state == .idle)
    }

    @Test("Chord key during hold cancels recording and ignores subsequent keyUp")
    func chordCancellation() {
        var sm = TalkGestureStateMachine()
        #expect(sm.handleTalkKeyDown(at: 2.0) == .startRecording(handsFree: false))
        #expect(sm.handleOtherKeyDown() == .cancelRecording)
        #expect(sm.handleTalkKeyUp(at: 2.5) == .none)
        // Next cycle is completely clean (no stale chord flag)
        #expect(sm.handleTalkKeyDown(at: 3.0) == .startRecording(handsFree: false))
        #expect(sm.handleTalkKeyUp(at: 3.5) == .stopAndTranscribe)
        #expect(sm.state == .idle)
    }

    @Test("Other key during awaitingSecondTap cancels pending tap")
    func otherKeyDuringAwaitingSecondTap() {
        var sm = TalkGestureStateMachine()
        _ = sm.handleTalkKeyDown(at: 1.0)
        _ = sm.handleTalkKeyUp(at: 1.05)
        #expect(sm.handleOtherKeyDown() == .cancelRecording)
        #expect(sm.state == .idle)
    }

    @Test("Escape cancels in holding, awaitingSecondTap, handsFree, and manual hands-free")
    func escapeAllStates() {
        var sm = TalkGestureStateMachine()
        #expect(sm.handleEscape() == .none)

        _ = sm.handleTalkKeyDown(at: 1.0)
        #expect(sm.handleEscape() == .cancelRecording)
        #expect(sm.state == .idle)

        _ = sm.handleTalkKeyDown(at: 2.0)
        _ = sm.handleTalkKeyUp(at: 2.05)
        #expect(sm.handleEscape() == .cancelRecording)
        #expect(sm.state == .idle)

        sm.enterManualHandsFree()
        #expect(sm.state == .handsFree)
        #expect(sm.handleEscape() == .cancelRecording)
        #expect(sm.state == .idle)
    }

    @Test("Reset cancels active recording on sleep/lock")
    func resetOnSleep() {
        var sm = TalkGestureStateMachine()
        #expect(sm.reset() == .none)
        _ = sm.handleTalkKeyDown(at: 1.0)
        #expect(sm.reset() == .cancelRecording)
        #expect(sm.state == .idle)
    }

    @Test("Ctrl+Fn chord from idle starts hands-free and single Fn tap stops")
    func handsFreeChordFromIdle() {
        var sm = TalkGestureStateMachine()
        #expect(sm.handleHandsFreeChordDown() == .startRecording(handsFree: true))
        #expect(sm.state == .handsFree)
        // Releasing Fn after the chord does not stop hands-free
        #expect(sm.handleTalkKeyUp(at: 1.1) == .none)
        // Repeated chord while already in hands-free is ignored
        #expect(sm.handleHandsFreeChordDown() == .none)
        #expect(sm.state == .handsFree)
        // Single Fn press stops and transcribes
        #expect(sm.handleTalkKeyDown(at: 3.0) == .stopAndTranscribe)
        #expect(sm.state == .idle)
    }

    @Test("Fn-then-Ctrl chord during hold locks hands-free")
    func handsFreeChordFromHold() {
        var sm = TalkGestureStateMachine()
        #expect(sm.handleTalkKeyDown(at: 1.0) == .startRecording(handsFree: false))
        #expect(sm.handleHandsFreeChordDown() == .lockHandsFree)
        #expect(sm.state == .handsFree)
        #expect(sm.handleTalkKeyUp(at: 1.1) == .none)
        #expect(sm.handleEscape() == .cancelRecording)
        #expect(sm.state == .idle)
    }
}

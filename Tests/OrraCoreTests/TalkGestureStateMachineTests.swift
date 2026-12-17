import Foundation
import OrraCore
import Testing

@Suite("TalkGestureStateMachine")
struct TalkGestureStateMachineTests {
    @Test("Hold past tap threshold starts and stops cleanly")
    func holdToTalk() {
        var sm = TalkGestureStateMachine(tapThreshold: 0.25, doubleTapWindow: 0.35)
        #expect(sm.handleTalkKeyDown(at: 1.0) == .startRecording(handsFree: false))
        // Repeated keyDown while holding is ignored
        #expect(sm.handleTalkKeyDown(at: 1.1) == .none)
        #expect(sm.handleTalkKeyUp(at: 1.6) == .stopAndTranscribe)
        #expect(sm.state == .idle)
    }

    @Test("Double-tap locks hands-free and single tap stops")
    func doubleTapHandsFree() {
        var sm = TalkGestureStateMachine(tapThreshold: 0.25, doubleTapWindow: 0.35)
        #expect(sm.handleTalkKeyDown(at: 1.00) == .startRecording(handsFree: false))
        #expect(sm.handleTalkKeyUp(at: 1.10) == .none)
        #expect(sm.handleTalkKeyDown(at: 1.25) == .lockHandsFree)
        #expect(sm.state == .handsFree)
        // Release of second tap does not stop hands-free
        #expect(sm.handleTalkKeyUp(at: 1.35) == .none)
        // Next tap stops and transcribes
        #expect(sm.handleTalkKeyDown(at: 4.00) == .stopAndTranscribe)
        #expect(sm.state == .idle)
    }

    @Test("Single short tap cancels when double-tap window expires")
    func singleTapTimeoutCancels() {
        var sm = TalkGestureStateMachine(tapThreshold: 0.25, doubleTapWindow: 0.35)
        #expect(sm.handleTalkKeyDown(at: 1.00) == .startRecording(handsFree: false))
        #expect(sm.handleTalkKeyUp(at: 1.08) == .none)
        #expect(sm.handleDoubleTapTimeout(at: 1.50) == .cancelRecording)
        #expect(sm.state == .idle)
    }

    @Test("Chord key during hold cancels recording and ignores subsequent keyUp")
    func chordCancellation() {
        var sm = TalkGestureStateMachine()
        #expect(sm.handleTalkKeyDown(at: 2.0) == .startRecording(handsFree: false))
        #expect(sm.handleOtherKeyDown() == .cancelRecording)
        #expect(sm.handleTalkKeyUp(at: 2.5) == .none)
        #expect(sm.state == .idle)
    }

    @Test("Escape cancels active hands-free recording")
    func escapeCancelsHandsFree() {
        var sm = TalkGestureStateMachine()
        _ = sm.handleTalkKeyDown(at: 1.0)
        _ = sm.handleTalkKeyUp(at: 1.05)
        #expect(sm.handleTalkKeyDown(at: 1.15) == .lockHandsFree)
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
}

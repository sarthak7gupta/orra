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

    @Test("Short tap below threshold cancels immediately without entering double-tap")
    func shortTapCancelsImmediately() {
        var sm = TalkGestureStateMachine(tapThreshold: 0.25)
        #expect(sm.handleTalkKeyDown(at: 1.00) == .startRecording(handsFree: false))
        #expect(sm.handleTalkKeyUp(at: 1.08) == .cancelRecording)
        #expect(sm.state == .idle)
        // A second tap starts a fresh hold cleanly instead of locking hands-free
        #expect(sm.handleTalkKeyDown(at: 1.20) == .startRecording(handsFree: false))
        #expect(sm.handleTalkKeyUp(at: 1.60) == .stopAndTranscribe)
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

    @Test("Escape cancels in holding, handsFree, and manual hands-free")
    func escapeAllStates() {
        var sm = TalkGestureStateMachine()
        #expect(sm.handleEscape() == .none)

        _ = sm.handleTalkKeyDown(at: 1.0)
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

    @Test("Control locks a long hold and the next Fn tap transcribes exactly once")
    func lockMidDictation() {
        var sm = TalkGestureStateMachine()
        #expect(sm.handleTalkKeyDown(at: 1) == .startRecording(handsFree: false))
        #expect(sm.handleHandsFreeChordDown() == .lockHandsFree)
        #expect(sm.handleTalkKeyUp(at: 15) == .none)
        #expect(sm.state == .handsFree)
        #expect(sm.handleTalkKeyDown(at: 45) == .stopAndTranscribe)
        #expect(sm.handleTalkKeyUp(at: 45.1) == .none)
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

import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import OrraCore

private extension TalkTriggerKey {
    var keyCode: Int64 {
        switch self {
        case .fnGlobe: return Int64(kVK_Function)
        case .rightOption: return Int64(kVK_RightOption)
        case .rightCommand: return Int64(kVK_RightCommand)
        }
    }

    /// Checks device-specific modifier bits for Right Option / Right Command so holding
    /// Left ⌘/⌥ while tapping Right ⌘/⌥ never gets stuck.
    func isPressed(in flags: CGEventFlags) -> Bool {
        switch self {
        case .fnGlobe:
            return flags.contains(.maskSecondaryFn)
        case .rightOption:
            // NX_DEVICERALTKEYMASK = 0x00000040
            return (flags.rawValue & UInt64(NX_DEVICERALTKEYMASK)) != 0
        case .rightCommand:
            // NX_DEVICERCMDKEYMASK = 0x00000010
            return (flags.rawValue & UInt64(NX_DEVICERCMDKEYMASK)) != 0
        }
    }
}

/// Event-driven global hotkey monitor backed by CGEventTap (zero polling).
/// Uses an active tap (`.defaultTap`) when permitted so Escape is consumed while cancelling
/// an active recording instead of closing modals in the frontmost app.
@MainActor
public final class GlobalHotkeyMonitor {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private(set) var isActiveTap = false
    private var stateMachine = TalkGestureStateMachine(tapThreshold: 0.32, doubleTapWindow: 0.45)
    private var triggerKey: TalkTriggerKey = .fnGlobe
    private var isTriggerDown = false
    private var isControlDown = false
    private var doubleTapTimer: DispatchWorkItem?

    public var onAction: ((TalkGestureAction) -> Void)?
    /// Optional hook for Tab-autocomplete keystroke handling (only called when `isActiveTap == true` and not dictating).
    /// Returns `true` to consume the keystroke (e.g., Tab to accept or Esc to dismiss ghost text).
    public var onTypingEvent: ((TypingKeyEvent) -> Bool)?
    /// Called on global mouse-down or scroll events so stale ghost suggestions dismiss immediately.
    public var onPointerEvent: (() -> Void)?

    public init(triggerKey: TalkTriggerKey = .fnGlobe) {
        self.triggerKey = triggerKey
    }

    public static func hasInputMonitoringAccess() -> Bool {
        CGPreflightListenEventAccess()
    }

    @discardableResult
    public static func requestInputMonitoringAccess() -> Bool {
        CGRequestListenEventAccess()
    }

    public func setTriggerKey(_ key: TalkTriggerKey) {
        guard key != triggerKey else { return }
        triggerKey = key
        resetState()
    }

    public func enterManualHandsFree() {
        doubleTapTimer?.cancel()
        doubleTapTimer = nil
        stateMachine.enterManualHandsFree()
    }

    public func resetState() {
        doubleTapTimer?.cancel()
        doubleTapTimer = nil
        isTriggerDown = false
        isControlDown = false
        let action = stateMachine.reset()
        if action != .none {
            onAction?(action)
        }
    }

    /// Silently resets gesture state without emitting `.cancelRecording` (used when AppController
    /// rejects a start or already cancelled).
    public func syncIdle() {
        doubleTapTimer?.cancel()
        doubleTapTimer = nil
        isTriggerDown = false
        isControlDown = false
        _ = stateMachine.reset()
    }

    // macOS can return a non-nil port with keyboard events removed from the mask.
    private func receivesKeyboardEvents(_ tap: CFMachPort) -> Bool {
        guard CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) else { return false }
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return false }
        var taps = Array(repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &taps, &count) == .success else { return false }
        let keyboard = CGEventMask(1) << CGEventType.flagsChanged.rawValue |
                       CGEventMask(1) << CGEventType.keyDown.rawValue
        return taps.contains {
            $0.tappingProcess == getpid() && $0.enabled && $0.eventsOfInterest & keyboard == keyboard
        }
    }

    @discardableResult
    public func start() -> Bool {
        guard Self.hasInputMonitoringAccess() || AXIsProcessTrusted() else {
            stop()
            return false
        }
        // If we previously fell back to listenOnly and Accessibility is now granted, upgrade to defaultTap.
        if let eventTap {
            if !receivesKeyboardEvents(eventTap) || (!isActiveTap && AXIsProcessTrusted()) {
                stop()
            } else {
                return true
            }
        }

        let eventMask =
            (CGEventMask(1) << CGEventType.flagsChanged.rawValue) |
            (CGEventMask(1) << CGEventType.keyDown.rawValue) |
            (CGEventMask(1) << CGEventType.leftMouseDown.rawValue) |
            (CGEventMask(1) << CGEventType.rightMouseDown.rawValue) |
            (CGEventMask(1) << CGEventType.scrollWheel.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo -> Unmanaged<CGEvent>? in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
            let shouldConsume = MainActor.assumeIsolated {
                monitor.handleEvent(type: type, event: event)
            }
            return shouldConsume ? nil : Unmanaged.passUnretained(event)
        }

        // Prefer `.defaultTap` so Escape can be swallowed when cancelling an active recording;
        // fall back to `.listenOnly` if only Input Monitoring (not Accessibility) is granted.
        let tap: CFMachPort
        if let activeTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: callback,
            userInfo: selfPtr
        ) {
            tap = activeTap
            isActiveTap = true
        } else if let listenTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: callback,
            userInfo: selfPtr
        ) {
            tap = listenTap
            isActiveTap = false
        } else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        guard receivesKeyboardEvents(tap) else {
            stop()
            return false
        }
        return true
    }

    public func stop() {
        doubleTapTimer?.cancel()
        doubleTapTimer = nil

        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
        isActiveTap = false
        isTriggerDown = false
        isControlDown = false
    }

    /// Returns `true` if the event should be swallowed (only effective when `isActiveTap == true`).
    private func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Reset held-key and gesture state so a missed release can never stick the mic on.
            resetState()
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        }

        // Use hardware HID event timestamp (nanoseconds since boot) when available so main-thread
        // audio startup latency never inflates tap duration or breaks double-tap Fn hands-free.
        let rawNanos = event.timestamp
        let eventTime: TimeInterval = rawNanos > 0
            ? Double(rawNanos) / 1_000_000_000.0
            : ProcessInfo.processInfo.systemUptime

        if type == .leftMouseDown || type == .rightMouseDown || type == .scrollWheel {
            if let onPointerEvent {
                DispatchQueue.main.async { onPointerEvent() }
            }
            return false
        }

        if type == .flagsChanged {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

            if keyCode == Int64(kVK_Control) || keyCode == Int64(kVK_RightControl) {
                let controlPressed = event.flags.contains(.maskControl)
                let wasControlDown = isControlDown
                isControlDown = controlPressed
                if controlPressed && !wasControlDown && isTriggerDown && stateMachine.state != .handsFree {
                    doubleTapTimer?.cancel()
                    doubleTapTimer = nil
                    let action = stateMachine.handleHandsFreeChordDown()
                    if action != .none {
                        emitActionAsync(action)
                    }
                }
                return false
            }

            guard keyCode == triggerKey.keyCode else { return false }

            let isPressed = triggerKey.isPressed(in: event.flags)
            guard isPressed != isTriggerDown else { return false }
            isTriggerDown = isPressed
            isControlDown = event.flags.contains(.maskControl)

            doubleTapTimer?.cancel()
            doubleTapTimer = nil

            let action: TalkGestureAction
            if isPressed {
                if event.flags.contains(.maskControl) && stateMachine.state != .handsFree {
                    action = stateMachine.handleHandsFreeChordDown()
                } else {
                    action = stateMachine.handleTalkKeyDown(at: eventTime)
                }
            } else {
                action = stateMachine.handleTalkKeyUp(at: eventTime)
                if case .awaitingSecondTap(let releasedAt) = stateMachine.state {
                    scheduleDoubleTapTimeout(releasedAt: releasedAt)
                }
            }

            if action != .none {
                emitActionAsync(action)
            }
            return false
        } else if type == .keyDown {
            // Ignore synthetic keystrokes posted by Orra itself (paste, auto-correct backspace/replace).
            if event.getIntegerValueField(.eventSourceUserData) == AccessibilityBridge.syntheticEventTag {
                return false
            }
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let chars = Self.unicodeString(from: event)
            if keyCode == Int64(kVK_Escape) {
                let wasActive = stateMachine.state != .idle
                doubleTapTimer?.cancel()
                let action = stateMachine.handleEscape()
                if action != .none {
                    emitActionAsync(action)
                }
                if wasActive {
                    // Consume Escape while Orra had an active recording.
                    return isActiveTap
                }
                // Only let autocomplete handle Escape when tap can actively consume events.
                if isActiveTap, let onTypingEvent, onTypingEvent(TypingKeyEvent(keyCode: keyCode, flags: event.flags, characters: chars)) {
                    return true
                }
                return false
            } else if isTriggerDown || stateMachine.state != .idle {
                let action = stateMachine.handleOtherKeyDown()
                if action != .none {
                    doubleTapTimer?.cancel()
                    emitActionAsync(action)
                }
            } else if isActiveTap, let onTypingEvent {
                if onTypingEvent(TypingKeyEvent(keyCode: keyCode, flags: event.flags, characters: chars)) {
                    return true
                }
            }
        }
        return false
    }

    /// Dispatches actions asynchronously so mic startup or AX reads never block the CGEventTap callback.
    private func emitActionAsync(_ action: TalkGestureAction) {
        DispatchQueue.main.async { [weak self] in
            self?.onAction?(action)
        }
    }

    private func scheduleDoubleTapTimeout(releasedAt: TimeInterval) {
        let delay = stateMachine.doubleTapWindow + 0.02
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let action = self.stateMachine.handleDoubleTapTimeout(at: releasedAt + delay)
            if action != .none {
                self.onAction?(action)
            }
        }
        doubleTapTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private static func unicodeString(from event: CGEvent) -> String {
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length, unicodeString: &buffer)
        guard length > 0 else { return "" }
        return String(utf16CodeUnits: buffer, count: length)
    }
}

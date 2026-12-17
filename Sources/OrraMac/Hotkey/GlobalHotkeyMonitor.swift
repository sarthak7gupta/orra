import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import OrraCore

public enum TalkTriggerKey: String, CaseIterable, Codable, Sendable, Identifiable {
    case fnGlobe
    case rightOption
    case rightCommand

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fnGlobe: return "Fn / Globe"
        case .rightOption: return "Right Option (⌥)"
        case .rightCommand: return "Right Command (⌘)"
        }
    }

    var keyCode: Int64 {
        switch self {
        case .fnGlobe: return Int64(kVK_Function)
        case .rightOption: return Int64(kVK_RightOption)
        case .rightCommand: return Int64(kVK_RightCommand)
        }
    }

    var flagMask: CGEventFlags {
        switch self {
        case .fnGlobe: return .maskSecondaryFn
        case .rightOption: return .maskAlternate
        case .rightCommand: return .maskCommand
        }
    }
}

/// Event-driven global hotkey monitor backed by CGEventTap (zero polling).
/// Handles hold-to-talk, double-tap hands-free lock, chord cancellation (e.g. Fn+Delete),
/// Escape cancellation, and sleep/screen-lock resets.
public final class GlobalHotkeyMonitor: @unchecked Sendable {
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var stateMachine = TalkGestureStateMachine()
    private var triggerKey: TalkTriggerKey = .fnGlobe
    private var isTriggerDown = false
    private var doubleTapTimer: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    public var onAction: (@Sendable (TalkGestureAction) -> Void)?

    public init(triggerKey: TalkTriggerKey = .fnGlobe) {
        self.triggerKey = triggerKey
    }

    deinit {
        stop()
    }

    public func setTriggerKey(_ key: TalkTriggerKey) {
        triggerKey = key
        isTriggerDown = false
        let action = stateMachine.reset()
        if action != .none {
            onAction?(action)
        }
    }

    @discardableResult
    public func start() -> Bool {
        if eventTap != nil { return true }

        let eventMask =
            (CGEventMask(1) << CGEventType.flagsChanged.rawValue) |
            (CGEventMask(1) << CGEventType.keyDown.rawValue)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                monitor.handleEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: selfPtr
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        installSystemObservers()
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
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        observers.removeAll()
        isTriggerDown = false
    }

    private func installSystemObservers() {
        let sleepObs = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.resetState()
        }
        let lockObs = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.resetState()
        }
        observers = [sleepObs, lockObs]
    }

    private func resetState() {
        doubleTapTimer?.cancel()
        doubleTapTimer = nil
        isTriggerDown = false
        let action = stateMachine.reset()
        if action != .none {
            onAction?(action)
        }
    }

    private func handleEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return
        }

        let now = ProcessInfo.processInfo.systemUptime

        if type == .flagsChanged {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard keyCode == triggerKey.keyCode else { return }

            let isPressed = event.flags.contains(triggerKey.flagMask)
            guard isPressed != isTriggerDown else { return }
            isTriggerDown = isPressed

            doubleTapTimer?.cancel()
            doubleTapTimer = nil

            let action: TalkGestureAction
            if isPressed {
                action = stateMachine.handleTalkKeyDown(at: now)
            } else {
                action = stateMachine.handleTalkKeyUp(at: now)
                if case .awaitingSecondTap = stateMachine.state {
                    scheduleDoubleTapTimeout()
                }
            }

            if action != .none {
                onAction?(action)
            }
        } else if type == .keyDown {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            if keyCode == Int64(kVK_Escape) {
                doubleTapTimer?.cancel()
                let action = stateMachine.handleEscape()
                if action != .none {
                    onAction?(action)
                }
            } else if isTriggerDown {
                // Another key pressed while talk key is held (e.g. Fn+Delete) -> cancel chord.
                doubleTapTimer?.cancel()
                let action = stateMachine.handleOtherKeyDown()
                if action != .none {
                    onAction?(action)
                }
            }
        }
    }

    private func scheduleDoubleTapTimeout() {
        let delay = stateMachine.doubleTapWindow + 0.02
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let action = self.stateMachine.handleDoubleTapTimeout(at: now)
            if action != .none {
                self.onAction?(action)
            }
        }
        doubleTapTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

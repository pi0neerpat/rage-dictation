import Foundation

public enum HotkeyAction: Equatable {
    case none
    case startRecording(handsFree: Bool)
    case stopRecording
    case cancelQuickTap
}

public struct HotkeyDecision: Equatable {
    public let action: HotkeyAction
    public let consumeEvent: Bool

    public init(action: HotkeyAction, consumeEvent: Bool) {
        self.action = action
        self.consumeEvent = consumeEvent
    }
}

public struct HotkeyStateMachine {
    public let maxTapDuration: TimeInterval
    public let doubleTapWindow: TimeInterval

    private enum State: Equatable {
        case idle
        case pttDown(downTime: TimeInterval)
        case chordIgnored
        case handsFreeEntering
        case handsFree
        case handsFreeStopCandidate
        case handsFreeChord
    }

    private var state: State = .idle
    private var lastQuickTapUpTime: TimeInterval?
    private var suppressingCurrentRelease = false

    public var isAwaitingRelease: Bool {
        switch state {
        case .pttDown, .chordIgnored, .handsFreeEntering, .handsFreeStopCandidate, .handsFreeChord:
            return true
        case .idle, .handsFree:
            return false
        }
    }

    public var isHoldingPTT: Bool {
        if case .pttDown = state { return true }
        return false
    }

    public func shouldReconcileRelease(for binding: HotkeyBinding, rawModifierFlags: UInt64, at now: TimeInterval) -> Bool {
        guard case .pttDown(let downTime) = state, now - downTime >= 0.15,
              case .preset(let preset) = binding else { return false }
        return !preset.isPressed(in: rawModifierFlags)
    }

    public var isHandsFree: Bool {
        switch state {
        case .handsFreeEntering, .handsFree, .handsFreeStopCandidate, .handsFreeChord:
            return true
        case .idle, .pttDown, .chordIgnored:
            return false
        }
    }

    public init(maxTapDuration: TimeInterval = 0.30, doubleTapWindow: TimeInterval = 0.40) {
        self.maxTapDuration = maxTapDuration
        self.doubleTapWindow = doubleTapWindow
    }

    public mutating func rightCommandDown(at now: TimeInterval) -> HotkeyAction {
        rightCommandDownDecision(at: now).action
    }

    public mutating func rightCommandUp(at now: TimeInterval) -> HotkeyAction {
        rightCommandUpDecision(at: now).action
    }

    public mutating func otherKeyOrModifierPressed(at time: TimeInterval) -> HotkeyAction {
        otherKeyOrModifierPressedDecision(at: time).action
    }

    public mutating func rightCommandDownDecision(at now: TimeInterval) -> HotkeyDecision {
        hotkeyDownDecision(at: now, consumePress: false)
    }

    public mutating func rightCommandUpDecision(at now: TimeInterval) -> HotkeyDecision {
        hotkeyUpDecision(at: now)
    }

    public mutating func hotkeyDownDecision(at now: TimeInterval, consumePress: Bool = false) -> HotkeyDecision {
        switch state {
        case .idle:
            if let lastUp = lastQuickTapUpTime, now - lastUp <= doubleTapWindow {
                lastQuickTapUpTime = nil
                state = .handsFreeEntering
                suppressingCurrentRelease = true
                return HotkeyDecision(action: .startRecording(handsFree: true), consumeEvent: true)
            }
            lastQuickTapUpTime = nil
            state = .pttDown(downTime: now)
            suppressingCurrentRelease = consumePress
            return HotkeyDecision(action: .startRecording(handsFree: false), consumeEvent: consumePress)
        case .handsFree:
            state = .handsFreeStopCandidate
            suppressingCurrentRelease = true
            return HotkeyDecision(action: .none, consumeEvent: true)
        case .pttDown, .chordIgnored, .handsFreeEntering, .handsFreeStopCandidate, .handsFreeChord:
            return HotkeyDecision(action: .none, consumeEvent: suppressingCurrentRelease)
        }
    }

    public mutating func hotkeyUpDecision(at now: TimeInterval) -> HotkeyDecision {
        let consume = suppressingCurrentRelease
        suppressingCurrentRelease = false
        switch state {
        case .pttDown(let downTime):
            state = .idle
            if now - downTime < maxTapDuration {
                lastQuickTapUpTime = now
                return HotkeyDecision(action: .cancelQuickTap, consumeEvent: consume)
            }
            lastQuickTapUpTime = nil
            return HotkeyDecision(action: .stopRecording, consumeEvent: consume)
        case .chordIgnored:
            state = .idle
            lastQuickTapUpTime = nil
            return HotkeyDecision(action: .none, consumeEvent: consume)
        case .handsFreeEntering:
            state = .handsFree
            return HotkeyDecision(action: .none, consumeEvent: consume)
        case .handsFreeStopCandidate:
            state = .idle
            lastQuickTapUpTime = nil
            return HotkeyDecision(action: .stopRecording, consumeEvent: consume)
        case .handsFreeChord:
            state = .handsFree
            return HotkeyDecision(action: .none, consumeEvent: consume)
        case .idle, .handsFree:
            return HotkeyDecision(action: .none, consumeEvent: consume)
        }
    }

    public mutating func otherKeyOrModifierPressedDecision(at time: TimeInterval) -> HotkeyDecision {
        switch state {
        case .idle:
            lastQuickTapUpTime = nil
            return HotkeyDecision(action: .none, consumeEvent: false)
        case .pttDown(let downTime):
            lastQuickTapUpTime = nil
            if time - downTime < maxTapDuration {
                state = .chordIgnored
                return HotkeyDecision(action: .cancelQuickTap, consumeEvent: false)
            }
            state = .idle
            return HotkeyDecision(action: .stopRecording, consumeEvent: false)
        case .handsFreeEntering:
            state = .handsFree
            return HotkeyDecision(action: .none, consumeEvent: false)
        case .handsFreeStopCandidate:
            state = .handsFreeChord
            return HotkeyDecision(action: .none, consumeEvent: false)
        case .chordIgnored, .handsFree, .handsFreeChord:
            return HotkeyDecision(action: .none, consumeEvent: false)
        }
    }

    public mutating func reset() {
        state = .idle
        lastQuickTapUpTime = nil
        suppressingCurrentRelease = false
    }
}

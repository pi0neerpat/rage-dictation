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
    public let doubleTapSuppressionWindow: TimeInterval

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
    private var suppressingRelease = false

    public var isHandsFree: Bool {
        switch state {
        case .handsFreeEntering, .handsFree, .handsFreeStopCandidate, .handsFreeChord:
            return true
        case .idle, .pttDown, .chordIgnored:
            return false
        }
    }

    public init(maxTapDuration: TimeInterval = 0.30, doubleTapWindow: TimeInterval = 0.40,
                doubleTapSuppressionWindow: TimeInterval = 0.75) {
        self.maxTapDuration = maxTapDuration
        self.doubleTapWindow = doubleTapWindow
        self.doubleTapSuppressionWindow = doubleTapSuppressionWindow
    }

    public mutating func rightCommandDown(at now: TimeInterval) -> HotkeyDecision {
        switch state {
        case .idle:
            let timeSinceLastTap = lastQuickTapUpTime.map { now - $0 } ?? .infinity
            lastQuickTapUpTime = nil
            if timeSinceLastTap <= doubleTapWindow {
                state = .handsFreeEntering
                suppressingRelease = true
                return HotkeyDecision(action: .startRecording(handsFree: true), consumeEvent: true)
            }
            state = .pttDown(downTime: now)
            suppressingRelease = timeSinceLastTap <= doubleTapSuppressionWindow
            return HotkeyDecision(action: .startRecording(handsFree: false), consumeEvent: suppressingRelease)
        case .handsFree:
            state = .handsFreeStopCandidate
            suppressingRelease = true
            return HotkeyDecision(action: .none, consumeEvent: true)
        case .pttDown, .chordIgnored, .handsFreeEntering, .handsFreeStopCandidate, .handsFreeChord:
            return HotkeyDecision(action: .none, consumeEvent: suppressingRelease)
        }
    }

    public mutating func rightCommandUp(at now: TimeInterval) -> HotkeyDecision {
        let consumeEvent = suppressingRelease
        suppressingRelease = false
        return HotkeyDecision(action: releaseAction(at: now), consumeEvent: consumeEvent)
    }

    private mutating func releaseAction(at now: TimeInterval) -> HotkeyAction {
        switch state {
        case .pttDown(let downTime):
            state = .idle
            if now - downTime < maxTapDuration {
                lastQuickTapUpTime = now
                return .cancelQuickTap
            }
            lastQuickTapUpTime = nil
            return .stopRecording
        case .chordIgnored:
            state = .idle
            lastQuickTapUpTime = nil
            return .none
        case .handsFreeEntering:
            state = .handsFree
            return .none
        case .handsFreeStopCandidate:
            state = .idle
            lastQuickTapUpTime = nil
            return .stopRecording
        case .handsFreeChord:
            state = .handsFree
            return .none
        case .idle, .handsFree:
            return .none
        }
    }

    public mutating func otherKeyOrModifierPressed(at time: TimeInterval) -> HotkeyDecision {
        suppressingRelease = false
        return HotkeyDecision(action: chordAction(at: time), consumeEvent: false)
    }

    private mutating func chordAction(at time: TimeInterval) -> HotkeyAction {
        switch state {
        case .idle:
            lastQuickTapUpTime = nil
            return .none
        case .pttDown(let downTime):
            lastQuickTapUpTime = nil
            if time - downTime < maxTapDuration {
                state = .chordIgnored
                return .cancelQuickTap
            }
            state = .idle
            return .stopRecording
        case .handsFreeEntering:
            state = .handsFree
            return .none
        case .handsFreeStopCandidate:
            state = .handsFreeChord
            return .none
        case .chordIgnored, .handsFree, .handsFreeChord:
            return .none
        }
    }

    public mutating func reset() {
        state = .idle
        lastQuickTapUpTime = nil
        suppressingRelease = false
    }
}

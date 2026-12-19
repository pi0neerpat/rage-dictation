import Foundation

public enum HotkeyAction: Equatable {
    case none
    case startRecording(handsFree: Bool)
    case stopRecording
    case cancelQuickTap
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
        switch state {
        case .idle:
            if let lastUp = lastQuickTapUpTime, now - lastUp <= doubleTapWindow {
                lastQuickTapUpTime = nil
                state = .handsFreeEntering
                return .startRecording(handsFree: true)
            }
            lastQuickTapUpTime = nil
            state = .pttDown(downTime: now)
            return .startRecording(handsFree: false)
        case .handsFree:
            state = .handsFreeStopCandidate
            return .none
        case .pttDown, .chordIgnored, .handsFreeEntering, .handsFreeStopCandidate, .handsFreeChord:
            return .none
        }
    }

    public mutating func rightCommandUp(at now: TimeInterval) -> HotkeyAction {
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

    public mutating func otherKeyOrModifierPressed(at time: TimeInterval) -> HotkeyAction {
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
    }
}

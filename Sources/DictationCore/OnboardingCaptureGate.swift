import Foundation

public enum OnboardingCaptureMode: Equatable, Sendable {
    case preview, practice
}

public enum OnboardingOutputRoute: Equatable, Sendable {
    case external, localOnly
}

public struct OnboardingCaptureGate: Equatable, Sendable {
    public static let cancelAllID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    public private(set) var sessionID: UUID?
    public private(set) var mode: OnboardingCaptureMode?
    public private(set) var activeTakeID: UInt64?
    public private(set) var hasCompletedPracticeTrialTake = false

    public init() {}

    public mutating func arm(id: UUID, mode: OnboardingCaptureMode) {
        sessionID = id
        self.mode = mode
        activeTakeID = nil
    }

    public mutating func beginTake(takeID: UInt64) -> Bool {
        guard sessionID != nil, activeTakeID == nil else { return false }
        activeTakeID = takeID
        return true
    }

    public func acceptsCommand(id: UUID, isCancel: Bool) -> Bool {
        guard let sessionID else { return false }
        if isCancel { return id == sessionID || id == Self.cancelAllID }
        return mode == .practice && id == sessionID
    }

    public func acceptsEvent(activeTakeID currentTakeID: UInt64, eventTakeID: UInt64) -> Bool {
        sessionID != nil && activeTakeID == currentTakeID && currentTakeID == eventTakeID
    }

    public func outputRoute(activeTakeID currentTakeID: UInt64, takeID: UInt64) -> OnboardingOutputRoute {
        acceptsEvent(activeTakeID: currentTakeID, eventTakeID: takeID) ? .localOnly : .external
    }

    public mutating func shouldRecordTrialCompletion(takeID: UInt64, transcript: String) -> Bool {
        guard mode == .practice, activeTakeID == takeID, !hasCompletedPracticeTrialTake,
              !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        hasCompletedPracticeTrialTake = true
        return true
    }

    public mutating func endTake(keepPracticeArmed: Bool) {
        if keepPracticeArmed && mode == .practice {
            activeTakeID = nil
        } else {
            clear()
        }
    }

    public mutating func clear() {
        sessionID = nil
        mode = nil
        activeTakeID = nil
    }
}

public struct OnboardingPracticeProgress: Equatable, Sendable {
    public enum PromptStage: Equatable, Sendable {
        case holdToTalk
        case handsFree
        case complete
    }

    public private(set) var completedHoldToTalk = false
    public private(set) var completedHandsFree = false

    public init() {}

    public var isComplete: Bool {
        completedHoldToTalk && completedHandsFree
    }

    public var promptStage: PromptStage {
        if !completedHoldToTalk { return .holdToTalk }
        if !completedHandsFree { return .handsFree }
        return .complete
    }

    public mutating func recordCompletedTake(handsFree: Bool, text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if handsFree {
            completedHandsFree = true
        } else {
            completedHoldToTalk = true
        }
    }
}

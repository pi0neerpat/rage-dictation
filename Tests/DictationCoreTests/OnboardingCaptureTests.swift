import Foundation
import XCTest
@testable import DictationCore

final class OnboardingCaptureTests: XCTestCase {
    func testRejectsStaleCommandsAndTakes() {
        var gate = OnboardingCaptureGate()
        let staleID = UUID()
        let sessionID = UUID()
        XCTAssertFalse(gate.acceptsCommand(id: OnboardingCaptureGate.cancelAllID, isCancel: true))
        XCTAssertFalse(gate.beginTake(takeID: 1))

        gate.arm(id: staleID, mode: .practice)
        XCTAssertTrue(gate.beginTake(takeID: 1))
        gate.clear()
        gate.arm(id: sessionID, mode: .practice)
        XCTAssertFalse(gate.acceptsCommand(id: staleID, isCancel: false))
        XCTAssertFalse(gate.acceptsCommand(id: staleID, isCancel: true))
        XCTAssertFalse(gate.acceptsCommand(id: OnboardingCaptureGate.cancelAllID, isCancel: false))
        XCTAssertTrue(gate.acceptsCommand(id: sessionID, isCancel: false))
        XCTAssertTrue(gate.acceptsCommand(id: sessionID, isCancel: true))

        XCTAssertTrue(gate.beginTake(takeID: 2))
        XCTAssertFalse(gate.beginTake(takeID: 1))
        XCTAssertFalse(gate.beginTake(takeID: 2))
        XCTAssertFalse(gate.acceptsEvent(activeTakeID: 2, eventTakeID: 1))
        XCTAssertFalse(gate.acceptsEvent(activeTakeID: 1, eventTakeID: 2))
        XCTAssertTrue(gate.acceptsEvent(activeTakeID: 2, eventTakeID: 2))

        if gate.acceptsCommand(id: OnboardingCaptureGate.cancelAllID, isCancel: true) {
            gate.clear()
        }
        XCTAssertNil(gate.sessionID)
        XCTAssertFalse(gate.acceptsEvent(activeTakeID: 2, eventTakeID: 2))
    }

    func testOnlyCurrentOnboardingTakesRouteLocally() {
        var gate = OnboardingCaptureGate()
        XCTAssertEqual(gate.outputRoute(activeTakeID: 1, takeID: 1), .external)
        for mode in [OnboardingCaptureMode.preview, .practice] {
            let sessionID = UUID()
            gate.arm(id: sessionID, mode: mode)
            XCTAssertEqual(gate.outputRoute(activeTakeID: 2, takeID: 2), .external)
            XCTAssertTrue(gate.beginTake(takeID: 2))
            XCTAssertEqual(gate.outputRoute(activeTakeID: 2, takeID: 2), .localOnly)
            XCTAssertEqual(gate.outputRoute(activeTakeID: 2, takeID: 1), .external)
            XCTAssertEqual(gate.outputRoute(activeTakeID: 1, takeID: 2), .external)
        }
    }

    func testOnlyFirstNonemptyPracticeTakeRecordsTrialCompletion() throws {
        let suite = "OnboardingCaptureTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date(timeIntervalSince1970: 1)
        let manager = LicenseManager(defaults: defaults, now: { start })
        let waitingState = manager.currentState()
        #if RAGE_COMMERCIAL_BUILD
        XCTAssertEqual(waitingState, .trialNotStarted(trialDays: LicenseManager.defaultTrialDays))
        #else
        XCTAssertEqual(waitingState, .unlicensedSourceBuild)
        #endif

        var gate = OnboardingCaptureGate()
        let previewID = UUID()
        gate.arm(id: previewID, mode: .preview)
        XCTAssertFalse(gate.acceptsCommand(id: previewID, isCancel: false))
        XCTAssertTrue(gate.beginTake(takeID: 1))
        let previewRecords = gate.shouldRecordTrialCompletion(takeID: 1, transcript: "Preview")
        if previewRecords { manager.recordFirstSuccessfulDictationIfNeeded() }
        XCTAssertFalse(previewRecords)
        XCTAssertEqual(manager.currentState(), waitingState)

        gate.arm(id: UUID(), mode: .practice)
        XCTAssertTrue(gate.beginTake(takeID: 2))
        XCTAssertFalse(gate.shouldRecordTrialCompletion(takeID: 1, transcript: "Stale"))
        XCTAssertFalse(gate.shouldRecordTrialCompletion(takeID: 2, transcript: ""))
        XCTAssertFalse(gate.shouldRecordTrialCompletion(takeID: 2, transcript: " \n\t"))
        XCTAssertFalse(gate.hasCompletedPracticeTrialTake)
        let firstPracticeRecords = gate.shouldRecordTrialCompletion(takeID: 2, transcript: " Practice ")
        if firstPracticeRecords { manager.recordFirstSuccessfulDictationIfNeeded() }
        XCTAssertTrue(firstPracticeRecords)
        XCTAssertTrue(gate.hasCompletedPracticeTrialTake)
        #if RAGE_COMMERCIAL_BUILD
        let days = LicenseManager.defaultTrialDays
        let expectedState = LicenseState.trialActive(daysRemaining: days, expiresAt: start.addingTimeInterval(Double(days) * 86_400))
        #else
        let expectedState = LicenseState.unlicensedSourceBuild
        #endif
        XCTAssertEqual(manager.currentState(), expectedState)

        gate.endTake(keepPracticeArmed: true)
        XCTAssertTrue(gate.beginTake(takeID: 3))
        XCTAssertFalse(gate.shouldRecordTrialCompletion(takeID: 3, transcript: "Again"))
        gate.clear()
        gate.arm(id: UUID(), mode: .practice)
        XCTAssertTrue(gate.beginTake(takeID: 4))
        let laterPracticeRecords = gate.shouldRecordTrialCompletion(takeID: 4, transcript: "New session")
        if laterPracticeRecords { manager.recordFirstSuccessfulDictationIfNeeded() }
        XCTAssertFalse(laterPracticeRecords)
        XCTAssertEqual(manager.currentState(), expectedState)
    }

    func testEndTakeKeepsPracticeArmedOnlyWhenRequested() {
        var gate = OnboardingCaptureGate()
        let practiceID = UUID()
        gate.arm(id: practiceID, mode: .practice)
        XCTAssertTrue(gate.beginTake(takeID: 1))
        gate.endTake(keepPracticeArmed: true)
        XCTAssertEqual(gate.sessionID, practiceID)
        XCTAssertEqual(gate.mode, .practice)
        XCTAssertNil(gate.activeTakeID)
        XCTAssertTrue(gate.beginTake(takeID: 2))
        gate.endTake(keepPracticeArmed: false)
        XCTAssertNil(gate.sessionID)
        XCTAssertNil(gate.mode)
        XCTAssertNil(gate.activeTakeID)

        gate.arm(id: UUID(), mode: .preview)
        XCTAssertTrue(gate.beginTake(takeID: 3))
        gate.endTake(keepPracticeArmed: true)
        XCTAssertNil(gate.sessionID)
        XCTAssertNil(gate.mode)
        XCTAssertNil(gate.activeTakeID)
    }

    func testPracticeProgressTracksBothModesAndIgnoresEmptyText() {
        var progress = OnboardingPracticeProgress()
        XCTAssertEqual(progress.promptStage, .holdToTalk)
        XCTAssertFalse(progress.isComplete)

        progress.recordCompletedTake(handsFree: false, text: "")
        progress.recordCompletedTake(handsFree: true, text: " \n\t")
        XCTAssertFalse(progress.completedHoldToTalk)
        XCTAssertFalse(progress.completedHandsFree)
        XCTAssertEqual(progress.promptStage, .holdToTalk)

        // Hold first, then hands-free
        progress.recordCompletedTake(handsFree: false, text: "hello world")
        XCTAssertTrue(progress.completedHoldToTalk)
        XCTAssertFalse(progress.completedHandsFree)
        XCTAssertFalse(progress.isComplete)
        XCTAssertEqual(progress.promptStage, .handsFree)

        progress.recordCompletedTake(handsFree: true, text: "hands free test")
        XCTAssertTrue(progress.completedHandsFree)
        XCTAssertTrue(progress.isComplete)
        XCTAssertEqual(progress.promptStage, .complete)

        // Repeated takes stay complete
        progress.recordCompletedTake(handsFree: false, text: "again")
        XCTAssertTrue(progress.isComplete)

        // Hands-free first, then hold
        var reversed = OnboardingPracticeProgress()
        reversed.recordCompletedTake(handsFree: true, text: "first hands free")
        XCTAssertFalse(reversed.completedHoldToTalk)
        XCTAssertTrue(reversed.completedHandsFree)
        XCTAssertFalse(reversed.isComplete)
        XCTAssertEqual(reversed.promptStage, .holdToTalk)

        reversed.recordCompletedTake(handsFree: false, text: "then hold")
        XCTAssertTrue(reversed.isComplete)
        XCTAssertEqual(reversed.promptStage, .complete)
    }
}

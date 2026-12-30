import XCTest
import DictationCore

final class HoldToTalkInputMethodTests: XCTestCase {
    func testModifierPresetsAcceptGenericFlagsAndPreserveStrictMatching() {
        let presets: [(HotkeyPreset, UInt64)] = [
            (.rightCommand, 0x00100000), (.leftCommand, 0x00100000),
            (.rightOption, 0x00080000), (.leftOption, 0x00080000),
            (.rightControl, 0x00040000), (.fn, 0x00800000),
        ]
        for (preset, flags) in presets {
            let binding = HotkeyBinding.preset(preset)
            let down = InputMethodHotkeyNotification.userInfo(kind: "flagsChanged", keyCode: preset.keyCode, modifierFlags: flags)
            let up = InputMethodHotkeyNotification.userInfo(kind: "flagsChanged", keyCode: preset.keyCode, modifierFlags: 0)
            XCTAssertEqual(InputMethodHotkeyNotification.match(down, binding: binding), .hotkeyDown, preset.rawValue)
            XCTAssertEqual(InputMethodHotkeyNotification.match(up, binding: binding), .hotkeyUp, preset.rawValue)
        }
        for flags: UInt64 in [0x00100008, 0x00120000, 0x00120010] {
            let event = InputMethodHotkeyNotification.userInfo(kind: "flagsChanged", keyCode: 54, modifierFlags: flags)
            XCTAssertEqual(InputMethodHotkeyNotification.match(event, binding: .default), .hotkeyUp)
        }
    }

    func testDualDeliveryStartsAndStopsOneHold() throws {
        let actions = try commandActions([
            (0x00100010, 10), (0x00100000, 10.012),
            (0, 11.5), (0, 11.511),
        ])
        XCTAssertEqual(actions, [.startRecording(handsFree: false), .stopRecording])
    }

    func testDedupPreservesRapidDoubleTapAndHandsFreeStop() throws {
        let actions = try commandActions([
            (0x00100010, 10), (0x00100000, 10.001),
            (0, 10.005), (0, 10.006),
            (0x00100010, 10.01), (0x00100000, 10.002),
            (0, 10.015), (0, 10.007),
            (0x00100010, 11), (0x00100000, 11.001),
            (0, 11.05), (0, 11.051),
        ])
        XCTAssertEqual(actions, [
            .startRecording(handsFree: false), .cancelQuickTap,
            .startRecording(handsFree: true), .stopRecording,
        ])
    }

    private func commandActions(_ events: [(flags: UInt64, time: TimeInterval)]) throws -> [HotkeyAction] {
        var dedup = HotkeyEventDeduplicator()
        var state = HotkeyStateMachine()
        return try events.compactMap { event in
            let info = InputMethodHotkeyNotification.userInfo(kind: "flagsChanged", keyCode: 54,
                                                               modifierFlags: event.flags, timestamp: event.time)
            let parsed = try XCTUnwrap(InputMethodHotkeyNotification.parse(info))
            let time = try XCTUnwrap(parsed.timestamp)
            let match = InputMethodHotkeyNotification.match(parsed, binding: .default)
            guard dedup.shouldHandle(match, keyCode: parsed.keyCode, at: time) else { return nil }
            let action = match == .hotkeyDown ? state.hotkeyDownDecision(at: time).action : state.hotkeyUpDecision(at: time).action
            return action == .none ? nil : action
        }
    }

    func testDroppedReleaseReconcilesOnlyAfterGraceForModifierPTT() {
        var state = HotkeyStateMachine()
        XCTAssertFalse(state.isAwaitingRelease)
        XCTAssertFalse(state.isHoldingPTT)
        XCTAssertEqual(state.hotkeyDownDecision(at: 10).action, .startRecording(handsFree: false))
        XCTAssertTrue(state.isAwaitingRelease)
        XCTAssertTrue(state.isHoldingPTT)
        XCTAssertFalse(state.shouldReconcileRelease(for: .default, rawModifierFlags: 0, at: 10.1))
        for (preset, flags): (HotkeyPreset, UInt64) in [
            (.rightCommand, 0x00100000), (.leftOption, 0x00080000),
            (.rightControl, 0x00040000), (.fn, 0x00800000),
        ] {
            XCTAssertFalse(state.shouldReconcileRelease(for: .preset(preset), rawModifierFlags: flags, at: 11))
            XCTAssertTrue(state.shouldReconcileRelease(for: .preset(preset), rawModifierFlags: 0, at: 11))
        }
        XCTAssertFalse(state.shouldReconcileRelease(for: .custom(keyCode: 49, modifiers: .option), rawModifierFlags: 0, at: 11))
        XCTAssertEqual(state.hotkeyUpDecision(at: 11).action, .stopRecording)
        XCTAssertFalse(state.isAwaitingRelease)
        XCTAssertFalse(state.isHoldingPTT)
        XCTAssertFalse(state.shouldReconcileRelease(for: .default, rawModifierFlags: 0, at: 12))
    }

    func testReleaseRemainsPendingDuringChordAndHandsFreeTransitions() {
        var state = HotkeyStateMachine()
        _ = state.hotkeyDownDecision(at: 10)
        _ = state.otherKeyOrModifierPressedDecision(at: 10.05)
        XCTAssertTrue(state.isAwaitingRelease)
        XCTAssertFalse(state.isHoldingPTT)
        _ = state.hotkeyUpDecision(at: 10.1)
        XCTAssertFalse(state.isAwaitingRelease)

        _ = state.hotkeyDownDecision(at: 11)
        _ = state.hotkeyUpDecision(at: 11.05)
        XCTAssertEqual(state.hotkeyDownDecision(at: 11.1).action, .startRecording(handsFree: true))
        XCTAssertTrue(state.isAwaitingRelease)
        XCTAssertFalse(state.isHoldingPTT)
        _ = state.hotkeyUpDecision(at: 11.15)
        XCTAssertFalse(state.isAwaitingRelease)
        _ = state.hotkeyDownDecision(at: 12)
        XCTAssertTrue(state.isAwaitingRelease)
        _ = state.otherKeyOrModifierPressedDecision(at: 12.1)
        XCTAssertTrue(state.isAwaitingRelease)
        _ = state.hotkeyUpDecision(at: 12.15)
        XCTAssertFalse(state.isAwaitingRelease)
    }

    private func command(_ down: Bool, at time: TimeInterval, state: inout HotkeyStateMachine) throws -> HotkeyAction {
        let info = InputMethodHotkeyNotification.userInfo(kind: "flagsChanged", keyCode: 54,
                                                        modifierFlags: down ? 0x00100010 : 0)
        let match = InputMethodHotkeyNotification.match(info, binding: .default)
        switch match {
        case .hotkeyDown: return state.hotkeyDownDecision(at: time).action
        case .hotkeyUp: return state.hotkeyUpDecision(at: time).action
        default: XCTFail("Unexpected Command event: \(match)"); return .none
        }
    }

    func testIMCustomShortcutEndsEvenWhenModifierIsReleasedFirst() {
        let binding = HotkeyBinding.custom(keyCode: 49, modifiers: .option)
        let down = InputMethodHotkeyNotification.userInfo(kind: "keyDown", keyCode: 49, modifierFlags: 0x00080000)
        let up = InputMethodHotkeyNotification.userInfo(kind: "keyUp", keyCode: 49, modifierFlags: 0)
        XCTAssertEqual(InputMethodHotkeyNotification.match(down, binding: binding), .hotkeyDown)
        XCTAssertEqual(InputMethodHotkeyNotification.match(up, binding: binding), .hotkeyUp)
        XCTAssertEqual(InputMethodHotkeyNotification.match(up, binding: .default), .ignore)
    }

    func testHoldCommitsEarlyAndLateFinalsTogetherAfterRelease() throws {
        var state = HotkeyStateMachine()
        guard case .startRecording(let handsFree) = try command(true, at: 1, state: &state) else {
            return XCTFail("Expected recording to start")
        }
        var output = TakeTextOutput(mode: .inputMethod, handsFree: handsFree)
        XCTAssertTrue(output.defersInsertion)
        XCTAssertNil(output.volatileCommand("Hel"))
        XCTAssertNil(output.append("Hello"))
        XCTAssertNil(output.append(", world"))
        XCTAssertEqual(try command(false, at: 3, state: &state), .stopRecording)
        XCTAssertNil(output.append("!"))
        XCTAssertNil(output.volatileCommand(""))
        XCTAssertEqual(output.finish(), "Hello, world!")
        XCTAssertFalse(output.defersInsertion)
        XCTAssertNil(output.finish())
    }

    func testPauseBeforeReleaseLeavesNoNewSegmentToTriggerInsertion() throws {
        var state = HotkeyStateMachine()
        XCTAssertEqual(try command(true, at: 1, state: &state), .startRecording(handsFree: false))
        var output = TakeTextOutput(mode: .inputMethod, handsFree: false)
        var segmenter = Segmenter(sampleRate: 16_000) { _, _, _ in
            XCTAssertNil(output.append("All done."))
        }
        segmenter.feed(frame: 8_000, level: -12, now: 1.5)
        segmenter.feed(frame: 16_000, level: -70, now: 2)
        segmenter.feed(frame: 24_000, level: -70, now: 2.5)
        XCTAssertEqual(output.transcript, "All done.")
        XCTAssertEqual(try command(false, at: 3, state: &state), .stopRecording)
        segmenter.flush(frame: 32_000, now: 3)
        XCTAssertEqual(output.finish(), "All done.")
    }

    func testDoublePressDiscardsFirstTakeAndStreamsWithoutReplayingOnStop() throws {
        var state = HotkeyStateMachine()
        XCTAssertEqual(try command(true, at: 1, state: &state), .startRecording(handsFree: false))
        XCTAssertEqual(try command(false, at: 1.1, state: &state), .cancelQuickTap)
        XCTAssertNil(TakeTextOutput(mode: .inputMethod, handsFree: false).volatileCommand(""))
        guard case .startRecording(let handsFree) = try command(true, at: 1.2, state: &state) else {
            return XCTFail("Expected hands-free recording to start")
        }
        var output = TakeTextOutput(mode: .inputMethod, handsFree: handsFree)
        XCTAssertEqual(try command(false, at: 1.3, state: &state), .none)
        XCTAssertEqual(output.volatileCommand("Hel"), .marked(text: "Hel"))
        XCTAssertEqual(output.volatileCommand(""), .clear)
        XCTAssertEqual(output.append("Hello"), "Hello")
        XCTAssertEqual(try command(true, at: 3, state: &state), .none)
        XCTAssertEqual(try command(false, at: 3.1, state: &state), .stopRecording)
        XCTAssertNil(output.finish())
    }

    func testAccessibilityHoldStillTypesEachFinalImmediately() {
        var output = TakeTextOutput(mode: .accessibility, handsFree: false)
        XCTAssertNil(output.volatileCommand("Hel"))
        XCTAssertEqual(output.append("Hello"), "Hello")
        XCTAssertEqual(output.append(" world"), " world")
        XCTAssertNil(output.finish())
    }

    func testHoldWithoutFinalDoesNotCommitVolatileText() {
        var output = TakeTextOutput(mode: .inputMethod, handsFree: false)
        XCTAssertNil(output.volatileCommand("unfinished"))
        XCTAssertNil(output.finish())
    }

    func testHoldCommitsFinalResultEvenWithoutIncrementalCallbacks() {
        var output = TakeTextOutput(mode: .inputMethod, handsFree: false)
        XCTAssertEqual(output.finish(finalText: "Hello, world!"), "Hello, world!")
        XCTAssertNil(output.finish(finalText: "Hello, world!"))
    }

    func testHoldPrefersCompleteFinalResultOverAnIncrementalPrefix() {
        var output = TakeTextOutput(mode: .inputMethod, handsFree: false)
        XCTAssertNil(output.append("Hello"))
        XCTAssertEqual(output.finish(finalText: "Hello, world!"), "Hello, world!")
    }

    func testHoldCanRecoverConfirmedTextWhenFinalizationFails() {
        var output = TakeTextOutput(mode: .inputMethod, handsFree: false)
        XCTAssertNil(output.append("Hello"))
        XCTAssertNil(output.volatileCommand(" world"))
        XCTAssertEqual(output.finish(), "Hello")
        XCTAssertNil(output.finish())
    }

    func testHandsFreeDoesNotReplayTheFinalResult() {
        var output = TakeTextOutput(mode: .inputMethod, handsFree: true)
        XCTAssertEqual(output.append("Hello"), "Hello")
        XCTAssertNil(output.finish(finalText: "Hello"))
    }

    func testFinishedTakesRejectLateResultsAndReleaseTranscript() {
        for mode in TextInsertionMode.allCases {
            for handsFree in [true, false] {
                var output = TakeTextOutput(mode: mode, handsFree: handsFree)
                _ = output.append("Hello")
                _ = output.finish()
                XCTAssertNil(output.append("late"))
                XCTAssertNil(output.volatileCommand("late"))
                XCTAssertTrue(output.transcript.isEmpty)
            }
        }
    }

    func testCancelledAnalyzerCannotFinishAsASuccessfulEmptyTake() async throws {
        guard #available(macOS 26, *) else { return }
        let session = SpeechAnalyzerStreamingSession()
        await session.cancel()
        do {
            _ = try await session.finish()
            XCTFail("Cancelled analyzer reported success")
        } catch is CancellationError {}
    }

    func testUnsentIMCommitReturnsDefiniteFailureForFallback() {
        let socket = "/tmp/rd-im-\(UUID().uuidString.prefix(8)).sock"
        let command = InputMethodCommand.commit(text: "Only once")
        let unavailable = InputMethodIPC.send(command, socketPath: socket)
        XCTAssertEqual(unavailable?.ok, false)
        XCTAssertNotNil(unavailable?.error)
        XCTAssertNil(InputMethodIPC.send(.ping, socketPath: socket))
    }
}

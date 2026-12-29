import XCTest
import DictationCore

final class HoldToTalkInputMethodTests: XCTestCase {
    private func command(_ down: Bool, at time: TimeInterval, state: inout HotkeyStateMachine) throws -> HotkeyAction {
        let info = InputMethodHotkeyNotification.userInfo(kind: "flagsChanged", keyCode: 54,
                                                        modifierFlags: down ? 0x00100010 : 0)
        let event = try XCTUnwrap(InputMethodHotkeyNotification.parse(info))
        let match = HotkeyBinding.default.matchEvent(isFlagsChanged: event.kind == "flagsChanged",
                                                    isKeyDown: false, isKeyUp: false, isAutoRepeat: false,
                                                    keyCode: event.keyCode, rawModifierFlags: event.modifierFlags)
        switch match {
        case .hotkeyDown: return state.hotkeyDownDecision(at: time).action
        case .hotkeyUp: return state.hotkeyUpDecision(at: time).action
        default: XCTFail("Unexpected Command event: \(match)"); return .none
        }
    }

    func testHoldCommitsEarlyAndLateFinalsTogetherAfterRelease() throws {
        var state = HotkeyStateMachine()
        guard case .startRecording(let handsFree) = try command(true, at: 1, state: &state) else {
            return XCTFail("Expected recording to start")
        }
        var output = TakeTextOutput(mode: .inputMethod, handsFree: handsFree)
        XCTAssertNil(output.volatileCommand("Hel"))
        XCTAssertNil(output.append("Hello"))
        XCTAssertNil(output.append(", world"))
        XCTAssertEqual(try command(false, at: 3, state: &state), .stopRecording)
        XCTAssertNil(output.append("!"))
        XCTAssertNil(output.volatileCommand(""))
        XCTAssertEqual(output.finish(), "Hello, world!")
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
}

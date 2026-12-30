import Foundation
import XCTest
import DictationCore

final class HotkeyAndEngineTests: XCTestCase {
    func testPresetNamesAndSoloModifierMatching() {
        let presets: [(HotkeyPreset, String, UInt16, UInt64, UInt64)] = [
            (.rightCommand, "Right ⌘", 54, 0x00100010, 0x08),
            (.leftCommand, "Left ⌘", 55, 0x00100008, 0x10),
            (.rightOption, "Right ⌥", 61, 0x00080040, 0x20),
            (.leftOption, "Left ⌥", 58, 0x00080020, 0x40),
            (.rightControl, "Right ⌃", 62, 0x00042000, 0x01),
            (.fn, "Fn / Globe", 63, 0x00800000, 0x10),
        ]
        XCTAssertEqual(presets.map { $0.0 }, HotkeyPreset.allCases)
        for (preset, name, keyCode, soloFlags, otherDeviceBit) in presets {
            let binding = HotkeyBinding.preset(preset)
            func match(_ rawFlags: UInt64, key: UInt16 = keyCode) -> HotkeyEventMatch {
                binding.matchEvent(isFlagsChanged: true, isKeyDown: false, isKeyUp: false,
                                   isAutoRepeat: false, keyCode: key, rawModifierFlags: rawFlags)
            }
            XCTAssertEqual(binding.displayName, name)
            XCTAssertEqual(preset.keyCode, keyCode)
            XCTAssertTrue(binding.isModifierOnly)
            XCTAssertEqual(match(soloFlags), .hotkeyDown)
            XCTAssertEqual(match(0), .hotkeyUp)
            XCTAssertEqual(match(soloFlags | otherDeviceBit), .hotkeyUp)
            XCTAssertEqual(match(soloFlags | 0x00020000), .hotkeyUp)
            XCTAssertEqual(match(soloFlags & 0x001E0000), preset == .fn ? .hotkeyUp : .hotkeyDown)
            XCTAssertEqual(match(soloFlags, key: keyCode + 1), .otherKeyOrModifier)
            if preset != .fn {
                XCTAssertEqual(match(soloFlags | 0x00800000), .hotkeyDown)
            }
        }
        XCTAssertTrue(HotkeyBinding.default.isDefault)
    }

    func testCustomHotkeyLabelsAndEventMatching() {
        XCTAssertEqual(HotkeyBinding.custom(keyCode: 96, modifiers: []).displayName, "F5")
        XCTAssertEqual(HotkeyBinding.custom(keyCode: 49, modifiers: .option).displayName, "⌥Space")
        let binding = HotkeyBinding.custom(keyCode: 2, modifiers: [.control, .shift])
        XCTAssertEqual(binding.displayName, "⌃⇧D")
        XCTAssertFalse(binding.isModifierOnly)
        XCTAssertFalse(binding.isDefault)

        let flags: UInt64 = 0x00060000
        func down(_ rawFlags: UInt64, key: UInt16 = 2, repeated: Bool = false) -> HotkeyEventMatch {
            binding.matchEvent(isFlagsChanged: false, isKeyDown: true, isKeyUp: false,
                               isAutoRepeat: repeated, keyCode: key, rawModifierFlags: rawFlags)
        }
        XCTAssertEqual(down(flags), .hotkeyDown)
        XCTAssertEqual(down(flags, repeated: true), .hotkeyRepeat)
        XCTAssertEqual(down(flags | 0x00100000), .otherKeyOrModifier)
        XCTAssertEqual(down(flags, key: 3), .otherKeyOrModifier)
        XCTAssertEqual(binding.matchEvent(isFlagsChanged: false, isKeyDown: false, isKeyUp: true,
                                          isAutoRepeat: false, keyCode: 2, rawModifierFlags: 0), .hotkeyUp)
        XCTAssertEqual(binding.matchEvent(isFlagsChanged: true, isKeyDown: false, isKeyUp: false,
                                          isAutoRepeat: false, keyCode: 56, rawModifierFlags: 0), .ignore)
    }

    func testConsumingHotkeyPressKeepsReleaseSuppressed() {
        var state = HotkeyStateMachine()
        XCTAssertEqual(state.hotkeyDownDecision(at: 1, consumePress: true),
                       HotkeyDecision(action: .startRecording(handsFree: false), consumeEvent: true))
        XCTAssertEqual(state.hotkeyUpDecision(at: 1.5),
                       HotkeyDecision(action: .stopRecording, consumeEvent: true))
        XCTAssertEqual(state.hotkeyDownDecision(at: 2, consumePress: true),
                       HotkeyDecision(action: .startRecording(handsFree: false), consumeEvent: true))
        XCTAssertEqual(state.hotkeyUpDecision(at: 2.1),
                       HotkeyDecision(action: .cancelQuickTap, consumeEvent: true))
        XCTAssertEqual(state.hotkeyDownDecision(at: 2.2, consumePress: true),
                       HotkeyDecision(action: .startRecording(handsFree: true), consumeEvent: true))
        XCTAssertEqual(state.hotkeyUpDecision(at: 2.3),
                       HotkeyDecision(action: .none, consumeEvent: true))
        XCTAssertTrue(state.isHandsFree)
    }

    func testHotkeyAndEnginePreferences() throws {
        let suite = "HotkeyAndEngineTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(HotkeyBinding.load(from: defaults), .default)
        for binding in [HotkeyBinding.preset(.fn), .custom(keyCode: 2, modifiers: [.control, .shift])] {
            binding.save(to: defaults)
            let data = try XCTUnwrap(defaults.data(forKey: HotkeyBinding.defaultsKey))
            XCTAssertEqual(try JSONDecoder().decode(HotkeyBinding.self, from: data), binding)
            XCTAssertEqual(HotkeyBinding.load(from: defaults), binding)
        }
        defaults.set(Data("invalid".utf8), forKey: HotkeyBinding.defaultsKey)
        XCTAssertEqual(HotkeyBinding.load(from: defaults), .default)

        XCTAssertEqual(SpeechEngine.load(from: defaults), .whisperCpp)
        for engine in SpeechEngine.allCases {
            engine.save(to: defaults)
            XCTAssertEqual(defaults.string(forKey: SpeechEngine.defaultsKey), engine.rawValue)
            XCTAssertEqual(SpeechEngine.load(from: defaults), engine)
        }
        defaults.set("unknown", forKey: SpeechEngine.defaultsKey)
        XCTAssertEqual(SpeechEngine.load(from: defaults), .whisperCpp)
    }

    func testSpeechEngineAliasesAndStreamingSupport() {
        let aliases: [(SpeechEngine, [String])] = [
            (.whisperCpp, ["whisper", "Whisper.cpp", "WHISPERCPP"]),
            (.parakeet, ["parakeet", "Parakeet-TDT"]),
            (.speechAnalyzer, ["speechanalyzer", "speech-analyzer", "Apple", "BUILTIN"]),
        ]
        for (engine, names) in aliases {
            for name in names {
                XCTAssertEqual(SpeechEngine.parseCLI(name), engine)
            }
            XCTAssertEqual(SpeechEngine.parseCLI(engine.cliName), engine)
        }
        XCTAssertNil(SpeechEngine.parseCLI("unknown"))
        XCTAssertEqual(SpeechEngine.allCases.filter(\.supportsStreaming), [.whisperCpp, .speechAnalyzer])
    }
}

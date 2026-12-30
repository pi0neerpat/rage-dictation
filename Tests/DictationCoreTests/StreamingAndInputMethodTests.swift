import Foundation
import XCTest
@testable import DictationCore

final class StreamingAndInputMethodTests: XCTestCase {
    func testSpeechEngineStreamingSupportMatrix() {
        XCTAssertTrue(SpeechEngine.whisperCpp.supportsStreaming)
        XCTAssertTrue(SpeechEngine.speechAnalyzer.supportsStreaming)
        XCTAssertFalse(SpeechEngine.parakeet.supportsStreaming)
    }

    func testSpeechAnalyzerJoinChunkSpacingAndPunctuation() {
        XCTAssertEqual(SpeechAnalyzerStreamingSession.joinChunk(previous: "", next: "Hello"), "Hello")
        XCTAssertEqual(SpeechAnalyzerStreamingSession.joinChunk(previous: "", next: "  Hello  "), "Hello")
        XCTAssertEqual(SpeechAnalyzerStreamingSession.joinChunk(previous: "Hello", next: "world"), " world")
        XCTAssertEqual(SpeechAnalyzerStreamingSession.joinChunk(previous: "Hello ", next: "world"), "world")
        XCTAssertEqual(SpeechAnalyzerStreamingSession.joinChunk(previous: "Hello", next: "."), ".")
        XCTAssertEqual(SpeechAnalyzerStreamingSession.joinChunk(previous: "Hello", next: ", world!"), ", world!")
        XCTAssertEqual(SpeechAnalyzerStreamingSession.joinChunk(previous: "Hello", next: "   "), "")
    }

    func testTextInsertionModeDefaultsAndPersistence() throws {
        let suite = "StreamingAndInputMethodTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(TextInsertionMode.load(from: defaults), .accessibility)
        for mode in TextInsertionMode.allCases {
            mode.save(to: defaults)
            XCTAssertEqual(TextInsertionMode.load(from: defaults), mode)
        }
        defaults.set("invalid", forKey: TextInsertionMode.defaultsKey)
        XCTAssertEqual(TextInsertionMode.load(from: defaults), .accessibility)
    }

    func testInputMethodStatusActivationAndSummary() {
        let cases: [(registered: Bool, enabled: Bool, selected: Bool, connected: Bool,
                     client: Bool, activated: Bool, summary: String)] = [
            (true, false, false, false, false, false, "Installed — add"),
            (true, true, false, false, false, true, "Added in Input Sources"),
            (true, false, true, false, false, true, "Selected in Input Sources"),
            (true, false, false, true, true, true, "Active & connected"),
            (true, false, false, true, false, false, "Installed — add"),
            (false, false, false, false, false, false, "log out and back in"),
        ]
        for state in cases {
            let status = InputMethodInstaller.evaluateStatus(
                isInstalled: true,
                isRegistered: state.registered,
                isEnabled: state.enabled,
                isSelected: state.selected,
                isConnected: state.connected,
                hasActiveClient: state.client
            )
            XCTAssertEqual(status.isRegistered, state.registered)
            XCTAssertEqual(status.isEnabled, state.enabled)
            XCTAssertEqual(status.isSelected, state.selected)
            XCTAssertEqual(status.isActivated, state.activated)
            XCTAssertTrue(status.summary.contains(state.summary), status.summary)
        }
    }

    func testCurrentKeyboardSourceCanIndicateInputMethodSelection() {
        for sourceID in [InputMethodInstaller.inputModeID, InputMethodInstaller.bundleIdentifier] {
            let status = InputMethodInstaller.evaluateStatus(
                isInstalled: true,
                isRegistered: true,
                isEnabled: false,
                isSelected: InputMethodInstaller.isInputMethodSelected(
                    enabledModeIsSelected: false, currentSourceID: sourceID
                ),
                isConnected: false,
                hasActiveClient: false
            )
            XCTAssertTrue(status.isSelected)
            XCTAssertTrue(status.isActivated)
        }
        XCTAssertFalse(InputMethodInstaller.isInputMethodSelected(
            enabledModeIsSelected: false, currentSourceID: "com.apple.keylayout.US"
        ))
    }

    func testIMHotkeyTimingUsesPhysicalHoldDurationDespiteDelayedDelivery() throws {
        var state = HotkeyStateMachine()
        let down = InputMethodHotkeyNotification.userInfo(kind: "flagsChanged", keyCode: 54, modifierFlags: 0x00100000, timestamp: 10)
        let up = InputMethodHotkeyNotification.userInfo(kind: "flagsChanged", keyCode: 54, modifierFlags: 0, timestamp: 11.5)
        let downEvent = try XCTUnwrap(InputMethodHotkeyNotification.parse(down))
        let upEvent = try XCTUnwrap(InputMethodHotkeyNotification.parse(up))
        XCTAssertEqual(downEvent.timestamp, 10)
        XCTAssertEqual(upEvent.timestamp, 11.5)
        XCTAssertEqual(InputMethodHotkeyNotification.match(downEvent, binding: .default), .hotkeyDown)
        XCTAssertEqual(InputMethodHotkeyNotification.match(upEvent, binding: .default), .hotkeyUp)
        XCTAssertEqual(state.hotkeyDownDecision(at: downEvent.timestamp ?? 20).action, .startRecording(handsFree: false))
        XCTAssertEqual(state.hotkeyUpDecision(at: upEvent.timestamp ?? 20.02).action, .stopRecording)
    }

    func testLegacyIMHotkeyPayloadLeavesTimestampUnset() throws {
        let payload = InputMethodHotkeyNotification.userInfo(kind: "flagsChanged", keyCode: 54, modifierFlags: 0x00100000)
        let parsed = try XCTUnwrap(InputMethodHotkeyNotification.parse(payload))
        XCTAssertNil(parsed.timestamp)
        XCTAssertEqual(InputMethodHotkeyNotification.match(parsed, binding: .default), .hotkeyDown)
    }

    func testInputMethodIPCDefaultTimeoutAllowsIMMainThreadDispatch() {
        XCTAssertGreaterThanOrEqual(InputMethodIPC.defaultTimeoutMs, 500)
    }

    func testInputMethodIPCLoopbackRoundTrip() throws {
        let socketPath = "/tmp/rd-im-\(UUID().uuidString.prefix(8)).sock"
        defer { try? FileManager.default.removeItem(atPath: socketPath) }

        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var received: [InputMethodCommand] = []
        }
        let box = Box()
        let server = InputMethodIPCServer(socketPath: socketPath) { command in
            box.lock.lock()
            box.received.append(command)
            box.lock.unlock()
            return InputMethodResponse(ok: true, activeClient: true)
        }
        try server.start()
        defer { server.stop() }

        let commands: [InputMethodCommand] = [
            .ping,
            .marked(text: "hello wor"),
            .commit(text: "hello world"),
            .clear,
        ]
        for command in commands {
            let response = InputMethodIPC.send(command, socketPath: socketPath, timeoutMs: 200)
            XCTAssertEqual(response, InputMethodResponse(ok: true, activeClient: true))
        }

        box.lock.lock()
        let recorded = box.received
        box.lock.unlock()
        XCTAssertEqual(recorded, commands)
    }

    func testInputMethodInstallerGeneratesValidBundleAndInfoPlist() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("im-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fakeBinary = root.appendingPathComponent("RageDictationIM")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeBinary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBinary.path)

        let installURL = root.appendingPathComponent("RageDictationIM.app", isDirectory: true)
        try InputMethodInstaller.installAndRegister(
            binaryURL: fakeBinary,
            installURL: installURL,
            registerWithTIS: false
        )

        let plistURL = installURL.appendingPathComponent("Contents/Info.plist")
        let stringsURL = installURL.appendingPathComponent("Contents/Resources/en.lproj/InfoPlist.strings")
        let iconURL = installURL.appendingPathComponent("Contents/Resources/\(InputMethodInstaller.iconFileName)")
        let installedBinary = installURL.appendingPathComponent("Contents/MacOS/RageDictationIM")
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stringsURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: iconURL.path))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installedBinary.path))

        let lint = Process()
        lint.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
        lint.arguments = ["-lint", plistURL.path]
        try lint.run()
        lint.waitUntilExit()
        XCTAssertEqual(lint.terminationStatus, 0)

        let plistData = try Data(contentsOf: plistURL)
        let raw = try PropertyListSerialization.propertyList(from: plistData, format: nil)
        let dict = try XCTUnwrap(raw as? [String: Any])
        XCTAssertEqual(dict["CFBundleIdentifier"] as? String, "com.patrickgallagher.inputmethod.RageDictation")
        XCTAssertEqual(dict["CFBundleSignature"] as? String, "????")
        XCTAssertEqual(dict["NSPrincipalClass"] as? String, "NSApplication")
        XCTAssertEqual(dict["LSUIElement"] as? Bool, true)
        XCTAssertEqual(dict["InputMethodConnectionName"] as? String, InputMethodInstaller.connectionName)
        XCTAssertEqual(dict["InputMethodServerControllerClass"] as? String, InputMethodInstaller.controllerClassName)
        XCTAssertEqual(dict["CFBundleExecutable"] as? String, InputMethodInstaller.executableName)
        XCTAssertEqual(dict["tsInputMethodCharacterRepertoireKey"] as? [String], ["Latn"])
        XCTAssertEqual(dict["tsInputMethodIconFileKey"] as? String, InputMethodInstaller.iconFileName)

        let modeDict = try XCTUnwrap(dict["ComponentInputModeDict"] as? [String: Any])
        XCTAssertEqual(modeDict["tsVisibleInputModeOrderedArrayKey"] as? [String], [InputMethodInstaller.inputModeID])
        let modeList = try XCTUnwrap(modeDict["tsInputModeListKey"] as? [String: [String: Any]])
        let mode = try XCTUnwrap(modeList[InputMethodInstaller.inputModeID])
        XCTAssertEqual(mode["TISInputSourceID"] as? String, InputMethodInstaller.inputModeID)
        XCTAssertEqual(mode["TISIntendedLanguage"] as? String, "en")
        XCTAssertEqual(mode["tsInputModeDefaultStateKey"] as? Bool, true)
        XCTAssertEqual(mode["tsInputModeIsVisibleKey"] as? Bool, true)
        XCTAssertEqual(mode["tsInputModeScriptKey"] as? String, "smRoman")

        let stringsContent = try String(contentsOf: stringsURL, encoding: .utf8)
        XCTAssertTrue(stringsContent.contains("\"\(InputMethodInstaller.inputModeID)\" = \"Rage Dictation\";"))

        let payload = InputMethodHotkeyNotification.userInfo(kind: "flagsChanged", keyCode: 54, modifierFlags: 0x00100010)
        let parsed = try XCTUnwrap(InputMethodHotkeyNotification.parse(payload))
        XCTAssertEqual(parsed.kind, "flagsChanged")
        XCTAssertEqual(parsed.keyCode, 54)
        XCTAssertEqual(parsed.modifierFlags, 0x00100010)
    }
}

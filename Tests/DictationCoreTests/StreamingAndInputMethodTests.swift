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
        let installedBinary = installURL.appendingPathComponent("Contents/MacOS/RageDictationIM")
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installedBinary.path))

        let plistData = try Data(contentsOf: plistURL)
        let raw = try PropertyListSerialization.propertyList(from: plistData, format: nil)
        let dict = try XCTUnwrap(raw as? [String: Any])
        XCTAssertEqual(dict["CFBundleIdentifier"] as? String, InputMethodInstaller.bundleIdentifier)
        XCTAssertEqual(dict["TISInputSourceID"] as? String, InputMethodInstaller.inputSourceID)
        XCTAssertEqual(dict["InputMethodConnectionName"] as? String, InputMethodInstaller.connectionName)
        XCTAssertEqual(dict["InputMethodServerControllerClass"] as? String, InputMethodInstaller.controllerClassName)
        XCTAssertEqual(dict["CFBundleExecutable"] as? String, InputMethodInstaller.executableName)
        XCTAssertEqual(dict["LSBackgroundOnly"] as? Bool, true)
        XCTAssertEqual(dict["tsInputMethodCharacterRepertoireKey"] as? [String], ["Latn"])
    }
}

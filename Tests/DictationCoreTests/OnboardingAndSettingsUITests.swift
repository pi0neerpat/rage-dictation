import Foundation
import XCTest

final class OnboardingAndSettingsUITests: XCTestCase {
    func testMinimumSizesFitThreeKeyboardCardsAndLongestCaption() throws {
        try checkSetupSupport("""
            let layout = SetupLayout.self
            let imageWidth = ceil(150.0 * 564 / 392)
            precondition(layout.cardWidth >= imageWidth + 2 * (7 + 9))
            let caption = "Select Rage Dictation → Add" as NSString
            let width = caption.size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .bold)]).width
            precondition(width + 19 + 7 + 2 * (2 + layout.cardPadding) <= layout.cardWidth)
            let rowWidth = 3 * layout.cardWidth + 2 * layout.cardSpacing + 2 * layout.screenPadding
            precondition(rowWidth == 836)
            precondition(layout.onboardingSize.width >= rowWidth + 17)
            precondition(layout.settingsMinSize.width >= rowWidth + 17 + 20)
            precondition(layout.onboardingSize.height >= 616 && layout.settingsMinSize.height >= 616)
            """)
    }

    func testUntrustedRequestPromptsAndOpensAccessibilityPane() throws {
        try checkSetupSupport("""
            var actions: [String] = []
            AccessibilityPermission.request(isTrusted: { false }, prompt: { actions.append("prompt") },
                                            open: { actions.append($0.absoluteString) })
            precondition(actions == ["prompt", "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"])
            """)
    }

    func testTrustedRequestDoesNotPromptOrOpenSettings() throws {
        try checkSetupSupport("""
            AccessibilityPermission.request(isTrusted: { true }, prompt: { fatalError("unexpected prompt") },
                                            open: { _ in fatalError("unexpected settings navigation") })
            """)
    }

    func testSavedAccessibilityDoesNotStopPollingButExplicitChoiceDoes() throws {
        try checkSetupSupport("""
            UserDefaults.standard.register(defaults: ["textInsertionMode": "accessibility"])
            var state = KeyboardSetupState()
            precondition(state.shouldPoll)
            state.choseAccessibility = true
            precondition(!state.shouldPoll)
            state = KeyboardSetupState()
            precondition(state.shouldPoll)
            state.isActivated = true
            precondition(!state.shouldPoll)
            """)
    }

    private func checkSetupSupport(_ checks: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/RageDictation/SetupWindowSupport.swift"), encoding: .utf8)
        let swift = Process()
        swift.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
        swift.arguments = ["-"]
        let input = Pipe()
        swift.standardInput = input
        try swift.run()
        let script = source + "\nMainActor.assumeIsolated {\n\(checks)\n}"
        try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
        try input.fileHandleForWriting.close()
        swift.waitUntilExit()
        XCTAssertEqual(swift.terminationStatus, 0, file: file, line: line)
    }
}

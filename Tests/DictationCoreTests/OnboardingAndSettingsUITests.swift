import Foundation
import XCTest
@testable import RageDictation

final class OnboardingAndSettingsUITests: XCTestCase {
    func testOnboardingStepCLINames() {
        let names = ["intro", "audio", "keyboard", "practice", "ready"]
        XCTAssertEqual(names.compactMap(OnboardingStep.init(cliName:)), OnboardingStep.allCases)
        XCTAssertNil(OnboardingStep(cliName: "--onboarding"))
    }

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

    func testSetupWindowsKeepMinimumSizesAfterLayoutAndFrameChanges() throws {
        try checkSetupSupport("""
            _ = NSApplication.shared
            for fixed in [true, false] {
                let size = fixed ? SetupLayout.onboardingSize : SetupLayout.settingsMinSize
                let style: NSWindow.StyleMask = fixed
                    ? [.titled, .closable, .fullSizeContentView]
                    : [.titled, .closable, .resizable]
                let window = SetupWindow(contentRect: NSRect(origin: .zero, size: size),
                                         styleMask: style, backing: .buffered, defer: false)
                if fixed {
                    window.titleVisibility = .hidden
                    window.titlebarAppearsTransparent = true
                    window.toolbar = NSToolbar(identifier: "test")
                    window.toolbarStyle = .unified
                }
                window.host(Color.clear.frame(minWidth: size.width, minHeight: size.height),
                            minimumContentSize: size)
                if fixed { window.contentMaxSize = size }
                precondition(window.level == .normal)
                for _ in 0..<2 {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
                    precondition(window.contentMinSize == size, "\\(window.contentMinSize) != \\(size)")
                    precondition(window.minSize == window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size)
                    window.setContentSize(NSSize(width: 400, height: 400))
                    precondition(window.frame.width >= size.width)
                    window.setFrame(NSRect(x: 0, y: 0, width: 350, height: 350), display: false)
                    precondition(window.frame.width >= size.width)
                    window.setFrame(NSRect(x: 0, y: 0, width: 350, height: 350), display: false, animate: false)
                    precondition(window.frame.width >= size.width)
                }
            }
            """)
    }

    func testTrustedRequestDoesNotPromptOrOpenSettings() throws {
        try checkSetupSupport("""
            AccessibilityPermission.request(isTrusted: { true }, prompt: { fatalError("unexpected prompt") },
                                            open: { _ in fatalError("unexpected settings navigation") })
            """)
    }

    func testKeyboardPollingContinuesAfterActivationUntilUserChoosesAccessibility() throws {
        try checkSetupSupport("""
            UserDefaults.standard.register(defaults: ["textInsertionMode": "accessibility"])
            var state = KeyboardSetupState()
            precondition(state.shouldPoll)
            state.choseAccessibility = true
            precondition(!state.shouldPoll)
            state = KeyboardSetupState()
            precondition(state.shouldPoll)
            state.isActivated = true
            precondition(state.shouldPoll)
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

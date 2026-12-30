import AppKit
import Foundation
import SwiftUI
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

    @MainActor
    func testPracticeHotkeyButtonKeepsItsRenderedYAcrossInstructionStates() {
        _ = NSApplication.shared
        let keycap = OnboardingKeycap(label: "Right ⌘", pressed: false, dark: false)
        let instructions = [
            OnboardingPracticeInstruction(phase: .idle, promptStage: .holdToTalk, pointerDown: false, keycap: keycap, onFinish: {}),
            OnboardingPracticeInstruction(phase: .hold, promptStage: .holdToTalk, pointerDown: false, keycap: keycap, onFinish: {}),
            OnboardingPracticeInstruction(phase: .hold, promptStage: .holdToTalk, pointerDown: true, keycap: keycap, onFinish: {}),
            OnboardingPracticeInstruction(phase: .handsFree, promptStage: .handsFree, pointerDown: false, keycap: keycap, onFinish: {}),
            OnboardingPracticeInstruction(phase: .transcribing, promptStage: .holdToTalk, pointerDown: false, keycap: keycap, onFinish: {}),
            OnboardingPracticeInstruction(phase: .idle, promptStage: .handsFree, pointerDown: false, keycap: keycap, onFinish: {}),
            OnboardingPracticeInstruction(phase: .idle, promptStage: .complete, pointerDown: false, keycap: keycap, onFinish: {})
        ]

        let positions = instructions.map { instruction in
            let measuredY = PracticeButtonY()
            let content = PracticeLayoutMeasurement(instruction: AnyView(instruction)) { measuredY.value = $0 }
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 562, height: 400),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: content)
            window.makeKeyAndOrderFront(nil)
            window.displayIfNeeded()
            window.contentView?.needsLayout = true
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            let y = measuredY.value
            window.close()
            return y
        }

        XCTAssertTrue(positions.allSatisfy { $0 > 0 })
        XCTAssertEqual(Set(positions).count, 1, "Change Hotkey moved between practice instruction states")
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

private final class PracticeButtonY {
    var value: CGFloat = 0
}

private struct PracticeLayoutMeasurement: View {
    let instruction: AnyView
    let onButtonY: (CGFloat) -> Void

    var body: some View {
        OnboardingPracticeControls(instruction: instruction, control: measuredButton)
            .frame(width: 562, height: 400, alignment: .top)
            .coordinateSpace(name: "practice")
    }

    private var measuredButton: some View {
        Button("Change Hotkey") {}
            .buttonStyle(.bordered)
            .controlSize(.small)
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.frame(in: .named("practice")).minY
            } action: { onButtonY($0) }
    }
}

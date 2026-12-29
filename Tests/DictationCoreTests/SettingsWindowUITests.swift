import AppKit
import DictationCore
import XCTest
@testable import RageDictation

final class SettingsWindowUITests: XCTestCase {
    func testTabMetadata() {
        XCTAssertEqual(SettingsTab.allCases, [.setup, .models, .about])
        XCTAssertEqual(SettingsTab.allCases.map(\.title), ["Setup", "Models", "About"])
        let identifiers = SettingsTab.allCases.map(\.toolbarIdentifier)
        XCTAssertEqual(identifiers.map(\.rawValue), ["settings.setup", "settings.models", "settings.about"])
        for tab in SettingsTab.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title))
        }
    }

    func testEngineModelUsage() {
        XCTAssertFalse(SpeechEngine.speechAnalyzer.usesLocalModels)
        XCTAssertTrue(SpeechEngine.whisperCpp.usesLocalModels)
        XCTAssertTrue(SpeechEngine.parakeet.usesLocalModels)
    }

    @MainActor
    func testNativeToolbarAndMinimumSize() async throws {
        try withSettingsController { controller, window in
            let toolbar = try XCTUnwrap(window.toolbar)
            XCTAssertEqual(window.toolbarStyle, .preference)
            XCTAssertEqual(window.titleVisibility, .visible)
            XCTAssertEqual(toolbar.displayMode, .iconAndLabel)
            XCTAssertEqual(window.titlebarSeparatorStyle, .line)
            XCTAssertFalse(toolbar.allowsUserCustomization)
            XCTAssertFalse(toolbar.autosavesConfiguration)

            let identifiers = SettingsTab.allCases.map(\.toolbarIdentifier)
            XCTAssertEqual(controller.toolbarDefaultItemIdentifiers(toolbar), identifiers)
            XCTAssertEqual(controller.toolbarAllowedItemIdentifiers(toolbar), identifiers)
            XCTAssertEqual(controller.toolbarSelectableItemIdentifiers(toolbar), identifiers)
            XCTAssertEqual(toolbar.items.map(\.itemIdentifier), identifiers)
            XCTAssertEqual(toolbar.items.map(\.label), SettingsTab.allCases.map(\.title))
            XCTAssertTrue(toolbar.items.allSatisfy { $0.image != nil })
            XCTAssertEqual(window.title, "Setup")
            XCTAssertEqual(toolbar.selectedItemIdentifier, SettingsTab.setup.toolbarIdentifier)

            controller.selectedTab = .about
            XCTAssertEqual(window.title, "About")
            XCTAssertEqual(toolbar.selectedItemIdentifier, SettingsTab.about.toolbarIdentifier)

            controller.speechEngine = .speechAnalyzer
            let modelsItem = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == SettingsTab.models.toolbarIdentifier })
            XCTAssertTrue(modelsItem.isEnabled)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(modelsItem.action), to: modelsItem.target, from: modelsItem))
            XCTAssertEqual(controller.selectedTab, .models)
            XCTAssertEqual(window.title, "Models")
            XCTAssertEqual(toolbar.selectedItemIdentifier, SettingsTab.models.toolbarIdentifier)

            XCTAssertEqual(window.contentMinSize, SetupLayout.settingsMinSize)
            XCTAssertEqual(window.minSize, window.frameRect(forContentRect: NSRect(origin: .zero, size: SetupLayout.settingsMinSize)).size)
            window.setFrame(NSRect(x: 0, y: 0, width: 350, height: 350), display: false)
            XCTAssertGreaterThanOrEqual(window.frame.width, SetupLayout.settingsMinSize.width)
        }
    }

    @MainActor
    func testSetupNavigationPreservesDeepLinkAndResetsNormalEntry() async throws {
        try withSettingsController { controller, window in
            controller.defaults.set(true, forKey: "hasCompletedOnboarding")
            controller.speechEngine = .speechAnalyzer
            for previousStep in [OnboardingStep.keyboard, .practice] {
                controller.openSetup(step: previousStep)
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                controller.selectedTab = .models
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                controller.openSetup(step: .audio)
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                XCTAssertEqual(controller.selectedTab, .setup)
                XCTAssertEqual(controller.setupStep, .audio)
                XCTAssertEqual(window.toolbar?.selectedItemIdentifier, SettingsTab.setup.toolbarIdentifier)
            }

            controller.show(tab: .setup)
            XCTAssertEqual(controller.setupStep, .intro)

            controller.setupStep = .audio
            let setupItem = try XCTUnwrap(window.toolbar?.items.first)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(setupItem.action), to: setupItem.target, from: setupItem))
            XCTAssertEqual(controller.selectedTab, .setup)
            XCTAssertEqual(controller.setupStep, .intro)
        }
    }

    @MainActor
    func testShortcutRecordingStopsWhenLeavingPracticeInEitherWindow() async throws {
        for standalone in [false, true] {
            var recordingChanges: [Bool] = []
            try withSettingsController(setRecordingHotkey: { recordingChanges.append($0) }) { controller, _ in
                if standalone {
                    controller.showOnboardingSheet(initialStep: .practice)
                } else {
                    controller.openSetup(step: .practice)
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                controller.startRecordingShortcut()
                XCTAssertTrue(controller.isRecordingShortcut)
                if standalone {
                    controller.finishOnboarding()
                } else {
                    controller.selectedTab = .models
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                XCTAssertFalse(controller.isRecordingShortcut)
                XCTAssertEqual(recordingChanges, [true, false])
                controller.stopRecordingShortcut()
            }
        }
    }

    @MainActor
    private func withSettingsController(
        setRecordingHotkey: @escaping (Bool) -> Void = { _ in },
        _ test: (SettingsWindowController, NSWindow) throws -> Void
    ) throws {
        let app = NSApplication.shared
        let activationPolicy = app.activationPolicy()
        defer { app.setActivationPolicy(activationPolicy) }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let suite = "SettingsWindowUITests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let controller = SettingsWindowController(
            stateDirectory: directory,
            modelsDir: directory,
            defaults: defaults,
            select: { _ in },
            download: { _ in },
            cancel: {},
            delete: { _ in },
            onPermissionsUpdated: {},
            selectEngine: { _ in },
            selectTextInsertionMode: { _ in },
            setHotkey: { _ in },
            setRecordingHotkey: setRecordingHotkey,
            onActivateLicense: { _ in },
            onDeactivateLicense: {},
            onBuyLicense: {},
            onboardingCapture: { _, _, _ in }
        )
        let window = try XCTUnwrap(controller.window)
        defer {
            if window.isVisible {
                // Drain the controller's deferred window activation before cleanup.
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            window.orderOut(nil)
            window.contentViewController = nil
        }
        try test(controller, window)
    }
}

import AppKit
import DictationCore
import ServiceManagement
import SwiftUI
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
    func testKeyboardAccessibilityAndPracticeFitStandaloneWindow() async throws {
        let inputMethod = InputMethodInstaller.status()
        try XCTSkipIf(inputMethod.isEnabled && !inputMethod.isSelected,
                      "Opening Keyboard setup would switch the active input source")
        try withSettingsController { controller, _ in
            let size = SetupLayout.onboardingSize
            XCTAssertEqual(size, NSSize(width: 856, height: 616))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            defer { window.close() }

            for (step, mode) in [
                (OnboardingStep.keyboard, TextInsertionMode.inputMethod),
                (.keyboard, .accessibility),
                (.practice, .inputMethod)
            ] {
                mode.save(to: controller.defaults)
                controller.setupStep = step
                let host = NSHostingView(
                    rootView: OnboardingFlowView(controller: controller, isStandalone: true, onDone: {})
                )
                window.contentView = host
                window.setContentSize(size)
                window.orderFrontRegardless()
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                host.layoutSubtreeIfNeeded()

                let scrollView = try XCTUnwrap(firstScrollView(in: host), "\(step) / \(mode)")
                XCTAssertEqual(host.frame.size, size)
                XCTAssertLessThanOrEqual(scrollView.contentView.documentRect.height, scrollView.documentVisibleRect.height + 1,
                                         "\(step) / \(mode) needs vertical scrolling")
                XCTAssertLessThanOrEqual(scrollView.contentView.documentRect.width, scrollView.documentVisibleRect.width + 1,
                                         "\(step) / \(mode) needs horizontal scrolling")
            }
        }
    }

    @MainActor
    func testStandaloneReadyRegistersOnceWithoutOpeningSettings() async throws {
        for registeredStatus in [SMAppService.Status.enabled, .requiresApproval] {
            var status = SMAppService.Status.notRegistered
            var registrations = 0
            var menuRefreshes = 0
            let manager = LoginItemManager(
                status: { status },
                register: { registrations += 1; status = registeredStatus },
                unregister: { status = .notRegistered },
                openSettings: { XCTFail("Default registration must stay quiet") }
            )
            try withSettingsController(loginItemManager: manager, onLoginItemChanged: { menuRefreshes += 1 }) { controller, _ in
                controller.showOnboardingSheet(initialStep: .ready)
                defer { controller.finishOnboarding() }
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                XCTAssertEqual(controller.loginItemStatus, registeredStatus)
                XCTAssertNil(controller.loginItemError)
                XCTAssertEqual(registrations, 1)
                XCTAssertEqual(menuRefreshes, 1)

                controller.setLoginItemEnabled(false)
                XCTAssertEqual(controller.loginItemStatus, .notRegistered)
                XCTAssertEqual(menuRefreshes, 2)
                controller.setupStep = .intro
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                controller.setupStep = .ready
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                XCTAssertEqual(controller.loginItemStatus, .notRegistered)
                XCTAssertEqual(registrations, 1)
            }
        }
    }

    @MainActor
    func testSettingsReadySyncsLiveStatusAndAppliesExplicitChanges() async throws {
        var status = SMAppService.Status.enabled
        var registrations = 0
        var settingsOpens = 0
        var menuRefreshes = 0
        let manager = LoginItemManager(
            status: { status },
            register: { registrations += 1; status = .requiresApproval },
            unregister: { status = .notRegistered },
            openSettings: { settingsOpens += 1 }
        )
        try withSettingsController(loginItemManager: manager, onLoginItemChanged: { menuRefreshes += 1 }) { controller, _ in
            status = .notFound
            controller.openSetup(step: .ready)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertEqual(controller.loginItemStatus, .notFound)
            XCTAssertEqual(registrations, 0)
            let beforeEnabling = menuRefreshes

            controller.setLoginItemEnabled(true)
            XCTAssertEqual(controller.loginItemStatus, .requiresApproval)
            XCTAssertEqual(registrations, 1)
            XCTAssertEqual(settingsOpens, 1)
            XCTAssertEqual(menuRefreshes, beforeEnabling + 1)

            status = .enabled
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            XCTAssertEqual(controller.loginItemStatus, .enabled)

            let beforeDisabling = menuRefreshes
            controller.setLoginItemEnabled(false)
            XCTAssertEqual(controller.loginItemStatus, .notRegistered)
            XCTAssertEqual(settingsOpens, 1)
            XCTAssertEqual(menuRefreshes, beforeDisabling + 1)
            XCTAssertNil(controller.loginItemError)
        }
    }

    @MainActor
    func testStandaloneReadyRegistrationFailureStaysInline() async throws {
        var settingsOpens = 0
        var menuRefreshes = 0
        let manager = LoginItemManager(
            status: { .notRegistered },
            register: { throw CocoaError(.fileWriteNoPermission) },
            unregister: { XCTFail("Registration failed") },
            openSettings: { settingsOpens += 1 }
        )
        try withSettingsController(loginItemManager: manager, onLoginItemChanged: { menuRefreshes += 1 }) { controller, _ in
            controller.showOnboardingSheet(initialStep: .ready)
            defer { controller.finishOnboarding() }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertEqual(controller.loginItemStatus, .notRegistered)
            XCTAssertNotNil(controller.loginItemError)
            XCTAssertEqual(settingsOpens, 0)
            XCTAssertEqual(menuRefreshes, 1)
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            XCTAssertNotNil(controller.loginItemError)
            controller.openLoginItemsSettings()
            XCTAssertEqual(settingsOpens, 1)
        }
    }

    private func firstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        return view.subviews.lazy.compactMap { self.firstScrollView(in: $0) }.first
    }

    @MainActor
    private func withSettingsController(
        setRecordingHotkey: @escaping (Bool) -> Void = { _ in },
        loginItemManager: LoginItemManager = LoginItemManager(
            status: { .notRegistered }, register: {}, unregister: {}, openSettings: {}
        ),
        onLoginItemChanged: @escaping () -> Void = {},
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
            onboardingCapture: { _, _, _ in },
            loginItemManager: loginItemManager,
            onLoginItemChanged: onLoginItemChanged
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

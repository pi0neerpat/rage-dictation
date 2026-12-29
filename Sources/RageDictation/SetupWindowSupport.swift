import AppKit
import ApplicationServices
import SwiftUI

enum SetupLayout {
    static let screenPadding: CGFloat = 34
    static let cardSpacing: CGFloat = 12
    static let cardPadding: CGFloat = 9
    static let imageInset: CGFloat = 7
    static let imageHeight: CGFloat = 150
    static let addImageAspect: CGFloat = 564 / 392
    static let cardWidth = ceil(imageHeight * addImageAspect) + 2 * (imageInset + cardPadding)
    private static let rowWidth = 3 * cardWidth + 2 * cardSpacing + 2 * screenPadding
    private static let scrollbarAllowance: CGFloat = 20
    private static let tabInsets: CGFloat = 20
    static let onboardingSize = NSSize(width: rowWidth + scrollbarAllowance, height: 616)
    static let settingsMinSize = NSSize(width: onboardingSize.width + tabInsets, height: onboardingSize.height)
}

struct KeyboardSetupState {
    var choseAccessibility = false
    var isActivated = false
    var didAutoSelect = false

    var shouldPoll: Bool { !choseAccessibility }
}

final class SetupWindow: NSWindow {
    func host<Content: View>(_ view: Content, minimumContentSize: NSSize) {
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = []
        // Keep SwiftUI below the root content view so it cannot overwrite the window's size limits.
        let container = NSViewController()
        container.view = NSView(frame: NSRect(origin: .zero, size: minimumContentSize))
        container.addChild(hosting)
        hosting.view.frame = container.view.bounds
        hosting.view.autoresizingMask = [.width, .height]
        container.view.addSubview(hosting.view)
        contentViewController = container
        // AppKit derives the frame minimum from this content minimum.
        contentMinSize = minimumContentSize
        setContentSize(minimumContentSize)
    }

    override func setFrame(_ frameRect: NSRect, display: Bool) {
        super.setFrame(frameClampedToMinimum(frameRect), display: display)
    }

    override func setFrame(_ frameRect: NSRect, display: Bool, animate: Bool) {
        super.setFrame(frameClampedToMinimum(frameRect), display: display, animate: animate)
    }

    private func frameClampedToMinimum(_ frame: NSRect) -> NSRect {
        var result = frame
        result.size.width = max(frame.width, minSize.width)
        result.size.height = max(frame.height, minSize.height)
        return result
    }
}

enum AccessibilityPermission {
    @MainActor
    static func request(
        isTrusted: () -> Bool = AXIsProcessTrusted,
        prompt: () -> Void = {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        },
        open: (URL) -> Void = openSettings
    ) {
        guard !isTrusted() else { return }
        prompt()
        open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    private static func openSettings(_ url: URL) {
        let workspace = NSWorkspace.shared
        let settings = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences")
            ?? URL(fileURLWithPath: "/System/Applications/System Settings.app", isDirectory: true)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        workspace.open([url], withApplicationAt: settings, configuration: configuration) { _, error in
            guard let error else { return }
            NSLog("Could not open Accessibility settings: %@", error.localizedDescription)
            workspace.openApplication(at: settings, configuration: configuration)
        }
    }
}

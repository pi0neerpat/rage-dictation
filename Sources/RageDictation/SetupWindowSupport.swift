import AppKit
import ApplicationServices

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
    var attemptedAutoSelect = false

    var shouldPoll: Bool { !isActivated && !choseAccessibility }
}

enum AccessibilityPermission {
    @MainActor
    static func request(
        isTrusted: () -> Bool = AXIsProcessTrusted,
        prompt: () -> Void = {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        },
        open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    ) {
        guard !isTrusted() else { return }
        prompt()
        open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

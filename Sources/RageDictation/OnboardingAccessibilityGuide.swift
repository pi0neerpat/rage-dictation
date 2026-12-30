import AppKit
import DictationCore
import SwiftUI

struct AccessibilityGuideCard: Equatable {
    let number: Int
    let action: String
    let imageName: String
    let aspectRatio: CGFloat
    let highlightRect: CGRect
    let circularHighlight: Bool
}

enum OnboardingAccessibilityGuide {
    static let overrideMinimumVersion = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
    #if RAGE_COMMERCIAL_BUILD
    private static let bundleName = "Rage Dictation.app"
    #else
    private static let bundleName = "RageDictation.app"
    #endif

    static func usesSystemProtectionOverride(version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        let minimum = overrideMinimumVersion
        return (version.majorVersion, version.minorVersion, version.patchVersion)
            >= (minimum.majorVersion, minimum.minorVersion, minimum.patchVersion)
    }

    static func title(version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        usesSystemProtectionOverride(version: version) ? "Allow Accessibility Access" : "Add Rage Dictation to Accessibility"
    }

    static func summary(version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        if usesSystemProtectionOverride(version: version) {
            return "Add \(bundleName) in Privacy & Security → System & App Protection Override so it can type into your apps."
        }
        return "Add \(bundleName) in Privacy & Security → Accessibility so it can type into your apps."
    }

    static func cards(version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> [AccessibilityGuideCard] {
        if usesSystemProtectionOverride(version: version) {
            return [
                AccessibilityGuideCard(
                    number: 1, action: "Click **+**", imageName: "accessibility-override-plus",
                    aspectRatio: 486 / 314, highlightRect: CGRect(x: 0.008, y: 0.875, width: 0.066, height: 0.102),
                    circularHighlight: true
                ),
                AccessibilityGuideCard(
                    number: 2, action: "Click **Override System Protections**", imageName: "accessibility-override-choose",
                    aspectRatio: 540 / 339, highlightRect: CGRect(x: 0.036, y: 0.865, width: 0.368, height: 0.082),
                    circularHighlight: false
                )
            ]
        }
        return [
            AccessibilityGuideCard(
                number: 1, action: "Click **+**", imageName: "accessibility-plus",
                aspectRatio: 476 / 408, highlightRect: CGRect(x: 0.014, y: 0.916, width: 0.068, height: 0.078),
                circularHighlight: true
            ),
            AccessibilityGuideCard(
                number: 2, action: "Select **\(bundleName)** → **Open**", imageName: "accessibility-legacy-open",
                aspectRatio: 476 / 426, highlightRect: CGRect(x: 0.818, y: 0.914, width: 0.156, height: 0.074),
                circularHighlight: false
            )
        ]
    }

    static func initialStep2Mode(savedMode: TextInsertionMode?) -> TextInsertionMode {
        savedMode ?? .inputMethod
    }

    static func step2Mode(savedMode: TextInsertionMode?, selection: TextInsertionMode?) -> TextInsertionMode {
        selection ?? initialStep2Mode(savedMode: savedMode)
    }
}

enum OnboardingStepProgressPolicy {
    static func shouldLockSteps(hasCompletedOnboarding: Bool) -> Bool {
        !hasCompletedOnboarding
    }

    static func canNavigate(to step: OnboardingStep, furthestStep: OnboardingStep, hasCompletedOnboarding: Bool) -> Bool {
        hasCompletedOnboarding || step.rawValue <= furthestStep.rawValue
    }

    static func canContinue(stepSatisfied: Bool, hasCompletedOnboarding: Bool) -> Bool {
        hasCompletedOnboarding || stepSatisfied
    }
}

extension View {
    func pointingHandCursor() -> some View {
        modifier(PointingHandCursor())
    }
}

private struct PointingHandCursor: ViewModifier {
    @State private var cursorPushed = false

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(.link)
        } else {
            content
                .onHover { hovering in
                    if hovering && !cursorPushed {
                        NSCursor.pointingHand.push()
                        cursorPushed = true
                    } else if !hovering {
                        popCursor()
                    }
                }
                .onDisappear { popCursor() }
        }
    }

    private func popCursor() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
    }
}

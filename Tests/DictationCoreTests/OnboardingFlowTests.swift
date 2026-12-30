import AppKit
import DictationCore
import XCTest
@testable import RageDictation

final class OnboardingFlowTests: XCTestCase {
    func testAccessibilityOverrideVersionBoundary() {
        for (version, expected) in [
            (version(26, 2, 0), false),
            (version(27, 2, 9), false),
            (version(27, 3, 0), true),
            (version(27, 4, 0), true),
            (version(28, 0, 0), true)
        ] {
            XCTAssertEqual(OnboardingAccessibilityGuide.usesSystemProtectionOverride(version: version), expected)
        }
    }

    func testAccessibilityGuideNamesTheCorrectPaneAndBundle() {
        let legacy = version(27, 2, 9)
        let modern = version(27, 3, 0)
        #if RAGE_COMMERCIAL_BUILD
        let bundle = "Rage Dictation.app"
        #else
        let bundle = "RageDictation.app"
        #endif
        XCTAssertTrue(OnboardingAccessibilityGuide.summary(version: legacy).contains("Privacy & Security → Accessibility"))
        XCTAssertTrue(OnboardingAccessibilityGuide.cards(version: legacy)[1].action.contains(bundle))
        XCTAssertTrue(OnboardingAccessibilityGuide.summary(version: modern).contains("Privacy & Security → System & App Protection Override"))
        XCTAssertTrue(OnboardingAccessibilityGuide.cards(version: modern)[1].action.contains("Override System Protections"))
    }

    func testAccessibilityCardsMatchScreenshotAssets() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let resources = repository.appendingPathComponent("Resources/Onboarding", isDirectory: true)
        for (version, names) in [
            (version(27, 2, 9), ["accessibility-plus", "accessibility-legacy-open"]),
            (version(27, 3, 0), ["accessibility-override-plus", "accessibility-override-choose"])
        ] {
            let cards = OnboardingAccessibilityGuide.cards(version: version)
            XCTAssertEqual(cards.map(\.imageName), names)
            XCTAssertEqual(cards.map(\.number), [1, 2])
            XCTAssertEqual(cards.map(\.circularHighlight), [true, false])
            for card in cards {
                XCTAssertFalse(card.action.isEmpty)
                XCTAssertTrue(card.action.contains("**"))
                XCTAssertGreaterThan(card.aspectRatio, 0)
                let rect = card.highlightRect
                XCTAssertGreaterThan(rect.width, 0)
                XCTAssertGreaterThan(rect.height, 0)
                XCTAssertGreaterThan(rect.minX, 0)
                XCTAssertGreaterThan(rect.minY, 0)
                XCTAssertLessThan(rect.maxX, 1)
                XCTAssertLessThan(rect.maxY, 1)

                let url = resources.appendingPathComponent(card.imageName).appendingPathExtension("png")
                let image = try XCTUnwrap(NSImage(contentsOf: url), "Could not load \(url.path)")
                let bitmap = try XCTUnwrap(image.representations.compactMap { $0 as? NSBitmapImageRep }.first)
                XCTAssertEqual(card.aspectRatio, CGFloat(bitmap.pixelsWide) / CGFloat(bitmap.pixelsHigh), accuracy: 0.01)
            }
        }
    }

    func testStep2InitialModeUsesOnlyAnExplicitSavedPreference() throws {
        let suite = "OnboardingFlowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let guide = OnboardingAccessibilityGuide.self
        XCTAssertNil(TextInsertionMode.saved(in: defaults))
        XCTAssertEqual(TextInsertionMode.load(from: defaults), .accessibility)
        XCTAssertEqual(guide.initialStep2Mode(savedMode: TextInsertionMode.saved(in: defaults)), .inputMethod)

        defaults.set("invalid", forKey: TextInsertionMode.defaultsKey)
        XCTAssertNil(TextInsertionMode.saved(in: defaults))
        XCTAssertEqual(TextInsertionMode.load(from: defaults), .accessibility)
        XCTAssertEqual(guide.initialStep2Mode(savedMode: TextInsertionMode.saved(in: defaults)), .inputMethod)

        for savedMode in TextInsertionMode.allCases {
            savedMode.save(to: defaults)
            XCTAssertEqual(TextInsertionMode.saved(in: defaults), savedMode)
            XCTAssertEqual(guide.initialStep2Mode(savedMode: TextInsertionMode.saved(in: defaults)), savedMode)
        }
    }

    func testStep2ModeCanSwitchEitherWayRegardlessOfSavedMode() {
        let guide = OnboardingAccessibilityGuide.self
        for savedMode: TextInsertionMode? in [nil, .accessibility, .inputMethod] {
            XCTAssertEqual(guide.step2Mode(savedMode: savedMode, selection: nil), savedMode ?? .inputMethod)
            XCTAssertEqual(guide.step2Mode(savedMode: savedMode, selection: .accessibility), .accessibility)
            XCTAssertEqual(guide.step2Mode(savedMode: savedMode, selection: .inputMethod), .inputMethod)
        }
    }

    func testStepProgressPolicyForFirstRunAndReturningUsers() {
        let policy = OnboardingStepProgressPolicy.self
        for completed in [false, true] {
            XCTAssertEqual(policy.shouldLockSteps(hasCompletedOnboarding: completed), !completed)
            XCTAssertTrue(policy.canNavigate(to: .audio, furthestStep: .keyboard, hasCompletedOnboarding: completed))
            XCTAssertTrue(policy.canNavigate(to: .keyboard, furthestStep: .keyboard, hasCompletedOnboarding: completed))
            XCTAssertEqual(policy.canNavigate(to: .practice, furthestStep: .keyboard, hasCompletedOnboarding: completed), completed)
            XCTAssertTrue(policy.canContinue(stepSatisfied: true, hasCompletedOnboarding: completed))
            XCTAssertEqual(policy.canContinue(stepSatisfied: false, hasCompletedOnboarding: completed), completed)
        }
    }

    private func version(_ major: Int, _ minor: Int, _ patch: Int) -> OperatingSystemVersion {
        OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: patch)
    }
}

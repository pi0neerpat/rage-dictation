import AppKit

enum OnboardingResources {
    /// Loads bundled onboarding guide PNGs: "step1-edit", "step2-plus", "step3-add".
    static func keyboardStepImage(named name: String) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Onboarding")
            ?? Bundle.main.url(forResource: name, withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }
}

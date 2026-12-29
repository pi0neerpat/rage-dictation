import Foundation
import XCTest
@testable import DictationCore

final class InputMethodInstallerTests: XCTestCase {
    private typealias Installer = InputMethodInstaller
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var bundled: URL { root.appendingPathComponent("Resources/RageDictationIM.app") }
    private var installed: URL { root.appendingPathComponent("Input Methods/RageDictationIM.app") }
    private let executable = "Contents/MacOS/RageDictationIM"
    private let info = "Contents/Info.plist"
    private let baseStrings = "Contents/Resources/Base.lproj/InfoPlist.strings"

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    func testTahoeThirdPartyEntryOverridesBuiltInOnlyHIToolbox() {
        let entry = ["Bundle ID": "com.patrickgallagher.inputmethod.RageDictation",
                     "Input Mode": "com.patrickgallagher.inputmethod.RageDictation.dictation",
                     "InputSourceKind": "Input Mode"]
        XCTAssertTrue(Installer.resolveIsEnabled(
            thirdPartyEntries: [entry], hitoolboxEntries: [["KeyboardLayout Name": "U.S."]]
        ))
    }

    func testLegacyAndThirdPartyListsAcceptModeOrBundleWithoutMode() {
        for entry in [["Input Mode": Installer.inputModeID], ["Bundle ID": Installer.bundleIdentifier]] {
            XCTAssertTrue(Installer.resolveIsEnabled(thirdPartyEntries: nil, hitoolboxEntries: [entry]))
            XCTAssertTrue(Installer.resolveIsEnabled(thirdPartyEntries: [entry], hitoolboxEntries: nil))
        }
    }

    func testMissingOrUnrelatedPreferencesDoNotEnableDefaultChildMode() {
        XCTAssertFalse(Installer.resolveIsEnabled(thirdPartyEntries: nil, hitoolboxEntries: nil))
        XCTAssertFalse(Installer.resolveIsEnabled(thirdPartyEntries: [], hitoolboxEntries: []))
        let unrelated: [Any] = ["invalid", ["Input Mode": 1], ["Bundle ID": "com.apple.PressAndHold"],
                                ["Bundle ID": "org.example.im", "Input Mode": Installer.inputModeID],
                                ["Bundle ID": Installer.bundleIdentifier, "Input Mode": "\(Installer.bundleIdentifier).other"],
                                ["Bundle ID": "org.example.im", "Input Mode": "org.example.im.dictation"]]
        XCTAssertFalse(Installer.resolveIsEnabled(thirdPartyEntries: unrelated, hitoolboxEntries: unrelated))
    }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/\(tool)")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, tool)
    }

    private func makeBundle() throws {
        try Installer.assembleBundle(binaryURL: URL(fileURLWithPath: "/usr/bin/true"), at: bundled)
        try run("codesign", ["--force", "--sign", "-", "--options", "runtime", bundled.path])
    }

    private func install() throws {
        try Installer.installAndRegister(binaryURL: root.appendingPathComponent("missing"), installURL: installed,
                                         registerWithTIS: false, bundledAppURL: bundled)
    }

    private var needsUpgrade: Bool {
        Installer.needsInstallOrUpgrade(installURL: installed, bundledAppURL: bundled)
    }

    func testPrebuiltInstallPreservesSignatureAndCleansQuarantineOnlyOnCopy() throws {
        try makeBundle()
        XCTAssertTrue(needsUpgrade)
        let quarantine = "com.apple.quarantine"
        for path in [bundled, bundled.appendingPathComponent(executable)] {
            try run("xattr", ["-w", quarantine, "0081;67500000;Safari;", path.path])
        }
        try install()
        XCTAssertFalse(needsUpgrade)
        XCTAssertTrue(FileManager.default.contentsEqual(atPath: installed.path, andPath: bundled.path))
        try run("codesign", ["--verify", "--strict", installed.path])
        for path in [installed, installed.appendingPathComponent(executable)] {
            XCTAssertEqual(getxattr(path.path, quarantine, nil, 0, 0, 0), -1)
            XCTAssertEqual(errno, ENOATTR)
        }
        XCTAssertGreaterThan(getxattr(bundled.path, quarantine, nil, 0, 0, 0), 0)
        try run("xattr", ["-w", quarantine, "0081;67500000;Safari;", installed.appendingPathComponent(executable).path])
        XCTAssertTrue(needsUpgrade)
        try install()
        XCTAssertFalse(needsUpgrade)
    }

    func testResigningSameBuildRequiresUpgrade() throws {
        try makeBundle()
        try install()
        try run("codesign", ["--force", "--sign", "-", installed.path])
        XCTAssertTrue(needsUpgrade)
        try install()
        XCTAssertFalse(needsUpgrade)
    }

    func testSameVersionChangesAndMissingResourcesRequireCleanUpgrade() throws {
        try makeBundle()
        try install()
        XCTAssertFalse(needsUpgrade)
        for path in [executable, info, baseStrings, "Contents/Resources/en.lproj/InfoPlist.strings",
                     "Contents/Resources/RageDictationIM.tiff", "Contents/_CodeSignature/CodeResources"] {
            let file = installed.appendingPathComponent(path)
            if path == executable || path == info {
                try Data("changed".utf8).write(to: file)
            } else {
                try FileManager.default.removeItem(at: file)
            }
            XCTAssertTrue(needsUpgrade, path)
            try install()
            XCTAssertFalse(needsUpgrade, path)
        }
        let plist = installed.appendingPathComponent(info)
        var dictionary = Installer.infoPlistDictionary()
        XCTAssertEqual(dictionary.removeValue(forKey: "CFBundleLocalizations") as? [String], ["en"])
        try PropertyListSerialization.data(fromPropertyList: dictionary, format: .xml, options: 0).write(to: plist)
        let obsolete = installed.appendingPathComponent("Contents/Resources/old.tiff")
        XCTAssertTrue(needsUpgrade)
        try Data().write(to: obsolete)
        try install()
        XCTAssertFalse(FileManager.default.fileExists(atPath: obsolete.path))
        XCTAssertFalse(needsUpgrade)
    }

    func testDamagedSourceLeavesPreviousInstallationIntact() throws {
        try makeBundle()
        try install()
        try Data("corrupt".utf8).write(to: bundled.appendingPathComponent(baseStrings))
        XCTAssertThrowsError(try install())
        try FileManager.default.removeItem(at: bundled.appendingPathComponent(executable))
        XCTAssertThrowsError(try install())
        try run("codesign", ["--verify", "--strict", installed.path])
    }
}

import Darwin
import Foundation
import ServiceManagement
import XCTest
@testable import RageDictation

final class LoginItemManagerTests: XCTestCase {
    private typealias Status = SMAppService.Status
    private let serviceErrorDomain = "SMAppServiceErrorDomain"

    func testEnabledUnregisters() throws {
        var status = Status.enabled
        var unregisterCount = 0
        let manager = LoginItemManager(
            status: { status },
            register: {},
            unregister: { unregisterCount += 1; status = .notRegistered },
            openSettings: { XCTFail("Settings should stay closed") }
        )

        try manager.toggle()

        XCTAssertEqual(unregisterCount, 1)
        XCTAssertEqual(status, .notRegistered)
    }

    func testRequiresApprovalOpensSettingsWithoutRegistering() throws {
        var registerCount = 0
        var openCount = 0
        let manager = LoginItemManager(
            status: { .requiresApproval },
            register: { registerCount += 1 },
            unregister: {},
            openSettings: { openCount += 1 }
        )

        try manager.toggle()

        XCTAssertEqual(registerCount, 0)
        XCTAssertEqual(openCount, 1)
    }

    func testNotRegisteredRegisters() throws {
        var status = Status.notRegistered
        let manager = LoginItemManager(
            status: { status },
            register: { status = .enabled },
            unregister: {},
            openSettings: { XCTFail("Settings should stay closed") }
        )

        try manager.toggle()

        XCTAssertEqual(status, .enabled)
    }

    func testNotFoundRegistersAndOpensSettingsIfApprovalIsRequired() throws {
        var status = Status.notFound
        var openCount = 0
        let manager = LoginItemManager(
            status: { status },
            register: { status = .requiresApproval },
            unregister: {},
            openSettings: { openCount += 1 }
        )

        try manager.toggle()

        XCTAssertEqual(openCount, 1)
    }

    func testRegisterErrorWithEnabledStatusIsSuccess() throws {
        var status = Status.notRegistered
        let manager = LoginItemManager(
            status: { status },
            register: {
                status = .enabled
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
            },
            unregister: { XCTFail("The app should remain registered") },
            openSettings: { XCTFail("Settings should stay closed") }
        )

        XCTAssertNoThrow(try manager.toggle())
    }

    func testAlreadyRegisteredErrorIsSuccess() throws {
        let manager = LoginItemManager(
            status: { .notRegistered },
            register: { throw self.serviceError(kSMErrorAlreadyRegistered) },
            unregister: {},
            openSettings: { XCTFail("Settings should stay closed") }
        )

        XCTAssertNoThrow(try manager.toggle())
    }

    func testLaunchDeniedErrorOpensSettings() throws {
        var openCount = 0
        let manager = LoginItemManager(
            status: { .notRegistered },
            register: { throw self.serviceError(kSMErrorLaunchDeniedByUser) },
            unregister: {},
            openSettings: { openCount += 1 }
        )

        try manager.toggle()

        XCTAssertEqual(openCount, 1)
    }

    func testSetEnabledLaunchDeniedReturnsApprovalWithoutOpeningSettingsWhenSuppressed() throws {
        var openCount = 0
        let manager = LoginItemManager(
            status: { .notRegistered },
            register: { throw self.serviceError(kSMErrorLaunchDeniedByUser) },
            unregister: {},
            openSettings: { openCount += 1 }
        )

        XCTAssertEqual(try manager.setEnabled(true, openSettingsOnApproval: false), .requiresApproval)
        XCTAssertEqual(openCount, 0)
    }

    func testSetEnabledFalseUnregistersEnabledAndPendingItems() throws {
        for initialStatus in [Status.enabled, .requiresApproval] {
            var status = initialStatus
            var unregisterCount = 0
            let manager = LoginItemManager(
                status: { status },
                register: { XCTFail("Disabling must not register") },
                unregister: { unregisterCount += 1; status = .notRegistered },
                openSettings: { XCTFail("Disabling must not open Settings") }
            )

            XCTAssertEqual(try manager.setEnabled(false), .notRegistered)
            XCTAssertEqual(unregisterCount, 1)
        }
    }

    func testSetEnabledFalseDoesNothingForUnregisteredItems() throws {
        for initialStatus in [Status.notRegistered, .notFound] {
            let manager = LoginItemManager(
                status: { initialStatus },
                register: { XCTFail("Disabling must not register") },
                unregister: { XCTFail("Unregistered items must not unregister") },
                openSettings: { XCTFail("Disabling must not open Settings") }
            )

            XCTAssertEqual(try manager.setEnabled(false), initialStatus)
        }
    }

    func testSetEnabledTrueReturnsEnabledWithoutRegistering() throws {
        let manager = LoginItemManager(
            status: { .enabled },
            register: { XCTFail("Enabled items must not register") },
            unregister: { XCTFail("Enabling must not unregister") },
            openSettings: { XCTFail("Enabled items need no approval") }
        )

        XCTAssertEqual(try manager.setEnabled(true), .enabled)
    }

    func testSetEnabledTrueOpensSettingsForExistingApprovalByDefault() throws {
        var openCount = 0
        let manager = LoginItemManager(
            status: { .requiresApproval },
            register: { XCTFail("Pending items must not register again") },
            unregister: { XCTFail("Enabling must not unregister") },
            openSettings: { openCount += 1 }
        )

        XCTAssertEqual(try manager.setEnabled(true), .requiresApproval)
        XCTAssertEqual(openCount, 1)
    }

    func testRegistrationErrorWithApprovalStatusOpensSettings() throws {
        var status = Status.notRegistered
        var openCount = 0
        let manager = LoginItemManager(
            status: { status },
            register: {
                status = .requiresApproval
                throw NSError(domain: self.serviceErrorDomain, code: Int(EPERM))
            },
            unregister: {},
            openSettings: { openCount += 1 }
        )

        try manager.toggle()

        XCTAssertEqual(openCount, 1)
    }

    func testNotRegisteredUnregisterJobNotFoundIsIgnored() throws {
        var status = Status.enabled
        let manager = LoginItemManager(
            status: { status },
            register: {},
            unregister: { status = .notRegistered; throw self.serviceError(kSMErrorJobNotFound) },
            openSettings: {}
        )

        XCTAssertNoThrow(try manager.toggle())
    }

    func testUnregisterJobNotFoundIsNotIgnoredWhenStillEnabled() {
        let manager = LoginItemManager(
            status: { .enabled },
            register: {},
            unregister: { throw self.serviceError(kSMErrorJobNotFound) },
            openSettings: {}
        )

        XCTAssertThrowsError(try manager.toggle())
    }

    func testRegistrationFailuresWithoutApprovalReachTheAlert() {
        let errors = [
            NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)),
            NSError(domain: serviceErrorDomain, code: Int(EPERM)),
            NSError(domain: serviceErrorDomain, code: kSMErrorInvalidSignature)
        ]
        for error in errors {
            let manager = LoginItemManager(
                status: { .notRegistered },
                register: { throw error },
                unregister: { XCTFail("The app is not registered") },
                openSettings: { XCTFail("Settings should open only if chosen in the alert") }
            )

            XCTAssertThrowsError(try manager.toggle()) { thrown in
                XCTAssertEqual(thrown as NSError, error)
            }
        }
    }

    func testFailureDetailsDiagnoseLocationsAndSignatures() {
        let cases: [(URL, LoginItemManager.SigningStatus, String)] = [
            (URL(fileURLWithPath: "/tmp/RageDictation"), .other, "app bundle"),
            (URL(fileURLWithPath: "/AppTranslocation/abc/Rage Dictation.app"), .other, "translocated"),
            (URL(fileURLWithPath: "/Volumes/RageDictation/Rage Dictation.app"), .other, "disk image"),
            (URL(fileURLWithPath: "/Applications/Rage Dictation.app"), .adHoc, "ad hoc"),
            (URL(fileURLWithPath: "/Applications/Rage Dictation.app"), .unsigned, "unsigned")
        ]

        for (url, signature, expected) in cases {
            let detail = LoginItemManager.failureDetail(
                for: NSError(domain: serviceErrorDomain, code: kSMErrorInvalidSignature),
                bundleURL: url,
                bundleIdentifier: "com.example.RageDictation",
                signature: { signature }
            )
            XCTAssertTrue(detail.localizedCaseInsensitiveContains(expected), detail)
        }
    }

    func testFailureDetailsExplainPermissionAndSignatureErrors() {
        let errors: [Error] = [
            NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)),
            NSError(domain: serviceErrorDomain, code: Int(EPERM))
        ]

        for error in errors {
            let detail = LoginItemManager.failureDetail(
                for: error,
                bundleURL: URL(fileURLWithPath: "/Applications/Rage Dictation.app"),
                bundleIdentifier: "com.example.RageDictation",
                signature: { .other }
            )
            XCTAssertTrue(detail.localizedCaseInsensitiveContains("Login Items"), detail)
        }

        let detail = LoginItemManager.failureDetail(
            for: serviceError(kSMErrorInvalidSignature),
            bundleURL: URL(fileURLWithPath: "/Applications/Rage Dictation.app"),
            bundleIdentifier: "com.example.RageDictation",
            signature: { .other }
        )
        XCTAssertTrue(detail.contains("rejected the app’s code signature"), detail)
    }

    private func serviceError(_ code: Int) -> NSError {
        NSError(domain: "kSMErrorDomainFramework", code: code)
    }
}

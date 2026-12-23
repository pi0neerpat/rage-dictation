import CryptoKit
import Foundation
import XCTest
@testable import DictationCore

final class LicenseManagerTests: XCTestCase {
    private let suiteName = "LicenseManagerTests.\(UUID().uuidString)"
    private let signingKey = Curve25519.Signing.PrivateKey()
    private let payload = Data(#"{"email":"user@example.com","tier":"personal","issuedAt":"2026-12-21T00:00:00Z"}"#.utf8)
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() {
        defaults?.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func manager(commercial: Bool = true, now: @escaping () -> Date = Date.init) -> LicenseManager {
        LicenseManager(
            defaults: defaults,
            publicKeyBase64: signingKey.publicKey.rawRepresentation.base64EncodedString(),
            enforceCommercialGate: commercial,
            now: now
        )
    }

    private func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func key(for payload: Data, signature: Data) -> String {
        "RAGE1-\(base64url(payload)).\(base64url(signature))"
    }

    func testActivationPersistsNormalizedKey() throws {
        let formattedPayload = Data(" \n\(String(decoding: payload, as: UTF8.self))\n".utf8)
        let key = key(for: formattedPayload, signature: try signingKey.signature(for: formattedPayload))
        let manager = manager()
        let activated = try manager.activate(key: " \n\(key)\t")
        XCTAssertEqual(activated.email, "user@example.com")
        XCTAssertEqual(activated.tier, "personal")
        XCTAssertEqual(activated.issuedAt, "2026-12-21T00:00:00Z")
        XCTAssertEqual(manager.storedKey(), key)
        XCTAssertEqual(self.manager().currentState(), .licensed(activated))
    }

    func testRejectsInvalidSignatures() throws {
        let signature = try signingKey.signature(for: payload)
        let modifiedPayload = Data(#"{"email":"other@example.com","tier":"personal","issuedAt":"2026-12-21T00:00:00Z"}"#.utf8)
        var modifiedSignature = signature
        modifiedSignature[0] ^= 1
        let wrongSignature = try Curve25519.Signing.PrivateKey().signature(for: payload)
        let manager = manager()

        for key in [
            key(for: modifiedPayload, signature: signature),
            key(for: payload, signature: modifiedSignature),
            key(for: payload, signature: wrongSignature),
        ] {
            XCTAssertThrowsError(try manager.activate(key: key)) {
                XCTAssertEqual($0 as? LicenseActivationError, .invalidSignature)
            }
        }
        XCTAssertNil(manager.storedKey())
    }

    func testRejectsMalformedKeys() throws {
        let signature = base64url(try signingKey.signature(for: payload))
        let encodedPayload = base64url(payload)
        let manager = manager()
        for key in [
            "RAGE2-\(encodedPayload).\(signature)",
            "RAGE1-\(encodedPayload)\(signature)",
            "RAGE1-\(encodedPayload).\(signature).extra",
            "RAGE1-.\(signature)",
            "RAGE1-\(encodedPayload).",
            "RAGE1-\(encodedPayload)=.\(signature)",
            "RAGE1-\(encodedPayload).\(signature)==",
            "RAGE1-+A.\(signature)",
            "RAGE1-/A.\(signature)",
            "RAGE1-!A.\(signature)",
            "RAGE1- A.\(signature)",
            "RAGE1-A.\(signature)",
            "RAGE1-AB.\(signature)",
            "RAGE1-\(encodedPayload).AA",
        ] {
            XCTAssertThrowsError(try manager.activate(key: key), key) {
                XCTAssertEqual($0 as? LicenseActivationError, .invalidFormat)
            }
        }
    }

    func testRejectsSignedInvalidPayloads() throws {
        let manager = manager()
        let utf16 = try XCTUnwrap(String(decoding: payload, as: UTF8.self).data(using: .utf16BigEndian))
        let invalidPayloads = [
            "{",
            #"{"email":"","tier":"personal","issuedAt":"2026-12-21T00:00:00Z"}"#,
            #"{"email":"user@example.com","tier":" ","issuedAt":"2026-12-21T00:00:00Z"}"#,
            #"{"email":"user@example.com","tier":"personal","issuedAt":""}"#,
        ].map { Data($0.utf8) } + [utf16]
        for data in invalidPayloads {
            let key = key(for: data, signature: try signingKey.signature(for: data))
            XCTAssertThrowsError(try manager.activate(key: key)) {
                XCTAssertEqual($0 as? LicenseActivationError, .invalidPayload)
            }
        }
    }

    func testEmbeddedPublicKeyIsValid() throws {
        let raw = try XCTUnwrap(Data(base64Encoded: LicenseManager.embeddedPublicKeyBase64))
        XCTAssertEqual(raw.count, 32)
        _ = try Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    func testExtractsActivationDeepLinks() throws {
        let key = key(for: payload, signature: try signingKey.signature(for: payload))
        for url in [
            "ragedictation://activate?key=\(key)",
            "RageDictation://Activate?key=%20\(key)%0A",
        ] {
            XCTAssertEqual(LicenseManager.extractLicenseKey(from: try XCTUnwrap(URL(string: url))), key)
        }
        for url in [
            "https://activate?key=\(key)",
            "ragedictation://settings?key=\(key)",
            "ragedictation://activate",
            "ragedictation://activate?key=",
            "ragedictation://activate?key=%20",
        ] {
            XCTAssertNil(LicenseManager.extractLicenseKey(from: try XCTUnwrap(URL(string: url))))
        }
    }

    func testSourceBuildIgnoresTrialAndLicense() throws {
        let manager = manager(commercial: false)
        XCTAssertEqual(manager.currentState(), .unlicensedSourceBuild)
        XCTAssertTrue(manager.canDictate)
        XCTAssertEqual(manager.recordFirstSuccessfulDictationIfNeeded(), .unlicensedSourceBuild)
        XCTAssertNil(defaults.object(forKey: "trial.startedAt"))

        defaults.set(0.0, forKey: "trial.startedAt")
        XCTAssertEqual(manager.currentState(), .unlicensedSourceBuild)
        XCTAssertTrue(manager.canDictate)
        try manager.activate(key: key(for: payload, signature: signingKey.signature(for: payload)))
        XCTAssertEqual(manager.currentState(), .unlicensedSourceBuild)
        XCTAssertTrue(manager.canDictate)
    }

    func testCommercialTrialLifecycleAndDeactivation() throws {
        let start = Date(timeIntervalSince1970: 0)
        let expiresAt = start.addingTimeInterval(14 * 86_400)
        var now = start
        let manager = manager(now: { now })

        XCTAssertEqual(manager.currentState(), .trialNotStarted(trialDays: 14))
        XCTAssertTrue(manager.canDictate)
        XCTAssertEqual(manager.recordFirstSuccessfulDictationIfNeeded(), .trialActive(daysRemaining: 14, expiresAt: expiresAt))
        XCTAssertTrue(manager.canDictate)

        now = start.addingTimeInterval(86_401)
        XCTAssertEqual(manager.recordFirstSuccessfulDictationIfNeeded(), .trialActive(daysRemaining: 13, expiresAt: expiresAt))
        now = expiresAt.addingTimeInterval(-1)
        XCTAssertEqual(manager.currentState(), .trialActive(daysRemaining: 1, expiresAt: expiresAt))

        now = expiresAt
        XCTAssertEqual(manager.currentState(), .trialExpired(expiredAt: expiresAt))
        XCTAssertFalse(manager.canDictate)
        let activated = try manager.activate(key: key(for: payload, signature: signingKey.signature(for: payload)))
        XCTAssertEqual(manager.currentState(), .licensed(activated))
        XCTAssertTrue(manager.canDictate)

        manager.deactivate()
        XCTAssertNil(manager.storedKey())
        XCTAssertEqual(defaults.object(forKey: "trial.startedAt") as? Double, 0)
        XCTAssertEqual(manager.currentState(), .trialExpired(expiredAt: expiresAt))
    }
}

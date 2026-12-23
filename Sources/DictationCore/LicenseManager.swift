import CryptoKit
import Foundation

public struct LicensePayload: Codable, Equatable, Sendable {
    public let email: String
    public let tier: String
    public let issuedAt: String
}

public enum LicenseState: Equatable, Sendable {
    case unlicensedSourceBuild
    case licensed(LicensePayload)
    case trialNotStarted(trialDays: Int)
    case trialActive(daysRemaining: Int, expiresAt: Date)
    case trialExpired(expiredAt: Date)
}

public enum LicenseActivationError: Error, Equatable, LocalizedError {
    case invalidFormat
    case invalidSignature
    case invalidPayload

    public var errorDescription: String? {
        switch self {
        case .invalidFormat: return "The license key format is invalid."
        case .invalidSignature: return "The license signature could not be verified."
        case .invalidPayload: return "The license details are invalid."
        }
    }
}

public final class LicenseManager {
    public static let defaultTrialDays: Int = 14

    #if RAGE_COMMERCIAL_BUILD
    public static let isCommercialBuild = true
    #else
    public static let isCommercialBuild = false
    #endif

    // Production Ed25519 raw 32-byte public key (matches ragedictation-web/lib/keygen.mjs rawPublicKeyBase64).
    public static let embeddedPublicKeyBase64 = "RnmjDFTcan/O+1610I66/67PWNPGuh5+nhAPAZhKCvI="

    private static let licenseKey = "license.key"
    private static let trialStartedAtKey = "trial.startedAt"

    private let defaults: UserDefaults
    private let publicKeyBase64: String
    private let trialDays: Int
    private let enforceCommercialGate: Bool
    private let now: () -> Date

    public static func extractLicenseKey(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "ragedictation",
              components.host?.lowercased() == "activate",
              let key = components.queryItems?.first(where: { $0.name == "key" })?.value?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return nil }
        return key
    }

    public init(
        defaults: UserDefaults = .standard,
        publicKeyBase64: String = LicenseManager.embeddedPublicKeyBase64,
        trialDays: Int = LicenseManager.defaultTrialDays,
        enforceCommercialGate: Bool = LicenseManager.isCommercialBuild,
        now: @escaping () -> Date = Date.init
    ) {
        self.defaults = defaults
        self.publicKeyBase64 = publicKeyBase64
        self.trialDays = trialDays
        self.enforceCommercialGate = enforceCommercialGate
        self.now = now
    }

    public func currentState() -> LicenseState {
        guard enforceCommercialGate else { return .unlicensedSourceBuild }
        if let key = storedKey(), let payload = try? verify(key: key) {
            return .licensed(payload)
        }
        guard let startedAt = defaults.object(forKey: Self.trialStartedAtKey) as? Double else {
            return .trialNotStarted(trialDays: trialDays)
        }

        let expiresAt = Date(timeIntervalSince1970: startedAt + Double(max(0, trialDays)) * 86_400)
        let current = now()
        guard current < expiresAt else { return .trialExpired(expiredAt: expiresAt) }
        let daysRemaining = max(1, Int(ceil(expiresAt.timeIntervalSince(current) / 86_400)))
        return .trialActive(daysRemaining: daysRemaining, expiresAt: expiresAt)
    }

    public var canDictate: Bool {
        if case .trialExpired = currentState() { return false }
        return true
    }

    @discardableResult
    public func recordFirstSuccessfulDictationIfNeeded() -> LicenseState {
        let state = currentState()
        guard case .trialNotStarted = state else { return state }
        defaults.set(now().timeIntervalSince1970, forKey: Self.trialStartedAtKey)
        return currentState()
    }

    @discardableResult
    public func activate(key: String) throws -> LicensePayload {
        let normalizedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let payload = try verify(key: normalizedKey)
        defaults.set(normalizedKey, forKey: Self.licenseKey)
        return payload
    }

    public func deactivate() {
        defaults.removeObject(forKey: Self.licenseKey)
    }

    public func storedKey() -> String? {
        defaults.string(forKey: Self.licenseKey)
    }

    private func verify(key: String) throws -> LicensePayload {
        let prefix = "RAGE1-"
        guard key.hasPrefix(prefix) else { throw LicenseActivationError.invalidFormat }
        let segments = key.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 2,
              let payloadData = Self.decodeBase64URL(segments[0]),
              let signature = Self.decodeBase64URL(segments[1]), signature.count == 64 else {
            throw LicenseActivationError.invalidFormat
        }
        guard let rawKey = Data(base64Encoded: publicKeyBase64), rawKey.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey),
              key.isValidSignature(signature, for: payloadData) else {
            throw LicenseActivationError.invalidSignature
        }
        // JSONDecoder also accepts UTF-16, whose ASCII characters can contain raw NULs.
        guard !payloadData.contains(0), String(data: payloadData, encoding: .utf8) != nil,
              let payload = try? JSONDecoder().decode(LicensePayload.self, from: payloadData),
              [payload.email, payload.tier, payload.issuedAt].allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else {
            throw LicenseActivationError.invalidPayload
        }
        return payload
    }

    private static func decodeBase64URL(_ segment: Substring) -> Data? {
        let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8
        let remainder = segment.utf8.count % 4
        guard !segment.isEmpty, remainder != 1,
              segment.utf8.allSatisfy(alphabet.contains) else { return nil }

        let base64 = segment.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            + String(repeating: "=", count: (4 - remainder) % 4)
        guard let data = Data(base64Encoded: base64), data.base64EncodedString() == base64 else {
            return nil
        }
        return data
    }
}

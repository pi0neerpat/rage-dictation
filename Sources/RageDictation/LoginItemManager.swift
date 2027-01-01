import Foundation
import Security
import ServiceManagement

struct LoginItemManager {
    let status: () -> SMAppService.Status
    let register: () throws -> Void
    let unregister: () throws -> Void
    let openSettings: () -> Void

    static var mainApp: Self {
        let service = SMAppService.mainApp
        return Self(status: { service.status }, register: service.register,
                    unregister: service.unregister, openSettings: SMAppService.openSystemSettingsLoginItems)
    }

    // The SDK constant is available from macOS 15, but the app also runs on macOS 14.
    private static let serviceErrorDomain = "SMAppServiceErrorDomain"

    func toggle() throws {
        switch status() {
        case .enabled:
            do {
                try unregister()
            } catch let error as NSError {
                guard Self.isServiceError(error, kSMErrorJobNotFound), status() == .notRegistered else {
                    throw error
                }
            }
        case .requiresApproval:
            openSettings()
        case .notRegistered, .notFound:
            do {
                try register()
            } catch let error as NSError {
                let currentStatus = status()
                if currentStatus == .enabled { return }
                if currentStatus == .requiresApproval || Self.isServiceError(error, kSMErrorLaunchDeniedByUser) {
                    openSettings()
                    return
                }
                if Self.isServiceError(error, kSMErrorAlreadyRegistered) { return }
                throw error
            }
            if status() == .requiresApproval { openSettings() }
        @unknown default:
            throw NSError(domain: Self.serviceErrorDomain, code: kSMErrorInternalFailure)
        }
    }

    private static func isServiceError(_ error: NSError, _ code: Int) -> Bool {
        (error.domain == serviceErrorDomain || error.domain == "kSMErrorDomainFramework")
            && error.code == code
    }

    enum SigningStatus {
        case adHoc, unsigned, other
    }

    static func signingStatus(at bundleURL: URL) -> SigningStatus {
        var code: SecStaticCode?
        let creation = SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code)
        if creation == errSecCSUnsigned { return .unsigned }
        guard creation == errSecSuccess, let code else { return .other }

        var information: CFDictionary?
        let copy = SecCodeCopySigningInformation(code, [], &information)
        if copy == errSecCSUnsigned { return .unsigned }
        guard copy == errSecSuccess, let fields = information as? [String: Any] else { return .other }
        guard fields[kSecCodeInfoIdentifier as String] != nil else { return .unsigned }
        guard let flags = fields[kSecCodeInfoFlags as String] as? NSNumber else { return .other }
        let adHocFlag: UInt32 = 0x0002 // kSecCodeSignatureAdhoc from Security/CSCommon.h.
        return flags.uint32Value & adHocFlag != 0 ? .adHoc : .other
    }

    static func failureDetail(for error: Error, bundleURL: URL, bundleIdentifier: String?,
                              signature: () -> SigningStatus) -> String {
        let error = error as NSError
        let invalidSignature = isServiceError(error, kSMErrorInvalidSignature)
        let permissionDenied = isServiceError(error, Int(EPERM))
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(EPERM))
        guard invalidSignature || permissionDenied else {
            return "macOS couldn’t change whether Rage Dictation opens at login. Check its entry in Login Items settings and try again."
        }

        if bundleURL.pathExtension.lowercased() != "app" || bundleIdentifier?.isEmpty != false {
            return "Open at Login requires the Rage Dictation app bundle. Open an installed copy of Rage Dictation from Applications and try again."
        }
        if bundleURL.pathComponents.contains("AppTranslocation") {
            return "macOS is running a translocated copy of Rage Dictation. Move Rage Dictation to Applications, reopen it from there, and try again."
        }
        if bundleURL.path.hasPrefix("/Volumes/") {
            return "Rage Dictation is running from a mounted volume. Copy the app from the disk image or volume to Applications, reopen it, and try again."
        }
        switch signature() {
        case .adHoc:
            return "This build is signed ad hoc, which macOS may reject for login items. Install and open the signed release of Rage Dictation, then try again."
        case .unsigned:
            return "This build is unsigned. Install and open the signed release of Rage Dictation, then try again."
        case .other:
            if invalidSignature {
                return "macOS rejected the app’s code signature. Install and open the signed release of Rage Dictation, then try again."
            }
            return "macOS denied the login item change. Check Rage Dictation in Login Items settings. If the setting is managed, contact your Mac administrator."
        }
    }
}

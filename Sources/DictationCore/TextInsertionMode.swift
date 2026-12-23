import Carbon
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum TextInsertionMode: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case accessibility = "accessibility"
    case inputMethod = "inputMethod"

    public static let defaultsKey = "textInsertionMode"
    public static let `default`: TextInsertionMode = .accessibility

    public var displayName: String {
        switch self {
        case .accessibility: return "Accessibility (CGEvent)"
        case .inputMethod: return "Input Method (Zero Accessibility)"
        }
    }

    public static func load(from defaults: UserDefaults) -> TextInsertionMode {
        guard let raw = defaults.string(forKey: defaultsKey) else { return .default }
        return Self(rawValue: raw) ?? .default
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

public enum InputMethodCommand: Codable, Equatable, Sendable {
    case ping
    case marked(text: String)
    case commit(text: String)
    case clear
}

public struct InputMethodResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let activeClient: Bool
    public let error: String?

    public init(ok: Bool, activeClient: Bool, error: String? = nil) {
        self.ok = ok
        self.activeClient = activeClient
        self.error = error
    }
}

public enum InputMethodIPC {
    public static var defaultSocketPath: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/rage-dictation-im.sock").path
    }

    public static func send(
        _ command: InputMethodCommand,
        socketPath: String = defaultSocketPath,
        timeoutMs: Int = 50
    ) -> InputMethodResponse? {
        guard let payload = try? JSONEncoder().encode(command) else { return nil }
        var line = payload
        line.append(0x0A)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(
            tv_sec: timeoutMs / 1000,
            tv_usec: __darwin_suseconds_t((timeoutMs % 1000) * 1000)
        )
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        guard var addr = makeSockAddr(path: socketPath) else { return nil }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }

        let wroteAll = line.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < line.count {
                let n = Darwin.write(fd, base.advanced(by: offset), line.count - offset)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        guard wroteAll else { return nil }

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 1024)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
            if data.contains(0x0A) || data.count > 16_384 { break }
        }
        if let newline = data.firstIndex(of: 0x0A) {
            data = data.prefix(upTo: newline)
        }
        return try? JSONDecoder().decode(InputMethodResponse.self, from: data)
    }

    fileprivate static func makeSockAddr(path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
        guard !bytes.isEmpty, bytes.count <= maxLen else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in bytes.enumerated() {
                raw[i] = b
            }
        }
        return addr
    }
}

public final class InputMethodIPCServer: @unchecked Sendable {
    private let socketPath: String
    private let handler: @Sendable (InputMethodCommand) -> InputMethodResponse
    private let queue = DispatchQueue(label: "rage-dictation.im-ipc-server")
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var running = false

    public init(
        socketPath: String = InputMethodIPC.defaultSocketPath,
        handler: @escaping @Sendable (InputMethodCommand) -> InputMethodResponse
    ) {
        self.socketPath = socketPath
        self.handler = handler
    }

    public func start() throws {
        lock.lock()
        guard !running else { lock.unlock(); return }
        lock.unlock()

        let parentDir = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        Darwin.unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard var addr = InputMethodIPC.makeSockAddr(path: socketPath) else {
            Darwin.close(fd)
            throw POSIXError(.ENAMETOOLONG)
        }
        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRC == 0, Darwin.listen(fd, 8) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            Darwin.close(fd)
            throw POSIXError(code)
        }

        lock.lock()
        listenFD = fd
        running = true
        lock.unlock()

        queue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
    }

    public func stop() {
        lock.lock()
        running = false
        let fd = listenFD
        listenFD = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        Darwin.unlink(socketPath)
    }

    deinit {
        stop()
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                lock.lock()
                let stillRunning = running
                lock.unlock()
                if !stillRunning { break }
                if errno == EINTR { continue }
                break
            }
            handleClient(clientFD)
        }
    }

    private func handleClient(_ fd: Int32) {
        defer { Darwin.close(fd) }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 0, tv_usec: 200_000)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 1024)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
            if data.contains(0x0A) || data.count > 65_536 { break }
        }
        if let newline = data.firstIndex(of: 0x0A) {
            data = data.prefix(upTo: newline)
        }
        let response: InputMethodResponse
        if let command = try? JSONDecoder().decode(InputMethodCommand.self, from: data) {
            response = handler(command)
        } else {
            response = InputMethodResponse(ok: false, activeClient: false, error: "Invalid command")
        }
        if var encoded = try? JSONEncoder().encode(response) {
            encoded.append(0x0A)
            encoded.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < encoded.count {
                    let n = Darwin.write(fd, base.advanced(by: offset), encoded.count - offset)
                    if n <= 0 { break }
                    offset += n
                }
            }
        }
    }
}

public struct InputMethodStatus: Equatable, Sendable {
    public let isInstalled: Bool
    public let isRegistered: Bool
    public let isEnabled: Bool
    public let isSelected: Bool
    public let isConnected: Bool
    public let hasActiveClient: Bool
    public let summary: String
    public var isActivated: Bool { isEnabled || isSelected || (isConnected && hasActiveClient) }

    public init(
        isInstalled: Bool,
        isRegistered: Bool = false,
        isEnabled: Bool,
        isSelected: Bool,
        isConnected: Bool,
        hasActiveClient: Bool,
        summary: String
    ) {
        self.isInstalled = isInstalled
        self.isRegistered = isRegistered
        self.isEnabled = isEnabled
        self.isSelected = isSelected
        self.isConnected = isConnected
        self.hasActiveClient = hasActiveClient
        self.summary = summary
    }
}

public enum InputMethodInstallerError: LocalizedError {
    case binaryNotFound
    case plistSerializationFailed
    case registrationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "RageDictationIM companion binary was not found alongside the app."
        case .plistSerializationFailed:
            return "Could not serialize RageDictationIM Info.plist."
        case .registrationFailed(let status):
            return "Could not register Input Method with macOS (OSStatus \(status))."
        }
    }
}

public enum InputMethodHotkeyNotification {
    public static let name = Notification.Name("com.patrickgallagher.ragedictation.im.hotkeyEvent")

    public static func userInfo(kind: String, keyCode: UInt16, modifierFlags: UInt64) -> [String: Any] {
        [
            "kind": kind,
            "keyCode": Int(keyCode),
            "modifierFlags": NSNumber(value: modifierFlags),
        ]
    }

    public static func parse(_ userInfo: [AnyHashable: Any]?) -> (kind: String, keyCode: UInt16, modifierFlags: UInt64)? {
        guard let userInfo,
              let kind = userInfo["kind"] as? String,
              let rawKeyCode = (userInfo["keyCode"] as? NSNumber)?.intValue,
              rawKeyCode >= 0 && rawKeyCode <= Int(UInt16.max),
              let rawFlags = (userInfo["modifierFlags"] as? NSNumber)?.uint64Value else {
            return nil
        }
        return (kind, UInt16(rawKeyCode), rawFlags)
    }
}

public enum InputMethodInstaller {
    public static let bundleIdentifier = "com.patrickgallagher.inputmethod.RageDictation"
    public static let inputModeID = "com.patrickgallagher.inputmethod.RageDictation.dictation"
    public static let inputSourceID = inputModeID
    public static let connectionName = "RageDictationIM_Connection"
    public static let controllerClassName = "RageDictationIMController"
    public static let executableName = "RageDictationIM"
    public static let iconFileName = "RageDictationIM.tiff"
    public static let displayName = "Rage Dictation"

    public static var defaultInstallURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Input Methods/RageDictationIM.app", isDirectory: true)
    }

    public static func infoPlistDictionary() -> [String: Any] {
        [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleDisplayName": displayName,
            "CFBundleExecutable": executableName,
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": displayName,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0",
            "CFBundleSignature": "????",
            "CFBundleVersion": "1.0",
            "NSPrincipalClass": "NSApplication",
            "LSUIElement": true,
            "LSMinimumSystemVersion": "14.0",
            "InputMethodConnectionName": connectionName,
            "InputMethodServerControllerClass": controllerClassName,
            "TISIntendedLanguage": "en",
            "tsInputMethodCharacterRepertoireKey": ["Latn"],
            "tsInputMethodIconFileKey": iconFileName,
            "ComponentInputModeDict": [
                "tsVisibleInputModeOrderedArrayKey": [inputModeID],
                "tsInputModeListKey": [
                    inputModeID: [
                        "TISInputSourceID": inputModeID,
                        "TISIntendedLanguage": "en",
                        "tsInputModeDefaultStateKey": true,
                        "tsInputModeIsVisibleKey": true,
                        "tsInputModePrimaryInScriptKey": true,
                        "tsInputModeScriptKey": "smRoman",
                        "tsInputModeMenuIconFileKey": iconFileName,
                        "tsInputModePaletteIconFileKey": iconFileName,
                    ],
                ],
            ],
        ]
    }

    public static func infoPlistStringsContent() -> String {
        """
        "CFBundleName" = "\(displayName)";
        "CFBundleDisplayName" = "\(displayName)";
        "\(inputModeID)" = "\(displayName)";
        """
    }

    public static func infoPlistData() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: infoPlistDictionary(), format: .xml, options: 0)
    }

    public static func locateBinary() -> URL? {
        let fm = FileManager.default
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            let sibling = execDir.appendingPathComponent(executableName)
            if fm.isExecutableFile(atPath: sibling.path) { return sibling }
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        for rel in [".build/release/\(executableName)", ".build/debug/\(executableName)"] {
            let candidate = cwd.appendingPathComponent(rel)
            if fm.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    private static func locateIcon() -> URL? {
        if let bundled = Bundle.main.url(forResource: "rage-menu-template", withExtension: "tiff") {
            return bundled
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let repoIcon = cwd.appendingPathComponent("assets/rage-menu-template.tiff")
        if FileManager.default.fileExists(atPath: repoIcon.path) {
            return repoIcon
        }
        return nil
    }

    private static func writeFallbackTemplateTIFF(to url: URL) throws {
        let size = 18
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else {
            throw InputMethodInstallerError.plistSerializationFailed
        }
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: 4, y: 3, width: 10, height: 12))
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil) else {
            throw InputMethodInstallerError.plistSerializationFailed
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw InputMethodInstallerError.plistSerializationFailed
        }
    }

    public static func installAndRegister(
        binaryURL: URL,
        installURL: URL = defaultInstallURL,
        registerWithTIS: Bool = true
    ) throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: binaryURL.path) else {
            throw InputMethodInstallerError.binaryNotFound
        }
        let contentsDir = installURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSDir = contentsDir.appendingPathComponent("MacOS", isDirectory: true)
        let resourcesDir = contentsDir.appendingPathComponent("Resources", isDirectory: true)
        let enLprojDir = resourcesDir.appendingPathComponent("en.lproj", isDirectory: true)
        try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: enLprojDir, withIntermediateDirectories: true)

        let plistData = try infoPlistData()
        try plistData.write(to: contentsDir.appendingPathComponent("Info.plist"), options: .atomic)
        try infoPlistStringsContent().write(
            to: enLprojDir.appendingPathComponent("InfoPlist.strings"),
            atomically: true,
            encoding: .utf8
        )

        let destIcon = resourcesDir.appendingPathComponent(iconFileName)
        if fm.fileExists(atPath: destIcon.path) {
            try fm.removeItem(at: destIcon)
        }
        if let sourceIcon = locateIcon() {
            try fm.copyItem(at: sourceIcon, to: destIcon)
        } else {
            try writeFallbackTemplateTIFF(to: destIcon)
        }

        let destBinary = macOSDir.appendingPathComponent(executableName)
        if fm.fileExists(atPath: destBinary.path) {
            try fm.removeItem(at: destBinary)
        }
        try fm.copyItem(at: binaryURL, to: destBinary)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destBinary.path)

        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", installURL.path]
        codesign.standardOutput = FileHandle.nullDevice
        codesign.standardError = FileHandle.nullDevice
        try? codesign.run()
        codesign.waitUntilExit()

        if registerWithTIS {
            try registerInputSource(at: installURL)
        }
    }

    public static func registerInputSource(at installURL: URL = defaultInstallURL) throws {
        let status = TISRegisterInputSource(installURL as CFURL)
        guard status == noErr else {
            throw InputMethodInstallerError.registrationFailed(status)
        }
    }

    @discardableResult
    public static func selectInputSource() -> Bool {
        let entries = enabledInputSources() ?? []
        guard entries.isEmpty || isEnabledInHIToolbox(entries: entries),
              let mode = findSource(id: inputModeID, includeAllInstalled: false),
              boolProperty(mode, key: kTISPropertyInputSourceIsSelectCapable) else {
            return false
        }
        return TISSelectInputSource(mode) == noErr
    }

    public static func status(
        socketPath: String = InputMethodIPC.defaultSocketPath,
        installURL: URL = defaultInstallURL
    ) -> InputMethodStatus {
        let binaryPath = installURL.appendingPathComponent("Contents/MacOS/\(executableName)").path
        let isInstalled = FileManager.default.isExecutableFile(atPath: binaryPath)
        // An all-installed lookup of the mode can make TIS report it enabled before the user adds it.
        let installedParent = findSource(id: bundleIdentifier, includeAllInstalled: true)
        let enabledEntries = enabledInputSources()
        let enabledMode = findSource(id: inputModeID, includeAllInstalled: false)
        let isEnabled = resolveIsEnabled(
            hitoolboxEntries: enabledEntries,
            enabledModeIsEnabled: enabledMode.map { boolProperty($0, key: kTISPropertyInputSourceIsEnabled) } ?? false
        )
        let isSelected = isInputMethodSelected(
            enabledModeIsSelected: enabledMode.map { boolProperty($0, key: kTISPropertyInputSourceIsSelected) } ?? false,
            currentSourceID: currentKeyboardInputSourceID()
        )
        let ping = InputMethodIPC.send(.ping, socketPath: socketPath, timeoutMs: 40)
        return evaluateStatus(
            isInstalled: isInstalled,
            isRegistered: installedParent != nil || enabledMode != nil || isEnabled,
            isEnabled: isEnabled,
            isSelected: isSelected,
            isConnected: ping?.ok == true,
            hasActiveClient: ping?.activeClient == true
        )
    }

    public static func evaluateStatus(
        isInstalled: Bool,
        isRegistered: Bool,
        isEnabled: Bool,
        isSelected: Bool,
        isConnected: Bool,
        hasActiveClient: Bool
    ) -> InputMethodStatus {
        let summary: String
        if !isInstalled {
            summary = "Not installed. Click Install & Register to set up."
        } else if isConnected && hasActiveClient {
            summary = "Active & connected (ready for zero-Accessibility typing)."
        } else if isSelected {
            summary = "Selected in Input Sources — focus any text field to connect."
        } else if isEnabled {
            summary = "Added in Input Sources — select \"Rage Dictation\" in the Input menu to activate it."
        } else if isRegistered {
            summary = "Installed — add \"Rage Dictation\" in Keyboard → Input Sources."
        } else {
            summary = "Installed, awaiting macOS registration — log out and back in once, then add \"Rage Dictation\" in Keyboard → Input Sources."
        }
        return InputMethodStatus(
            isInstalled: isInstalled,
            isRegistered: isRegistered,
            isEnabled: isEnabled,
            isSelected: isSelected,
            isConnected: isConnected,
            hasActiveClient: hasActiveClient,
            summary: summary
        )
    }

    private static func enabledInputSources() -> [Any]? {
        CFPreferencesCopyAppValue(
            "AppleEnabledInputSources" as CFString,
            "com.apple.HIToolbox" as CFString
        ) as? [Any]
    }

    static func resolveIsEnabled(hitoolboxEntries: [Any]?, enabledModeIsEnabled: Bool) -> Bool {
        guard let hitoolboxEntries, !hitoolboxEntries.isEmpty else {
            return enabledModeIsEnabled
        }
        return isEnabledInHIToolbox(entries: hitoolboxEntries)
    }

    static func isEnabledInHIToolbox(entries: [Any]) -> Bool {
        entries.contains { entry in
            guard let dict = entry as? [String: Any] else { return false }
            return dict["Input Mode"] as? String == inputModeID
                || (dict["Input Mode"] == nil && dict["Bundle ID"] as? String == bundleIdentifier)
        }
    }

    static func isInputMethodSelected(enabledModeIsSelected: Bool, currentSourceID: String?) -> Bool {
        enabledModeIsSelected || currentSourceID == inputModeID || currentSourceID == bundleIdentifier
    }

    private static func currentKeyboardInputSourceID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
    }

    private static func findSource(id: String, includeAllInstalled: Bool) -> TISInputSource? {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, includeAllInstalled)?.takeRetainedValue() as? [TISInputSource] else {
            return nil
        }
        return list.first
    }

    private static func boolProperty(_ source: TISInputSource, key: CFString) -> Bool {
        guard let ptr = TISGetInputSourceProperty(source, key) else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(ptr).takeUnretainedValue())
    }
}

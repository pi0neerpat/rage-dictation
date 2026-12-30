import Foundation

public struct HotkeyModifiers: OptionSet, Codable, Equatable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let command = Self(rawValue: 1 << 0)
    public static let option = Self(rawValue: 1 << 1)
    public static let control = Self(rawValue: 1 << 2)
    public static let shift = Self(rawValue: 1 << 3)

    public var displaySymbols: String {
        var symbols = ""
        if contains(.control) { symbols += "⌃" }
        if contains(.option) { symbols += "⌥" }
        if contains(.shift) { symbols += "⇧" }
        if contains(.command) { symbols += "⌘" }
        return symbols
    }

    public static func fromRawModifierFlags(_ raw: UInt64) -> Self {
        var modifiers: Self = []
        if raw & 0x00020000 != 0 { modifiers.insert(.shift) }
        if raw & 0x00040000 != 0 { modifiers.insert(.control) }
        if raw & 0x00080000 != 0 { modifiers.insert(.option) }
        if raw & 0x00100000 != 0 { modifiers.insert(.command) }
        return modifiers
    }
}

public enum HotkeyPreset: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case rightCommand, leftCommand, rightOption, leftOption, rightControl, fn

    public var displayName: String { details.displayName }
    public var keyCode: UInt16 { details.keyCode }

    func isPressed(in rawModifierFlags: UInt64) -> Bool {
        if self == .fn { return rawModifierFlags & details.deviceBit != 0 }
        return HotkeyModifiers.fromRawModifierFlags(rawModifierFlags).contains(details.modifiers)
    }

    fileprivate var details: (displayName: String, keyCode: UInt16, deviceBit: UInt64, modifiers: HotkeyModifiers) {
        switch self {
        case .rightCommand: return ("Right ⌘", 54, 0x0010, .command)
        case .leftCommand: return ("Left ⌘", 55, 0x0008, .command)
        case .rightOption: return ("Right ⌥", 61, 0x0040, .option)
        case .leftOption: return ("Left ⌥", 58, 0x0020, .option)
        case .rightControl: return ("Right ⌃", 62, 0x2000, .control)
        case .fn: return ("Fn / Globe", 63, 0x00800000, [])
        }
    }
}

public enum HotkeyEventMatch: Equatable, Sendable {
    case hotkeyDown, hotkeyUp, hotkeyRepeat, otherKeyOrModifier, ignore
}

public enum HotkeyBinding: Codable, Equatable, Hashable, Sendable {
    case preset(HotkeyPreset)
    case custom(keyCode: UInt16, modifiers: HotkeyModifiers)

    public static let `default`: HotkeyBinding = .preset(.rightCommand)
    public static let defaultsKey = "hotkeyBinding"

    public var displayName: String {
        switch self {
        case .preset(let preset): return preset.displayName
        case .custom(let keyCode, let modifiers): return modifiers.displaySymbols + Self.keyLabel(for: keyCode)
        }
    }

    public var isDefault: Bool { self == .default }

    public var isModifierOnly: Bool {
        if case .preset = self { return true }
        return false
    }

    public static func load(from defaults: UserDefaults) -> HotkeyBinding {
        guard let data = defaults.data(forKey: defaultsKey) else { return .default }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? .default
    }

    public func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    private static let keyLabels: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I",
        35: "P", 36: "Return", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\",
        43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space", 50: "`",
        51: "Delete", 53: "Esc", 117: "Forward Delete",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
        106: "F16", 64: "F17", 79: "F18", 80: "F19",
    ]

    public static func keyLabel(for keyCode: UInt16) -> String {
        keyLabels[keyCode] ?? "Key \(keyCode)"
    }

    public func matchEvent(isFlagsChanged: Bool, isKeyDown: Bool, isKeyUp: Bool, isAutoRepeat: Bool,
                           keyCode: UInt16, rawModifierFlags: UInt64) -> HotkeyEventMatch {
        switch self {
        case .preset(let preset):
            if isFlagsChanged && keyCode == preset.keyCode {
                let details = preset.details
                let deviceModifierMask: UInt64 = 0x207F
                let pressedBits = rawModifierFlags & (deviceModifierMask | details.deviceBit)
                let modifiers = HotkeyModifiers.fromRawModifierFlags(rawModifierFlags)
                if pressedBits == 0 && !details.modifiers.isEmpty {
                    return modifiers == details.modifiers ? .hotkeyDown : .hotkeyUp
                }
                return pressedBits == details.deviceBit && modifiers.isSubset(of: details.modifiers)
                    ? .hotkeyDown : .hotkeyUp
            }
            return isKeyDown || isFlagsChanged ? .otherKeyOrModifier : .ignore
        case .custom(let boundKeyCode, let modifiers):
            if isKeyDown {
                guard keyCode == boundKeyCode,
                      HotkeyModifiers.fromRawModifierFlags(rawModifierFlags) == modifiers else {
                    return .otherKeyOrModifier
                }
                return isAutoRepeat ? .hotkeyRepeat : .hotkeyDown
            }
            return isKeyUp && keyCode == boundKeyCode ? .hotkeyUp : .ignore
        }
    }
}

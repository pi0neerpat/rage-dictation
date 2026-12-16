import Foundation
import Carbon

public struct KeyboardMapping: Equatable {
    public let keyCode: UInt16
    public let shift: Bool
    public let option: Bool

    public init(keyCode: UInt16, shift: Bool, option: Bool) {
        self.keyCode = keyCode
        self.shift = shift
        self.option = option
    }

    private static func build(translate: (UInt16, UInt32) -> String?) -> [UnicodeScalar: KeyboardMapping] {
        let modifiers: [(UInt32, Bool, Bool)] = [
            (0, false, false), (UInt32(shiftKey >> 8), true, false), (UInt32(optionKey >> 8), false, true)
        ]
        var mapping: [UnicodeScalar: KeyboardMapping] = [:]
        for (modifier, shift, option) in modifiers {
            for keyCode in UInt16(0)...127 {
                guard let text = translate(keyCode, modifier), text.unicodeScalars.count == 1,
                      let scalar = text.unicodeScalars.first, mapping[scalar] == nil else { continue }
                mapping[scalar] = KeyboardMapping(keyCode: keyCode, shift: shift, option: option)
            }
        }
        return mapping
    }

    public static func currentLayout() -> [UnicodeScalar: KeyboardMapping] {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let data = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        return build(layoutData: unsafeBitCast(data, to: CFData.self), keyboardType: UInt32(LMGetKbdType()))
    }

    public static func build(layoutData: CFData, keyboardType: UInt32) -> [UnicodeScalar: KeyboardMapping] {
        withExtendedLifetime(layoutData) {
            guard let bytes = CFDataGetBytePtr(layoutData) else { return [:] }
            let keyboardLayout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            return build { keyCode, modifier in
                var deadKeyState: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 8)
                let status = UCKeyTranslate(keyboardLayout, keyCode, UInt16(kUCKeyActionDown), modifier,
                                            keyboardType, 0, &deadKeyState, characters.count, &length, &characters)
                guard status == noErr, deadKeyState == 0, length > 0 else { return nil }
                return String(utf16CodeUnits: characters, count: length)
            }
        }
    }
}

import Foundation
import CoreGraphics

public enum UnicodeTyper {
    public static let syntheticEventTag: Int64 = 0x52414745

    public static func type(_ text: String) {
        guard !text.isEmpty else { return }
        let source = CGEventSource(stateID: .privateState)
        let characters = Array(text.unicodeScalars)
        for offset in stride(from: 0, to: characters.count, by: 10) {
            let chunk = Array(String(String.UnicodeScalarView(characters[offset..<min(offset + 10, characters.count)])).utf16)
            chunk.withUnsafeBufferPointer { buffer in
                guard let pointer = buffer.baseAddress else { return }
                for keyDown in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown) else { continue }
                    event.flags = []
                    event.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
                    if keyDown { event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: pointer) }
                    event.post(tap: .cghidEventTap)
                }
            }
        }
    }

    public static func isTartVM(bundleIdentifier: String?, localizedName: String?, executableName: String?) -> Bool {
        executableName?.lowercased() == "tart"
            || localizedName?.lowercased() == "tart"
            || bundleIdentifier == "org.cirruslabs.tart"
    }
}

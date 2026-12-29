import Foundation

public enum InputMethodHotkeyNotification {
    public static let name = Notification.Name("com.patrickgallagher.ragedictation.im.hotkeyEvent")

    public static func match(_ userInfo: [AnyHashable: Any]?, binding: HotkeyBinding) -> HotkeyEventMatch {
        guard let event = parse(userInfo) else { return .ignore }
        return binding.matchEvent(
            isFlagsChanged: event.kind == "flagsChanged", isKeyDown: event.kind == "keyDown",
            isKeyUp: event.kind == "keyUp", isAutoRepeat: false,
            keyCode: event.keyCode, rawModifierFlags: event.modifierFlags
        )
    }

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

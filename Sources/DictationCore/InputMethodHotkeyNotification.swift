import Foundation

public enum InputMethodHotkeyNotification {
    public static let name = Notification.Name("com.patrickgallagher.ragedictation.im.hotkeyEvent")

    public static func match(_ userInfo: [AnyHashable: Any]?, binding: HotkeyBinding) -> HotkeyEventMatch {
        guard let event = parse(userInfo) else { return .ignore }
        return match(event, binding: binding)
    }

    public static func match(_ event: Event, binding: HotkeyBinding) -> HotkeyEventMatch {
        binding.matchEvent(
            isFlagsChanged: event.kind == "flagsChanged", isKeyDown: event.kind == "keyDown",
            isKeyUp: event.kind == "keyUp", isAutoRepeat: false,
            keyCode: event.keyCode, rawModifierFlags: event.modifierFlags
        )
    }

    public typealias Event = (kind: String, keyCode: UInt16, modifierFlags: UInt64, timestamp: TimeInterval?)

    public static func userInfo(kind: String, keyCode: UInt16, modifierFlags: UInt64,
                                timestamp: TimeInterval? = nil) -> [String: Any] {
        var info: [String: Any] = [
            "kind": kind,
            "keyCode": Int(keyCode),
            "modifierFlags": NSNumber(value: modifierFlags),
        ]
        if let timestamp { info["timestamp"] = timestamp }
        return info
    }

    public static func parse(_ userInfo: [AnyHashable: Any]?) -> Event? {
        guard let userInfo,
              let kind = userInfo["kind"] as? String,
              let rawKeyCode = (userInfo["keyCode"] as? NSNumber)?.intValue,
              rawKeyCode >= 0 && rawKeyCode <= Int(UInt16.max),
              let rawFlags = (userInfo["modifierFlags"] as? NSNumber)?.uint64Value else {
            return nil
        }
        let timestamp = userInfo["timestamp"] as? TimeInterval
        return (kind, UInt16(rawKeyCode), rawFlags, timestamp.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
    }
}

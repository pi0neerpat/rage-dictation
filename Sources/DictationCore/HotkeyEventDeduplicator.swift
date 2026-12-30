import Foundation

public struct HotkeyEventDeduplicator {
    private var latestByKey: [UInt16: (match: HotkeyEventMatch, timestamp: TimeInterval, isPhysicalTime: Bool)] = [:]

    public init() {}

    public mutating func shouldHandle(_ match: HotkeyEventMatch, keyCode: UInt16, at timestamp: TimeInterval,
                                      isPhysicalTime: Bool = true) -> Bool {
        if let latest = latestByKey[keyCode] {
            let elapsed = timestamp - latest.timestamp
            // A delayed copy can arrive after the opposite edge has already been handled.
            if elapsed < 0, isPhysicalTime, latest.isPhysicalTime { return false }
            if match == latest.match, abs(elapsed) <= 0.02 { return false }
        }
        latestByKey[keyCode] = (match, timestamp, isPhysicalTime)
        return true
    }
}

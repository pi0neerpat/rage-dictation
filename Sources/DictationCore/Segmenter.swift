import Foundation

public struct Segmenter {
    public let sampleRate: Int
    private let onSegment: (Int, Int, TimeInterval) -> Void
    private var floor = -45.0
    private var frame = 0
    private var start = 0
    private var speech: Int?
    private var quietSince: (frame: Int, time: TimeInterval)?
    private var recent: [(frame: Int, level: Double, voiced: Bool)] = []

    public init(sampleRate: Int, onSegment: @escaping (Int, Int, TimeInterval) -> Void) {
        self.sampleRate = sampleRate
        self.onSegment = onSegment
    }

    public mutating func feed(frame: Int, level: Double, now: TimeInterval) {
        let elapsed = Double(frame - self.frame) / Double(sampleRate)
        self.frame = frame
        if level > -120 { floor = min(level, floor + elapsed, -22) }
        let voiced = level > floor + 6
        if voiced {
            if speech == nil { speech = frame }
            quietSince = nil
        } else if speech != nil && quietSince == nil {
            quietSince = (frame, now)
        }
        recent.append((frame, level, voiced))
        recent.removeAll { $0.frame < frame - 2 * sampleRate }

        if let quietSince, frame - quietSince.frame >= Int(0.4 * Double(sampleRate)) {
            let cut = quietSince.frame + Int((0.12 * Double(sampleRate)).rounded())
            onSegment(start, cut, quietSince.time)
            start = max(cut, frame - Int((0.12 * Double(sampleRate)).rounded()))
            speech = nil
            self.quietSince = nil
        } else if let speech, quietSince == nil, frame - speech >= 9 * sampleRate {
            let cut = recent.min { $0.level < $1.level }?.frame ?? frame
            onSegment(start, cut, now)
            start = cut
            self.speech = recent.first { $0.voiced && $0.frame > cut }?.frame
        } else if speech == nil {
            start = max(start, frame - Int((0.12 * Double(sampleRate)).rounded()))
        }
    }

    public mutating func flush(frame: Int, now: TimeInterval) {
        if speech != nil && frame > start { onSegment(start, frame, now) }
    }
}

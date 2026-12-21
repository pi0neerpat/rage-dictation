import Foundation

public enum SpeechEngine: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case whisperCpp = "whisper.cpp"
    case parakeet = "parakeet"
    case speechAnalyzer = "speechanalyzer"

    public static let defaultsKey = "speechEngine"
    public static let `default`: SpeechEngine = .whisperCpp

    public var displayName: String {
        switch self {
        case .whisperCpp: return "whisper.cpp"
        case .parakeet: return "Parakeet (CoreML)"
        case .speechAnalyzer: return "Apple SpeechAnalyzer"
        }
    }

    public var shortName: String {
        switch self {
        case .whisperCpp: return "whisper.cpp"
        case .parakeet: return "Parakeet"
        case .speechAnalyzer: return "SpeechAnalyzer"
        }
    }

    // shortcut: Parakeet stays batch-only until FluidAudio Parakeet EOU streaming is wired.
    public var supportsStreaming: Bool { self == .whisperCpp || self == .speechAnalyzer }
    public var cliName: String { self == .whisperCpp ? "whisper" : rawValue }

    public static func parseCLI(_ raw: String) -> SpeechEngine? {
        switch raw.lowercased() {
        case "whisper", "whisper.cpp", "whispercpp": return .whisperCpp
        case "parakeet", "parakeet-tdt": return .parakeet
        case "speechanalyzer", "speech-analyzer", "apple", "builtin": return .speechAnalyzer
        default: return nil
        }
    }

    public static func load(from defaults: UserDefaults) -> SpeechEngine {
        guard let raw = defaults.string(forKey: defaultsKey) else { return .default }
        return Self(rawValue: raw) ?? .default
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

public struct EngineStatus: Equatable, Sendable {
    public let isAvailable: Bool
    public let isReady: Bool
    public let summary: String

    public init(isAvailable: Bool, isReady: Bool, summary: String) {
        self.isAvailable = isAvailable
        self.isReady = isReady
        self.summary = summary
    }
}

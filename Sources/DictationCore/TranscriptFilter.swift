import Foundation

public struct TranscriptSegment: Equatable {
    public let text: String
    public let noSpeechProb: Double?
    public let avgLogprob: Double?

    public init(text: String, noSpeechProb: Double? = nil, avgLogprob: Double? = nil) {
        self.text = text
        self.noSpeechProb = noSpeechProb
        self.avgLogprob = avgLogprob
    }
}

public enum TranscriptFilter {
    private static let nonSpeech = try! NSRegularExpression(
        pattern: #"\[[^\[\]]*\]|\([^()]*\)|\*[^*]*\*|♪[^♪]*♪|[♫♪♬]"#
    )
    private static let trailingYouTubeOutro = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[.!?])\s*|[,;:]?\s+)(?:thanks|thank\s+you)\s+for\s+(?:watching|listening)[.!?,;:\s]*$"#,
        options: .caseInsensitive
    )
    private static let youTubeOutroPhrases: Set<String> = [
        "thanks for watching",
        "thank you for watching",
        "thanks for listening",
        "thank you for listening",
    ]
    private static let thankYouCandidates: Set<String> = [
        "thank you",
        "thank you very much",
        "thank you so much",
        "thanks",
        "thank you all",
        "thanks everyone",
    ]

    public static func clean(_ input: String) -> String {
        let normalized = normalize(input)
        guard !normalized.isEmpty else { return "" }
        let stripped = trailingYouTubeOutro.stringByReplacingMatches(
            in: normalized,
            range: NSRange(normalized.startIndex..., in: normalized),
            withTemplate: ""
        )
        return normalize(stripped)
    }

    public static func clean(_ input: String, audioRMSdBFS: Double?) -> String {
        let cleaned = clean(input)
        guard !cleaned.isEmpty else { return "" }
        return clean(segments: [TranscriptSegment(text: cleaned)], audioRMSdBFS: audioRMSdBFS)
    }

    public static func clean(segments: [TranscriptSegment], audioRMSdBFS: Double? = nil) -> String {
        var kept: [String] = []
        for segment in segments {
            if let noSpeechProb = segment.noSpeechProb, noSpeechProb >= 0.60 {
                continue
            }
            let cleaned = clean(segment.text)
            guard !cleaned.isEmpty, !isYouTubeOutro(cleaned) else { continue }

            if isThankYouHallucinationCandidate(cleaned) {
                if let noSpeechProb = segment.noSpeechProb, noSpeechProb > 0.10 { continue }
                if let avgLogprob = segment.avgLogprob, avgLogprob < -0.25 { continue }
                if let audioRMSdBFS, audioRMSdBFS < -35.0 { continue }

                let isTrailing = !kept.isEmpty
                if isTrailing && ((segment.noSpeechProb ?? 1.0) > 0.05 || (segment.avgLogprob ?? -1.0) < -0.20) {
                    continue
                }
                if segment.noSpeechProb == nil && segment.avgLogprob == nil {
                    if isTrailing { continue }
                    if let audioRMSdBFS, audioRMSdBFS < -32.0 { continue }
                }
            }
            kept.append(cleaned)
        }
        guard !kept.isEmpty else { return "" }
        return normalize(kept.joined(separator: " "))
    }

    public static func isThankYouHallucinationCandidate(_ text: String) -> Bool {
        thankYouCandidates.contains(normalizedPhrase(text))
    }

    private static func isYouTubeOutro(_ text: String) -> Bool {
        youTubeOutroPhrases.contains(normalizedPhrase(text))
    }

    private static func normalizedPhrase(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func normalize(_ input: String) -> String {
        var text = nonSpeech.stringByReplacingMatches(in: input, range: NSRange(input.startIndex..., in: input), withTemplate: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        text = text.replacingOccurrences(of: #"(?:^|(?<=\s))-+(?:\s+|$)"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+([,.!?;:])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.rangeOfCharacter(from: .alphanumerics.union(CharacterSet(charactersIn: "_"))) != nil else { return "" }
        return String(text.drop(while: { ",.;: ".contains($0) }))
    }
}

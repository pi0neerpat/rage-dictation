import Foundation

public struct TranscriptSegment: Equatable {
    public let text: String
    public let start: Double?
    public let end: Double?
    public let noSpeechProb: Double?
    public let avgLogprob: Double?
    public let minWordProb: Double?
    public let trailingThankYouMinWordProb: Double?
    public let segmentRMSdBFS: Double?

    public init(
        text: String,
        start: Double? = nil,
        end: Double? = nil,
        noSpeechProb: Double? = nil,
        avgLogprob: Double? = nil,
        minWordProb: Double? = nil,
        trailingThankYouMinWordProb: Double? = nil,
        segmentRMSdBFS: Double? = nil
    ) {
        self.text = text
        self.start = start
        self.end = end
        self.noSpeechProb = noSpeechProb
        self.avgLogprob = avgLogprob
        self.minWordProb = minWordProb
        self.trailingThankYouMinWordProb = trailingThankYouMinWordProb
        self.segmentRMSdBFS = segmentRMSdBFS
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
        "thanks so much",
        "thanks very much",
        "thanks a lot",
        "thank you all",
        "thank you everyone",
        "thanks everyone",
        "thank you guys",
        "thanks guys",
        "thank you for your time",
        "thank you bye",
        "thank you thank you",
    ]
    private static let trailingThankYouSentence: NSRegularExpression = {
        let alternatives = thankYouCandidates
            .sorted { $0.count > $1.count }
            .map { $0.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"[,\s]+"#) }
            .joined(separator: "|")
        return try! NSRegularExpression(
            pattern: #"(?<=[.!?])\s+(?:"# + alternatives + #")[.!?,;:\s]*$"#,
            options: .caseInsensitive
        )
    }()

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
            var cleaned = clean(segment.text)
            guard !cleaned.isEmpty, !isYouTubeOutro(cleaned) else { continue }

            let effectiveRMS = segment.segmentRMSdBFS ?? audioRMSdBFS
            let hasConfidence = segment.noSpeechProb != nil || segment.avgLogprob != nil

            if hasTrailingThankYouSentence(cleaned) {
                let shouldStrip: Bool
                if hasConfidence || segment.trailingThankYouMinWordProb != nil {
                    shouldStrip = (segment.trailingThankYouMinWordProb.map { $0 < 0.90 } ?? false)
                        || (segment.noSpeechProb.map { $0 > 0.02 } ?? false)
                        || (segment.avgLogprob.map { $0 < -0.15 } ?? false)
                        || (effectiveRMS.map { $0 < -24.0 } ?? false)
                } else {
                    shouldStrip = effectiveRMS.map { $0 < -20.0 } ?? true
                }
                if shouldStrip {
                    cleaned = stripTrailingThankYouSentence(cleaned)
                    guard !cleaned.isEmpty, !isYouTubeOutro(cleaned) else { continue }
                }
            }

            if isThankYouHallucinationCandidate(cleaned) {
                let isTrailing = !kept.isEmpty
                if isTrailing {
                    guard (segment.noSpeechProb ?? 1.0) <= 0.01,
                          (segment.avgLogprob ?? -1.0) >= -0.08,
                          (segment.minWordProb ?? 1.0) >= 0.92,
                          (effectiveRMS ?? -100.0) >= -22.0 else {
                        continue
                    }
                } else if hasConfidence {
                    guard (segment.noSpeechProb ?? 1.0) <= 0.02,
                          (segment.avgLogprob ?? -1.0) >= -0.12,
                          (segment.minWordProb ?? 1.0) >= 0.85,
                          (effectiveRMS ?? 0.0) >= -24.0 else {
                        continue
                    }
                } else {
                    guard (effectiveRMS ?? -100.0) >= -20.0 else {
                        continue
                    }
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

    public static func hasTrailingThankYouSentence(_ text: String) -> Bool {
        trailingThankYouSentence.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func stripTrailingThankYouSentence(_ text: String) -> String {
        let stripped = trailingThankYouSentence.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..., in: text),
            withTemplate: ""
        )
        return normalize(stripped)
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

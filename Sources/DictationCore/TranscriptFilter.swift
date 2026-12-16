import Foundation

public enum TranscriptFilter {
    private static let nonSpeech = try! NSRegularExpression(
        pattern: #"\[[^\[\]]*\]|\([^()]*\)|\*[^*]*\*|♪[^♪]*♪|[♫♪♬]"#
    )

    public static func clean(_ input: String) -> String {
        var text = nonSpeech.stringByReplacingMatches(in: input, range: NSRange(input.startIndex..., in: input), withTemplate: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        text = text.replacingOccurrences(of: #"(?:^|(?<=\s))-+(?:\s+|$)"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+([,.!?;:])"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.rangeOfCharacter(from: .alphanumerics.union(CharacterSet(charactersIn: "_"))) != nil else { return "" }
        return String(text.drop(while: { ",.;: ".contains($0) }))
    }
}

import Foundation

/// Turns a translated message back into its English original, so logs read the same in every language.
struct EnglishText {
    private var exact: [String: String] = [:]
    private var formats: [(pattern: NSRegularExpression, english: String)] = []

    /// Takes the app's translations, keyed by their English text.
    init(translations: [String: String]) {
        for (english, translated) in translations.sorted(by: { $0.key < $1.key }) where english != translated {
            let pieces = Self.pieces(translated)
            if pieces.placeholders.isEmpty { exact[translated] = exact[translated] ?? english; continue }
            let pattern = pieces.text.map(NSRegularExpression.escapedPattern).joined(separator: "(.+?)")
            // A format that is only a placeholder would match anything.
            guard pieces.text.joined().count > 3, let expression = try? NSRegularExpression(pattern: "^\(pattern)$", options: .dotMatchesLineSeparators) else { continue }
            formats.append((expression, english))
        }
        // The most specific format first.
        formats.sort { $0.pattern.pattern.count > $1.pattern.pattern.count }
    }

    func callAsFunction(_ message: String) -> String {
        if let english = exact[message] { return english }
        for (pattern, english) in formats {
            guard let match = pattern.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)) else { continue }
            let values = (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: message).map { String(message[$0]) } }
            let pieces = Self.pieces(english).text
            guard values.count == pieces.count - 1 else { continue }
            return zip(pieces, values + [""]).map { $0 + $1 }.joined()
        }
        // Several failures are reported on separate lines.
        guard message.contains("\n") else { return message }
        return message.split(separator: "\n", omittingEmptySubsequences: false).map { self(String($0)) }.joined(separator: "\n")
    }

    private static func pieces(_ format: String) -> (text: [String], placeholders: [String]) {
        var text = [""], placeholders: [String] = []
        var rest = Substring(format)
        while let match = rest.firstMatch(of: #/%(?:\d+\$)?(?:@|l*d)/#) {
            text[text.count - 1] += rest[..<match.range.lowerBound]
            placeholders.append(String(match.output))
            text.append("")
            rest = rest[match.range.upperBound...]
        }
        text[text.count - 1] += rest
        return (text, placeholders)
    }
}

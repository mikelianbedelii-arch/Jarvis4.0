import Foundation
import JarvisCore
import NaturalLanguage

/// NaturalLanguage rung of the capability ladder: runs on every supported iPhone, no model download.
/// Output is a `RawProposal` (untrusted shape) that still goes through `ProposalValidator`.
enum TextInsights {
    /// Confidence is deliberately modest: these are heuristics. With the planner's thresholds this
    /// renames only files whose current name is generic, never a meaningfully named file.
    static let confidence = 0.65

    static func proposal(from text: String, now: Date = Date(), timeZone: TimeZone = .current) -> RawProposal? {
        let title = heading(in: text)
        let organization = frequentOrganization(in: text)
        let date = explicitDate(in: text, now: now, timeZone: timeZone)
        guard title != nil || organization != nil || date != nil else { return nil }
        return RawProposal(category: "other", folder: organization, title: title, date: date, confidence: confidence)
    }

    /// First line that reads like a title: 2–10 words, mostly letters, not a sentence.
    static func heading(in text: String) -> String? {
        for line in text.split(separator: "\n").prefix(8) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let words = trimmed.split(separator: " ")
            guard (2...10).contains(words.count), trimmed.count <= 80 else { continue }
            let letters = trimmed.filter(\.isLetter).count
            guard Double(letters) / Double(trimmed.count) >= 0.6, !trimmed.hasSuffix(".") else { continue }
            return trimmed
        }
        return nil
    }

    /// An organization name that occurs at least twice (one-off mentions are noise).
    static func frequentOrganization(in text: String) -> String? {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var counts: [String: Int] = [:]
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            if tag == .organizationName { counts[String(text[range]), default: 0] += 1 }
            return true
        }
        guard let best = counts.filter({ $0.value >= 2 }).max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) else { return nil }
        return best.key
    }

    /// `yyyy-MM-dd` of the first date that spells out a four-digit year ("14 March 2024",
    /// "2024-03-14"). Relative dates such as "tomorrow" or "next Friday" are ignored on purpose.
    static func explicitDate(in text: String, now: Date, timeZone: TimeZone) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let nsText = text as NSString
        let full = NSRange(location: 0, length: nsText.length)
        for match in detector.matches(in: text, options: [], range: full) {
            guard let date = match.date else { continue }
            let matched = nsText.substring(with: match.range)
            guard matched.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression) != nil else { continue }
            return DateText.day(date, timeZone: timeZone)
        }
        return nil
    }
}

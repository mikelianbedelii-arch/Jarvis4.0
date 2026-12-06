import Foundation

/// Unvalidated suggestion: strings straight from a language model or OCR text. Never use
/// any field of this type directly in a path.
public struct RawProposal: Sendable {
    public var category: String
    public var folder: String?
    public var title: String?
    public var date: String?
    public var confidence: Double

    public init(category: String, folder: String?, title: String?, date: String?, confidence: Double) {
        self.category = category
        self.folder = folder
        self.title = title
        self.date = date
        self.confidence = confidence
    }
}

/// The trust boundary between model output and the planner. Whatever the model (or a
/// malicious document that talked it into something) says, the result is a closed category,
/// ≤ 3 sanitized folder levels, a sanitized ≤ 80-byte title, a plausible date and a clamped score.
public enum ProposalValidator {
    public static let maxTitleBytes = 80

    private static let synonyms: [String: FileCategory] = [
        "document": .documents, "documents": .documents, "doc": .documents, "text": .documents,
        "spreadsheet": .spreadsheets, "spreadsheets": .spreadsheets, "sheet": .spreadsheets,
        "presentation": .presentations, "presentations": .presentations, "slides": .presentations, "deck": .presentations,
        "image": .images, "images": .images, "photo": .images, "photos": .images, "picture": .images, "photograph": .images,
        "screenshot": .screenshots, "screenshots": .screenshots,
        "audio": .audio, "music": .audio, "sound": .audio, "recording": .audio,
        "video": .video, "videos": .video, "movie": .video,
        "archive": .archives, "archives": .archives,
        "code": .code, "source": .code,
        "book": .books, "books": .books, "ebook": .books,
        "installer": .installers, "installers": .installers,
        "other": .other,
    ]

    public static func validate(_ raw: RawProposal, for path: SafeRelativePath, source: ProposalSource,
                                now: Date = Date()) -> FileProposal {
        let category = synonyms[raw.category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] ?? .other
        let label = raw.folder.flatMap { NameSanitizer.sanitizeFolderLabel($0) }
        let title = raw.title.flatMap { NameSanitizer.sanitizeComponent($0, maxBytes: maxTitleBytes) }
        let confidence: Double = raw.confidence.isNaN ? 0 : min(max(raw.confidence, 0), 1)
        return FileProposal(path: path, category: category, folderLabel: label, suggestedTitle: title,
                            documentDate: raw.date.flatMap { parseDay($0, now: now) }, confidence: confidence, source: source)
    }

    /// Strict `yyyy-MM-dd` in UTC (a calendar date, not an instant), 1990 … next year.
    static func parseDay(_ text: String, now: Date) -> Date? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        let calendar = DateText.calendar(.gmt)
        let currentYear = calendar.component(.year, from: now)
        guard (1990...(currentYear + 1)).contains(year), (1...12).contains(month) else { return nil }
        guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let days = calendar.range(of: .day, in: .month, for: first), days.contains(day) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }
}

import Foundation

public enum FileCategory: String, Codable, Sendable, CaseIterable {
    case documents, spreadsheets, presentations, images, screenshots, audio, video
    case archives, code, books, installers, other

    /// Default folder (1–2 levels) under the authorized root.
    public var folderComponents: [String] {
        switch self {
        case .documents: ["Documents"]
        case .spreadsheets: ["Spreadsheets"]
        case .presentations: ["Presentations"]
        case .images: ["Images"]
        case .screenshots: ["Images", "Screenshots"]
        case .audio: ["Audio"]
        case .video: ["Video"]
        case .archives: ["Archives"]
        case .code: ["Code"]
        case .books: ["Books"]
        case .installers: ["Installers"]
        case .other: ["Other"]
        }
    }

    public var displayName: String { folderComponents.joined(separator: "/") }
}

/// Where a proposal came from, shown to the user so they know which rung of on-device
/// intelligence handled each file.
public enum ProposalSource: String, Codable, Sendable {
    case foundationModels, naturalLanguage, rules
}

/// A *validated* suggestion for one file. Construct from untrusted data only through
/// `ProposalValidator`; the planner treats it as data, never as a command.
public struct FileProposal: Sendable, Hashable {
    public var path: SafeRelativePath
    public var category: FileCategory
    public var folderLabel: SafeRelativePath?
    public var suggestedTitle: String?
    public var documentDate: Date?
    public var confidence: Double
    public var source: ProposalSource

    public init(path: SafeRelativePath, category: FileCategory, folderLabel: SafeRelativePath?,
                suggestedTitle: String?, documentDate: Date?, confidence: Double, source: ProposalSource) {
        self.path = path
        self.category = category
        self.folderLabel = folderLabel
        self.suggestedTitle = suggestedTitle
        self.documentDate = documentDate
        self.confidence = confidence
        self.source = source
    }
}

public enum ExtensionClassifier {
    private static let table: [(FileCategory, Set<String>)] = [
        (.documents, ["pdf", "doc", "docx", "txt", "rtf", "md", "pages", "odt", "tex", "wpd"]),
        (.spreadsheets, ["xls", "xlsx", "csv", "tsv", "numbers", "ods"]),
        (.presentations, ["ppt", "pptx", "key", "odp"]),
        (.images, ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "svg", "raw", "dng", "cr2", "nef", "arw"]),
        (.audio, ["mp3", "m4a", "wav", "aac", "flac", "aiff", "aif", "ogg", "opus", "caf"]),
        (.video, ["mp4", "mov", "m4v", "avi", "mkv", "webm", "hevc"]),
        (.archives, ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "tar.gz", "tar.bz2", "tar.xz", "tar.zst"]),
        (.code, ["swift", "py", "js", "ts", "json", "xml", "yaml", "yml", "c", "h", "cpp", "m", "java", "kt", "go", "rs", "rb", "sh", "css", "sql", "ipynb", "html", "htm"]),
        (.books, ["epub", "mobi", "azw", "azw3", "cbz", "cbr"]),
        (.installers, ["dmg", "pkg", "ipa", "apk", "exe", "msi", "deb"]),
    ]

    public static func category(forFileName name: String) -> FileCategory {
        let ext = NameParts.split(name).ext.lowercased()
        let lowerName = name.lowercased()
        let category = table.first { $0.1.contains(ext) }?.0 ?? .other
        if category == .images,
           lowerName.hasPrefix("screenshot") || lowerName.hasPrefix("screen shot") || lowerName.hasPrefix("simulator screenshot") {
            return .screenshots
        }
        return category
    }
}

/// Decides whether an existing file name carries information worth keeping.
public enum NameQuality {
    private static let genericPrefixes = [
        "simulator screenshot", "whatsapp image", "whatsapp video", "new document", "screen shot", "screenshot",
        "camscanner", "recording", "untitled", "document", "download", "scanned", "picture", "attachment",
        "image", "photo", "scan", "file", "img", "dscn", "dscf", "dsc", "pxl", "mvimg", "vid",
    ]
    private static let fillerWords: Set<String> = ["at", "am", "pm", "copy", "of"]
    private static let separators = CharacterSet(charactersIn: "0123456789 _-().,:")

    public static func isGeneric(stem: String) -> Bool {
        let lower = stem.lowercased().trimmingCharacters(in: .whitespaces)
        guard !lower.isEmpty else { return true }

        // Digits/dates/separators only: "20250314_101112", "1234".
        if lower.count >= 4, lower.unicodeScalars.allSatisfy({ separators.contains($0) }) { return true }

        // Long hex-ish identifiers: "a1b2c3d4e5f6a7b8", UUIDs.
        let hexDigits = CharacterSet(charactersIn: "0123456789abcdef-_")
        if lower.count >= 12, lower.unicodeScalars.allSatisfy({ hexDigits.contains($0) }),
           lower.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) }) { return true }

        // Names JARVIS itself generated ("Photo 2025-03-14 10.22.11", optionally " (2)") are meaningful:
        // treating them as generic would rename them again on every run.
        for label in generatedLabels where lower.hasPrefix(label) {
            if isGeneratedTimestamp(String(lower.dropFirst(label.count))) { return false }
        }

        for prefix in genericPrefixes where lower.hasPrefix(prefix) {
            let remainder = String(lower.dropFirst(prefix.count))
            let words = remainder.split(whereSeparator: { ch in ch.unicodeScalars.allSatisfy { separators.contains($0) } })
            if words.allSatisfy({ fillerWords.contains(String($0)) }) { return true }
        }
        return false
    }
}

extension NameQuality {
    static let generatedLabels = ["photo", "recording", "video", "document"]

    /// `" 2025-03-14 10.22.11"` or `" 2025-03-14 10.22.11 (2)"`
    static func isGeneratedTimestamp(_ text: String) -> Bool {
        var chars = Array(text.trimmingCharacters(in: .whitespaces))
        if chars.last == ")", let open = chars.lastIndex(of: "("), open > 0, chars[open - 1] == " ",
           chars[(open + 1)..<(chars.count - 1)].allSatisfy({ $0.isASCII && $0.isNumber }), open + 1 < chars.count - 1 {
            chars.removeSubrange((open - 1)...)
        }
        let pattern = Array("dddd-dd-dd dd.dd.dd")
        guard chars.count == pattern.count else { return false }
        for (c, p) in zip(chars, pattern) {
            if p == "d" { guard c.isASCII, c.isNumber else { return false } } else if c != p { return false }
        }
        return true
    }
}

public enum DateText {
    static func calendar(_ tz: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        return calendar
    }

    private static func pad(_ n: Int, _ width: Int = 2) -> String {
        let s = String(n)
        return String(repeating: "0", count: max(0, width - s.count)) + s
    }

    /// `2025-03-14`
    public static func day(_ date: Date, timeZone: TimeZone) -> String {
        let c = calendar(timeZone).dateComponents([.year, .month, .day], from: date)
        return "\(pad(c.year ?? 0, 4))-\(pad(c.month ?? 0))-\(pad(c.day ?? 0))"
    }

    /// `2025-03-14 10.22.11` (dots, not colons, so it is a valid file name everywhere)
    public static func timestamp(_ date: Date, timeZone: TimeZone) -> String {
        let c = calendar(timeZone).dateComponents([.hour, .minute, .second], from: date)
        return day(date, timeZone: timeZone) + " \(pad(c.hour ?? 0)).\(pad(c.minute ?? 0)).\(pad(c.second ?? 0))"
    }
}

/// Always-available rung of the capability ladder: metadata and name only, never fails.
public enum HeuristicProposer {
    public static func propose(for entry: FileEntry, timeZone: TimeZone = .current) -> FileProposal {
        let category = ExtensionClassifier.category(forFileName: entry.name)
        var title: String?
        let lowerStem = entry.stem.lowercased()
        let alreadyDated = lowerStem.hasPrefix("screenshot") || lowerStem.hasPrefix("screen shot")
        if let modified = entry.modified, NameQuality.isGeneric(stem: entry.stem), !alreadyDated {
            let label: String? = switch category {
            case .images, .screenshots: "Photo"
            case .audio: "Recording"
            case .video: "Video"
            case .documents: "Document"
            default: nil
            }
            if let label { title = "\(label) \(DateText.timestamp(modified, timeZone: timeZone))" }
        }
        return FileProposal(path: entry.path, category: category, folderLabel: nil, suggestedTitle: title,
                            documentDate: nil, confidence: title == nil ? 0.5 : 0.6, source: .rules)
    }
}

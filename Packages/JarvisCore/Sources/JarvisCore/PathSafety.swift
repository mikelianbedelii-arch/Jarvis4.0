import Foundation

/// Why a path was rejected. Every path JARVIS touches goes through `SafeRelativePath`,
/// so these are the only ways a path can fail to be valid.
public enum PathError: Error, Equatable, Sendable {
    case empty
    case absolute
    case traversal
    case invalidComponent(String)
    case componentTooLong
    case tooDeep
    case outsideRoot
}

/// A path relative to an authorized root, validated at construction.
///
/// Guarantees (so downstream code never has to re-check them):
///  * non-empty, no empty components (`a//b`, trailing `/`)
///  * no `.` or `..` components, never absolute
///  * no NUL / control characters, no `/` inside a component
///  * each component ≤ 255 UTF-8 bytes (APFS limit), depth ≤ `maxDepth`
public struct SafeRelativePath: Hashable, Sendable, Codable, CustomStringConvertible {
    public static let maxDepth = 32
    public static let maxComponentBytes = 255

    public let components: [String]

    public init(components: [String]) throws {
        guard !components.isEmpty else { throw PathError.empty }
        guard components.count <= Self.maxDepth else { throw PathError.tooDeep }
        for component in components {
            try Self.validate(component)
        }
        self.components = components
    }

    public init(_ raw: String) throws {
        guard !raw.isEmpty else { throw PathError.empty }
        guard !raw.hasPrefix("/") else { throw PathError.absolute }
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        try self.init(components: parts)
    }

    /// For values that are valid by construction (sanitizer output, prefixes of valid paths).
    init(uncheckedComponents components: [String]) {
        self.components = components
    }

    private static func validate(_ component: String) throws {
        if component.isEmpty { throw PathError.invalidComponent(component) }
        if component == "." || component == ".." { throw PathError.traversal }
        if component.utf8.count > maxComponentBytes { throw PathError.componentTooLong }
        for scalar in component.unicodeScalars {
            if scalar == "/" || scalar.properties.generalCategory == .control {
                throw PathError.invalidComponent(component)
            }
        }
    }

    public var string: String { components.joined(separator: "/") }
    public var description: String { string }
    public var lastComponent: String { components[components.count - 1] }

    public var parent: SafeRelativePath? {
        components.count > 1 ? SafeRelativePath(uncheckedComponents: Array(components.dropLast())) : nil
    }

    public func appending(_ component: String) throws -> SafeRelativePath {
        try SafeRelativePath(components: components + [component])
    }

    public func replacingLastComponent(with component: String) throws -> SafeRelativePath {
        try SafeRelativePath(components: Array(components.dropLast()) + [component])
    }

    /// Component-wise prefix test (`Docs` is a prefix of `Docs/a.txt`, not of `Docs2/a.txt`).
    public func hasPrefix(_ other: SafeRelativePath) -> Bool {
        components.starts(with: other.components)
    }

    /// Case-insensitive identity used for collision detection (APFS/exFAT are case-insensitive by default).
    public var collisionKey: String { string.lowercased() }

    public func resolved(in root: URL) -> URL {
        components.reduce(root) { $0.appendingPathComponent($1) }
    }

    // MARK: Codable — decoding re-validates, so a tampered journal can never smuggle `../`.

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        try self.init(try container.decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(string)
    }
}

/// Turns untrusted text (file names, OCR output, model suggestions) into safe path components.
/// Never throws: unusable input yields `nil`, and callers fall back to the original name.
public enum NameSanitizer {
    public static let maxNameBytes = 120
    private static let maxExtensionBytes = 16
    private static let dashed: Set<Character> = ["/", "\\", ":"]
    private static let removed: Set<Character> = ["*", "?", "\"", "<", ">", "|"]

    public static func sanitizeComponent(_ raw: String, maxBytes: Int = maxNameBytes) -> String? {
        var cleaned = ""
        for ch in raw {
            if ch.isWhitespace {
                cleaned.append(" ")
            } else if ch.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
                continue
            } else if dashed.contains(ch) {
                cleaned.append("-")
            } else if removed.contains(ch) {
                continue
            } else {
                cleaned.append(ch)
            }
        }
        let collapsed = cleaned.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let trimmed = trimEdges(collapsed)
        guard !trimmed.isEmpty, maxBytes > 0 else { return nil }
        let truncated = truncate(trimmed, toBytes: maxBytes)
        let final = trimEdges(truncated)
        return final.isEmpty ? nil : final
    }

    /// `base` + sanitized `ext` (letters, digits and inner dots only), whole name ≤ `maxNameBytes`.
    public static func sanitizeFileName(base: String, ext: String) -> String? {
        let cleanExt = sanitizeExtension(ext)
        let extBytes = cleanExt.isEmpty ? 0 : cleanExt.utf8.count + 1
        guard let cleanBase = sanitizeComponent(base, maxBytes: maxNameBytes - extBytes) else { return nil }
        return cleanExt.isEmpty ? cleanBase : cleanBase + "." + cleanExt
    }

    public static func sanitizeExtension(_ ext: String) -> String {
        let filtered = String(ext.filter { $0.isLetter || $0.isNumber || $0 == "." })
        let trimmed = filtered.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let collapsed = trimmed.split(separator: ".", omittingEmptySubsequences: true).joined(separator: ".")
        return collapsed.utf8.count <= maxExtensionBytes ? collapsed : ""
    }

    /// `"Taxes/2025/Receipts"` → up to three sanitized levels. Pieces that sanitize to nothing
    /// (`..`, empty) are dropped, so traversal text can only ever become a harmless label.
    public static func sanitizeFolderLabel(_ raw: String, maxLevels: Int = 3) -> SafeRelativePath? {
        let pieces = raw.split(separator: "/", omittingEmptySubsequences: true)
            .compactMap { sanitizeComponent(String($0), maxBytes: 60) }
            .prefix(maxLevels)
        guard !pieces.isEmpty else { return nil }
        return SafeRelativePath(uncheckedComponents: Array(pieces))
    }

    /// First free name of the form `stem.ext`, `stem (2).ext`, `stem (3).ext` …, where "free" is
    /// decided by `isTaken`. The suffix is never truncated away, so the loop always makes progress.
    public static func uniqueFileName(stem: String, ext: String, isTaken: (String) -> Bool) -> String? {
        let cleanExt = sanitizeExtension(ext)
        let extBytes = cleanExt.isEmpty ? 0 : cleanExt.utf8.count + 1
        func name(_ base: String) -> String { cleanExt.isEmpty ? base : base + "." + cleanExt }
        guard let first = sanitizeComponent(stem, maxBytes: maxNameBytes - extBytes) else { return nil }
        if !isTaken(name(first)) { return name(first) }
        for n in 2...9_999 {
            let suffix = " (\(n))"
            let budget = maxNameBytes - extBytes - suffix.utf8.count
            guard let trimmed = sanitizeComponent(stem, maxBytes: budget) else { return nil }
            let candidate = name(trimmed + suffix)
            if !isTaken(candidate) { return candidate }
        }
        return nil
    }

    private static func trimEdges(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    }

    private static func truncate(_ s: String, toBytes limit: Int) -> String {
        var used = 0
        var out = ""
        for ch in s {
            let n = String(ch).utf8.count
            if used + n > limit { break }
            used += n
            out.append(ch)
        }
        return out
    }
}

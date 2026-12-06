import Foundation

/// Splits `report.final.pdf` → (`report.final`, `pdf`); knows common double extensions
/// and treats leading-dot names (`.profile`) as having no extension.
public enum NameParts {
    private static let doubleExtensions = ["tar.gz", "tar.bz2", "tar.xz", "tar.zst"]

    public static func split(_ name: String) -> (stem: String, ext: String) {
        let lower = name.lowercased()
        for double in doubleExtensions where lower.hasSuffix("." + double) && name.count > double.count + 1 {
            let stem = String(name.dropLast(double.count + 1))
            return (stem, String(name.suffix(double.count)))
        }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        let ext = String(name[name.index(after: dot)...])
        guard !ext.isEmpty, ext.count <= 10, !ext.contains(" ") else { return (name, "") }
        return (String(name[..<dot]), ext)
    }
}

public struct FileEntry: Sendable, Hashable, Codable {
    public let path: SafeRelativePath
    public let size: Int64
    public let modified: Date?
    public let created: Date?

    public init(path: SafeRelativePath, size: Int64, modified: Date?, created: Date?) {
        self.path = path
        self.size = size
        self.modified = modified
        self.created = created
    }

    public var name: String { path.lastComponent }
    public var stem: String { NameParts.split(name).stem }
    public var fileExtension: String { NameParts.split(name).ext }
    public var parentPath: SafeRelativePath? { path.parent }
}

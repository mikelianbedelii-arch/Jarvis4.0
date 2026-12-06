import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum ItemKind: Sendable, Equatable {
    case missing, file, directory, symlink, other
}

public struct ItemAttributes: Sendable, Equatable {
    public var size: Int64
    public var modified: Date?
    public var created: Date?

    public init(size: Int64, modified: Date?, created: Date?) {
        self.size = size
        self.modified = modified
        self.created = created
    }
}

public enum FileSystemError: Error, Equatable, Sendable {
    case destinationExists(String)
    case notEmpty(String)
    case notFound(String)
    case failed(String)
}

/// The *only* surface through which JARVIS changes user files. It deliberately has no
/// delete, no replace and no copy: the capabilities that could destroy data do not exist.
public protocol FileSystem: Sendable {
    /// Kind of the item itself (symlinks are reported as `.symlink`, never followed).
    func kind(of url: URL) -> ItemKind
    func contents(of directory: URL) throws -> [URL]
    func attributes(of url: URL) throws -> ItemAttributes
    /// Creates exactly one directory level. Throws if it already exists.
    func createDirectory(at url: URL) throws
    /// Moves/renames. MUST throw `destinationExists` instead of replacing anything.
    func moveItem(at source: URL, to destination: URL) throws
    func isDirectoryEmpty(at url: URL) throws -> Bool
    /// Removes a directory only if it is empty (POSIX `rmdir`; can never remove files).
    func removeEmptyDirectory(at url: URL) throws
    /// Path with symlinks resolved on the deepest existing ancestor; the (validated,
    /// `..`-free) remainder is appended lexically. Used for containment checks.
    func canonicalPath(of url: URL) -> String
}

public struct LocalFileSystem: FileSystem {
    public init() {}

    public func kind(of url: URL) -> ItemKind {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return .missing }
        switch attrs[.type] as? FileAttributeType {
        case .typeRegular?: return .file
        case .typeDirectory?: return .directory
        case .typeSymbolicLink?: return .symlink
        default: return .other
        }
    }

    public func contents(of directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: [])
    }

    public func attributes(of url: URL) throws -> ItemAttributes {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        return ItemAttributes(
            size: size,
            modified: attrs[.modificationDate] as? Date,
            created: attrs[.creationDate] as? Date
        )
    }

    public func createDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    public func moveItem(at source: URL, to destination: URL) throws {
        // lstat-based check: also catches a dangling symlink sitting at the destination.
        guard kind(of: destination) == .missing else {
            throw FileSystemError.destinationExists(destination.lastPathComponent)
        }
        guard kind(of: source) != .missing else {
            throw FileSystemError.notFound(source.lastPathComponent)
        }
        try FileManager.default.moveItem(at: source, to: destination)
    }

    public func isDirectoryEmpty(at url: URL) throws -> Bool {
        try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty
    }

    public func removeEmptyDirectory(at url: URL) throws {
        let result = url.path.withCString { rmdir($0) }
        guard result != 0 else { return }
        let code = errno
        if code == ENOTEMPTY || code == EEXIST { throw FileSystemError.notEmpty(url.lastPathComponent) }
        if code == ENOENT { throw FileSystemError.notFound(url.lastPathComponent) }
        throw FileSystemError.failed(String(cString: strerror(code)))
    }

    public func canonicalPath(of url: URL) -> String {
        var existing = url.standardizedFileURL
        var remainder: [String] = []
        while kind(of: existing) == .missing, existing.pathComponents.count > 1 {
            remainder.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath().path
        for part in remainder {
            resolved += (resolved.hasSuffix("/") ? "" : "/") + part
        }
        return resolved
    }
}

public enum Containment {
    /// True when `target` is `root` itself or lies inside it, after symlink resolution.
    public static func isContained(_ target: URL, in root: URL, fileSystem: any FileSystem) -> Bool {
        let rootPath = fileSystem.canonicalPath(of: root)
        let targetPath = fileSystem.canonicalPath(of: target)
        if targetPath == rootPath { return true }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return targetPath.hasPrefix(prefix)
    }
}

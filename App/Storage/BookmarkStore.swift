import Foundation
import JarvisCore

/// A folder the user explicitly authorized through the system picker. The bookmark is the
/// *only* thing that grants JARVIS access to it; no other path is ever touched.
struct AuthorizedFolder: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var displayName: String
    var bookmark: Data
    var addedAt: Date
}

enum FolderAvailability: Equatable, Sendable {
    case available
    case unavailable(String)
}

enum BookmarkError: Error, Equatable, LocalizedError {
    case notAFolder
    case overlapsAppData
    case unknownFolder
    case unavailable(String)
    case persistence(String)

    var errorDescription: String? {
        switch self {
        case .notAFolder: "That is not a folder."
        case .overlapsAppData: "That folder contains JARVIS's own data, so it cannot be organized."
        case .unknownFolder: "That folder is no longer authorized."
        case .unavailable(let name): "\(name) is not reachable right now. It may have been moved, renamed, or its storage is offline."
        case .persistence(let detail): "Could not save the folder list: \(detail)"
        }
    }

    /// Short sentence suitable for speech (no file names beyond the folder the user chose).
    var spokenMessage: String { errorDescription ?? "Something went wrong with that folder." }
}

/// Persistent, security-scoped access to user-chosen folders (iOS: bookmarks created while the
/// picker URL is accessed; no `.withSecurityScope` option, which is macOS-only).
actor BookmarkStore {
    private let fileURL: URL
    private let protectedDirectories: [URL]
    private var folders: [AuthorizedFolder] = []
    private var loaded = false

    // One definition of the on-disk format: writing and reading must agree on dates.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// - Parameter protectedDirectories: locations (JARVIS's own data) that may never lie inside an authorized folder.
    init(fileURL: URL, protectedDirectories: [URL] = []) {
        self.fileURL = fileURL
        self.protectedDirectories = protectedDirectories
    }

    // MARK: Queries

    func list() throws -> [AuthorizedFolder] {
        try loadIfNeeded()
        return folders
    }

    func availability(of id: UUID) throws -> FolderAvailability {
        try loadIfNeeded()
        guard let folder = folders.first(where: { $0.id == id }) else { throw BookmarkError.unknownFolder }
        do {
            let url = try resolve(folder).url
            return Self.isDirectory(url) ? .available : .unavailable("\(folder.displayName) is no longer a folder.")
        } catch {
            return .unavailable("\(folder.displayName) is not reachable.")
        }
    }

    // MARK: Changes

    /// `pickedURL` comes straight from `.fileImporter` and is security-scoped.
    @discardableResult
    func add(pickedURL: URL) throws -> AuthorizedFolder {
        try loadIfNeeded()
        let started = pickedURL.startAccessingSecurityScopedResource()
        defer { if started { pickedURL.stopAccessingSecurityScopedResource() } }

        guard Self.isDirectory(pickedURL) else { throw BookmarkError.notAFolder }
        let fileSystem = LocalFileSystem()
        for directory in protectedDirectories where Containment.isContained(directory, in: pickedURL, fileSystem: fileSystem) {
            throw BookmarkError.overlapsAppData
        }

        let standardized = pickedURL.standardizedFileURL.resolvingSymlinksInPath().path
        for existing in folders {
            if let url = try? resolve(existing).url,
               url.standardizedFileURL.resolvingSymlinksInPath().path == standardized {
                return existing
            }
        }

        let data: Data
        do {
            data = try pickedURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            throw BookmarkError.unavailable(pickedURL.lastPathComponent)
        }
        let folder = AuthorizedFolder(id: UUID(), displayName: pickedURL.lastPathComponent, bookmark: data, addedAt: Date())
        folders.append(folder)
        do { try persist() } catch {
            folders.removeAll { $0.id == folder.id }
            throw BookmarkError.persistence(error.localizedDescription)
        }
        return folder
    }

    /// Stops managing a folder. Never touches anything inside it.
    func remove(id: UUID) throws {
        try loadIfNeeded()
        guard folders.contains(where: { $0.id == id }) else { throw BookmarkError.unknownFolder }
        let backup = folders
        folders.removeAll { $0.id == id }
        do { try persist() } catch {
            folders = backup
            throw BookmarkError.persistence(error.localizedDescription)
        }
    }

    // MARK: Using a folder

    /// Holds security-scoped access for the *whole* operation (scan → plan → execute / undo).
    func withAccess<T: Sendable>(to id: UUID, _ body: @Sendable (URL) async throws -> T) async throws -> T {
        try loadIfNeeded()
        guard let index = folders.firstIndex(where: { $0.id == id }) else { throw BookmarkError.unknownFolder }
        let resolved = try resolve(folders[index])
        if let refreshed = resolved.refreshed {
            folders[index].bookmark = refreshed
            try? persist()   // a failed refresh-save only means we refresh again next time
        }
        let url = resolved.url
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        guard Self.isDirectory(url) else { throw BookmarkError.unavailable(folders[index].displayName) }
        return try await body(url)
    }

    // MARK: Internals

    private func resolve(_ folder: AuthorizedFolder) throws -> (url: URL, refreshed: Data?) {
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: folder.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            throw BookmarkError.unavailable(folder.displayName)
        }
        var refreshed: Data?
        if stale {
            let started = url.startAccessingSecurityScopedResource()
            defer { if started { url.stopAccessingSecurityScopedResource() } }
            refreshed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        return (url, refreshed)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func loadIfNeeded() throws {
        guard !loaded else { return }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let data = try Data(contentsOf: fileURL)
            do {
                folders = try Self.decoder.decode([AuthorizedFolder].self, from: data)
            } catch {
                // Keep the unreadable file for inspection instead of overwriting it with an empty list.
                let aside = fileURL.deletingLastPathComponent().appendingPathComponent("folders.unreadable-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.moveItem(at: fileURL, to: aside)
                folders = []
            }
        }
        loaded = true
    }

    private func persist() throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try Self.encoder.encode(folders)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true      // bookmarks are device-specific
        var mutable = fileURL
        try? mutable.setResourceValues(values)
    }
}

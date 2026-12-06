import Foundation
import JarvisCore

/// iOS adapter for `FileSystem`: identical to `LocalFileSystem` except that moves go through
/// `NSFileCoordinator`, so iCloud Drive and File Provider extensions see a real rename instead of
/// an unexplained disappearance. It adds no capability: there is still no delete, replace or copy.
struct CoordinatedFileSystem: FileSystem {
    private let base = LocalFileSystem()

    func kind(of url: URL) -> ItemKind { base.kind(of: url) }
    func contents(of directory: URL) throws -> [URL] { try base.contents(of: directory) }
    func attributes(of url: URL) throws -> ItemAttributes { try base.attributes(of: url) }
    func createDirectory(at url: URL) throws { try base.createDirectory(at: url) }
    func isDirectoryEmpty(at url: URL) throws -> Bool { try base.isDirectoryEmpty(at: url) }
    func removeEmptyDirectory(at url: URL) throws { try base.removeEmptyDirectory(at: url) }
    func canonicalPath(of url: URL) -> String { base.canonicalPath(of: url) }

    func moveItem(at source: URL, to destination: URL) throws {
        guard base.kind(of: destination) == .missing else {
            throw FileSystemError.destinationExists(destination.lastPathComponent)
        }
        var coordinationError: NSError?
        var moveError: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: source, options: .forMoving,
            writingItemAt: destination, options: .forReplacing,
            error: &coordinationError
        ) { coordinatedSource, coordinatedDestination in
            // `LocalFileSystem.moveItem` re-checks (lstat) that nothing exists at the destination
            // and `FileManager.moveItem` itself refuses to replace: coordination never enables overwriting.
            do { try base.moveItem(at: coordinatedSource, to: coordinatedDestination) } catch { moveError = error }
        }
        if let moveError { throw moveError }
        if let coordinationError { throw FileSystemError.failed(coordinationError.localizedDescription) }
    }
}

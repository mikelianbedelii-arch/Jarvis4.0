import Foundation
@testable import JarvisCore

/// A real temporary directory tree (tests never mock the file system).
final class Sandbox: @unchecked Sendable {
    let root: URL
    let fs = LocalFileSystem()
    private let base: URL

    init() {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("jarvis-tests-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("root", isDirectory: true)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Tests only: remove the whole sandbox.
    func cleanup() { try? FileManager.default.removeItem(at: base) }

    /// A location *next to* the root (outside it) for containment tests.
    var outside: URL { base.appendingPathComponent("outside", isDirectory: true) }

    @discardableResult
    func write(_ relative: String, _ content: String = "x", age: TimeInterval = 3600) -> URL {
        let url = root.appendingPathComponent(relative)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(content.utf8).write(to: url)
        try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    func mkdir(_ relative: String) {
        try! FileManager.default.createDirectory(at: root.appendingPathComponent(relative), withIntermediateDirectories: true)
    }

    func symlink(_ relative: String, to destination: URL) {
        let url = root.appendingPathComponent(relative)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! FileManager.default.createSymbolicLink(at: url, withDestinationURL: destination)
    }

    func exists(_ relative: String) -> Bool {
        fs.kind(of: root.appendingPathComponent(relative)) != .missing
    }

    func read(_ relative: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }

    /// Sorted `path = content` lines for every regular file, plus `path/` for every directory.
    func snapshot() -> [String] {
        var lines: [String] = []
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        let rootPath = root.resolvingSymlinksInPath().path
        for case let url as URL in e {
            let path = url.resolvingSymlinksInPath().path
            let rel = String(path.dropFirst(rootPath.count + 1))
            var isDir: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue { lines.append(rel + "/") }
            else { lines.append(rel + " = " + ((try? String(contentsOf: url, encoding: .utf8)) ?? "?")) }
        }
        return lines.sorted()
    }
}

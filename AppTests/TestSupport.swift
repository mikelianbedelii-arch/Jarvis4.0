import Foundation

/// A real temporary directory tree for tests (test code removes only its own temp directory).
struct TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jarvis-apptests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    @discardableResult
    func makeDirectory(_ relative: String) throws -> URL {
        let directory = url.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Writes a file whose modification date is `age` seconds in the past (the scanner skips very recent files).
    @discardableResult
    func write(_ relative: String, _ contents: String = "content", age: TimeInterval = 3_600) throws -> URL {
        let file = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: file.path)
        return file
    }

    func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(relative).path)
    }

    func contents(_ relative: String) throws -> String {
        try String(contentsOf: url.appendingPathComponent(relative), encoding: .utf8)
    }

    /// Names (relative paths) of every regular file below `relative`, sorted.
    func files(under relative: String = "") -> [String] {
        let root = relative.isEmpty ? url : url.appendingPathComponent(relative)
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var result: [String] = []
        let rootPath = root.resolvingSymlinksInPath().path
        for case let item as URL in enumerator {
            if (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                result.append(String(item.resolvingSymlinksInPath().path.dropFirst(rootPath.count + 1)))
            }
        }
        return result.sorted()
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

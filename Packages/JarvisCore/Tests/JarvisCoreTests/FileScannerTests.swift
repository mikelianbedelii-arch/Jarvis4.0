import Foundation
import Testing
@testable import JarvisCore

@Suite("FileScanner")
struct FileScannerTests {
    private func scan(_ box: Sandbox, _ options: ScanOptions = ScanOptions(minimumAge: 0)) async throws -> ScanResult {
        try await FileScanner(fileSystem: box.fs).scan(root: box.root, options: options)
    }

    @Test("discovers files recursively with sizes and sorted paths")
    func recursive() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        box.write("b.txt", "12345"); box.write("a.txt"); box.write("deep/er/c.pdf", "xx")
        let result = try await scan(box)
        #expect(result.entries.map(\.path.string) == ["a.txt", "b.txt", "deep/er/c.pdf"])
        #expect(result.entries.first { $0.name == "b.txt" }?.size == 5)
        #expect(result.directories.map(\.string) == ["deep", "deep/er"])
    }

    @Test("skips hidden files and iCloud placeholders, and counts them")
    func hidden() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        box.write("visible.txt"); box.write(".DS_Store"); box.write(".Report.pdf.icloud")
        let result = try await scan(box)
        #expect(result.entries.map(\.name) == ["visible.txt"])
        #expect(result.skipCounts[.hidden] == 1)
        #expect(result.skipCounts[.cloudPlaceholder] == 1)
    }

    @Test("never follows symlinks, including ones that point outside the root")
    func symlinks() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: box.outside.appendingPathComponent("secret.txt"))
        box.write("real.txt")
        box.symlink("escape", to: box.outside)
        box.symlink("filelink.txt", to: box.outside.appendingPathComponent("secret.txt"))
        let result = try await scan(box)
        #expect(result.entries.map(\.name) == ["real.txt"])
        #expect(result.skipCounts[.symlink] == 2)
    }

    @Test("treats packages as opaque")
    func packages() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        box.write("Thing.app/Contents/Info.plist"); box.write("Doc.pages/index.xml"); box.write("ok.txt")
        let result = try await scan(box)
        #expect(result.entries.map(\.name) == ["ok.txt"])
        #expect(result.skipCounts[.package] == 2)
    }

    @Test("skips files modified within the minimum age")
    func tooRecent() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        box.write("old.txt", age: 3600); box.write("fresh.txt", age: 5)
        let result = try await scan(box, ScanOptions(minimumAge: 120))
        #expect(result.entries.map(\.name) == ["old.txt"])
        #expect(result.skipCounts[.tooRecent] == 1)
    }

    @Test("respects depth and entry limits and reports truncation")
    func limits() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        box.write("top.txt"); box.write("l1/l2/l3/deep.txt")
        let shallow = try await scan(box, ScanOptions(maxDepth: 2, minimumAge: 0))
        #expect(shallow.entries.map(\.name) == ["top.txt"])
        #expect(shallow.skipCounts[.tooDeep] == 1)

        for i in 0..<10 { box.write("many/f\(i).txt") }
        let capped = try await scan(box, ScanOptions(maxEntries: 3, minimumAge: 0))
        #expect(capped.entries.count == 3)
        #expect(capped.truncated)
    }

    @Test("records an unreadable subdirectory and keeps going")
    func unreadable() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        box.write("ok.txt"); box.write("locked/inner.txt")
        let locked = box.root.appendingPathComponent("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let result = try await scan(box)
        #expect(result.entries.map(\.name).contains("ok.txt"))
        // Running as root (cloud sandbox) can still read it; elsewhere it must be recorded, not fatal.
        #expect(result.entries.count == 2 || result.skipCounts[.unreadable] == 1)
    }

    @Test("is cancellable")
    func cancellation() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        for i in 0..<50 { box.write("d\(i)/f.txt") }
        let task = Task { try await FileScanner(fileSystem: box.fs).scan(root: box.root, options: ScanOptions(minimumAge: 0)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("an empty root yields an empty result")
    func empty() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        let result = try await scan(box)
        #expect(result.entries.isEmpty && result.directories.isEmpty && !result.truncated)
    }
}

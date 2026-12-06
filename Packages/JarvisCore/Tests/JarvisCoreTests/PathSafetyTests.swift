import Foundation
import Testing
@testable import JarvisCore

@Suite("SafeRelativePath")
struct SafeRelativePathTests {
    @Test("accepts ordinary relative paths", arguments: [
        "a", "Documents/Invoices", "My Folder/sub folder/file.pdf", "Ünïcode/日本語.txt", "a.b.c",
    ])
    func accepts(_ raw: String) throws {
        let path = try SafeRelativePath(raw)
        #expect(path.string == raw)
    }

    @Test("rejects traversal, absolute, empty and dot components", arguments: [
        "", "/", "/etc/passwd", "../x", "a/../b", "a/..", "./a", "a/./b", "a//b", "a/", "..", ".",
    ])
    func rejects(_ raw: String) {
        #expect(throws: PathError.self) { try SafeRelativePath(raw) }
    }

    @Test("rejects NUL and control characters")
    func rejectsControl() {
        #expect(throws: PathError.self) { try SafeRelativePath("a\u{0}b") }
        #expect(throws: PathError.self) { try SafeRelativePath("a\nb") }
        #expect(throws: PathError.self) { try SafeRelativePath("a\u{7}") }
    }

    @Test("rejects over-long components and excessive depth")
    func rejectsLong() {
        let long = String(repeating: "a", count: 256)
        #expect(throws: PathError.self) { try SafeRelativePath(long) }
        let deep = Array(repeating: "d", count: SafeRelativePath.maxDepth + 1).joined(separator: "/")
        #expect(throws: PathError.self) { try SafeRelativePath(deep) }
    }

    @Test("accepts a 255-byte component but not 256 bytes of multibyte text")
    func byteLimit() throws {
        _ = try SafeRelativePath(String(repeating: "a", count: 255))
        let multibyte = String(repeating: "日", count: 86) // 258 bytes
        #expect(throws: PathError.self) { try SafeRelativePath(multibyte) }
    }

    @Test("parent, last component and appending")
    func structure() throws {
        let path = try SafeRelativePath("a/b/c.txt")
        #expect(path.lastComponent == "c.txt")
        #expect(path.parent?.string == "a/b")
        #expect(try SafeRelativePath("solo").parent == nil)
        #expect(try path.appending("d").string == "a/b/c.txt/d")
        #expect(throws: PathError.self) { try path.appending("../x") }
        #expect(throws: PathError.self) { try path.appending("x/y") }
    }

    @Test("prefix check is component-wise, not string-wise")
    func prefix() throws {
        let folder = try SafeRelativePath("Docs")
        #expect(try SafeRelativePath("Docs/a.txt").hasPrefix(folder))
        #expect(try SafeRelativePath("Docs").hasPrefix(folder))
        #expect(try !SafeRelativePath("Docs2/a.txt").hasPrefix(folder))
    }

    @Test("round-trips through Codable and rejects tampered JSON")
    func codable() throws {
        let path = try SafeRelativePath("a/b")
        let data = try JSONEncoder().encode(path)
        #expect(try JSONDecoder().decode(SafeRelativePath.self, from: data) == path)
        let evil = Data(#""../../etc/passwd""#.utf8)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(SafeRelativePath.self, from: evil) }
    }

    @Test("resolves under a root URL")
    func resolve() throws {
        let root = URL(fileURLWithPath: "/tmp/root", isDirectory: true)
        let url = try SafeRelativePath("a/b.txt").resolved(in: root)
        #expect(url.path == "/tmp/root/a/b.txt")
    }
}

@Suite("NameSanitizer")
struct NameSanitizerTests {
    @Test("replaces separators and strips illegal characters")
    func illegal() {
        #expect(NameSanitizer.sanitizeComponent("a/b\\c:d") == "a-b-c-d")
        #expect(NameSanitizer.sanitizeComponent("what?*\"<>|now") == "whatnow")
    }

    @Test("collapses whitespace, trims dots and spaces, blocks hidden names")
    func trimming() {
        #expect(NameSanitizer.sanitizeComponent("  hello    world  ") == "hello world")
        #expect(NameSanitizer.sanitizeComponent("...secret") == "secret")
        #expect(NameSanitizer.sanitizeComponent("name...") == "name")
    }

    @Test("returns nil when nothing usable remains", arguments: ["", "   ", "...", "///", "?*", "\u{0}\u{1}"])
    func empty(_ raw: String) {
        // "///" becomes "---" which is a usable (if ugly) name; everything else is nil.
        let result = NameSanitizer.sanitizeComponent(raw)
        if raw == "///" { #expect(result == "---") } else { #expect(result == nil) }
    }

    @Test("neutralises traversal text so the result is always a valid component")
    func traversal() throws {
        for raw in ["..", "../..", "../../etc/passwd", "a/../../b"] {
            if let cleaned = NameSanitizer.sanitizeComponent(raw) {
                _ = try SafeRelativePath(cleaned)
            }
        }
    }

    @Test("truncates on character boundaries within the byte budget")
    func truncation() throws {
        let long = String(repeating: "日本語", count: 100)
        let cleaned = try #require(NameSanitizer.sanitizeComponent(long, maxBytes: 50))
        #expect(cleaned.utf8.count <= 50)
        #expect(cleaned.unicodeScalars.allSatisfy { $0 == "日" || $0 == "本" || $0 == "語" })
    }

    @Test("file names keep a sanitized extension and respect the total budget")
    func fileNames() {
        #expect(NameSanitizer.sanitizeFileName(base: "Quarterly: Report", ext: "pdf") == "Quarterly- Report.pdf")
        #expect(NameSanitizer.sanitizeFileName(base: "x", ext: "tar.gz") == "x.tar.gz")
        let long = NameSanitizer.sanitizeFileName(base: String(repeating: "a", count: 400), ext: "pdf")
        #expect(long?.utf8.count ?? 999 <= 120)
        #expect(long?.hasSuffix(".pdf") == true)
        #expect(NameSanitizer.sanitizeFileName(base: "???", ext: "pdf") == nil)
        #expect(NameSanitizer.sanitizeFileName(base: "doc", ext: "p/d f") == "doc.pdf")
    }

    @Test("folder labels: up to three sanitized levels")
    func folderLabels() {
        #expect(NameSanitizer.sanitizeFolderLabel("Invoices")?.string == "Invoices")
        #expect(NameSanitizer.sanitizeFolderLabel("Taxes/2025/Receipts")?.string == "Taxes/2025/Receipts")
        #expect(NameSanitizer.sanitizeFolderLabel("a/b/c/d/e")?.components.count == 3)
        #expect(NameSanitizer.sanitizeFolderLabel("../../etc")?.string == "etc")
        #expect(NameSanitizer.sanitizeFolderLabel("/") == nil)
        #expect(NameSanitizer.sanitizeFolderLabel("") == nil)
    }
}

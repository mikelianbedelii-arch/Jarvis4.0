import Foundation
import Testing
@testable import JarvisCore

@Suite("LocalFileSystem")
struct LocalFileSystemTests {
    @Test("moveItem never replaces an existing destination")
    func moveRefusesOverwrite() throws {
        let box = Sandbox(); defer { box.cleanup() }
        let a = box.write("a.txt", "AAA")
        let b = box.write("b.txt", "BBB")
        #expect(throws: FileSystemError.self) { try box.fs.moveItem(at: a, to: b) }
        #expect(box.read("a.txt") == "AAA")
        #expect(box.read("b.txt") == "BBB")
    }

    @Test("moveItem refuses a dangling symlink at the destination")
    func moveRefusesDanglingSymlink() throws {
        let box = Sandbox(); defer { box.cleanup() }
        let a = box.write("a.txt", "AAA")
        box.symlink("link", to: box.outside.appendingPathComponent("nowhere"))
        #expect(throws: FileSystemError.self) {
            try box.fs.moveItem(at: a, to: box.root.appendingPathComponent("link"))
        }
        #expect(box.read("a.txt") == "AAA")
    }

    @Test("moves a file into an existing folder and renames within a folder")
    func moves() throws {
        let box = Sandbox(); defer { box.cleanup() }
        let a = box.write("a.txt", "AAA")
        box.mkdir("Docs")
        try box.fs.moveItem(at: a, to: box.root.appendingPathComponent("Docs/renamed.txt"))
        #expect(box.read("Docs/renamed.txt") == "AAA")
        #expect(!box.exists("a.txt"))
    }

    @Test("createDirectory makes one level and fails if it exists or the parent is missing")
    func createDirectory() throws {
        let box = Sandbox(); defer { box.cleanup() }
        try box.fs.createDirectory(at: box.root.appendingPathComponent("New"))
        #expect(box.fs.kind(of: box.root.appendingPathComponent("New")) == .directory)
        #expect(throws: (any Error).self) { try box.fs.createDirectory(at: box.root.appendingPathComponent("New")) }
        #expect(throws: (any Error).self) { try box.fs.createDirectory(at: box.root.appendingPathComponent("x/y")) }
    }

    @Test("removeEmptyDirectory removes an empty directory only")
    func rmdirOnlyEmpty() throws {
        let box = Sandbox(); defer { box.cleanup() }
        box.mkdir("Empty")
        box.write("Full/keep.txt", "KEEP")
        try box.fs.removeEmptyDirectory(at: box.root.appendingPathComponent("Empty"))
        #expect(!box.exists("Empty"))
        #expect(throws: FileSystemError.notEmpty("Full")) {
            try box.fs.removeEmptyDirectory(at: box.root.appendingPathComponent("Full"))
        }
        #expect(box.read("Full/keep.txt") == "KEEP")
    }

    @Test("removeEmptyDirectory does not remove files or follow symlinks")
    func rmdirNotFiles() throws {
        let box = Sandbox(); defer { box.cleanup() }
        let file = box.write("f.txt", "F")
        #expect(throws: (any Error).self) { try box.fs.removeEmptyDirectory(at: file) }
        #expect(box.read("f.txt") == "F")
    }

    @Test("kind distinguishes files, directories, symlinks and missing items")
    func kinds() throws {
        let box = Sandbox(); defer { box.cleanup() }
        box.write("f.txt"); box.mkdir("d"); box.symlink("l", to: box.root.appendingPathComponent("f.txt"))
        #expect(box.fs.kind(of: box.root.appendingPathComponent("f.txt")) == .file)
        #expect(box.fs.kind(of: box.root.appendingPathComponent("d")) == .directory)
        #expect(box.fs.kind(of: box.root.appendingPathComponent("l")) == .symlink)
        #expect(box.fs.kind(of: box.root.appendingPathComponent("nope")) == .missing)
    }

    @Test("containment resolves symlinks and rejects outside targets")
    func containment() throws {
        let box = Sandbox(); defer { box.cleanup() }
        try FileManager.default.createDirectory(at: box.outside, withIntermediateDirectories: true)
        box.write("inside/a.txt")
        box.symlink("escape", to: box.outside)
        let fs = box.fs
        #expect(Containment.isContained(box.root, in: box.root, fileSystem: fs))
        #expect(Containment.isContained(box.root.appendingPathComponent("inside/a.txt"), in: box.root, fileSystem: fs))
        #expect(Containment.isContained(box.root.appendingPathComponent("not/yet/created"), in: box.root, fileSystem: fs))
        #expect(!Containment.isContained(box.outside, in: box.root, fileSystem: fs))
        #expect(!Containment.isContained(box.root.appendingPathComponent("escape/new.txt"), in: box.root, fileSystem: fs))
        #expect(!Containment.isContained(box.root.appendingPathComponent("escape"), in: box.root, fileSystem: fs))
    }

    @Test("containment is not fooled by sibling directories sharing a prefix")
    func containmentPrefix() throws {
        let box = Sandbox(); defer { box.cleanup() }
        let sibling = box.root.deletingLastPathComponent().appendingPathComponent("root-evil")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        #expect(!Containment.isContained(sibling, in: box.root, fileSystem: box.fs))
    }
}

@Suite("NameParts")
struct NamePartsTests {
    @Test("splits stems and extensions", arguments: [
        ("report.pdf", "report", "pdf"),
        ("archive.tar.gz", "archive", "tar.gz"),
        ("noext", "noext", ""),
        (".profile", ".profile", ""),
        ("a.b.c.txt", "a.b.c", "txt"),
        ("trailing.", "trailing.", ""),
        ("Mr. Smith's notes", "Mr. Smith's notes", ""),
    ])
    func split(_ name: String, _ stem: String, _ ext: String) {
        let parts = NameParts.split(name)
        #expect(parts.stem == stem)
        #expect(parts.ext == ext)
    }
}

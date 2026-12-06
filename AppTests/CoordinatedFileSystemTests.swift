import Foundation
import JarvisCore
import Testing
@testable import JARVIS

@Suite("CoordinatedFileSystem")
struct CoordinatedFileSystemTests {
    @Test func movesAFile() throws {
        let dir = try TempDir(); defer { dir.remove() }
        try dir.write("a.txt", "alpha")
        try dir.makeDirectory("Sub")
        try CoordinatedFileSystem().moveItem(at: dir.url.appendingPathComponent("a.txt"),
                                             to: dir.url.appendingPathComponent("Sub/a.txt"))
        #expect(!dir.exists("a.txt"))
        #expect(try dir.contents("Sub/a.txt") == "alpha")
    }

    @Test func refusesToOverwriteAnExistingDestination() throws {
        let dir = try TempDir(); defer { dir.remove() }
        try dir.write("a.txt", "alpha")
        try dir.write("b.txt", "beta")
        #expect(throws: FileSystemError.self) {
            try CoordinatedFileSystem().moveItem(at: dir.url.appendingPathComponent("a.txt"),
                                                 to: dir.url.appendingPathComponent("b.txt"))
        }
        #expect(try dir.contents("a.txt") == "alpha")
        #expect(try dir.contents("b.txt") == "beta")
    }

    @Test func removeEmptyDirectoryRefusesANonEmptyOne() throws {
        let dir = try TempDir(); defer { dir.remove() }
        try dir.write("Full/file.txt")
        #expect(throws: FileSystemError.self) {
            try CoordinatedFileSystem().removeEmptyDirectory(at: dir.url.appendingPathComponent("Full"))
        }
        #expect(dir.exists("Full/file.txt"))
    }
}

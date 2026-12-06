import Foundation
import Testing
@testable import JARVIS

@Suite("BookmarkStore")
struct BookmarkStoreTests {
    @Test func addPersistListAndRemoveNeverTouchesTheFolder() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let folderURL = try dir.makeDirectory("Docs")
        try dir.write("Docs/keep.txt")
        let storeFile = dir.url.appendingPathComponent("data/folders.json")

        let store = BookmarkStore(fileURL: storeFile)
        let added = try await store.add(pickedURL: folderURL)
        #expect(added.displayName == "Docs")

        // A fresh instance (as after an app relaunch) sees the same authorization.
        let reloaded = BookmarkStore(fileURL: storeFile)
        let list = try await reloaded.list()
        #expect(list.map(\.id) == [added.id])

        let accessedPath = try await reloaded.withAccess(to: added.id) { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        #expect(accessedPath == folderURL.standardizedFileURL.resolvingSymlinksInPath().path)

        try await reloaded.remove(id: added.id)
        let afterRemove = try await reloaded.list()
        #expect(afterRemove.isEmpty)
        #expect(dir.exists("Docs/keep.txt"))
    }

    @Test func addingTheSameFolderTwiceReturnsTheExistingEntry() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let folderURL = try dir.makeDirectory("Docs")
        let store = BookmarkStore(fileURL: dir.url.appendingPathComponent("data/folders.json"))
        let first = try await store.add(pickedURL: folderURL)
        let second = try await store.add(pickedURL: folderURL)
        #expect(first.id == second.id)
        let list = try await store.list()
        #expect(list.count == 1)
    }

    @Test func aFileIsNotAFolder() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let file = try dir.write("note.txt")
        let store = BookmarkStore(fileURL: dir.url.appendingPathComponent("data/folders.json"))
        await #expect(throws: BookmarkError.notAFolder) { try await store.add(pickedURL: file) }
    }

    @Test func aFolderContainingJarvisOwnDataIsRefused() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let appData = try dir.makeDirectory("AppData")
        let store = BookmarkStore(fileURL: appData.appendingPathComponent("folders.json"), protectedDirectories: [appData])
        // The parent of the app's data would let JARVIS move its own journal.
        await #expect(throws: BookmarkError.overlapsAppData) { try await store.add(pickedURL: dir.url) }
        // A sibling that does not contain the data is fine.
        let sibling = try dir.makeDirectory("Sibling")
        let added = try await store.add(pickedURL: sibling)
        #expect(added.displayName == "Sibling")
    }

    @Test func aFolderThatDisappearsIsReportedUnavailableButKept() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let folderURL = try dir.makeDirectory("Temporary")
        let store = BookmarkStore(fileURL: dir.url.appendingPathComponent("data/folders.json"))
        let added = try await store.add(pickedURL: folderURL)
        try FileManager.default.removeItem(at: folderURL)   // the *test* simulates the user removing it

        let availability = try await store.availability(of: added.id)
        if case .available = availability { Issue.record("a missing folder must not be reported as available") }
        let list = try await store.list()
        #expect(list.map(\.id) == [added.id])               // entry is kept, never silently dropped
        await #expect(throws: BookmarkError.self) { try await store.withAccess(to: added.id) { _ in 0 } }
    }

    @Test func anUnreadableStoreIsKeptAsideNotOverwritten() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let storeFile = dir.url.appendingPathComponent("data/folders.json")
        try FileManager.default.createDirectory(at: storeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: storeFile)

        let store = BookmarkStore(fileURL: storeFile)
        let list = try await store.list()
        #expect(list.isEmpty)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: storeFile.deletingLastPathComponent().path)
        #expect(leftovers.contains { $0.hasPrefix("folders.unreadable-") })
    }
}

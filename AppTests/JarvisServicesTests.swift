import Foundation
import JarvisCore
import Testing
@testable import JARVIS

/// End-to-end through the same entry point Siri, Shortcuts and the UI use, on real temp directories:
/// bookmark → scan → plan → coordinated moves → journal → undo.
@Suite("JarvisServices")
struct JarvisServicesTests {
    private func makeServices(in dir: TempDir, settings: OrganizeSettings = OrganizeSettings()) -> JarvisServices {
        let data = dir.url.appendingPathComponent("AppData")
        return JarvisServices(
            bookmarks: BookmarkStore(fileURL: data.appendingPathComponent("folders.json"), protectedDirectories: [data]),
            journal: OperationJournal(fileURL: data.appendingPathComponent("journal.jsonl")),
            proposer: RulesProposer(),
            settings: { settings })
    }

    @Test func spokenOrganizeThenUndoRoundTrip() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let inbox = try dir.makeDirectory("Inbox")
        try dir.write("Inbox/report.pdf", "pdf")
        try dir.write("Inbox/song.mp3", "mp3")
        try dir.write("Inbox/IMG_0001.jpg", "jpg")
        let services = makeServices(in: dir)
        try await services.bookmarks.add(pickedURL: inbox)

        let utterance = "Hey JARVIS, please organize my inbox folder"
        let organize = await services.perform(CommandParser.parse(utterance), utterance: utterance)
        #expect(organize.kind == .success, "\(organize.message)")

        let after = dir.files(under: "Inbox")
        #expect(after.contains("Documents/report.pdf"))
        #expect(after.contains("Audio/song.mp3"))
        #expect(after.contains { $0.hasPrefix("Images/Photo ") && $0.hasSuffix(".jpg") })   // generic name replaced
        #expect(after.allSatisfy { $0.contains("/") })                                       // nothing left loose
        #expect(after.count == 3)                                                             // nothing lost

        let undo = await services.perform(.undoLast, utterance: "undo")
        #expect(undo.kind == .success, "\(undo.message)")
        #expect(dir.files(under: "Inbox") == ["IMG_0001.jpg", "report.pdf", "song.mp3"])
        #expect(!dir.exists("Inbox/Documents") && !dir.exists("Inbox/Audio") && !dir.exists("Inbox/Images"))
        #expect(try dir.contents("Inbox/report.pdf") == "pdf")
    }

    @Test func journalSurvivesRelaunchSoUndoStillWorks() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let inbox = try dir.makeDirectory("Inbox")
        try dir.write("Inbox/report.pdf", "pdf")
        let first = makeServices(in: dir)
        try await first.bookmarks.add(pickedURL: inbox)
        _ = await first.perform(.organize(.all), utterance: "organize everything")
        #expect(dir.exists("Inbox/Documents/report.pdf"))

        let relaunched = makeServices(in: dir)       // new actors, same files on disk
        let undo = await relaunched.perform(.undoLast, utterance: "undo")
        #expect(undo.kind == .success, "\(undo.message)")
        #expect(dir.exists("Inbox/report.pdf"))
    }

    @Test func nothingIsEverDeletedOrOverwritten() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let inbox = try dir.makeDirectory("Inbox")
        try dir.write("Inbox/a.pdf", "A")
        try dir.write("Inbox/Documents/a.pdf", "ALREADY THERE")   // same name at the destination
        try dir.write("Inbox/b.pdf", "B")
        let services = makeServices(in: dir, settings: OrganizeSettings(onlyLooseFiles: false))
        try await services.bookmarks.add(pickedURL: inbox)

        _ = await services.perform(.organize(.all), utterance: "organize everything")
        let contents = dir.files(under: "Inbox").map { (try? dir.contents("Inbox/" + $0)) ?? "?" }.sorted()
        #expect(contents == ["A", "ALREADY THERE", "B"])
    }

    @Test func destructiveRequestsAreRefusedAndTouchNothing() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let inbox = try dir.makeDirectory("Inbox")
        try dir.write("Inbox/a.pdf")
        let services = makeServices(in: dir)
        try await services.bookmarks.add(pickedURL: inbox)

        let utterance = "delete everything in my inbox"
        let result = await services.perform(CommandParser.parse(utterance), utterance: utterance)
        #expect(result.kind == .refusal)
        #expect(dir.files(under: "Inbox") == ["a.pdf"])
    }

    @Test func unknownFolderNameListsWhatIsAvailable() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let inbox = try dir.makeDirectory("Inbox")
        let services = makeServices(in: dir)
        try await services.bookmarks.add(pickedURL: inbox)

        let result = await services.perform(.organize(.named("holiday photos")), utterance: "organize holiday photos")
        #expect(result.kind == .warning)
        #expect(result.message.contains("Inbox"))
    }

    @Test func withoutAuthorizedFoldersJarvisSendsTheUserToTheFoldersTab() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let result = await makeServices(in: dir).perform(.organize(.all), utterance: "organize everything")
        #expect(result.destination == .folders)
    }

    @Test func undoWithNothingToUndoSaysSo() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let result = await makeServices(in: dir).perform(.undoLast, utterance: "undo")
        #expect(result.kind == .warning)
        #expect(result.message == ServiceError.nothingToUndo.localizedDescription)
    }

    @Test func removedFolderCannotBeUndoneButNothingIsTouched() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let inbox = try dir.makeDirectory("Inbox")
        try dir.write("Inbox/report.pdf")
        let services = makeServices(in: dir)
        let folder = try await services.bookmarks.add(pickedURL: inbox)
        _ = await services.perform(.organize(.all), utterance: "organize everything")
        try await services.bookmarks.remove(id: folder.id)

        let result = await services.perform(.undoLast, utterance: "undo")
        #expect(result.kind == .warning)
        #expect(dir.exists("Inbox/Documents/report.pdf"))
    }

    @Test func interruptedBatchIsReconciledOnNextLaunch() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        let inbox = try dir.makeDirectory("Inbox")
        try dir.makeDirectory("Inbox/Documents")
        try dir.write("Inbox/Documents/report.pdf", "pdf")           // the move happened…
        let services = makeServices(in: dir)
        let folder = try await services.bookmarks.add(pickedURL: inbox)

        // …but the process died before the journal recorded it: a planned op and no `finish` line.
        let journal = services.journal
        try await journal.load()
        let batch = try await journal.beginBatch(rootID: folder.id, rootName: "Inbox", command: "organize")
        try await journal.record(OperationRecord(
            batchID: batch.id, kind: .move, source: try SafeRelativePath("report.pdf"),
            destination: try SafeRelativePath("Documents/report.pdf"), status: .planned))

        let relaunched = makeServices(in: dir)
        let notice = try await relaunched.prepare()
        #expect(notice != nil)
        let unfinished = await relaunched.journal.unfinishedBatches()
        #expect(unfinished.isEmpty)
        let operations = await relaunched.journal.operations(in: batch.id)
        #expect(operations.first?.status == .applied)

        let undo = await relaunched.perform(.undoLast, utterance: "undo")
        #expect(undo.kind == .success, "\(undo.message)")
        #expect(dir.exists("Inbox/report.pdf"))
    }
}

@Suite("OrganizeSettings")
struct OrganizeSettingsTests {
    @Test func defaultsAndOverrides() throws {
        let suiteName = "jarvis-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(OrganizeSettings.current(defaults) == OrganizeSettings())
        defaults.set(true, forKey: OrganizeSettings.onlyLooseFilesKey)
        defaults.set(false, forKey: OrganizeSettings.prefixDocumentDateKey)
        let settings = OrganizeSettings.current(defaults)
        #expect(settings.onlyLooseFiles)
        #expect(!settings.prefixDocumentDate)
        #expect(settings.planOptions.onlyLooseFiles)
        #expect(!settings.planOptions.prefixDocumentDate)
    }
}

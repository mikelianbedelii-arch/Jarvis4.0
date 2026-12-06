import Foundation
import Testing
@testable import JarvisCore

@Suite("CommandParser")
struct CommandParserTests {
    @Test("organize commands, with and without a folder", arguments: [
        ("organize my downloads", JarvisCommand.organize(.named("downloads"))),
        ("Organise my downloads folder.", .organize(.named("downloads"))),
        ("hey jarvis can you please organize my downloads folder", .organize(.named("downloads"))),
        ("Jarvis, tidy up everything", .organize(.all)),
        ("organize everything", .organize(.all)),
        ("organize all my folders", .organize(.all)),
        ("organize my files", .organize(.all)),
        ("clean up", .organize(.all)),
        ("put my files in order", .organize(.all)),
        ("sort the files in my taxes folder", .organize(.named("taxes"))),
        ("rename the files in documents", .organize(.named("documents"))),
        ("sort my photos", .organize(.named("photos"))),
        ("could you clean up my desktop for me", .organize(.named("desktop"))),
        ("categorize the files on my external drive", .organize(.named("external drive"))),
    ])
    func organize(_ text: String, _ expected: JarvisCommand) {
        #expect(CommandParser.parse(text) == expected)
    }

    @Test("undo phrases", arguments: [
        "undo", "Undo that", "jarvis undo the last thing", "revert that", "roll back the changes",
        "put them back", "put it back where it was", "take that back", "restore my files", "reverse that",
    ])
    func undo(_ text: String) {
        #expect(CommandParser.parse(text) == .undoLast)
    }

    @Test("history, folder list and help", arguments: [
        ("what did you just do", JarvisCommand.showHistory),
        ("what have you done", .showHistory),
        ("show me the history", .showHistory),
        ("show recent changes", .showHistory),
        ("what folders can you access", .listFolders),
        ("list my folders", .listFolders),
        ("which folders do you have", .listFolders),
        ("help", .help),
        ("what can you do", .help),
    ])
    func info(_ text: String, _ expected: JarvisCommand) {
        #expect(CommandParser.parse(text) == expected)
    }

    @Test("anything that sounds like deleting is refused, never mapped to an action", arguments: [
        "delete my downloads", "erase everything", "remove all duplicates", "trash the old files", "get rid of my screenshots",
        "throw away everything in documents", "wipe my desktop", "organize and delete the rest", "undo the delete",
        "destroy these files", "please delete",
    ])
    func destructive(_ text: String) {
        #expect(CommandParser.parse(text) == .refuseDestructive)
    }

    @Test("unrecognised or empty speech is unknown and keeps the raw text", arguments: ["", "   ", "what's the weather", "play some music", "blah blah"])
    func unknown(_ text: String) {
        guard case .unknown(let raw) = CommandParser.parse(text) else { Issue.record("expected .unknown for \(text)"); return }
        #expect(raw == text)
    }

    @Test("punctuation, casing and extra spaces do not matter")
    func normalisation() {
        #expect(CommandParser.parse("   ORGANIZE,   my   DOWNLOADS!!! ") == .organize(.named("downloads")))
    }
}

@Suite("FolderMatcher")
struct FolderMatcherTests {
    private let downloads = FolderCandidate(id: UUID(), displayName: "Downloads")
    private let documents = FolderCandidate(id: UUID(), displayName: "Documents")
    private let taxes = FolderCandidate(id: UUID(), displayName: "Taxes 2025")
    private let work = FolderCandidate(id: UUID(), displayName: "Work Documents")

    @Test("exact, plural and case-insensitive matches")
    func exact() {
        let all = [downloads, documents, taxes]
        #expect(FolderMatcher.match("downloads", among: all) == .match(downloads.id))
        #expect(FolderMatcher.match("DOWNLOAD", among: all) == .match(downloads.id))
        #expect(FolderMatcher.match("taxes", among: all) == .match(taxes.id))
    }

    @Test("a more specific name wins over a partial one")
    func specificity() {
        #expect(FolderMatcher.match("documents", among: [documents, work]) == .match(documents.id))
        #expect(FolderMatcher.match("work documents", among: [documents, work]) == .match(work.id))
    }

    @Test("a partial that fits several folders is ambiguous")
    func ambiguous() {
        let a = FolderCandidate(id: UUID(), displayName: "Work Documents")
        let b = FolderCandidate(id: UUID(), displayName: "Home Documents")
        #expect(FolderMatcher.match("documents", among: [a, b]) == .ambiguous([a.id, b.id]))
    }

    @Test("tolerates small speech-recognition misspellings of long words")
    func fuzzy() {
        #expect(FolderMatcher.match("downloads", among: [FolderCandidate(id: downloads.id, displayName: "Downlaods")]) == .match(downloads.id))
        #expect(FolderMatcher.match("documnts", among: [documents, downloads]) == .match(documents.id))
    }

    @Test("no match for unrelated names or an empty list")
    func none() {
        #expect(FolderMatcher.match("pictures", among: [downloads, documents]) == .none)
        #expect(FolderMatcher.match("downloads", among: []) == .none)
        #expect(FolderMatcher.match("", among: [downloads]) == .none)
    }
}

@Suite("SpokenSummary")
struct SpokenSummaryTests {
    private func report(moved: Int, renamed: Int, folders: Int, failures: Int = 0, cancelled: Bool = false,
                        opsPlanned: Int? = nil, skippedByScan: Int = 0) -> OrganizeReport {
        let batch = BatchRecord(id: UUID(), rootID: UUID(), rootName: "Downloads", command: "c", started: Date(), finished: nil, undone: nil)
        var scan = ScanResult(); if skippedByScan > 0 { scan.skipCounts[.hidden] = skippedByScan }
        var outcome = ExecutionOutcome(batch: batch)
        outcome.moved = moved; outcome.renamed = renamed; outcome.createdFolders = folders; outcome.cancelled = cancelled
        outcome.failures = (0..<failures).map { OperationFailure(path: "f\($0)", message: "x") }
        let ops = (0..<(opsPlanned ?? (moved + folders))).map { _ in
            PlannedOperation(kind: .move, source: try! SafeRelativePath("a"), destination: try! SafeRelativePath("b"), rationale: "")
        }
        return OrganizeReport(scan: scan, plan: OrganizationPlan(operations: ops, unchangedCount: 0, skipped: []), outcome: outcome)
    }

    @Test("pluralises correctly")
    func plurals() {
        #expect(SpokenSummary.count(1, "file") == "1 file")
        #expect(SpokenSummary.count(2, "file") == "2 files")
        #expect(SpokenSummary.count(0, "folder") == "0 folders")
    }

    @Test("says nothing to do when everything is already organised")
    func nothingToDo() {
        let text = SpokenSummary.organize(report(moved: 0, renamed: 0, folders: 0, opsPlanned: 0), folderName: "Downloads")
        #expect(text == "Everything in Downloads is already organized.")
    }

    @Test("reports moved, renamed, new folders, failures and how to undo — without file names")
    func full() {
        let text = SpokenSummary.organize(report(moved: 42, renamed: 7, folders: 3, failures: 2), folderName: "Downloads")
        #expect(text.contains("42 files"))
        #expect(text.contains("7 renamed"))
        #expect(text.contains("3 new folders"))
        #expect(text.contains("2 files could not be moved"))
        #expect(text.localizedCaseInsensitiveContains("undo"))
    }

    @Test("a stopped run says so honestly")
    func cancelled() {
        let text = SpokenSummary.organize(report(moved: 5, renamed: 0, folders: 1, cancelled: true, opsPlanned: 30), folderName: "Downloads")
        #expect(text.contains("Stopped"))
        #expect(text.contains("5 files"))
    }

    @Test("undo summaries mention restored files, renamed restores and skipped items")
    func undo() {
        var outcome = UndoOutcome()
        outcome.restored = 10; outcome.removedFolders = 2
        outcome.restoredUnderNewName = [RestoredUnderNewName(original: "a", restoredAs: "a (2)")]
        outcome.skipped = [UndoSkip(path: "x", reason: "gone")]
        let text = SpokenSummary.undo(outcome)
        #expect(text.contains("10 files"))
        #expect(text.contains("1 had to be restored under a new name"))
        #expect(text.contains("1 item was left as it is"))
    }
}

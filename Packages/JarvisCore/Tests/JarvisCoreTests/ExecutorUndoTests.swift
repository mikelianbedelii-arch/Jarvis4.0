import Foundation
import Testing
@testable import JarvisCore

/// Harness: real temp tree + real journal file.
private struct Rig {
    let box = Sandbox()
    let journal: OperationJournal
    let rootID = UUID()

    init() {
        journal = OperationJournal(fileURL: box.root.deletingLastPathComponent().appendingPathComponent("journal.jsonl"))
    }

    var service: OrganizerService { OrganizerService(fileSystem: box.fs, journal: journal) }
    var undo: UndoEngine { UndoEngine(fileSystem: box.fs, journal: journal) }

    func organize(command: String = "organize", options: PlanOptions = PlanOptions(timeZone: .gmt)) async throws -> OrganizeReport {
        try await service.organize(root: box.root, rootID: rootID, rootName: "Test", command: command,
                                   proposer: RulesProposer(timeZone: .gmt), planOptions: options,
                                   scanOptions: ScanOptions(minimumAge: 0))
    }
}

@Suite("Executor and undo")
struct ExecutorUndoTests {
    @Test("organize then undo restores the exact original tree")
    func roundTrip() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.write("report.pdf", "PDF"); rig.box.write("song.mp3", "MP3"); rig.box.write("IMG_0001.jpg", "JPG")
        rig.box.write("Projects/notes.txt", "NOTES"); rig.box.write("x.zip", "ZIP")
        let before = rig.box.snapshot()

        let report = try await rig.organize()
        #expect(report.outcome.moved == 5)
        #expect(report.outcome.failures.isEmpty)
        #expect(rig.box.snapshot() != before)
        #expect(rig.box.read("Audio/song.mp3") == "MP3")

        let undone = try await rig.undo.undo(batchID: report.outcome.batch.id, root: rig.box.root, rootID: rig.rootID)
        #expect(undone.skipped.isEmpty)
        #expect(rig.box.snapshot() == before)
    }

    @Test("running organize twice yields zero operations the second time")
    func idempotent() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        for i in 0..<12 { rig.box.write("doc\(i).pdf"); rig.box.write("pic\(i).png"); rig.box.write("IMG_\(i).jpg") }
        _ = try await rig.organize()
        let second = try await rig.organize()
        #expect(second.plan.operations.isEmpty)
        #expect(second.outcome.moved == 0)
    }

    @Test("a destination that appears after planning is never overwritten")
    func lateCollision() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.write("a.pdf", "NEW")
        let scan = try await FileScanner(fileSystem: rig.box.fs).scan(root: rig.box.root, options: ScanOptions(minimumAge: 0))
        let plan = PlanBuilder.build(entries: scan.entries, existingDirectories: scan.directories, proposals: [:], options: PlanOptions(timeZone: .gmt))
        // Between planning and executing, someone creates the destination.
        rig.box.write("Documents/a.pdf", "PRECIOUS")
        let outcome = try await OrganizerExecutor(fileSystem: rig.box.fs, journal: rig.journal)
            .execute(plan, root: rig.box.root, rootID: rig.rootID, rootName: "T", command: "c")
        #expect(rig.box.read("Documents/a.pdf") == "PRECIOUS")
        #expect(rig.box.read("Documents/a (2).pdf") == "NEW")
        #expect(outcome.moved == 1)
        let ops = await rig.journal.operations(in: outcome.batch.id).filter { $0.kind == .move }
        #expect(ops.first?.destination.string == "Documents/a (2).pdf")
    }

    @Test("file contents are preserved: nothing is lost across organize with many name collisions")
    func contentPreserved() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        for i in 0..<30 { rig.box.write("dir\(i % 5)/report.pdf", "content-\(i)") }
        for i in 0..<10 { rig.box.write("Report.PDF.\(i).pdf", "other-\(i)") }
        func contents() -> [String] {
            rig.box.snapshot().compactMap { $0.contains(" = ") ? String($0.split(separator: "=", maxSplits: 1)[1]) : nil }.sorted()
        }
        let before = contents()
        let report = try await rig.organize()
        #expect(report.outcome.failures.isEmpty)
        #expect(contents() == before)
        _ = try await rig.undo.undo(batchID: report.outcome.batch.id, root: rig.box.root, rootID: rig.rootID)
        #expect(contents() == before)
    }

    @Test("undo restores under a free name when the original name has been taken meanwhile")
    func undoNameTaken() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.write("a.pdf", "ORIGINAL")
        let report = try await rig.organize()
        rig.box.write("a.pdf", "NEWCOMER")
        let undone = try await rig.undo.undo(batchID: report.outcome.batch.id, root: rig.box.root, rootID: rig.rootID)
        #expect(rig.box.read("a.pdf") == "NEWCOMER")
        #expect(rig.box.read("a (2).pdf") == "ORIGINAL")
        #expect(undone.restoredUnderNewName.count == 1)
    }

    @Test("undo skips a file the user has since moved away, without error or data loss")
    func undoFileGone() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.write("a.pdf", "A"); rig.box.write("b.pdf", "B")
        let report = try await rig.organize()
        try FileManager.default.removeItem(at: rig.box.root.appendingPathComponent("Documents/a.pdf")) // the *user* acts
        let undone = try await rig.undo.undo(batchID: report.outcome.batch.id, root: rig.box.root, rootID: rig.rootID)
        #expect(undone.skipped.count == 1)
        #expect(rig.box.read("b.pdf") == "B")
        #expect(await rig.journal.latestUndoableBatch() == nil)
    }

    @Test("undo removes only empty folders it created and leaves folders that gained files")
    func undoFolders() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.write("a.pdf", "A"); rig.box.write("s.mp3", "S")
        let report = try await rig.organize()
        rig.box.write("Audio/user-added.mp3", "USER")
        let undone = try await rig.undo.undo(batchID: report.outcome.batch.id, root: rig.box.root, rootID: rig.rootID)
        #expect(!rig.box.exists("Documents"))
        #expect(rig.box.exists("Audio"))
        #expect(rig.box.read("Audio/user-added.mp3") == "USER")
        #expect(rig.box.read("s.mp3") == "S")
        #expect(undone.removedFolders == 1)
        #expect(undone.skipped.count == 1)
    }

    @Test("undo never removes a pre-existing folder")
    func undoKeepsPreexisting() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.mkdir("Documents"); rig.box.write("a.pdf", "A")
        let report = try await rig.organize()
        _ = try await rig.undo.undo(batchID: report.outcome.batch.id, root: rig.box.root, rootID: rig.rootID)
        #expect(rig.box.exists("Documents"))
        #expect(rig.box.read("a.pdf") == "A")
    }

    @Test("a second undo of the same batch is rejected")
    func doubleUndo() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.write("a.pdf", "A")
        let report = try await rig.organize()
        _ = try await rig.undo.undo(batchID: report.outcome.batch.id, root: rig.box.root, rootID: rig.rootID)
        await #expect(throws: UndoError.alreadyUndone) {
            try await rig.undo.undo(batchID: report.outcome.batch.id, root: rig.box.root, rootID: rig.rootID)
        }
    }

    @Test("undo refuses a root that does not own the batch")
    func rootMismatch() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.write("a.pdf", "A")
        let report = try await rig.organize()
        await #expect(throws: UndoError.rootMismatch) {
            try await rig.undo.undo(batchID: report.outcome.batch.id, root: rig.box.root, rootID: UUID())
        }
    }

    @Test("one vanished file is recorded as a failure and the rest still move")
    func partialFailure() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.write("a.pdf", "A"); rig.box.write("b.pdf", "B"); rig.box.write("c.pdf", "C")
        let scan = try await FileScanner(fileSystem: rig.box.fs).scan(root: rig.box.root, options: ScanOptions(minimumAge: 0))
        let plan = PlanBuilder.build(entries: scan.entries, existingDirectories: scan.directories, proposals: [:], options: PlanOptions(timeZone: .gmt))
        try FileManager.default.removeItem(at: rig.box.root.appendingPathComponent("b.pdf"))
        let outcome = try await OrganizerExecutor(fileSystem: rig.box.fs, journal: rig.journal)
            .execute(plan, root: rig.box.root, rootID: rig.rootID, rootName: "T", command: "c")
        #expect(outcome.moved == 2)
        #expect(outcome.failures.count == 1)
        #expect(rig.box.read("Documents/a.pdf") == "A" && rig.box.read("Documents/c.pdf") == "C")
        // The journal records attempted actions only; the vanished file failed a pre-check, so nothing was
        // attempted for it. Its failure is reported through `outcome.failures` (asserted above).
        let statuses = await rig.journal.operations(in: outcome.batch.id).filter { $0.kind == .move }.map(\.status)
        #expect(statuses == [.applied, .applied])
        #expect(outcome.failures.first?.path == "b.pdf")
    }

    @Test("a plan that tries to leave the root through a symlink is refused and nothing lands outside")
    func containmentEnforced() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        try FileManager.default.createDirectory(at: rig.box.outside, withIntermediateDirectories: true)
        rig.box.write("a.pdf", "A")
        rig.box.symlink("escape", to: rig.box.outside)
        let evil = OrganizationPlan(operations: [
            PlannedOperation(kind: .move, source: try SafeRelativePath("a.pdf"), destination: try SafeRelativePath("escape/a.pdf"), rationale: "evil"),
        ], unchangedCount: 0, skipped: [])
        let outcome = try await OrganizerExecutor(fileSystem: rig.box.fs, journal: rig.journal)
            .execute(evil, root: rig.box.root, rootID: rig.rootID, rootName: "T", command: "c")
        #expect(outcome.moved == 0 && outcome.failures.count == 1)
        #expect(rig.box.read("a.pdf") == "A")
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.box.outside.path).isEmpty)
    }

    @Test("a crafted plan cannot pull a file in from outside the root through a symlinked folder")
    func sourceThroughSymlinkedAncestor() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        try FileManager.default.createDirectory(at: rig.box.outside, withIntermediateDirectories: true)
        try Data("OUTSIDE".utf8).write(to: rig.box.outside.appendingPathComponent("secret.txt"))
        rig.box.symlink("linkdir", to: rig.box.outside)
        rig.box.mkdir("Documents")
        let evil = OrganizationPlan(operations: [
            PlannedOperation(kind: .move, source: try SafeRelativePath("linkdir/secret.txt"),
                             destination: try SafeRelativePath("Documents/secret.txt"), rationale: "evil"),
        ], unchangedCount: 0, skipped: [])
        let outcome = try await OrganizerExecutor(fileSystem: rig.box.fs, journal: rig.journal)
            .execute(evil, root: rig.box.root, rootID: rig.rootID, rootName: "T", command: "c")
        #expect(outcome.moved == 0 && outcome.failures.count == 1)
        #expect(FileManager.default.fileExists(atPath: rig.box.outside.appendingPathComponent("secret.txt").path))
        #expect(!rig.box.exists("Documents/secret.txt"))
    }

    @Test("a source that has become a symlink is not moved")
    func symlinkSource() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        try FileManager.default.createDirectory(at: rig.box.outside, withIntermediateDirectories: true)
        try Data("S".utf8).write(to: rig.box.outside.appendingPathComponent("secret.txt"))
        rig.box.symlink("a.pdf", to: rig.box.outside.appendingPathComponent("secret.txt"))
        rig.box.mkdir("Documents")
        let plan = OrganizationPlan(operations: [
            PlannedOperation(kind: .move, source: try SafeRelativePath("a.pdf"), destination: try SafeRelativePath("Documents/a.pdf"), rationale: ""),
        ], unchangedCount: 0, skipped: [])
        let outcome = try await OrganizerExecutor(fileSystem: rig.box.fs, journal: rig.journal)
            .execute(plan, root: rig.box.root, rootID: rig.rootID, rootName: "T", command: "c")
        #expect(outcome.moved == 0 && outcome.failures.count == 1)
        #expect(rig.box.fs.kind(of: rig.box.root.appendingPathComponent("a.pdf")) == .symlink)
    }

    @Test("cancellation stops between operations; what was done is journaled and undoable")
    func cancellation() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        for i in 0..<40 { rig.box.write("f\(i).pdf", "C\(i)") }
        let before = rig.box.snapshot()
        let scan = try await FileScanner(fileSystem: rig.box.fs).scan(root: rig.box.root, options: ScanOptions(minimumAge: 0))
        let plan = PlanBuilder.build(entries: scan.entries, existingDirectories: scan.directories, proposals: [:], options: PlanOptions(timeZone: .gmt))
        let executor = OrganizerExecutor(fileSystem: rig.box.fs, journal: rig.journal)
        let task = Task {
            try await executor.execute(plan, root: rig.box.root, rootID: rig.rootID, rootName: "T", command: "c") { done, _ in
                if done >= 5 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let outcome = try await task.value
        #expect(outcome.cancelled)
        #expect(outcome.moved < 40)
        let batch = try #require(await rig.journal.batch(outcome.batch.id))
        #expect(batch.finished != nil)
        _ = try await rig.undo.undo(batchID: outcome.batch.id, root: rig.box.root, rootID: rig.rootID)
        #expect(rig.box.snapshot() == before)
    }

    @Test("reconcile: move happened but the 'applied' line was lost → marked applied")
    func reconcileApplied() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.write("a.pdf", "A"); rig.box.mkdir("Documents")
        let batch = try await rig.journal.beginBatch(rootID: rig.rootID, rootName: "T", command: "c")
        let op = OperationRecord(batchID: batch.id, kind: .move, source: try SafeRelativePath("a.pdf"),
                                 destination: try SafeRelativePath("Documents/a.pdf"), status: .planned)
        try await rig.journal.record(op)
        try FileManager.default.moveItem(at: rig.box.root.appendingPathComponent("a.pdf"),
                                         to: rig.box.root.appendingPathComponent("Documents/a.pdf")) // crash right after the move
        let outcome = try await JournalReconciler(fileSystem: rig.box.fs, journal: rig.journal)
            .reconcile { _ in rig.box.root }
        #expect(outcome.markedApplied == 1 && outcome.markedFailed == 0)
        #expect(await rig.journal.operations(in: batch.id).first?.status == .applied)
        #expect(await rig.journal.unfinishedBatches().isEmpty)
        #expect(await rig.journal.latestUndoableBatch()?.id == batch.id)
    }

    @Test("reconcile: crash before the move → marked failed, nothing touched")
    func reconcileFailed() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        rig.box.write("a.pdf", "A"); rig.box.mkdir("Documents")
        let batch = try await rig.journal.beginBatch(rootID: rig.rootID, rootName: "T", command: "c")
        try await rig.journal.record(OperationRecord(batchID: batch.id, kind: .move, source: try SafeRelativePath("a.pdf"),
                                                     destination: try SafeRelativePath("Documents/a.pdf"), status: .planned))
        let outcome = try await JournalReconciler(fileSystem: rig.box.fs, journal: rig.journal).reconcile { _ in rig.box.root }
        #expect(outcome.markedFailed == 1)
        #expect(rig.box.read("a.pdf") == "A")
    }

    @Test("reconcile leaves a batch alone when its root cannot be resolved")
    func reconcileUnknownRoot() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        let batch = try await rig.journal.beginBatch(rootID: rig.rootID, rootName: "T", command: "c")
        let outcome = try await JournalReconciler(fileSystem: rig.box.fs, journal: rig.journal).reconcile { _ in nil }
        #expect(outcome.unresolvedBatches == 1)
        #expect(await rig.journal.unfinishedBatches().map(\.id) == [batch.id])
    }

    @Test("an empty root reports nothing to do")
    func emptyRoot() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        let report = try await rig.organize()
        #expect(report.plan.isEmpty && report.outcome.moved == 0)
    }

    @Test("handles several hundred files quickly")
    func scale() async throws {
        let rig = Rig(); defer { rig.box.cleanup() }
        for i in 0..<400 { rig.box.write("batch/file\(i).\(["pdf", "png", "mp3", "txt"][i % 4])", "c\(i)") }
        let start = Date()
        let report = try await rig.organize()
        #expect(report.outcome.moved == 400)
        #expect(Date().timeIntervalSince(start) < 20)
    }
}

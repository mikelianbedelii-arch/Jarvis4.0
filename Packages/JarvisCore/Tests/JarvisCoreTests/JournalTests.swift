import Foundation
import Testing
@testable import JarvisCore

@Suite("OperationJournal")
struct JournalTests {
    private func journalURL(_ box: Sandbox) -> URL {
        box.root.deletingLastPathComponent().appendingPathComponent("journal-\(UUID().uuidString).jsonl")
    }

    private func move(_ batch: UUID, _ from: String, _ to: String, _ status: OperationStatus = .applied, id: UUID = UUID()) throws -> OperationRecord {
        OperationRecord(id: id, batchID: batch, kind: .move, source: try SafeRelativePath(from),
                        destination: try SafeRelativePath(to), status: status, note: nil, date: Date())
    }

    @Test("round-trips batches and operations through a new instance")
    func roundTrip() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        let url = journalURL(box)
        let journal = OperationJournal(fileURL: url)
        let rootID = UUID()
        let batch = try await journal.beginBatch(rootID: rootID, rootName: "Downloads", command: "organize my downloads")
        try await journal.record(try move(batch.id, "a.pdf", "Documents/a.pdf"))
        try await journal.finishBatch(batch.id)

        let reloaded = OperationJournal(fileURL: url)
        try await reloaded.load()
        let batches = await reloaded.batches()
        #expect(batches.count == 1)
        #expect(batches[0].rootID == rootID && batches[0].rootName == "Downloads")
        #expect(batches[0].command == "organize my downloads")
        #expect(batches[0].finished != nil && batches[0].undone == nil)
        let ops = await reloaded.operations(in: batch.id)
        #expect(ops.map(\.destination.string) == ["Documents/a.pdf"])
    }

    @Test("the latest state of an operation wins and order of first appearance is kept")
    func latestStateWins() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        let journal = OperationJournal(fileURL: journalURL(box))
        let batch = try await journal.beginBatch(rootID: UUID(), rootName: "R", command: "c")
        let firstID = UUID(), secondID = UUID()
        try await journal.record(try move(batch.id, "1", "A/1", .planned, id: firstID))
        try await journal.record(try move(batch.id, "2", "A/2", .planned, id: secondID))
        try await journal.record(try move(batch.id, "1", "A/1", .applied, id: firstID))
        let ops = await journal.operations(in: batch.id)
        #expect(ops.map(\.id) == [firstID, secondID])
        #expect(ops.map(\.status) == [.applied, .planned])
    }

    @Test("a truncated last line is ignored and appending afterwards still works")
    func truncatedTail() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        let url = journalURL(box)
        let journal = OperationJournal(fileURL: url)
        let batch = try await journal.beginBatch(rootID: UUID(), rootName: "R", command: "c")
        try await journal.record(try move(batch.id, "a", "B/a"))
        // Simulate a crash mid-write: append half a JSON object with no newline.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"v":1,"t":"op","op":{"id":"#.utf8))
        try handle.close()

        let recovered = OperationJournal(fileURL: url)
        try await recovered.load()
        #expect(await recovered.corruptLineCount == 1)
        #expect(await recovered.operations(in: batch.id).count == 1)
        try await recovered.record(try move(batch.id, "b", "B/b"))

        let again = OperationJournal(fileURL: url)
        try await again.load()
        #expect(await again.operations(in: batch.id).map(\.destination.string) == ["B/a", "B/b"])
    }

    @Test("a tampered path in the journal is rejected instead of trusted")
    func tamperedPath() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        let url = journalURL(box)
        let journal = OperationJournal(fileURL: url)
        let batch = try await journal.beginBatch(rootID: UUID(), rootName: "R", command: "c")
        try await journal.record(try move(batch.id, "good", "G/good"))
        var text = try String(contentsOf: url, encoding: .utf8)
        try #require(text.contains("G/good"), "precondition: the journal text must contain the path we tamper with")
        text = text.replacingOccurrences(of: "G/good", with: "../../etc/passwd")
        try text.write(to: url, atomically: true, encoding: .utf8)

        let reloaded = OperationJournal(fileURL: url)
        try await reloaded.load()
        #expect(await reloaded.corruptLineCount == 1)
        #expect(await reloaded.operations(in: batch.id).isEmpty)
    }

    @Test("latestUndoableBatch skips undone and empty batches")
    func undoable() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        let journal = OperationJournal(fileURL: journalURL(box))
        let first = try await journal.beginBatch(rootID: UUID(), rootName: "R", command: "first")
        try await journal.record(try move(first.id, "a", "X/a"))
        try await journal.finishBatch(first.id)
        let second = try await journal.beginBatch(rootID: UUID(), rootName: "R", command: "second")
        try await journal.record(try move(second.id, "b", "X/b"))
        try await journal.finishBatch(second.id)
        let emptyBatch = try await journal.beginBatch(rootID: UUID(), rootName: "R", command: "nothing to do")
        try await journal.finishBatch(emptyBatch.id)

        #expect(await journal.latestUndoableBatch()?.id == second.id)
        try await journal.markBatchUndone(second.id)
        #expect(await journal.latestUndoableBatch()?.id == first.id)
        try await journal.markBatchUndone(first.id)
        #expect(await journal.latestUndoableBatch() == nil)
    }

    @Test("lists unfinished batches (crash evidence)")
    func unfinished() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        let journal = OperationJournal(fileURL: journalURL(box))
        let done = try await journal.beginBatch(rootID: UUID(), rootName: "R", command: "done")
        try await journal.finishBatch(done.id)
        let open = try await journal.beginBatch(rootID: UUID(), rootName: "R", command: "open")
        #expect(await journal.unfinishedBatches().map(\.id) == [open.id])
    }

    @Test("batches are listed newest first")
    func ordering() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        let journal = OperationJournal(fileURL: journalURL(box))
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let a = try await journal.beginBatch(rootID: UUID(), rootName: "R", command: "a", now: t0)
        let b = try await journal.beginBatch(rootID: UUID(), rootName: "R", command: "b", now: t0.addingTimeInterval(10))
        #expect(await journal.batches().map(\.id) == [b.id, a.id])
    }

    @Test("loading a missing file is an empty journal, not an error")
    func missingFile() async throws {
        let box = Sandbox(); defer { box.cleanup() }
        let journal = OperationJournal(fileURL: journalURL(box))
        try await journal.load()
        #expect(await journal.batches().isEmpty)
    }
}

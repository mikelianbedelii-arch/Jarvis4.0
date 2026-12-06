import Foundation

public enum UndoError: Error, Equatable, Sendable {
    case unknownBatch
    case alreadyUndone
    case rootMismatch
}

public struct UndoSkip: Sendable, Equatable {
    public let path: String
    public let reason: String
}

public struct RestoredUnderNewName: Sendable, Equatable {
    public let original: String
    public let restoredAs: String
}

public struct UndoOutcome: Sendable {
    public var restored = 0
    public var restoredUnderNewName: [RestoredUnderNewName] = []
    public var removedFolders = 0
    public var skipped: [UndoSkip] = []
    public var failures: [OperationFailure] = []
}

/// Reverses one batch, newest operation first. Like the executor it can only move files and
/// remove *empty directories this batch created*; it never overwrites and never deletes files.
public struct UndoEngine: Sendable {
    private let fileSystem: any FileSystem
    private let journal: OperationJournal

    public init(fileSystem: any FileSystem, journal: OperationJournal) {
        self.fileSystem = fileSystem
        self.journal = journal
    }

    public func undo(batchID: UUID, root: URL, rootID: UUID) async throws -> UndoOutcome {
        guard let batch = await journal.batch(batchID) else { throw UndoError.unknownBatch }
        guard batch.undone == nil else { throw UndoError.alreadyUndone }
        guard batch.rootID == rootID else { throw UndoError.rootMismatch }

        var outcome = UndoOutcome()
        let applied = await journal.operations(in: batchID).filter { $0.status == .applied }
        for var op in applied.reversed() {
            switch op.kind {
            case .move: try await undoMove(&op, root: root, outcome: &outcome)
            case .createFolder: try await undoFolder(&op, root: root, outcome: &outcome)
            }
            try await journal.record(op)
        }
        let stillApplied = await journal.operations(in: batchID).contains { $0.status == .applied }
        if !stillApplied { try await journal.markBatchUndone(batchID) }
        return outcome
    }

    private func undoMove(_ op: inout OperationRecord, root: URL, outcome: inout UndoOutcome) async throws {
        guard let source = op.source else { return }
        func skip(_ reason: String) {
            op.status = .undoSkipped; op.note = reason
            outcome.skipped.append(UndoSkip(path: op.destination.string, reason: reason))
        }
        let current = op.destination.resolved(in: root)
        guard Containment.isContained(current, in: root, fileSystem: fileSystem) else { return skip("Outside the authorized folder") }
        guard fileSystem.kind(of: current) == .file else { return skip("The file is no longer at its new location") }

        let parentURL = source.parent?.resolved(in: root) ?? root
        guard Containment.isContained(parentURL, in: root, fileSystem: fileSystem) else { return skip("Original folder is outside the authorized folder") }
        guard ensureDirectory(parentURL, root: root) else { return skip("The original folder cannot be recreated") }

        var target = source
        var targetURL = source.resolved(in: root)
        if fileSystem.kind(of: targetURL) != .missing {
            let parts = NameParts.split(source.lastComponent)
            guard let free = NameSanitizer.uniqueFileName(stem: parts.stem, ext: parts.ext, isTaken: {
                fileSystem.kind(of: parentURL.appendingPathComponent($0)) != .missing
            }), let adjusted = try? source.replacingLastComponent(with: free) else {
                return skip("No free name at the original location")
            }
            target = adjusted
            targetURL = adjusted.resolved(in: root)
        }
        do {
            try fileSystem.moveItem(at: current, to: targetURL)
            op.status = .undone
            outcome.restored += 1
            if target != source {
                op.note = "Restored as \(target.lastComponent)"
                outcome.restoredUnderNewName.append(RestoredUnderNewName(original: source.string, restoredAs: target.string))
            }
        } catch {
            // Leave status `.applied`: the user can retry the undo later.
            outcome.failures.append(OperationFailure(path: op.destination.string, message: OrganizerExecutor.describe(error)))
        }
    }

    private func undoFolder(_ op: inout OperationRecord, root: URL, outcome: inout UndoOutcome) async throws {
        let url = op.destination.resolved(in: root)
        func skip(_ reason: String) {
            op.status = .undoSkipped; op.note = reason
            outcome.skipped.append(UndoSkip(path: op.destination.string, reason: reason))
        }
        guard Containment.isContained(url, in: root, fileSystem: fileSystem) else { return skip("Outside the authorized folder") }
        switch fileSystem.kind(of: url) {
        case .missing:
            op.status = .undone; op.note = "Folder was already gone"
        case .directory:
            do {
                guard try fileSystem.isDirectoryEmpty(at: url) else { return skip("Folder now contains other files; left in place") }
                try fileSystem.removeEmptyDirectory(at: url)
                op.status = .undone
                outcome.removedFolders += 1
            } catch FileSystemError.notEmpty {
                skip("Folder now contains other files; left in place")
            } catch {
                outcome.failures.append(OperationFailure(path: op.destination.string, message: OrganizerExecutor.describe(error)))
            }
        default:
            skip("No longer a folder")
        }
    }

    /// Recreates missing ancestors one level at a time (never removing or replacing anything).
    private func ensureDirectory(_ url: URL, root: URL) -> Bool {
        switch fileSystem.kind(of: url) {
        case .directory: return true
        case .missing:
            guard url.standardizedFileURL.path != root.standardizedFileURL.path,
                  ensureDirectory(url.deletingLastPathComponent(), root: root) else { return false }
            return (try? fileSystem.createDirectory(at: url)) != nil
        default: return false
        }
    }
}

public struct ReconcileOutcome: Sendable, Equatable {
    public var markedApplied = 0
    public var markedFailed = 0
    public var unresolvedBatches = 0
}

/// After a crash, `planned` operations without an outcome are resolved from what is actually on disk.
public struct JournalReconciler: Sendable {
    private let fileSystem: any FileSystem
    private let journal: OperationJournal

    public init(fileSystem: any FileSystem, journal: OperationJournal) {
        self.fileSystem = fileSystem
        self.journal = journal
    }

    public func reconcile(_ rootResolver: (UUID) -> URL?) async throws -> ReconcileOutcome {
        var outcome = ReconcileOutcome()
        for batch in await journal.unfinishedBatches() {
            guard let root = rootResolver(batch.rootID) else { outcome.unresolvedBatches += 1; continue }
            for var op in await journal.operations(in: batch.id) where op.status == .planned {
                let destination = fileSystem.kind(of: op.destination.resolved(in: root))
                switch op.kind {
                case .createFolder:
                    op.status = destination == .directory ? .applied : .failed
                    op.note = destination == .directory ? "Recovered after interruption" : "Interrupted before the folder was created"
                case .move:
                    let source = op.source.map { fileSystem.kind(of: $0.resolved(in: root)) } ?? .missing
                    switch (source, destination) {
                    case (.missing, .file): op.status = .applied; op.note = "Recovered after interruption"
                    case (.file, .missing): op.status = .failed; op.note = "Interrupted before the move"
                    case (.file, .file): op.status = .failed; op.note = "Ambiguous after interruption; nothing was changed"
                    default: op.status = .failed; op.note = "Changed outside JARVIS after interruption"
                    }
                }
                if op.status == .applied { outcome.markedApplied += 1 } else { outcome.markedFailed += 1 }
                try await journal.record(op)
            }
            try await journal.finishBatch(batch.id)
        }
        return outcome
    }
}

import Foundation

public struct OperationFailure: Sendable, Equatable {
    public let path: String
    public let message: String
}

public struct ExecutionOutcome: Sendable {
    public var batch: BatchRecord
    public var createdFolders = 0
    public var moved = 0
    public var renamed = 0
    public var failures: [OperationFailure] = []
    public var cancelled = false
}

/// Applies an `OrganizationPlan` to disk. The contract (see `file-organizer-safety`):
/// journal-before-act, containment on every path, never overwrite (collisions get a free
/// name), per-file failures never abort the batch, cancellation stops cleanly between operations.
public struct OrganizerExecutor: Sendable {
    private let fileSystem: any FileSystem
    private let journal: OperationJournal

    public init(fileSystem: any FileSystem, journal: OperationJournal) {
        self.fileSystem = fileSystem
        self.journal = journal
    }

    public func execute(_ plan: OrganizationPlan, root: URL, rootID: UUID, rootName: String, command: String,
                        progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> ExecutionOutcome {
        let batch = try await journal.beginBatch(rootID: rootID, rootName: rootName, command: command)
        var outcome = ExecutionOutcome(batch: batch)
        let total = plan.operations.count

        for (index, operation) in plan.operations.enumerated() {
            if Task.isCancelled { outcome.cancelled = true; break }
            switch operation.kind {
            case .createFolder:
                try await createFolder(operation, root: root, batch: batch.id, outcome: &outcome)
            case .move:
                try await move(operation, root: root, batch: batch.id, outcome: &outcome)
            }
            progress?(index + 1, total)
        }
        try await journal.finishBatch(batch.id)
        return outcome
    }

    // MARK: Steps

    private func createFolder(_ op: PlannedOperation, root: URL, batch: UUID, outcome: inout ExecutionOutcome) async throws {
        let url = op.destination.resolved(in: root)
        func fail(_ message: String) { outcome.failures.append(OperationFailure(path: op.destination.string, message: message)) }

        guard Containment.isContained(url, in: root, fileSystem: fileSystem) else { return fail("Outside the authorized folder") }
        switch fileSystem.kind(of: url) {
        case .directory: return                      // already there: not ours, never recorded, never removed on undo
        case .missing: break
        default: return fail("A file or link already uses this name")
        }
        guard fileSystem.kind(of: url.deletingLastPathComponent()) == .directory else { return fail("Parent folder is missing") }

        var record = OperationRecord(id: op.id, batchID: batch, kind: .createFolder, source: nil,
                                     destination: op.destination, status: .planned)
        try await journal.record(record)
        do {
            try fileSystem.createDirectory(at: url)
            record.status = .applied
            try await journal.record(record)
            outcome.createdFolders += 1
        } catch {
            record.status = .failed
            record.note = Self.describe(error)
            try await journal.record(record)
            fail(Self.describe(error))
        }
    }

    private func move(_ op: PlannedOperation, root: URL, batch: UUID, outcome: inout ExecutionOutcome) async throws {
        guard let source = op.source else { return }
        func fail(_ message: String) { outcome.failures.append(OperationFailure(path: source.string, message: message)) }

        let sourceURL = source.resolved(in: root)
        guard Containment.isContained(sourceURL, in: root, fileSystem: fileSystem) else { return fail("Outside the authorized folder") }
        guard fileSystem.kind(of: sourceURL) == .file else { return fail("The file is no longer there or is not a regular file") }

        var destination = op.destination
        let parentURL = destination.parent?.resolved(in: root) ?? root
        guard Containment.isContained(parentURL, in: root, fileSystem: fileSystem) else { return fail("Destination is outside the authorized folder") }
        guard fileSystem.kind(of: parentURL) == .directory else { return fail("Destination folder is missing") }

        var destinationURL = destination.resolved(in: root)
        if fileSystem.kind(of: destinationURL) != .missing {
            let parts = NameParts.split(destination.lastComponent)
            guard let free = NameSanitizer.uniqueFileName(stem: parts.stem, ext: parts.ext, isTaken: {
                fileSystem.kind(of: parentURL.appendingPathComponent($0)) != .missing
            }), let adjusted = try? destination.replacingLastComponent(with: free) else {
                return fail("No free name at the destination")
            }
            destination = adjusted
            destinationURL = destination.resolved(in: root)
        }
        guard Containment.isContained(destinationURL, in: root, fileSystem: fileSystem) else { return fail("Destination is outside the authorized folder") }

        var record = OperationRecord(id: op.id, batchID: batch, kind: .move, source: source,
                                     destination: destination, status: .planned)
        try await journal.record(record)                 // write-ahead
        do {
            try fileSystem.moveItem(at: sourceURL, to: destinationURL)
        } catch {
            record.status = .failed
            record.note = Self.describe(error)
            try await journal.record(record)
            return fail(Self.describe(error))
        }
        record.status = .applied
        try await journal.record(record)
        outcome.moved += 1
        if destination.lastComponent != source.lastComponent { outcome.renamed += 1 }
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case let e as FileSystemError:
            switch e {
            case .destinationExists: "Something already exists at the destination"
            case .notEmpty: "The folder is not empty"
            case .notFound: "Not found"
            case .failed(let message): message
            }
        default: error.localizedDescription
        }
    }
}

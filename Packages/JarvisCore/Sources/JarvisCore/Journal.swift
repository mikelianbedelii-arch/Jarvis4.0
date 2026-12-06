import Foundation

public enum OperationKind: String, Codable, Sendable {
    case createFolder
    case move
}

public enum OperationStatus: String, Codable, Sendable {
    /// Written *before* the file system is touched (write-ahead).
    case planned
    case applied
    case failed
    case undone
    /// Undo could not restore this operation (e.g. the user moved the file since). Final.
    case undoSkipped
}

/// One file-system operation. Paths are relative to the batch's authorized root, so the
/// journal stays valid even if the absolute location of the root changes between launches.
public struct OperationRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var batchID: UUID
    public var kind: OperationKind
    public var source: SafeRelativePath?
    public var destination: SafeRelativePath
    public var status: OperationStatus
    public var note: String?
    public var date: Date

    public init(id: UUID = UUID(), batchID: UUID, kind: OperationKind, source: SafeRelativePath?,
                destination: SafeRelativePath, status: OperationStatus, note: String? = nil, date: Date = Date()) {
        self.id = id
        self.batchID = batchID
        self.kind = kind
        self.source = source
        self.destination = destination
        self.status = status
        self.note = note
        self.date = date
    }
}

/// One user command = one batch = one undo step.
public struct BatchRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var rootID: UUID
    public var rootName: String
    public var command: String
    public var started: Date
    public var finished: Date?
    public var undone: Date?
}

/// Append-only JSON Lines journal. Format is versioned (`v`) and flat so it stays readable
/// and migratable. Every line is independent: a corrupt or truncated line is skipped and
/// counted, never fatal, and never discards earlier history.
public actor OperationJournal {
    private struct Line: Codable {
        var v = 1
        var t: String            // "batch" | "op" | "finish" | "undone"
        var batch: BatchRecord?
        var op: OperationRecord?
        var id: UUID?
        var date: Date?
    }

    public let fileURL: URL
    public private(set) var corruptLineCount = 0

    private var batchOrder: [UUID] = []
    private var batchByID: [UUID: BatchRecord] = [:]
    private var opOrder: [UUID: [UUID]] = [:]       // batch → op ids by first appearance
    private var opByID: [UUID: OperationRecord] = [:]
    private var needsLeadingNewline = false

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    // MARK: Loading

    public func load() throws {
        batchOrder = []; batchByID = [:]; opOrder = [:]; opByID = [:]; corruptLineCount = 0
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let data = try Data(contentsOf: fileURL)
        needsLeadingNewline = !data.isEmpty && data.last != UInt8(ascii: "\n")
        for slice in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
            guard let line = try? Self.decoder.decode(Line.self, from: Data(slice)), line.v == 1 else {
                corruptLineCount += 1
                continue
            }
            apply(line)
        }
    }

    private func apply(_ line: Line) {
        switch line.t {
        case "batch":
            if let batch = line.batch {
                if batchByID[batch.id] == nil { batchOrder.append(batch.id) }
                batchByID[batch.id] = batch
            }
        case "op":
            if let op = line.op {
                if opByID[op.id] == nil { opOrder[op.batchID, default: []].append(op.id) }
                opByID[op.id] = op
            }
        case "finish":
            if let id = line.id, var batch = batchByID[id] { batch.finished = line.date; batchByID[id] = batch }
        case "undone":
            if let id = line.id, var batch = batchByID[id] { batch.undone = line.date; batchByID[id] = batch }
        default:
            corruptLineCount += 1
        }
    }

    // MARK: Writing

    @discardableResult
    public func beginBatch(rootID: UUID, rootName: String, command: String, now: Date = Date()) throws -> BatchRecord {
        let batch = BatchRecord(id: UUID(), rootID: rootID, rootName: rootName, command: command,
                                started: now, finished: nil, undone: nil)
        let line = Line(t: "batch", batch: batch)
        try append(line, durable: true)
        apply(line)
        return batch
    }

    public func record(_ op: OperationRecord) throws {
        let line = Line(t: "op", op: op)
        try append(line, durable: false)
        apply(line)
    }

    public func finishBatch(_ id: UUID, now: Date = Date()) throws {
        let line = Line(t: "finish", id: id, date: now)
        try append(line, durable: true)
        apply(line)
    }

    public func markBatchUndone(_ id: UUID, now: Date = Date()) throws {
        let line = Line(t: "undone", id: id, date: now)
        try append(line, durable: true)
        apply(line)
    }

    private func append(_ line: Line, durable: Bool) throws {
        var data = Data()
        if needsLeadingNewline { data.append(UInt8(ascii: "\n")); needsLeadingNewline = false }
        data.append(try Self.encoder.encode(line))
        data.append(UInt8(ascii: "\n"))

        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: fileURL.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: fileURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        // A process kill cannot lose bytes already handed to the OS; fsync at batch
        // boundaries additionally survives power loss without paying for it per file.
        if durable { try handle.synchronize() }
    }

    // MARK: Queries

    /// Newest first.
    public func batches() -> [BatchRecord] {
        batchOrder.compactMap { batchByID[$0] }.sorted { $0.started > $1.started }
    }

    public func batch(_ id: UUID) -> BatchRecord? { batchByID[id] }

    public func operations(in batchID: UUID) -> [OperationRecord] {
        (opOrder[batchID] ?? []).compactMap { opByID[$0] }
    }

    public func latestUndoableBatch() -> BatchRecord? {
        batches().first { batch in
            batch.undone == nil && operations(in: batch.id).contains { $0.status == .applied }
        }
    }

    public func unfinishedBatches() -> [BatchRecord] {
        batches().filter { $0.finished == nil }
    }
}

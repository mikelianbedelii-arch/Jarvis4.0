import Foundation
import JarvisCore

/// User preferences that change what a plan contains. Read at the start of each command.
struct OrganizeSettings: Sendable, Equatable {
    static let onlyLooseFilesKey = "onlyLooseFiles"
    static let prefixDocumentDateKey = "prefixDocumentDate"
    static let speakResponsesKey = "speakResponses"

    var onlyLooseFiles = false
    var prefixDocumentDate = true
    var speakResponses = true

    static func current(_ defaults: UserDefaults = .standard) -> OrganizeSettings {
        var settings = OrganizeSettings()
        if defaults.object(forKey: onlyLooseFilesKey) != nil { settings.onlyLooseFiles = defaults.bool(forKey: onlyLooseFilesKey) }
        if defaults.object(forKey: prefixDocumentDateKey) != nil { settings.prefixDocumentDate = defaults.bool(forKey: prefixDocumentDateKey) }
        if defaults.object(forKey: speakResponsesKey) != nil { settings.speakResponses = defaults.bool(forKey: speakResponsesKey) }
        return settings
    }

    var planOptions: PlanOptions {
        PlanOptions(onlyLooseFiles: onlyLooseFiles, prefixDocumentDate: prefixDocumentDate)
    }
}

enum ServiceError: Error, Equatable, LocalizedError {
    case busy
    case nothingToUndo
    case folderNotAuthorized

    var errorDescription: String? {
        switch self {
        case .busy: "JARVIS is already working on something. Wait for it to finish or stop it first."
        case .nothingToUndo: "There is nothing to undo."
        case .folderNotAuthorized: "The folder for that change is no longer authorized. Add it again to undo."
        }
    }
}

/// A plan that was computed (and can be shown) but not yet applied.
struct PreparedOrganization: Sendable {
    let folder: AuthorizedFolder
    let command: String
    let scan: ScanResult
    let plan: OrganizationPlan
}

/// What the user sees and hears after a command.
struct CommandResult: Sendable, Equatable {
    enum Kind: Sendable, Equatable { case info, success, warning, refusal }
    var kind: Kind
    var message: String
    var destination: AppTab?
}

enum AppTab: Hashable, Sendable { case talk, folders, history, settings }

/// Allows one file-changing operation at a time (UI, Siri and Shortcuts share one process).
actor OperationGate {
    private var busy = false
    func acquire() -> Bool {
        if busy { return false }
        busy = true
        return true
    }
    func release() { busy = false }
}

/// Runs the (journal load + crash recovery) step exactly once, however many callers race
/// (the UI scene and a Siri intent can start at the same time).
actor PreparationState {
    private var task: Task<String?, Error>?

    func run(_ work: @escaping @Sendable () async throws -> String?) async throws -> String? {
        if let task { return try await task.value }
        let created = Task { try await work() }
        task = created
        do { return try await created.value } catch {
            task = nil
            throw error
        }
    }
}

/// Composition root for everything that touches the disk. UI, App Intents and tests all go through here.
struct JarvisServices: Sendable {
    let bookmarks: BookmarkStore
    let journal: OperationJournal
    let fileSystem: any FileSystem
    let proposer: any FileProposer
    let settings: @Sendable () -> OrganizeSettings
    private let gate = OperationGate()
    private let preparation = PreparationState()

    init(bookmarks: BookmarkStore, journal: OperationJournal, fileSystem: any FileSystem = CoordinatedFileSystem(),
         proposer: any FileProposer = OnDeviceProposer(),
         settings: @escaping @Sendable () -> OrganizeSettings = { OrganizeSettings.current() }) {
        self.bookmarks = bookmarks
        self.journal = journal
        self.fileSystem = fileSystem
        self.proposer = proposer
        self.settings = settings
    }

    static let shared = JarvisServices.live()

    static func live() -> JarvisServices {
        let directory = dataDirectory()
        return JarvisServices(
            bookmarks: BookmarkStore(fileURL: directory.appendingPathComponent("folders.json"), protectedDirectories: [directory]),
            journal: OperationJournal(fileURL: directory.appendingPathComponent("journal.jsonl"))
        )
    }

    static func dataDirectory() -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("JARVIS", isDirectory: true)
    }

    // MARK: Startup

    /// Loads the journal and resolves operations that a crash or kill left in flight.
    /// Returns a sentence to show the user when something was recovered.
    @discardableResult
    func prepare() async throws -> String? {
        try await preparation.run { try await performPreparation() }
    }

    private func performPreparation() async throws -> String? {
        try await journal.load()
        var recovered = 0
        var failed = 0
        for rootID in Set(await journal.unfinishedBatches().map(\.rootID)) {
            let outcome = try? await bookmarks.withAccess(to: rootID) { root in
                try await JournalReconciler(fileSystem: fileSystem, journal: journal).reconcile { $0 == rootID ? root : nil }
            }
            recovered += outcome?.markedApplied ?? 0
            failed += outcome?.markedFailed ?? 0
        }
        guard recovered + failed > 0 else { return nil }
        return "JARVIS was interrupted last time. It checked the folder and recorded \(recovered) finished and \(failed) unfinished operations. Nothing was lost or deleted."
    }

    // MARK: Organizing

    func prepareOrganization(folderID: UUID, command: String,
                             progress: (@Sendable (OrganizeProgress) -> Void)? = nil) async throws -> PreparedOrganization {
        try await prepare()
        guard let folder = try await bookmarks.list().first(where: { $0.id == folderID }) else { throw BookmarkError.unknownFolder }
        let options = settings().planOptions
        let (scan, plan) = try await bookmarks.withAccess(to: folderID) { root in
            try await OrganizerService(fileSystem: fileSystem, journal: journal)
                .makePlan(root: root, proposer: proposer, planOptions: options, progress: progress)
        }
        return PreparedOrganization(folder: folder, command: command, scan: scan, plan: plan)
    }

    func execute(_ prepared: PreparedOrganization,
                 progress: (@Sendable (OrganizeProgress) -> Void)? = nil) async throws -> OrganizeReport {
        try await prepare()
        return try await exclusive {
            let outcome = try await bookmarks.withAccess(to: prepared.folder.id) { root in
                try await OrganizerExecutor(fileSystem: fileSystem, journal: journal).execute(
                    prepared.plan, root: root, rootID: prepared.folder.id, rootName: prepared.folder.displayName,
                    command: prepared.command) { done, total in progress?(.moving(done: done, total: total)) }
            }
            return OrganizeReport(scan: prepared.scan, plan: prepared.plan, outcome: outcome)
        }
    }

    func organize(folderID: UUID, command: String,
                  progress: (@Sendable (OrganizeProgress) -> Void)? = nil) async throws -> (folder: AuthorizedFolder, report: OrganizeReport) {
        try await prepare()
        return try await exclusive {
            guard let folder = try await bookmarks.list().first(where: { $0.id == folderID }) else { throw BookmarkError.unknownFolder }
            let options = settings().planOptions
            let report = try await bookmarks.withAccess(to: folderID) { root in
                try await OrganizerService(fileSystem: fileSystem, journal: journal).organize(
                    root: root, rootID: folder.id, rootName: folder.displayName, command: command,
                    proposer: proposer, planOptions: options, progress: progress)
            }
            return (folder, report)
        }
    }

    // MARK: Undo

    @discardableResult
    func undo(batchID: UUID) async throws -> UndoOutcome {
        try await prepare()
        return try await exclusive {
            guard let batch = await journal.batch(batchID) else { throw UndoError.unknownBatch }
            guard (try? await bookmarks.list())?.contains(where: { $0.id == batch.rootID }) == true else {
                throw ServiceError.folderNotAuthorized
            }
            return try await bookmarks.withAccess(to: batch.rootID) { root in
                try await UndoEngine(fileSystem: fileSystem, journal: journal).undo(batchID: batchID, root: root, rootID: batch.rootID)
            }
        }
    }

    func undoLatest() async throws -> UndoOutcome {
        try await prepare()
        guard let batch = await journal.latestUndoableBatch() else { throw ServiceError.nothingToUndo }
        return try await undo(batchID: batch.id)
    }

    // MARK: Commands (voice, typed, Siri, Shortcuts)

    func perform(_ command: JarvisCommand, utterance: String,
                 progress: (@Sendable (OrganizeProgress) -> Void)? = nil) async -> CommandResult {
        do {
            try await prepare()
            switch command {
            case .organize(let target):
                return try await organize(target: target, utterance: utterance, progress: progress)
            case .undoLast:
                let outcome = try await undoLatest()
                return CommandResult(kind: outcome.restored > 0 ? .success : .warning, message: SpokenSummary.undo(outcome), destination: nil)
            case .showHistory:
                let batches = await journal.batches()
                guard let last = batches.first else {
                    return CommandResult(kind: .info, message: "I haven't changed anything yet.", destination: .history)
                }
                let count = batches.count
                return CommandResult(kind: .info,
                                     message: "I have made \(SpokenSummary.count(count, "change")) so far. The most recent was in \(last.rootName). The History tab has the details.",
                                     destination: .history)
            case .listFolders:
                let folders = try await bookmarks.list()
                guard !folders.isEmpty else {
                    return CommandResult(kind: .info, message: "You haven't authorized any folders yet. Open the Folders tab to add one.", destination: .folders)
                }
                let names = folders.map(\.displayName).joined(separator: ", ")
                return CommandResult(kind: .info, message: "I can organize: \(names).", destination: nil)
            case .help:
                return CommandResult(kind: .info, message: Self.helpText, destination: nil)
            case .refuseDestructive:
                return CommandResult(kind: .refusal,
                                     message: "I never delete files. I can organize them into folders, rename them, and undo any change I make.",
                                     destination: nil)
            case .unknown:
                return CommandResult(kind: .warning, message: "I didn't understand that. Try saying: organize my downloads, or: undo.", destination: nil)
            }
        } catch {
            return .failure(error)
        }
    }

    static let helpText = "You can say: organize my downloads. Organize everything. Undo. What did you do? Or: which folders can you see. I never delete anything, and every change can be undone."

    private func organize(target: FolderTarget, utterance: String,
                          progress: (@Sendable (OrganizeProgress) -> Void)?) async throws -> CommandResult {
        let folders = try await bookmarks.list()
        guard !folders.isEmpty else {
            return CommandResult(kind: .info, message: "You haven't authorized any folders yet. Open the Folders tab and add one first.", destination: .folders)
        }
        let chosen: [AuthorizedFolder]
        switch target {
        case .all:
            chosen = folders
        case .named(let hint):
            switch FolderMatcher.match(hint, among: folders.map { FolderCandidate(id: $0.id, displayName: $0.displayName) }) {
            case .match(let id):
                chosen = folders.filter { $0.id == id }
            case .ambiguous(let ids):
                let names = folders.filter { ids.contains($0.id) }.map(\.displayName).joined(separator: " or ")
                return CommandResult(kind: .warning, message: "I found more than one match: \(names). Please say which one.", destination: nil)
            case .none:
                let names = folders.map(\.displayName).joined(separator: ", ")
                return CommandResult(kind: .warning, message: "I couldn't find a folder called \(hint). I can organize: \(names).", destination: nil)
            }
        }

        let undoHint = " Say undo to reverse it."
        var sentences: [String] = []
        var worst = CommandResult.Kind.success
        for folder in chosen {
            do {
                let (_, report) = try await organize(folderID: folder.id, command: utterance, progress: progress)
                sentences.append(SpokenSummary.organize(report, folderName: folder.displayName))
                if !report.outcome.failures.isEmpty { worst = .warning }
                if report.outcome.cancelled { break }
            } catch let error as BookmarkError {
                sentences.append(error.spokenMessage)
                worst = .warning
            }
        }
        // One undo hint at the end instead of one per folder.
        let trimmed = sentences.map { $0.hasSuffix(undoHint) ? String($0.dropLast(undoHint.count)) : $0 }
        let anyUndoable = sentences.contains { $0.hasSuffix(undoHint) }
        let message = trimmed.joined(separator: " ") + (anyUndoable ? undoHint : "")
        return CommandResult(kind: worst, message: message, destination: nil)
    }

    private func exclusive<T>(_ body: () async throws -> T) async throws -> T {
        guard await gate.acquire() else { throw ServiceError.busy }
        do {
            let value = try await body()
            await gate.release()
            return value
        } catch {
            await gate.release()
            throw error
        }
    }
}

extension CommandResult {
    /// Maps any error from the services to a short, speakable, user-facing result.
    static func failure(_ error: Error) -> CommandResult {
        switch error {
        case let error as BookmarkError:
            return CommandResult(kind: .warning, message: error.spokenMessage, destination: nil)
        case let error as ServiceError:
            return CommandResult(kind: .warning, message: error.localizedDescription, destination: nil)
        case let error as UndoError:
            let message = switch error {
            case .alreadyUndone: "That change was already undone."
            case .unknownBatch: "I can't find that change in my history."
            case .rootMismatch: "That change belongs to a different folder, so I left it alone."
            }
            return CommandResult(kind: .warning, message: message, destination: nil)
        case is CancellationError:
            return CommandResult(kind: .info, message: "Stopped.", destination: nil)
        default:
            return CommandResult(kind: .warning, message: "That didn't work: \(error.localizedDescription)", destination: nil)
        }
    }
}

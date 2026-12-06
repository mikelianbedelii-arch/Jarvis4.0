import Foundation

public enum OrganizeProgress: Sendable, Equatable {
    case scanning
    case analyzing(done: Int, total: Int)
    case moving(done: Int, total: Int)
}

/// Produces validated proposals for scanned files. The core ships the always-available
/// rules implementation; the app target adds Foundation Models / Vision / NaturalLanguage rungs.
public protocol FileProposer: Sendable {
    func proposals(for entries: [FileEntry], root: URL,
                   progress: @Sendable (Int, Int) -> Void) async -> [SafeRelativePath: FileProposal]
}

public struct RulesProposer: FileProposer {
    private let timeZone: TimeZone

    public init(timeZone: TimeZone = .current) { self.timeZone = timeZone }

    public func proposals(for entries: [FileEntry], root: URL,
                          progress: @Sendable (Int, Int) -> Void) async -> [SafeRelativePath: FileProposal] {
        var result: [SafeRelativePath: FileProposal] = [:]
        for (index, entry) in entries.enumerated() {
            result[entry.path] = HeuristicProposer.propose(for: entry, timeZone: timeZone)
            progress(index + 1, entries.count)
        }
        return result
    }
}

public struct OrganizeReport: Sendable {
    public var scan: ScanResult
    public var plan: OrganizationPlan
    public var outcome: ExecutionOutcome

    public init(scan: ScanResult, plan: OrganizationPlan, outcome: ExecutionOutcome) {
        self.scan = scan
        self.plan = plan
        self.outcome = outcome
    }
}

/// scan → propose → plan → execute, with the journal recording the batch.
public struct OrganizerService: Sendable {
    private let fileSystem: any FileSystem
    private let journal: OperationJournal

    public init(fileSystem: any FileSystem = LocalFileSystem(), journal: OperationJournal) {
        self.fileSystem = fileSystem
        self.journal = journal
    }

    /// Side-effect-free: what *would* happen. Used for previews and by `organize`.
    public func makePlan(root: URL, proposer: any FileProposer, planOptions: PlanOptions = PlanOptions(),
                         scanOptions: ScanOptions = ScanOptions(),
                         progress: (@Sendable (OrganizeProgress) -> Void)? = nil) async throws -> (ScanResult, OrganizationPlan) {
        progress?(.scanning)
        let scan = try await FileScanner(fileSystem: fileSystem).scan(root: root, options: scanOptions)
        try Task.checkCancellation()
        let proposals = await proposer.proposals(for: scan.entries, root: root) { done, total in
            progress?(.analyzing(done: done, total: total))
        }
        try Task.checkCancellation()
        let plan = PlanBuilder.build(entries: scan.entries, existingDirectories: scan.directories,
                                     proposals: proposals, options: planOptions)
        return (scan, plan)
    }

    public func organize(root: URL, rootID: UUID, rootName: String, command: String, proposer: any FileProposer,
                         planOptions: PlanOptions = PlanOptions(), scanOptions: ScanOptions = ScanOptions(),
                         progress: (@Sendable (OrganizeProgress) -> Void)? = nil) async throws -> OrganizeReport {
        let (scan, plan) = try await makePlan(root: root, proposer: proposer, planOptions: planOptions,
                                              scanOptions: scanOptions, progress: progress)
        let outcome = try await OrganizerExecutor(fileSystem: fileSystem, journal: journal)
            .execute(plan, root: root, rootID: rootID, rootName: rootName, command: command) { done, total in
                progress?(.moving(done: done, total: total))
            }
        return OrganizeReport(scan: scan, plan: plan, outcome: outcome)
    }
}

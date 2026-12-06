import Foundation

public struct PlanOptions: Sendable {
    /// Below this a model/rules title never renames a file.
    public var minimumRenameConfidence: Double
    /// At or above this a title may rename even a file whose current name is descriptive.
    public var highConfidence: Double
    /// Only touch files directly in the root; leave existing sub-folder structure alone.
    public var onlyLooseFiles: Bool
    public var prefixDocumentDate: Bool
    public var timeZone: TimeZone

    public init(minimumRenameConfidence: Double = 0.5, highConfidence: Double = 0.8, onlyLooseFiles: Bool = false,
                prefixDocumentDate: Bool = true, timeZone: TimeZone = .current) {
        self.minimumRenameConfidence = minimumRenameConfidence
        self.highConfidence = highConfidence
        self.onlyLooseFiles = onlyLooseFiles
        self.prefixDocumentDate = prefixDocumentDate
        self.timeZone = timeZone
    }
}

public struct PlannedOperation: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let kind: OperationKind
    public let source: SafeRelativePath?
    public let destination: SafeRelativePath
    public let rationale: String
    public let proposalSource: ProposalSource?

    public init(id: UUID = UUID(), kind: OperationKind, source: SafeRelativePath?, destination: SafeRelativePath,
                rationale: String, proposalSource: ProposalSource? = nil) {
        self.id = id
        self.kind = kind
        self.source = source
        self.destination = destination
        self.rationale = rationale
        self.proposalSource = proposalSource
    }
}

public struct PlanSkip: Sendable, Hashable {
    public let path: SafeRelativePath
    public let reason: String
}

public struct OrganizationPlan: Sendable {
    public var operations: [PlannedOperation]
    public var unchangedCount: Int
    public var skipped: [PlanSkip]

    public var folderCount: Int { operations.filter { $0.kind == .createFolder }.count }
    public var moveCount: Int { operations.filter { $0.kind == .move }.count }
    public var renameCount: Int {
        operations.filter { $0.kind == .move && $0.source?.lastComponent != $0.destination.lastComponent }.count
    }
    public var isEmpty: Bool { operations.isEmpty }
}

/// Pure function from "what exists + what we think each file is" to an ordered list of
/// non-destructive operations. No I/O: previews, tests and the real run share this code.
public enum PlanBuilder {
    public static func build(entries: [FileEntry], existingDirectories: [SafeRelativePath],
                             proposals: [SafeRelativePath: FileProposal], options: PlanOptions = PlanOptions()) -> OrganizationPlan {
        var occupied = Set<String>()
        var fileKeys = Set<String>()
        var knownDirectories = Set<String>()
        for entry in entries { occupied.insert(entry.path.collisionKey); fileKeys.insert(entry.path.collisionKey) }
        for directory in existingDirectories { occupied.insert(directory.collisionKey); knownDirectories.insert(directory.collisionKey) }

        var folderOperations: [PlannedOperation] = []
        var moveOperations: [PlannedOperation] = []
        var skipped: [PlanSkip] = []
        var unchanged = 0

        for entry in entries.sorted(by: { $0.path.string < $1.path.string }) {
            if options.onlyLooseFiles, entry.parentPath != nil { unchanged += 1; continue }

            let proposal = proposals[entry.path] ?? HeuristicProposer.propose(for: entry, timeZone: options.timeZone)
            let categoryFolder = proposal.category.folderComponents
            let currentParent = entry.parentPath?.components ?? []

            // Stability: a file already inside its category's folder stays where it is.
            let alreadyInCategory = !currentParent.isEmpty && currentParent.starts(with: categoryFolder)
            let folder = alreadyInCategory
                ? currentParent
                : Array((categoryFolder + (proposal.folderLabel?.components ?? [])).prefix(3))

            let newName = chooseName(for: entry, proposal: proposal, options: options)
            if folder == currentParent, newName == entry.name { unchanged += 1; continue }

            // A regular file occupying a would-be folder name blocks the move (never replace it).
            let blocked = folder.indices.contains { fileKeys.contains(folder[0...$0].joined(separator: "/").lowercased()) }
            if blocked {
                skipped.append(PlanSkip(path: entry.path, reason: "A file already uses the folder name \(folder.joined(separator: "/"))"))
                continue
            }

            let stem = NameParts.split(newName).stem
            let ext = NameParts.split(newName).ext
            guard let finalName = NameSanitizer.uniqueFileName(stem: stem, ext: ext, isTaken: { name in
                guard let candidate = try? SafeRelativePath(components: folder + [name]) else { return true }
                return occupied.contains(candidate.collisionKey)
            }), let destination = try? SafeRelativePath(components: folder + [finalName]) else {
                skipped.append(PlanSkip(path: entry.path, reason: "No valid destination name"))
                continue
            }
            if destination == entry.path { unchanged += 1; continue }
            occupied.insert(destination.collisionKey)

            for depth in folder.indices {
                let prefix = Array(folder[0...depth])
                let key = prefix.joined(separator: "/").lowercased()
                if !knownDirectories.contains(key), let path = try? SafeRelativePath(components: prefix) {
                    knownDirectories.insert(key)
                    occupied.insert(key)
                    folderOperations.append(PlannedOperation(kind: .createFolder, source: nil, destination: path,
                                                             rationale: "New folder for \(proposal.category.displayName)"))
                }
            }
            let renamed = finalName != entry.name
            moveOperations.append(PlannedOperation(
                kind: .move, source: entry.path, destination: destination,
                rationale: (renamed ? "Renamed and moved" : "Moved") + " to \(folder.joined(separator: "/"))",
                proposalSource: proposal.source))
        }

        folderOperations.sort { ($0.destination.components.count, $0.destination.string) < ($1.destination.components.count, $1.destination.string) }
        return OrganizationPlan(operations: folderOperations + moveOperations, unchangedCount: unchanged, skipped: skipped)
    }

    private static func chooseName(for entry: FileEntry, proposal: FileProposal, options: PlanOptions) -> String {
        guard let title = proposal.suggestedTitle, proposal.confidence >= options.minimumRenameConfidence,
              NameQuality.isGeneric(stem: entry.stem) || proposal.confidence >= options.highConfidence else { return entry.name }
        var stem = title
        if options.prefixDocumentDate, let date = proposal.documentDate {
            let day = DateText.day(date, timeZone: .gmt)
            if !stem.hasPrefix(day) { stem = day + " " + stem }
        }
        return NameSanitizer.sanitizeFileName(base: stem, ext: entry.fileExtension) ?? entry.name
    }
}

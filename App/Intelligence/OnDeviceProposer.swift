import Foundation
import JarvisCore

/// The app's `FileProposer`: rules for every file, plus content understanding for a bounded
/// number of files — Foundation Models when available, NaturalLanguage heuristics otherwise.
/// Everything stays on this device. Models never decide; they propose and the validator disposes.
struct OnDeviceProposer: FileProposer {
    /// Content analysis is slow (OCR, LLM); files beyond the budget get the rules-only proposal.
    var analysisBudget = 150
    var perFileSeconds = 12.0
    var timeZone = TimeZone.current

    func proposals(for entries: [FileEntry], root: URL,
                   progress: @Sendable (Int, Int) -> Void) async -> [SafeRelativePath: FileProposal] {
        var result: [SafeRelativePath: FileProposal] = [:]
        var analyzed = 0

        for (index, entry) in entries.enumerated() {
            if Task.isCancelled { break }
            let base = HeuristicProposer.propose(for: entry, timeZone: timeZone)
            result[entry.path] = base

            if analyzed < analysisBudget, ContentExtractor.canExtract(fileExtension: entry.fileExtension) {
                analyzed += 1
                let url = entry.path.resolved(in: root)
                let name = entry.name
                let ext = entry.fileExtension
                let zone = timeZone
                let refined = await TimeLimit.run(seconds: perFileSeconds) {
                    await Self.refine(base: base, entry: entry, url: url, fileName: name, fileExtension: ext, timeZone: zone)
                }
                if let refined { result[entry.path] = refined }
            }
            progress(index + 1, entries.count)
        }
        return LabelCanonicalizer.canonicalize(result)
    }

    private static func refine(base: FileProposal, entry: FileEntry, url: URL, fileName: String,
                               fileExtension: String, timeZone: TimeZone) async -> FileProposal? {
        let excerpt = await Task.detached(priority: .utility) {
            ContentExtractor.sample(at: url, fileExtension: fileExtension)
        }.value
        guard let excerpt, !Task.isCancelled else { return nil }

        var raw: RawProposal?
        var source = ProposalSource.naturalLanguage
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), FoundationModelsClassifier.isAvailable,
           let suggestion = await FoundationModelsClassifier().suggest(fileName: fileName, excerpt: excerpt) {
            raw = suggestion
            source = .foundationModels
        }
        #endif
        if raw == nil { raw = TextInsights.proposal(from: excerpt, timeZone: timeZone) }
        guard let raw else { return nil }
        return ProposalMerger.merge(base: base, model: ProposalValidator.validate(raw, for: entry.path, source: source), entry: entry)
    }
}

/// Races an operation against a timer; returns `nil` on timeout.
enum TimeLimit {
    static func run<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

import Foundation
import Testing
@testable import JarvisCore

@Suite("ProposalMerger")
struct ProposalMergerTests {
    private func entry(_ name: String) throws -> FileEntry {
        FileEntry(path: try SafeRelativePath(name), size: 10,
                  modified: Date(timeIntervalSince1970: 1_700_000_000), created: nil)
    }

    private func model(_ entry: FileEntry, category: FileCategory = .documents, label: String? = nil,
                       title: String? = nil, confidence: Double = 0.9, source: ProposalSource = .foundationModels) -> FileProposal {
        FileProposal(path: entry.path, category: category, folderLabel: label.flatMap { NameSanitizer.sanitizeFolderLabel($0) },
                     suggestedTitle: title, documentDate: nil, confidence: confidence, source: source)
    }

    @Test func modelNeverRenamesAFileThatAlreadyHasAMeaningfulName() throws {
        let file = try entry("Tax return 2023 final.pdf")
        let base = HeuristicProposer.propose(for: file)
        let merged = ProposalMerger.merge(base: base, model: model(file, label: "Taxes", title: "Completely different name", confidence: 0.99), entry: file)

        let plan = PlanBuilder.build(entries: [file], existingDirectories: [], proposals: [file.path: merged])
        let move = try #require(plan.operations.first { $0.kind == .move })
        #expect(move.destination.lastComponent == "Tax return 2023 final.pdf")   // moved, not renamed
        #expect(move.destination.string.hasPrefix("Documents/Taxes/"))
    }

    @Test func modelTitleRenamesAGenericallyNamedFile() throws {
        let file = try entry("scan0012.pdf")
        let base = HeuristicProposer.propose(for: file)
        let merged = ProposalMerger.merge(base: base, model: model(file, title: "Electricity Bill March", confidence: 0.85), entry: file)
        let plan = PlanBuilder.build(entries: [file], existingDirectories: [], proposals: [file.path: merged],
                                     options: PlanOptions(prefixDocumentDate: false))
        let move = try #require(plan.operations.first { $0.kind == .move })
        #expect(move.destination.lastComponent == "Electricity Bill March.pdf")
    }

    @Test func fileExtensionDecidesTheCategoryNotTheModel() throws {
        let file = try entry("notes.pdf")
        let base = HeuristicProposer.propose(for: file)
        let merged = ProposalMerger.merge(base: base, model: model(file, category: .installers), entry: file)
        #expect(merged.category == .documents)
    }

    @Test func modelMayCategoriseAnUnknownExtension() throws {
        let file = try entry("export.zzz")
        let base = HeuristicProposer.propose(for: file)
        #expect(base.category == .other)
        let merged = ProposalMerger.merge(base: base, model: model(file, category: .spreadsheets), entry: file)
        #expect(merged.category == .spreadsheets)
    }

    @Test func unsureModelDoesNotCreateATopicFolder() throws {
        let file = try entry("scan0012.pdf")
        let base = HeuristicProposer.propose(for: file)
        let merged = ProposalMerger.merge(base: base, model: model(file, label: "Taxes", confidence: 0.3), entry: file)
        #expect(merged.folderLabel == nil)
    }

    @Test func confidentModelCreatesATopicFolder() throws {
        let file = try entry("scan0012.pdf")
        let base = HeuristicProposer.propose(for: file)
        let merged = ProposalMerger.merge(base: base, model: model(file, label: "Taxes", confidence: 0.9), entry: file)
        #expect(merged.folderLabel?.string == "Taxes")
        #expect(merged.source == .foundationModels)
    }

    @Test func rulesTitleSurvivesWhenModelOffersNoTitle() throws {
        let file = try entry("IMG_0001.jpg")
        let base = HeuristicProposer.propose(for: file)
        let baseTitle = try #require(base.suggestedTitle)
        let merged = ProposalMerger.merge(base: base, model: model(file, category: .images, label: nil, title: nil, confidence: 0.2), entry: file)
        #expect(merged.suggestedTitle == baseTitle)
        #expect(merged.confidence >= PlanOptions().minimumRenameConfidence)
    }

    @Test func documentDateComesFromTheModel() throws {
        let file = try entry("scan0012.pdf")
        let base = HeuristicProposer.propose(for: file)
        var proposal = model(file, title: "Invoice", confidence: 0.9)
        proposal.documentDate = Date(timeIntervalSince1970: 1_710_374_400)
        #expect(ProposalMerger.merge(base: base, model: proposal, entry: file).documentDate == proposal.documentDate)
    }
}

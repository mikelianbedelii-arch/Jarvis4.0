import Foundation
import JarvisCore
import os
import Testing
import UIKit
@testable import JARVIS

@Suite("ContentExtractor")
struct ContentExtractorTests {
    @Test func readsAnExcerptOfAPlainTextFile() throws {
        let dir = try TempDir(); defer { dir.remove() }
        let file = try dir.write("note.txt", "Quarterly Budget Review\n\nThe numbers   for the   quarter are below.")
        let sample = try #require(ContentExtractor.sample(at: file, fileExtension: "txt"))
        #expect(sample.hasPrefix("Quarterly Budget Review"))
        #expect(sample.contains("The numbers for the quarter"))   // whitespace collapsed
    }

    @Test func limitsTheExcerptLength() throws {
        let dir = try TempDir(); defer { dir.remove() }
        let file = try dir.write("long.txt", String(repeating: "word ", count: 10_000))
        let sample = try #require(ContentExtractor.sample(at: file, fileExtension: "txt"))
        #expect(sample.count <= ContentExtractor.maxCharacters)
    }

    @Test func binaryDataMasqueradingAsTextIsIgnored() throws {
        let dir = try TempDir(); defer { dir.remove() }
        let file = dir.url.appendingPathComponent("blob.txt")
        try Data([0x41, 0x00, 0x42, 0x00, 0xFF]).write(to: file)
        #expect(ContentExtractor.sample(at: file, fileExtension: "txt") == nil)
    }

    @Test func unsupportedTypesAreNotRead() throws {
        let dir = try TempDir(); defer { dir.remove() }
        let file = try dir.write("movie.mov", "pretend video")
        #expect(!ContentExtractor.canExtract(fileExtension: "mov"))
        #expect(ContentExtractor.sample(at: file, fileExtension: "mov") == nil)
    }

    @Test func extractsEmbeddedTextFromAPDF() throws {
        let dir = try TempDir(); defer { dir.remove() }
        let file = dir.url.appendingPathComponent("letter.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
        let data = renderer.pdfData { context in
            context.beginPage()
            let text = "Electricity bill for March 2024. Please pay the amount shown before the due date to avoid a late fee."
            (text as NSString).draw(in: CGRect(x: 40, y: 40, width: 520, height: 200),
                                    withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        }
        try data.write(to: file)
        let sample = try #require(ContentExtractor.sample(at: file, fileExtension: "pdf"))
        #expect(sample.contains("Electricity bill"))
    }

    @Test func recognisesTextInAnImageOnDevice() throws {
        let dir = try TempDir(); defer { dir.remove() }
        let file = dir.url.appendingPathComponent("scan.png")
        let size = CGSize(width: 1000, height: 400)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ("INVOICE 2024" as NSString).draw(at: CGPoint(x: 60, y: 120), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 140), .foregroundColor: UIColor.black,
            ])
        }
        try #require(image.pngData()).write(to: file)
        let sample = try #require(ContentExtractor.sample(at: file, fileExtension: "png"))
        #expect(sample.uppercased().contains("INVOICE"))
    }
}

@Suite("TextInsights")
struct TextInsightsTests {
    @Test func findsAnExplicitDate() {
        let date = TextInsights.explicitDate(in: "Invoice date: 14 March 2024\nAmount due: 100", now: Date(), timeZone: .current)
        #expect(date == "2024-03-14")
    }

    @Test func ignoresRelativeDates() {
        #expect(TextInsights.explicitDate(in: "Please reply tomorrow or next Friday", now: Date(), timeZone: .current) == nil)
    }

    @Test func picksATitleLikeFirstLine() {
        let text = "Quarterly Budget Review\nThe budget for the quarter is attached and the numbers look fine."
        #expect(TextInsights.heading(in: text) == "Quarterly Budget Review")
    }

    @Test func doesNotTreatASentenceAsATitle() {
        #expect(TextInsights.heading(in: "This is a complete sentence that ends with a full stop.") == nil)
        #expect(TextInsights.heading(in: "12345 67890 11111") == nil)
    }

    @Test func proposalIsUntrustedShapeAndGoesThroughTheValidator() throws {
        let raw = try #require(TextInsights.proposal(from: "../../etc/passwd Report\nbody text here"))
        let path = try SafeRelativePath("scan.pdf")
        let validated = ProposalValidator.validate(raw, for: path, source: .naturalLanguage)
        #expect(validated.suggestedTitle?.contains("/") != true)
        #expect(validated.confidence <= 1)
    }
}

@Suite("OnDeviceProposer")
struct OnDeviceProposerTests {
    private func entry(_ name: String, in dir: TempDir) throws -> FileEntry {
        let attributes = try FileManager.default.attributesOfItem(atPath: dir.url.appendingPathComponent(name).path)
        return FileEntry(path: try SafeRelativePath(name), size: (attributes[.size] as? Int64) ?? 0,
                         modified: attributes[.modificationDate] as? Date, created: nil)
    }

    @Test func titlesAGenericallyNamedTextFileFromItsContent() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        try dir.write("scan0012.txt", "Quarterly Budget Review\nThe budget for the quarter is attached and the numbers look fine.")
        let file = try entry("scan0012.txt", in: dir)

        let proposals = await OnDeviceProposer().proposals(for: [file], root: dir.url) { _, _ in }
        let proposal = try #require(proposals[file.path])
        #expect(proposal.category == .documents)
        if !IntelligenceStatus.foundationModelsAvailable {
            // NaturalLanguage rung: deterministic heading extraction.
            #expect(proposal.suggestedTitle == "Quarterly Budget Review")
            #expect(proposal.source == .naturalLanguage)
        }
    }

    @Test func aMeaningfulNameIsNeverRenamed() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        try dir.write("Holiday plan 2024.txt", "Completely Different Heading\nsome body text that is long enough to read.")
        let file = try entry("Holiday plan 2024.txt", in: dir)

        let proposals = await OnDeviceProposer().proposals(for: [file], root: dir.url) { _, _ in }
        let plan = PlanBuilder.build(entries: [file], existingDirectories: [], proposals: proposals)
        let move = try #require(plan.operations.first { $0.kind == .move })
        #expect(move.destination.lastComponent == "Holiday plan 2024.txt")
    }

    @Test func filesBeyondTheAnalysisBudgetStillGetRulesProposals() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        for index in 0..<4 { try dir.write("scan000\(index).txt", "Heading Number \(index)\nbody of the document goes here for reading.") }
        let files = try (0..<4).map { try entry("scan000\($0).txt", in: dir) }

        var proposer = OnDeviceProposer()
        proposer.analysisBudget = 1
        let proposals = await proposer.proposals(for: files, root: dir.url) { _, _ in }
        #expect(proposals.count == 4)
        #expect(proposals.values.allSatisfy { $0.category == .documents })
    }

    @Test func reportsProgressForEveryFile() async throws {
        let dir = try TempDir(); defer { dir.remove() }
        try dir.write("a.txt"); try dir.write("b.mp3")
        let files = [try entry("a.txt", in: dir), try entry("b.mp3", in: dir)]
        let last = OSAllocatedUnfairLock(initialState: (done: 0, total: 0))
        _ = await OnDeviceProposer().proposals(for: files, root: dir.url) { done, total in
            last.withLock { $0 = (done, total) }
        }
        #expect(last.withLock { $0 } == (done: 2, total: 2))
    }
}

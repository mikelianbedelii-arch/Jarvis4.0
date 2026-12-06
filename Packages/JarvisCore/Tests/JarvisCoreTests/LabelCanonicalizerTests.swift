import Foundation
import Testing
@testable import JarvisCore

@Suite("LabelCanonicalizer")
struct LabelCanonicalizerTests {
    private func proposal(_ file: String, category: FileCategory = .documents, label: String?,
                          confidence: Double = 0.9) throws -> FileProposal {
        FileProposal(path: try SafeRelativePath(file), category: category,
                     folderLabel: label.flatMap { NameSanitizer.sanitizeFolderLabel($0) },
                     suggestedTitle: nil, documentDate: nil, confidence: confidence, source: .foundationModels)
    }

    private func run(_ list: [FileProposal]) -> [SafeRelativePath: FileProposal] {
        LabelCanonicalizer.canonicalize(Dictionary(uniqueKeysWithValues: list.map { ($0.path, $0) }))
    }

    @Test func mergesCaseAndPluralVariantsIntoOneFolder() throws {
        let out = run([
            try proposal("a.pdf", label: "Invoices"),
            try proposal("b.pdf", label: "invoice"),
            try proposal("c.pdf", label: "INVOICES"),
        ])
        let labels = Set(out.values.compactMap { $0.folderLabel?.string })
        #expect(labels == ["Invoices"])   // first spelling in path order wins ("a.pdf")
    }

    @Test func differentTopicsStaySeparate() throws {
        let out = run([try proposal("a.pdf", label: "Taxes"), try proposal("b.pdf", label: "Insurance")])
        #expect(Set(out.values.compactMap { $0.folderLabel?.string }) == ["Taxes", "Insurance"])
    }

    @Test func labelsAreScopedByCategory() throws {
        let out = run([
            try proposal("a.pdf", category: .documents, label: "Travel"),
            try proposal("b.png", category: .images, label: "travels"),
        ])
        // Same topic in different category folders may keep its own spelling per category.
        #expect(out[try SafeRelativePath("a.pdf")]?.folderLabel?.string == "Travel")
        #expect(out[try SafeRelativePath("b.png")]?.folderLabel?.string == "travels")
    }

    @Test func dropsLabelThatRepeatsTheCategoryFolder() throws {
        let out = run([try proposal("a.pdf", category: .documents, label: "Documents"),
                       try proposal("b.png", category: .screenshots, label: "Screenshots")])
        #expect(out.values.allSatisfy { $0.folderLabel == nil })
    }

    @Test func dropsLabelWhenConfidenceIsLow() throws {
        let out = run([try proposal("a.pdf", label: "Taxes", confidence: 0.4)])
        #expect(out.values.first?.folderLabel == nil)
    }

    @Test func keepsConfidentLabelAtTheThreshold() throws {
        let out = run([try proposal("a.pdf", label: "Taxes", confidence: LabelCanonicalizer.minimumConfidence)])
        #expect(out.values.first?.folderLabel?.string == "Taxes")
    }

    @Test func shortWordsAreNotStemmed() throws {
        // "bus" must not collapse into "bu"; "gas" stays distinct from "ga".
        let out = run([try proposal("a.pdf", label: "Bus"), try proposal("b.pdf", label: "Bu")])
        #expect(Set(out.values.compactMap { $0.folderLabel?.string }) == ["Bus", "Bu"])
    }

    @Test func multiLevelLabelsAreNormalizedPerFullPath() throws {
        let out = run([
            try proposal("a.pdf", label: "Taxes/2024"),
            try proposal("b.pdf", label: "taxes/2024"),
            try proposal("c.pdf", label: "Taxes/2023"),
        ])
        #expect(Set(out.values.compactMap { $0.folderLabel?.string }) == ["Taxes/2024", "Taxes/2023"])
    }

    @Test func isIdempotent() throws {
        let once = run([try proposal("a.pdf", label: "Invoices"), try proposal("b.pdf", label: "invoice")])
        let twice = LabelCanonicalizer.canonicalize(once)
        #expect(once == twice)
    }
}

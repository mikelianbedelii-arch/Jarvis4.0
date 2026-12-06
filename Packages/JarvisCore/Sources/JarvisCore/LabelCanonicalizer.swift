import Foundation

/// Language models name the same topic differently from file to file ("Invoices", "invoice",
/// "INVOICES"). Left alone that fragments the user's folders. This pass makes the labels of one
/// run consistent and drops labels that add no information. Pure and deterministic.
public enum LabelCanonicalizer {
    /// Below this confidence a proposal's topic folder is ignored: the file goes into its plain
    /// category folder instead of a possibly wrong sub-folder.
    public static let minimumConfidence = 0.6

    public static func canonicalize(_ proposals: [SafeRelativePath: FileProposal]) -> [SafeRelativePath: FileProposal] {
        var firstSpelling: [String: SafeRelativePath] = [:]
        var result = proposals

        // Path order makes "first spelling wins" independent of dictionary ordering.
        for path in proposals.keys.sorted(by: { $0.string < $1.string }) {
            guard var proposal = proposals[path], let label = proposal.folderLabel else { continue }

            if proposal.confidence < minimumConfidence || repeatsCategory(label, proposal.category) {
                proposal.folderLabel = nil
            } else {
                let key = proposal.category.folderComponents.joined(separator: "/") + "|"
                    + label.components.map(stem).joined(separator: "/")
                if let known = firstSpelling[key] {
                    proposal.folderLabel = known
                } else {
                    firstSpelling[key] = label
                }
            }
            result[path] = proposal
        }
        return result
    }

    private static func repeatsCategory(_ label: SafeRelativePath, _ category: FileCategory) -> Bool {
        guard label.components.count == 1, let last = category.folderComponents.last else { return false }
        return label.components[0].lowercased() == last.lowercased()
    }

    /// Crude English singularisation, enough to merge "Invoices"/"Invoice" and "Taxes"/"Tax".
    static func stem(_ component: String) -> String {
        let word = component.lowercased()
        guard word.count > 3 else { return word }
        if word.hasSuffix("ies"), word.count > 4 { return String(word.dropLast(3)) + "y" }
        for ending in ["sses", "xes", "ches", "shes"] where word.hasSuffix(ending) { return String(word.dropLast(2)) }
        if word.hasSuffix("ss") { return word }
        if word.hasSuffix("s") { return String(word.dropLast()) }
        return word
    }
}

import Foundation

/// Combines the always-available rules proposal with a (validated) model proposal.
/// Policy, all of it deterministic:
/// * the file extension decides the category, the model only fills in `.other`;
/// * the model contributes topic folder, title and document date;
/// * a topic folder is used only when the model itself was reasonably sure;
/// * a file whose current name is already meaningful is never renamed by a model
///   (its confidence is capped below the planner's "rename anyway" threshold).
public enum ProposalMerger {
    public static let capForMeaningfulNames = 0.79

    public static func merge(base: FileProposal, model: FileProposal, entry: FileEntry) -> FileProposal {
        var merged = base
        if base.category == .other { merged.category = model.category }
        merged.folderLabel = model.confidence >= LabelCanonicalizer.minimumConfidence ? model.folderLabel : nil
        merged.documentDate = model.documentDate
        merged.source = model.source

        if let title = model.suggestedTitle {
            merged.suggestedTitle = title
            merged.confidence = model.confidence
        } else {
            // Nothing new to say about the name: keep the rules' own rename decision, and let the
            // model's confidence govern whether its topic folder is used.
            merged.confidence = model.folderLabel == nil ? base.confidence : max(base.confidence, model.confidence)
        }
        if !NameQuality.isGeneric(stem: entry.stem) { merged.confidence = min(merged.confidence, capForMeaningfulNames) }
        return merged
    }
}

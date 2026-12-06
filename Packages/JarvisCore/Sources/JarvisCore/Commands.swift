import Foundation

public enum FolderTarget: Sendable, Equatable {
    case all
    case named(String)
}

/// Closed set of things a spoken or typed request can mean. Anything outside it is `.unknown`;
/// nothing the user (or a model) says can produce an operation that is not in this enum.
public enum JarvisCommand: Sendable, Equatable {
    case organize(FolderTarget)
    case undoLast
    case showHistory
    case listFolders
    case help
    /// The user asked for deletion. JARVIS never deletes and says so.
    case refuseDestructive
    case unknown(String)
}

/// Deterministic English grammar for the safety-critical verbs. An on-device model may be
/// asked to *map* `.unknown` utterances onto this same enum, but never replaces this parser.
public enum CommandParser {
    private static let destructive = [
        "delete", "deleting", "deletes", "erase", "erasing", "remove", "removing", "trash", "wipe", "destroy",
        "shred", "discard", "dispose", "get rid", "throw away", "throw out",
    ]
    private static let undo = [
        "undo", "revert", "roll back", "rollback", "put it back", "put them back", "put that back",
        "take that back", "restore", "reverse that", "reverse it", "go back",
    ]
    private static let history = [
        "what did you", "what have you done", "what you did", "history", "recent changes", "recent activity",
        "activity log", "what changed",
    ]
    private static let organizeVerbs = [
        "organize", "organise", "organizing", "organising", "sort", "sorting", "tidy", "clean up", "cleanup", "clean",
        "arrange", "categorize", "categorise", "in order", "declutter", "rename", "file away", "group",
    ]
    private static let listFolders = ["what folders", "which folders", "list folders", "list my folders", "my folders", "authorized folders"]
    private static let help = ["help", "what can you do", "how do you work", "what are the commands", "commands"]

    /// Words that never belong to a folder name hint.
    private static let dropped: Set<String> = [
        "hey", "ok", "okay", "jarvis", "please", "can", "could", "would", "you", "i", "want", "need", "to", "go", "ahead",
        "and", "just", "now", "for", "me", "up", "out", "the", "my", "a", "an", "in", "on", "from", "inside", "within",
        "of", "at", "all", "files", "file", "folder", "folders", "directory", "stuff", "things", "everything", "it",
        "them", "that", "this", "these", "those", "some", "with", "by", "into", "off", "contents", "content", "put",
        "order", "away", "organize", "organise", "organizing", "organising", "sort", "sorting", "tidy", "clean",
        "cleanup", "arrange", "categorize", "categorise", "declutter", "rename", "group", "then", "also",
    ]

    public static func parse(_ text: String) -> JarvisCommand {
        let tokens = normalize(text)
        guard !tokens.isEmpty else { return .unknown(text) }
        let padded = " " + tokens.joined(separator: " ") + " "
        func has(_ phrases: [String]) -> Bool { phrases.contains { padded.contains(" \($0) ") } }

        if has(destructive) { return .refuseDestructive }
        if has(undo) { return .undoLast }
        if has(history) { return .showHistory }
        if has(organizeVerbs) { return .organize(target(from: tokens)) }
        if has(listFolders) { return .listFolders }
        if has(help) { return .help }
        return .unknown(text)
    }

    private static func target(from tokens: [String]) -> FolderTarget {
        if tokens.contains("everything") { return .all }
        let hint = tokens.filter { !dropped.contains($0) }
        return hint.isEmpty ? .all : .named(hint.joined(separator: " "))
    }

    static func normalize(_ text: String) -> [String] {
        let lowered = text.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
        let mapped = lowered.map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(mapped).split(separator: " ").map(String.init)
    }
}

public struct FolderCandidate: Sendable, Equatable {
    public let id: UUID
    public let displayName: String

    public init(id: UUID, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

public enum FolderMatch: Sendable, Equatable {
    case match(UUID)
    case ambiguous([UUID])
    case none
}

/// Maps a spoken folder name onto the user's authorized folders. Tolerates plurals, word
/// order, partial names and small speech-recognition misspellings; reports ambiguity instead of guessing.
public enum FolderMatcher {
    public static func match(_ hint: String, among candidates: [FolderCandidate]) -> FolderMatch {
        let wanted = tokens(hint)
        guard !wanted.isEmpty, !candidates.isEmpty else { return .none }
        let scored = candidates.map { ($0.id, score(wanted, tokens($0.displayName))) }
        guard let best = scored.map(\.1).max(), best >= 40 else { return .none }
        let top = scored.filter { $0.1 == best }.map(\.0)
        return top.count == 1 ? .match(top[0]) : .ambiguous(top)
    }

    static func tokens(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map { word in
            let w = String(word)
            return w.count > 3 && w.hasSuffix("s") ? String(w.dropLast()) : w
        }
    }

    private static func score(_ wanted: [String], _ name: [String]) -> Int {
        if wanted == name { return 100 }
        let w = Set(wanted), n = Set(name)
        if w.isSubset(of: n) { return 80 - (n.count - w.count) }
        if n.isSubset(of: w) { return 70 }
        if wanted.allSatisfy({ token in name.contains { close(token, $0) } }) { return 60 }
        if !w.isDisjoint(with: n) { return 50 }
        if wanted.contains(where: { token in name.contains { close(token, $0) } }) { return 40 }
        return 0
    }

    private static func close(_ a: String, _ b: String) -> Bool {
        let allowed = min(a.count, b.count) <= 3 ? 0 : (min(a.count, b.count) <= 6 ? 1 : 2)
        return a == b || editDistance(Array(a), Array(b)) <= allowed
    }

    /// Optimal string alignment distance (insert/delete/substitute/adjacent transposition).
    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1)
                }
            }
        }
        return d[a.count][b.count]
    }
}

/// Short, factual sentences for text-to-speech and the result card. Never includes file names
/// (they could be overheard); the history screen shows them.
public enum SpokenSummary {
    public static func count(_ n: Int, _ noun: String) -> String {
        "\(n) \(noun)\(n == 1 ? "" : "s")"
    }

    public static func organize(_ report: OrganizeReport, folderName: String) -> String {
        let outcome = report.outcome
        if report.plan.isEmpty, outcome.failures.isEmpty, !outcome.cancelled {
            return "Everything in \(folderName) is already organized."
        }
        var sentence = outcome.cancelled
            ? "Stopped after moving \(count(outcome.moved, "file")) in \(folderName)."
            : "Organized \(count(outcome.moved, "file")) in \(folderName)"
        var details: [String] = []
        if outcome.renamed > 0 { details.append("\(outcome.renamed) renamed") }
        if outcome.createdFolders > 0 { details.append(count(outcome.createdFolders, "new folder")) }
        if !outcome.cancelled { sentence += details.isEmpty ? "." : ": " + details.joined(separator: ", ") + "." }
        else if !details.isEmpty { sentence += " " + details.joined(separator: ", ") + "." }
        if !outcome.failures.isEmpty { sentence += " \(count(outcome.failures.count, "file")) could not be moved." }
        let skips = report.scan.skipCounts
        let left = [SkipReason.cloudPlaceholder, .tooRecent, .unreadable, .limitReached].reduce(0) { $0 + (skips[$1] ?? 0) }
        if left > 0 { sentence += " \(count(left, "item")) \(left == 1 ? "was" : "were") left alone because \(left == 1 ? "it is" : "they are") not downloaded, still in use, or unreadable." }
        if outcome.moved > 0 || outcome.createdFolders > 0 { sentence += " Say undo to reverse it." }
        return sentence
    }

    public static func undo(_ outcome: UndoOutcome) -> String {
        var sentence = outcome.restored > 0 ? "Restored \(count(outcome.restored, "file"))." : "Nothing was restored."
        if outcome.removedFolders > 0 { sentence += " Removed \(count(outcome.removedFolders, "empty folder"))." }
        let renamed = outcome.restoredUnderNewName.count
        if renamed > 0 { sentence += " \(renamed) had to be restored under a new name because the original name was taken." }
        let skipped = outcome.skipped.count
        if skipped > 0 { sentence += " \(skipped) \(skipped == 1 ? "item was" : "items were") left as \(skipped == 1 ? "it is" : "they are")." }
        if !outcome.failures.isEmpty { sentence += " \(count(outcome.failures.count, "file")) could not be restored." }
        return sentence
    }
}

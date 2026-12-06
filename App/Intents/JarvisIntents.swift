import AppIntents
import JarvisCore

/// Siri / Shortcuts entry points. They run inside the app process (`openAppWhenRun`), so they use
/// the same security-scoped bookmarks, journal and safety rules as the UI. There is no custom
/// wake word on iOS: users say "Hey Siri, organize my files with JARVIS".

struct OrganizeFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Organize files"
    static let description = IntentDescription(
        "Sorts, renames and files everything in a folder you authorized. Nothing is deleted, and you can undo it.")
    static let openAppWhenRun = true

    @Parameter(title: "Folder", description: "Name of an authorized folder. Leave empty to organize all of them.")
    var folder: String?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let name = folder?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let command = JarvisCommand.organize(name.isEmpty ? .all : .named(name))
        let utterance = name.isEmpty ? "Organize everything (Siri)" : "Organize \(name) (Siri)"
        let result = await JarvisServices.shared.perform(command, utterance: utterance)
        return .result(dialog: IntentDialog(stringLiteral: result.message))
    }
}

struct UndoLastChangeIntent: AppIntent {
    static let title: LocalizedStringResource = "Undo last change"
    static let description = IntentDescription("Reverses the most recent organizing change JARVIS made.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = await JarvisServices.shared.perform(.undoLast, utterance: "Undo (Siri)")
        return .result(dialog: IntentDialog(stringLiteral: result.message))
    }
}

struct TellJarvisIntent: AppIntent {
    static let title: LocalizedStringResource = "Tell JARVIS"
    static let description = IntentDescription("Give JARVIS a command such as “organize my downloads” or “undo”.")
    static let openAppWhenRun = true

    @Parameter(title: "Command", requestValueDialog: "What should I do?")
    var command: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let result = await JarvisServices.shared.perform(CommandParser.parse(command), utterance: command)
        return .result(dialog: IntentDialog(stringLiteral: result.message))
    }
}

struct JarvisShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OrganizeFilesIntent(),
            phrases: [
                "Organize my files with \(.applicationName)",
                "Tidy up with \(.applicationName)",
                "\(.applicationName), organize everything",
            ],
            shortTitle: "Organize files",
            systemImageName: "folder.badge.gearshape")
        AppShortcut(
            intent: UndoLastChangeIntent(),
            phrases: [
                "Undo with \(.applicationName)",
                "\(.applicationName), undo that",
            ],
            shortTitle: "Undo last change",
            systemImageName: "arrow.uturn.backward")
        AppShortcut(
            intent: TellJarvisIntent(),
            phrases: [
                "Tell \(.applicationName) what to do",
                "Ask \(.applicationName) to do something",
            ],
            shortTitle: "Tell JARVIS",
            systemImageName: "waveform")
    }
}

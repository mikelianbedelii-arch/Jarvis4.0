import Foundation
import JarvisCore
import Observation
import OSLog

private let log = Logger(subsystem: "dev.jarvis.app", category: "engine")

/// UI-facing state machine: listen → parse → plan → execute → speak. All real work happens in
/// `JarvisServices` and `JarvisCore`; this type only sequences it and publishes state.
@MainActor
@Observable
final class JarvisEngine {
    enum Phase: Equatable {
        case idle
        case listening
        case working(String)
        case speaking
    }

    // Published state
    private(set) var phase: Phase = .idle
    private(set) var transcript = ""
    private(set) var result: CommandResult?
    private(set) var folders: [AuthorizedFolder] = []
    private(set) var folderAvailability: [UUID: FolderAvailability] = [:]
    private(set) var batches: [BatchRecord] = []
    private(set) var latestUndoableID: UUID?
    private(set) var startupNotice: String?
    var errorMessage: String?
    var selectedTab: AppTab = .talk
    var typedCommand = ""

    private let services: JarvisServices
    private let recognizer = SpeechRecognizer()
    private let speaker = Speaker()
    private var currentTask: Task<Void, Never>?

    init(services: JarvisServices = .shared) {
        self.services = services
    }

    var isBusy: Bool {
        if case .working = phase { return true }
        return false
    }

    var settings: OrganizeSettings { services.settings() }

    // MARK: Lifecycle

    func start() async {
        do {
            startupNotice = try await services.prepare()
        } catch {
            errorMessage = "The history could not be loaded: \(error.localizedDescription)"
        }
        await refresh()
    }

    func refresh() async {
        do {
            let list = try await services.bookmarks.list()
            var availability: [UUID: FolderAvailability] = [:]
            for folder in list { availability[folder.id] = (try? await services.bookmarks.availability(of: folder.id)) ?? .unavailable("Unknown") }
            folders = list
            folderAvailability = availability
        } catch {
            errorMessage = error.localizedDescription
        }
        batches = await services.journal.batches()
        latestUndoableID = await services.journal.latestUndoableBatch()?.id
    }

    // MARK: Folders

    func addFolder(_ pickedURL: URL) async {
        do {
            try await services.bookmarks.add(pickedURL: pickedURL)
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeFolder(_ id: UUID) async {
        do {
            try await services.bookmarks.remove(id: id)
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func prepareOrganization(_ folder: AuthorizedFolder) async -> PreparedOrganization? {
        phase = .working("Looking at \(folder.displayName)…")
        defer { phase = .idle }
        do {
            return try await services.prepareOrganization(folderID: folder.id, command: "Organize \(folder.displayName) (from Folders)") { [weak self] progress in
                Task { @MainActor in self?.show(progress) }
            }
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func execute(_ prepared: PreparedOrganization) {
        run(initialStatus: "Organizing \(prepared.folder.displayName)…") { [services] progress in
            do {
                let report = try await services.execute(prepared, progress: progress)
                return CommandResult(kind: report.outcome.failures.isEmpty ? .success : .warning,
                                     message: SpokenSummary.organize(report, folderName: prepared.folder.displayName), destination: nil)
            } catch {
                return .failure(error)
            }
        }
    }

    // MARK: Commands

    func submitTypedCommand() {
        let text = typedCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        typedCommand = ""
        handle(utterance: text)
    }

    func handle(utterance: String) {
        transcript = utterance
        let command = CommandParser.parse(utterance)
        run(initialStatus: "Working…") { [services] progress in
            await services.perform(command, utterance: utterance, progress: progress)
        }
    }

    func undo(batchID: UUID) {
        run(initialStatus: "Undoing…") { [services] _ in
            do {
                let outcome = try await services.undo(batchID: batchID)
                return CommandResult(kind: outcome.restored > 0 ? .success : .warning, message: SpokenSummary.undo(outcome), destination: nil)
            } catch {
                return .failure(error)
            }
        }
    }

    func operations(in batchID: UUID) async -> [OperationRecord] {
        await services.journal.operations(in: batchID)
    }

    func cancelCurrentWork() {
        currentTask?.cancel()
    }

    // MARK: Voice

    func toggleListening() async {
        if recognizer.isListening {
            recognizer.stop()
            return
        }
        guard !isBusy else { return }
        speaker.stop()
        if !(await SpeechRecognizer.requestAuthorization()) {
            errorMessage = SpeechFailure.notAuthorized.localizedDescription
            return
        }
        do {
            transcript = ""
            result = nil
            phase = .listening
            try recognizer.start { [weak self] text, isFinal in
                guard let self else { return }
                self.transcript = text
                if isFinal {
                    self.phase = .idle
                    if text.isEmpty {
                        self.errorMessage = "I didn't hear anything. Tap the microphone and try again."
                    } else {
                        self.handle(utterance: text)
                    }
                }
            }
        } catch {
            phase = .idle
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Internals

    private func run(initialStatus: String,
                     _ work: @escaping @Sendable (@escaping @Sendable (OrganizeProgress) -> Void) async -> CommandResult) {
        guard currentTask == nil else {
            errorMessage = ServiceError.busy.localizedDescription
            return
        }
        phase = .working(initialStatus)
        result = nil
        let sink: @Sendable (OrganizeProgress) -> Void = { [weak self] progress in
            Task { @MainActor in self?.show(progress) }
        }
        currentTask = Task { [weak self] in
            let outcome = await work(sink)
            guard let self else { return }
            self.currentTask = nil
            self.result = outcome
            if let destination = outcome.destination { self.selectedTab = destination }
            await self.refresh()
            if self.settings.speakResponses {
                self.phase = .speaking
                await self.speaker.speak(outcome.message)
            }
            self.phase = .idle
        }
    }

    private func show(_ progress: OrganizeProgress) {
        guard case .working = phase else { return }
        switch progress {
        case .scanning: phase = .working("Looking through your files…")
        case .analyzing(let done, let total): phase = .working("Reading files… \(done) of \(total)")
        case .moving(let done, let total): phase = .working("Moving files… \(done) of \(total)")
        }
    }
}

import JarvisCore
import SwiftUI

struct HistoryView: View {
    @Environment(JarvisEngine.self) private var engine

    var body: some View {
        NavigationStack {
            Group {
                if engine.batches.isEmpty {
                    ContentUnavailableView("Nothing yet", systemImage: "clock.arrow.circlepath",
                                           description: Text("Every change JARVIS makes is recorded here, and can be undone."))
                } else {
                    List(engine.batches) { batch in
                        NavigationLink {
                            BatchDetailView(batch: batch)
                        } label: {
                            BatchRow(batch: batch, isLatestUndoable: engine.latestUndoableID == batch.id)
                        }
                    }
                }
            }
            .navigationTitle("History")
            .refreshable { await engine.refresh() }
        }
    }
}

private struct BatchRow: View {
    let batch: BatchRecord
    let isLatestUndoable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(batch.rootName).font(.headline)
            Text(batch.command).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            HStack {
                Text(batch.started, format: .dateTime.day().month().hour().minute())
                Spacer()
                if batch.undone != nil {
                    Label("Undone", systemImage: "arrow.uturn.backward")
                } else if batch.finished == nil {
                    Label("Interrupted", systemImage: "exclamationmark.triangle")
                } else if isLatestUndoable {
                    Label("Can undo", systemImage: "arrow.uturn.backward.circle")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct BatchDetailView: View {
    let batch: BatchRecord
    @Environment(JarvisEngine.self) private var engine
    @State private var operations: [OperationRecord] = []

    private var moves: [OperationRecord] { operations.filter { $0.kind == .move } }
    private var folders: [OperationRecord] { operations.filter { $0.kind == .createFolder } }

    var body: some View {
        List {
            Section {
                LabeledContent("Folder", value: batch.rootName)
                LabeledContent("Command", value: batch.command)
                LabeledContent("Files moved", value: "\(moves.filter { $0.status == .applied || $0.status == .undone || $0.status == .undoSkipped }.count)")
                LabeledContent("Folders created", value: "\(folders.filter { $0.status != .failed }.count)")
                if batch.undone != nil { LabeledContent("Status", value: "Undone") }
            }

            if engine.latestUndoableID == batch.id {
                Section {
                    Button("Undo this change", systemImage: "arrow.uturn.backward") {
                        engine.undo(batchID: batch.id)
                        engine.selectedTab = .talk
                    }
                    .disabled(engine.isBusy)
                } footer: {
                    Text("Moves every file back to where it was and removes only the empty folders this change created.")
                }
            }

            Section("Files") {
                ForEach(moves) { operation in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(operation.source?.string ?? "").font(.subheadline)
                        Label(operation.destination.string, systemImage: "arrow.turn.down.right")
                            .font(.footnote).foregroundStyle(.secondary)
                        if operation.status != .applied {
                            Text(statusText(operation)).font(.caption).foregroundStyle(.orange)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .navigationTitle(batch.rootName)
        .navigationBarTitleDisplayMode(.inline)
        .task { operations = await engine.operations(in: batch.id) }
    }

    private func statusText(_ operation: OperationRecord) -> String {
        let base: String = switch operation.status {
        case .planned: "Interrupted before it finished"
        case .applied: "Moved"
        case .failed: "Not moved"
        case .undone: "Moved back"
        case .undoSkipped: "Left in place by undo"
        }
        if let note = operation.note { return base + ": " + note }
        return base
    }
}

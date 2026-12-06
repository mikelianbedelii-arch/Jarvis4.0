import JarvisCore
import SwiftUI
import UniformTypeIdentifiers

extension PreparedOrganization: Identifiable {
    var id: UUID { folder.id }
}

struct FoldersView: View {
    @Environment(JarvisEngine.self) private var engine
    @State private var showPicker = false
    @State private var prepared: PreparedOrganization?

    var body: some View {
        NavigationStack {
            List {
                if engine.folders.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No folders yet").font(.headline)
                            Text("Add a folder and JARVIS can sort, rename and file everything inside it. iOS only lets an app see folders you choose, so this is the one place you grant access.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }

                ForEach(engine.folders) { folder in
                    FolderRow(folder: folder, availability: engine.folderAvailability[folder.id] ?? .available,
                              busy: engine.isBusy) {
                        Task { prepared = await engine.prepareOrganization(folder) }
                    }
                    .swipeActions {
                        Button("Remove") { Task { await engine.removeFolder(folder.id) } }
                            .tint(.gray)
                    }
                }

                Section {
                    EmptyView()
                } footer: {
                    Text("Removing a folder only stops JARVIS from managing it. Nothing inside is ever deleted.")
                }
            }
            .navigationTitle("Folders")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Folder", systemImage: "folder.badge.plus") { showPicker = true }
                        .accessibilityHint("Opens the Files picker so you can choose a folder for JARVIS to manage")
                }
            }
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url): Task { await engine.addFolder(url) }
                case .failure(let error): engine.errorMessage = error.localizedDescription
                }
            }
            .sheet(item: $prepared) { PlanPreviewSheet(prepared: $0) }
            .refreshable { await engine.refresh() }
        }
    }
}

private struct FolderRow: View {
    let folder: AuthorizedFolder
    let availability: FolderAvailability
    let busy: Bool
    let onPreview: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "folder.fill").foregroundStyle(.tint).accessibilityHidden(true)
                Text(folder.displayName).font(.headline)
            }
            switch availability {
            case .available:
                Button("Preview and organize", action: onPreview)
                    .buttonStyle(.bordered)
                    .disabled(busy)
                    .accessibilityLabel("Preview and organize \(folder.displayName)")
            case .unavailable(let reason):
                Label(reason, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 4)
    }
}

struct PlanPreviewSheet: View {
    let prepared: PreparedOrganization
    @Environment(JarvisEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    private var plan: OrganizationPlan { prepared.plan }

    var body: some View {
        NavigationStack {
            List {
                Section("Summary") {
                    LabeledContent("Files to move", value: "\(plan.moveCount)")
                    LabeledContent("Files to rename", value: "\(plan.renameCount)")
                    LabeledContent("New folders", value: "\(plan.folderCount)")
                    LabeledContent("Already in place", value: "\(plan.unchangedCount)")
                    if prepared.scan.totalSkipped > 0 {
                        LabeledContent("Left alone", value: "\(prepared.scan.totalSkipped)")
                    }
                    if prepared.scan.truncated {
                        Text("This folder is very large; only part of it was scanned. Run again to continue.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    ForEach(Array(plan.operations.prefix(60))) { operation in
                        VStack(alignment: .leading, spacing: 2) {
                            if let source = operation.source {
                                Text(source.string).font(.subheadline)
                                Label(operation.destination.string, systemImage: "arrow.turn.down.right")
                                    .font(.footnote).foregroundStyle(.secondary)
                            } else {
                                Label("New folder: \(operation.destination.string)", systemImage: "folder.badge.plus")
                                    .font(.subheadline)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text(plan.operations.count > 60 ? "First 60 of \(plan.operations.count) changes" : "Changes")
                } footer: {
                    Text("Nothing is deleted or overwritten. If a name is already taken, JARVIS picks a new one. You can undo the whole batch afterwards.")
                }
            }
            .navigationTitle(prepared.folder.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Organize") {
                        engine.selectedTab = .talk
                        engine.execute(prepared)
                        dismiss()
                    }
                    .disabled(plan.isEmpty)
                }
            }
        }
    }
}

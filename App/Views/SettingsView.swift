import Speech
import SwiftUI

struct SettingsView: View {
    @AppStorage(OrganizeSettings.onlyLooseFilesKey) private var onlyLooseFiles = false
    @AppStorage(OrganizeSettings.prefixDocumentDateKey) private var prefixDocumentDate = true
    @AppStorage(OrganizeSettings.speakResponsesKey) private var speakResponses = true

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Only files directly in the folder", isOn: $onlyLooseFiles)
                    Toggle("Put the document date in new names", isOn: $prefixDocumentDate)
                } header: {
                    Text("Organizing")
                } footer: {
                    Text("With the first option on, files already inside sub-folders are left exactly where they are. Only files with unhelpful names such as IMG_1234 or scan0012 are renamed; good names are kept.")
                }

                Section("Voice") {
                    Toggle("Speak responses", isOn: $speakResponses)
                    LabeledContent("Speech recognition", value: onDeviceSpeechStatus)
                }

                Section {
                    LabeledContent("Apple Intelligence", value: IntelligenceStatus.foundationModelsDescription)
                    LabeledContent("Text in images and scans", value: "On-device (Vision)")
                    LabeledContent("Network use", value: "None")
                } header: {
                    Text("On-device intelligence")
                } footer: {
                    Text("Without Apple Intelligence, JARVIS falls back to on-device language analysis and file metadata. File contents never leave this iPhone.")
                }

                Section("About") {
                    LabeledContent("Version", value: version)
                    Text("JARVIS never deletes or overwrites a file. Every change is recorded in History and can be undone. This is a pre-release build: see docs/LIMITATIONS.md in the repository for what is and is not verified.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
        }
    }

    private var onDeviceSpeechStatus: String {
        guard let recognizer = SFSpeechRecognizer() else { return "Not available for this language" }
        return recognizer.supportsOnDeviceRecognition ? "On-device" : "Not available on-device"
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }
}

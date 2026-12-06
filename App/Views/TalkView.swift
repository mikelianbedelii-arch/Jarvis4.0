import SwiftUI

struct TalkView: View {
    @Environment(JarvisEngine.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    if let notice = engine.startupNotice {
                        Label(notice, systemImage: "info.circle")
                            .font(.footnote)
                            .padding()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }

                    controlButton
                    statusLine

                    if !engine.transcript.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("You said").font(.caption).foregroundStyle(.secondary)
                            Text(engine.transcript).font(.title3)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }

                    if let result = engine.result {
                        ResultCard(result: result)
                    }

                    VStack(spacing: 12) {
                        TextField("Or type a command", text: $engine.typedCommand)
                            .textFieldStyle(.roundedBorder)
                            .submitLabel(.go)
                            .onSubmit { engine.submitTypedCommand() }
                            .disabled(engine.isBusy)
                            .accessibilityLabel("Type a command")
                        suggestions
                    }
                }
                .padding()
            }
            .navigationTitle("JARVIS")
        }
    }

    @ViewBuilder
    private var controlButton: some View {
        if engine.isBusy {
            Button {
                engine.cancelCurrentWork()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 128, height: 128)
                    .background(Color.orange, in: Circle())
            }
            .accessibilityLabel("Stop")
            .accessibilityHint("Stops the current task after the file being moved. Changes already made stay in History and can be undone.")
        } else {
            let listening = engine.phase == .listening
            Button {
                Task { await engine.toggleListening() }
            } label: {
                Image(systemName: listening ? "stop.fill" : "mic.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 128, height: 128)
                    .background(listening ? Color.red : Color.accentColor, in: Circle())
            }
            .accessibilityLabel(listening ? "Stop listening" : "Start listening")
            .accessibilityHint("Then say a command, for example: organize my downloads")
        }
    }

    private var statusLine: some View {
        Group {
            switch engine.phase {
            case .idle: Text("Tap the microphone and speak")
            case .listening: Text("Listening…")
            case .working(let status): Text(status)
            case .speaking: Text("Speaking…")
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .accessibilityLiveRegion()
    }

    private var suggestions: some View {
        VStack(spacing: 8) {
            ForEach(["Organize everything", "Undo the last change", "What did you do?"], id: \.self) { phrase in
                Button(phrase) { engine.handle(utterance: phrase) }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                    .disabled(engine.isBusy)
            }
        }
    }
}

private extension View {
    func accessibilityLiveRegion() -> some View {
        accessibilityAddTraits(.updatesFrequently)
    }
}

struct ResultCard: View {
    let result: CommandResult

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(result.message)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch result.kind {
        case .success: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .refusal: "hand.raised.fill"
        }
    }

    private var tint: Color {
        switch result.kind {
        case .success: .green
        case .info: .blue
        case .warning: .orange
        case .refusal: .red
        }
    }
}

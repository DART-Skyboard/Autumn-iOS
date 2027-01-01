import SwiftUI
import AutumnServices

// MARK: - Connectors + minimal grouped menu (iOS port of web CONNECTORS panel
// and minimal UI categories: Chat / Theming / Scene & View / Tools /
// Data & Account / Help). Presentation + wiring only; existing handlers kept.
struct ConnectorsSheet: View {
    @EnvironmentObject var chatVM: ChatViewModel
    @EnvironmentObject var themeVM: ThemeViewModel
    @EnvironmentObject var authVM: AuthViewModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var ergo = ErgoConnector.shared
    @State private var hfToken = ""
    @AppStorage("autumn.ergo.chat.v1") private var useErgoInChat = true
    @AppStorage("autumn.correction.notes.v1") private var showCorrectionNotes = false
    @AppStorage("autumn.debug.log.v1") private var debugLog = false
    @AppStorage(AutumnTTS.voiceDefaultsKey) private var selectedVoiceID = ""
    @State private var voiceOptions: [AutumnVoiceOption] = []
    @AppStorage("autumn_minimal_ui") private var minimalUI = true

    var body: some View {
        NavigationStack {
            List {
                Section("Connectors") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Ergo Shell64 — model source").font(.headline)
                        Text(ErgoConnector.bucketURL)
                            .font(.caption).foregroundColor(.secondary)
                            .lineLimit(2)
                        Text(ergo.status)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(ergo.connected ? .green : .secondary)
                        if let user = ergo.hfUsername {
                            Text("● Hugging Face signed in as \(user)")
                                .font(.caption).foregroundColor(.green)
                        }
                        Text("Connect needs no login — the Ergo bucket is public. Optional: paste your own HF token (kept only in this app session) for private buckets / rate limits. Chat prompts allocate through the grammar reference, look up decoded Ergo shell64 states, and train the native index. That is decoded-index lookup, not inference: Ergo cannot generate text yet (no tokenizer / forward pass / expert routing).")
                            .font(.caption).foregroundColor(.secondary)
                        HStack {
                            Button(ergo.connected ? "● Connected" : "Connect") {
                                Task { await ergo.connect() }
                            }
                            .disabled(ergo.connecting)
                            Button("Reconnect") { Task { await ergo.connect() } }
                                .disabled(ergo.connecting)
                            Button("Disconnect", role: .destructive) { ergo.disconnect() }
                                .disabled(!ergo.connected)
                        }
                        .buttonStyle(.bordered)
                        SecureField("HF token (optional)", text: $hfToken)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                        Button("Connect with token") {
                            Task { await ergo.connect(token: hfToken) }
                        }
                        .disabled(hfToken.isEmpty || ergo.connecting)
                        Toggle("Use Ergo in main chat (decoded-index lookup)", isOn: $useErgoInChat)
                        Toggle("Show “I read that as…” correction note", isOn: $showCorrectionNotes)
                    }
                    .padding(.vertical, 4)
                }

                Section("Native Shell64 (Ash Tree)") {
                    Text(Shell64Socket.shared.statusLine())
                        .font(.subheadline)
                    Text("The socket receives every source — prompts, voice, attachments, connectors, web — allocates by Tool Radian rules (±45°, db = both polarities), and condenses each interaction into the native index. Learned states persist on device and keep improving after other models disconnect.")
                        .font(.caption).foregroundColor(.secondary)
                }

                Section("Journal Cognition") {
                    Text(JournalCognition.shared.statusLine())
                        .font(.subheadline)
                    Text("The journal is a neural network; the shell64 index is its redundant twin. Either can rebuild the other's structural states. Raw text is journaled only with admin content learning on.")
                        .font(.caption).foregroundColor(.secondary)
                    Button("Optimize journal") { _ = JournalCognition.shared.optimize() }
                    Button("Sync redundancy (journal ↔ shell64)") {
                        _ = JournalCognition.shared.syncRedundancy()
                    }
                    Button("Reflect") { _ = JournalCognition.shared.reflect(threshold: 1) }
                }

                Section("Voice") {
                    Text("Current: \(AutumnTTS.shared.currentVoiceOption?.displayName ?? "System default")")
                        .font(.subheadline.weight(.semibold))
                    Picker("Autumn's voice", selection: $selectedVoiceID) {
                        Text("Best available (automatic)").tag("")
                        ForEach(voiceOptions) { option in
                            Text(option.displayName).tag(option.id)
                        }
                    }
                    .onChange(of: selectedVoiceID) { id in
                        AutumnTTS.shared.selectedVoiceIdentifier = id.isEmpty ? nil : id
                    }
                    Button("Preview voice") {
                        if selectedVoiceID.isEmpty {
                            AutumnTTS.shared.speak("Hello, I'm Autumn. This is how I'll sound when we talk.", emotion: .neutral)
                        } else {
                            AutumnTTS.shared.previewVoice(identifier: selectedVoiceID)
                        }
                    }
                    Text("For a much calmer, more natural voice, download an Enhanced or Premium English voice: iOS Settings → Accessibility → Spoken Content → Voices → English, then pick it here. Premium voices rank first automatically.")
                        .font(.caption).foregroundColor(.secondary)
                    Toggle("Debug log (sources, states, corrections)", isOn: $debugLog)
                    Text("Off by default: chat and speech stay grammatical conversation only. Behind-the-scenes logic goes to the journal/console.")
                        .font(.caption).foregroundColor(.secondary)
                }
                Section("Chat") {
                    Button(chatVM.callActive ? "End call" : "Start voice call") {
                        chatVM.toggleCall()
                    }
                    Button("Clear chat", role: .destructive) { chatVM.messages.removeAll() }
                }
                Section("Theming") {
                    Toggle("Minimal grouped UI", isOn: $minimalUI)
                    Text("Theme, art and palette live in the top chrome pills; this toggle persists your layout preference.")
                        .font(.caption).foregroundColor(.secondary)
                }
                Section("Scene & View") {
                    Text("Ash Canvas, BRPN scene and chat keep their splits — minimal UI only groups controls.")
                        .font(.caption).foregroundColor(.secondary)
                }
                Section("Data & Account") {
                    Text(authVM.githubConnected
                         ? "Signed in as \(authVM.githubUsername)\(authVM.adminAllowed ? " (admin)" : "")"
                         : "Guest — sign in from the profile menu to enable account connectors")
                        .font(.subheadline)
                }
                Section("Help") {
                    Text("Grammar: prompts are spell/grammar corrected locally before research. Voice: tap ☎ for call mode — talk, type and attach at the same time; only hang-up ends the call.")
                        .font(.caption).foregroundColor(.secondary)
                }
            }
            .navigationTitle("CONNECTORS")
            .onAppear {
                voiceOptions = AutumnTTS.voiceOptions()
                if selectedVoiceID.isEmpty {
                    selectedVoiceID = AutumnTTS.shared.selectedVoiceIdentifier ?? ""
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Call bar (web autumn-call.js port): mic / expand / hang-up,
// composer + attachments stay live, typed sends never end the call.
struct CallBar: View {
    @EnvironmentObject var chatVM: ChatViewModel
    @EnvironmentObject var themeVM: ThemeViewModel

    var body: some View {
        if chatVM.callActive {
            HStack(spacing: 14) {
                Circle()
                    .fill(chatVM.callMuted ? Color.gray : Color.green)
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 1) {
                    Text(chatVM.callStatusLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                    if chatVM.liveTranscript.isEmpty {
                        Text(chatVM.callTimerLabel + (chatVM.queuedCount > 0 ? " · \(chatVM.queuedCount) queued" : ""))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(themeVM.current.textSecondary)
                    } else {
                        // Interim voice transcript lives here in the
                        // Listening bar — never in the prompt field.
                        Text(chatVM.liveTranscript)
                            .font(.system(size: 12))
                            .foregroundColor(.white)
                            .lineLimit(2)
                    }
                }
                Spacer()
                Button { chatVM.toggleCallMute() } label: {
                    Image(systemName: chatVM.callMuted ? "mic.slash.fill" : "mic.fill")
                        .frame(width: 40, height: 40)
                }
                .accessibilityLabel(chatVM.callMuted ? "Unmute" : "Mute")
                Button { chatVM.callExpanded.toggle() } label: {
                    Image(systemName: chatVM.callExpanded
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 40, height: 40)
                }
                .accessibilityLabel(chatVM.callExpanded ? "Collapse call" : "Expand call")
                Button { chatVM.endCall() } label: {
                    Image(systemName: "phone.down.fill")
                        .foregroundColor(.white)
                        .frame(width: 48, height: 40)
                        .background(Color.red)
                        .cornerRadius(20)
                }
                .accessibilityLabel("Hang up")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial)
            .overlay(
                Rectangle().frame(height: 1)
                    .foregroundColor(themeVM.current.accent.opacity(0.25)),
                alignment: .top)
        }
    }
}

/// Expanded call orb: collapse returns to the bar, never hangs up.
struct CallOrbOverlay: View {
    @EnvironmentObject var chatVM: ChatViewModel
    @EnvironmentObject var themeVM: ThemeViewModel

    var body: some View {
        if chatVM.callActive && chatVM.callExpanded {
            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(themeVM.current.accent.opacity(chatVM.isSpeaking ? 0.45 : 0.2))
                        .frame(width: 120, height: 120)
                    Circle()
                        .stroke(themeVM.current.accent, lineWidth: 2)
                        .frame(width: 120, height: 120)
                    Image(systemName: chatVM.isListening ? "waveform" : "sparkles")
                        .font(.system(size: 36))
                        .foregroundColor(.white)
                }
                Text(chatVM.callStatusLabel)
                    .font(.headline).foregroundColor(.white)
                if !chatVM.liveTranscript.isEmpty {
                    Text(chatVM.liveTranscript)
                        .font(.callout).foregroundColor(.white)
                        .multilineTextAlignment(.center)
                }
                Text("Talk, type, or attach — all at once. Collapse keeps the call; only hang-up ends it.")
                    .font(.caption).foregroundColor(themeVM.current.textSecondary)
                    .multilineTextAlignment(.center)
                HStack(spacing: 16) {
                    Button("Collapse") { chatVM.callExpanded = false }
                        .buttonStyle(.bordered)
                    Button("Hang up", role: .destructive) { chatVM.endCall() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(24)
            .background(.ultraThinMaterial)
            .cornerRadius(24)
            .padding(20)
        }
    }
}

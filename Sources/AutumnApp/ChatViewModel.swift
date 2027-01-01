import SwiftUI
import AVFoundation
import Speech
import Vision
import LEATRCore
import AutumnServices

@MainActor
public final class ChatViewModel: ObservableObject {

    @Published public var messages: [ChatMessage] = []
    @Published public var inputText = ""
    @Published public var isThinking = false
    // TF154: real, reactive speaking state — AutumnTTS.isSpeaking is a
    // plain computed property (not @Published), so SwiftUI never redrew on
    // its own when speech started/stopped. Wired through TTS's existing
    // onSpeakingStart/onSpeakingFinish closures instead of polling.
    @Published public var isSpeaking = false
    private var currentSendTask: Task<Void, Never>?
    @Published public var currentEmotion: EmotionType = .neutral
    @Published public var currentBuoyancy: Double = 0.5
    @Published public var currentTool: NaturalTool = .maze
    @Published public var currentShell: BRPNShell = .maritime
    @Published public var sentienceState: SentienceState = .idle
    @Published public var isListening = false
    @Published public var errorMessage: String? = nil
    @Published public var pendingAttachments: [ChatAttachment] = []
    /// Behind-the-scenes log (sources/states/corrections/meta) — off by
    /// default; chat bubbles and speech carry grammatical conversation only.
    public var debugLogEnabled: Bool {
        UserDefaults.standard.bool(forKey: "autumn.debug.log.v1")
    }
    private var lastSpokenText = ""
    private var lastSpokenAt: Date?
    private func speakReply(_ text: String, emotion: EmotionType) {
        lastSpokenText = text
        lastSpokenAt = Date()
        tts.speak(text, emotion: emotion)
    }
    /// True when a transcript is Autumn hearing herself (e.g. her
    /// "tell me more" coming back through the mic).
    private func isOwnEcho(_ text: String) -> Bool {
        func norm(_ s: String) -> [String] {
            s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }
        }
        let heard = norm(text), spoken = norm(lastSpokenText)
        guard heard.count >= 2, !spoken.isEmpty else { return false }
        if let at = lastSpokenAt, !isSpeaking,
           Date().timeIntervalSince(at) > 20 { return false }
        let spokenSet = Set(spoken)
        let overlap = heard.filter { spokenSet.contains($0) }.count
        return Double(overlap) / Double(heard.count) >= 0.6
    }
    /// Strip a leading echo fragment (her last spoken words bleeding
    /// into the start of a real user utterance, e.g. "Concerned I
    /// know build me...") so only the user's words dispatch.
    private func stripEchoPrefix(_ text: String) -> String {
        let spoken = Set(lastSpokenText.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })
        guard !spoken.isEmpty else { return text }
        var words = text.split(separator: " ").map(String.init)
        var stripped = 0
        while words.count > 2, stripped < 3,
              spoken.contains(words[0].lowercased()
                .trimmingCharacters(in: .punctuationCharacters)) {
            words.removeFirst(); stripped += 1
        }
        return words.joined(separator: " ")
    }
    private var lastVoiceSentText = ""
    private var lastVoiceSentAt: Date?
    /// Long-press context menu state: reply quote + edit-in-place target.
    @Published public var replyContext: String? = nil
    @Published public var editingMessageID: UUID? = nil

    public func deleteMessage(_ id: UUID) {
        messages.removeAll { $0.id == id }
        if editingMessageID == id { editingMessageID = nil; inputText = "" }
    }
    public func beginReply(to message: ChatMessage) {
        replyContext = String(message.content.prefix(160))
    }
    public func beginEdit(_ message: ChatMessage) {
        editingMessageID = message.id
        inputText = message.content
    }
    public func resend(_ message: ChatMessage) {
        guard !message.content.isEmpty else { return }
        enqueuePrompt(text: message.content, attachments: [], source: "typed")
    }

    // MARK: — Call mode (web autumn-call.js port)
    // Persistent call: voice, typed prompts and attachments merge into one
    // ordered queue; composer stays live; only hang-up ends the call.
    @Published public var callActive = false
    @Published public var callMuted = false
    @Published public var callExpanded = false
    @Published public var queuedCount = 0
    private var callStartedAt: Date?
    private var callTimer: Timer?
    @Published public var callElapsed: TimeInterval = 0
    /// Unified ordered allocation queue: voice finals, typed prompts
    /// and attachment sends all enter here in arrival order. Sources
    /// keep listening/typing concurrently; dispatch is sequential so
    /// no source blocks or clobbers another. The composer field is
    /// text-only — voice never writes into it.
    struct QueuedPrompt {
        let text: String
        let attachments: [ChatAttachment]
        let source: String // voice | typed | attachment
    }
    private var promptQueue: [QueuedPrompt] = []
    private var queueDraining = false
    private var resumeRemainder: String?

    public func enqueuePrompt(text: String, attachments: [ChatAttachment],
                              source: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }
        // Barge-in: a prompt arriving while Autumn speaks stops her
        // speech; the prompt still takes its ordered place in queue.
        if isSpeaking { tts.stop(); isSpeaking = false }
        promptQueue.append(QueuedPrompt(text: trimmed,
                                        attachments: attachments,
                                        source: source))
        queuedCount = promptQueue.count
        drainPromptQueue()
    }

    private func drainPromptQueue() {
        guard !queueDraining else { return }
        queueDraining = true
        currentSendTask = Task {
            while !self.promptQueue.isEmpty {
                let next = self.promptQueue.removeFirst()
                self.queuedCount = self.promptQueue.count
                await self.send(overrideText: next.text,
                                overrideAttachments: next.attachments,
                                source: next.source)
            }
            self.queueDraining = false
        }
    }

    public var callStatusLabel: String {
        if callMuted { return "Muted" }
        if isSpeaking { return "Speaking" }
        if isThinking { return "Thinking" }
        if isListening { return "Listening" }
        return "On call — type or talk"
    }
    public var callTimerLabel: String {
        let s = Int(callElapsed)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    public func toggleCall() { callActive ? endCall() : startCall() }

    public func startCall() {
        callActive = true
        callMuted = false
        callStartedAt = Date()
        callElapsed = 0
        callTimer?.invalidate()
        callTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let start = self.callStartedAt else { return }
                self.callElapsed = Date().timeIntervalSince(start)
            }
        }
        if !isListening { startListening() }
    }

    public func endCall() {
        callActive = false
        callExpanded = false
        callTimer?.invalidate()
        callTimer = nil
        // Hang-up ends the call only; a recognized final still
        // dispatches into chat/allocation, queued prompts continue.
        flushPendingVoice()
        liveTranscript = ""
        if isListening { stopListening() }
        tts.stop()
        isSpeaking = false
    }

    public func toggleCallMute() {
        callMuted.toggle()
        if callMuted {
            if isListening { stopListening() }
        } else if callActive && !isListening {
            startListening()
        }
    }

    public var memoryOwner: String = "guest"
    public var sessionSID: String = String(UUID().uuidString.prefix(8)).lowercased()

    private var reasoningProvider: any ReasoningProvider = LEATROnlyProvider()
    private let tts = AutumnTTS.shared
    private let maxMemory = 40

    public init() {
        // TF154: reflect TTS's real start/finish into a @Published property
        // so the stop/send button actually redraws when speech begins or
        // ends, rather than only when a new message is processed.
        tts.onSpeakingStart = { [weak self] in
            DispatchQueue.main.async { self?.isSpeaking = true }
        }
        tts.onSpeakingFinish = { [weak self] in
            DispatchQueue.main.async { self?.isSpeaking = false }
        }
    }

    public func configure(apiKey: String?) {
        // Autumn runs only on her own LEATR engine (Apple Intelligence where available).
        if #available(iOS 26.0, *) {
            reasoningProvider = AppleIntelligenceProvider()
        } else {
            reasoningProvider = LEATROnlyProvider()
        }
    }

    public func injectAndSend(_ text: String) async {
        enqueuePrompt(text: text, attachments: [], source: "typed")
    }

    // MARK: — Send (grammar-first, same loop as web processForChat)
    public func importFiles(from urls: [URL]) {
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.lowercased()
            let name = url.lastPathComponent
            let stored = UUID().uuidString + (ext.isEmpty ? "" : ".\(ext)")
            let dest = ChatAttachment.directory.appendingPathComponent(stored)
            do {
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.copyItem(at: url, to: dest)
                pendingAttachments.append(ChatAttachment(
                    fileName: name,
                    ext: ext,
                    kind: ChatAttachment.kind(for: ext),
                    storedName: stored
                ))
            } catch {
                errorMessage = "Attach failed: \(name)"
            }
        }
    }

    public func removePending(_ id: UUID) {
        if let a = pendingAttachments.first(where: { $0.id == id }) {
            try? FileManager.default.removeItem(at: a.fileURL)
        }
        pendingAttachments.removeAll { $0.id == id }
    }

    public func send(overrideText: String? = nil,
                     overrideAttachments: [ChatAttachment]? = nil,
                     source: String = "prompt") async {
        let text = (overrideText ?? inputText).trimmingCharacters(in: .whitespacesAndNewlines)
        let files = overrideAttachments ?? (overrideText == nil ? pendingAttachments : [])
        guard !text.isEmpty || !files.isEmpty else { return }
        if overrideText == nil {
            inputText = ""
            pendingAttachments = []
            if let editID = editingMessageID,
               let idx = messages.firstIndex(where: { $0.id == editID }) {
                messages[idx].content = text
                editingMessageID = nil
            }
        }
        let replyQuote = replyContext
        replyContext = nil

        // TF154: was echoing raw filenames (autumn-pick-<uuid>...) both in
        // the chat bubble and into what GrammarEngine sees — ugly and,
        // worse, spoken back by TTS. The bubble now shows only the actual
        // message text (the thumbnail/stack already shows what's
        // attached, no text placeholder needed); GrammarEngine gets a
        // plain kind/count signal instead of names, e.g. "[2 images
        // attached]", so a reply can still reference that something was
        // attached without ever surfacing a filename.
        // Shell64 socket: grammar-correct first, allocate by Tool Radian
        // rules, research (Ergo/native), then learn from the interaction.
        let allocation = Shell64Socket.shared.allocate(text, source: source)
        // Core order of operations: buoyancy -> tools -> emotion ->
        // 63 checks -> data kind -> 25 orders ladder -> solution.
        // The 3D tree executes this trace, then reflexes to default.
        let ashOrder = AshOrder.execute(
            text, mediaKinds: files.map { $0.kind.rawValue })
        NotificationCenter.default.post(
            name: .ashOrderExecution, object: nil,
            userInfo: ["trace": ashOrder.trace])
        if debugLogEnabled, let note = allocation.correctionNote, !text.isEmpty {
            messages.append(ChatMessage(role: .assistant, content: note, isInternal: false))
        }
        let display = text
        let kindCounts = Dictionary(grouping: files, by: { $0.kind }).mapValues(\.count)
        let kindSummary = kindCounts.map { kind, count in
            count == 1 ? "\(count) \(kind.rawValue)" : "\(count) \(kind.rawValue)s"
        }.joined(separator: ", ")
        let corrected = text.isEmpty ? display : allocation.correctedText
        var grammar = files.isEmpty ? corrected : (corrected.isEmpty ? "[\(kindSummary) attached]" : corrected + "\n\n[\(kindSummary) attached]")
        if let replyQuote, !replyQuote.isEmpty {
            grammar = "Replying to: \"" + replyQuote + "\"\n\n" + grammar
        }

        let userMsg = ChatMessage(role: .user, content: display, attachments: files)
        messages.append(userMsg)

        let lc = text.lowercased()
        let isSync = lc.range(of: #"\b(backup|back up|sync memory|sync memories|sync all|sync everything|sync my memory|sync the memory|memory sync|commit memory|archive memory|save memory|save data|save all|save to github|sync to github|force save|push memory|push to github)\b"#, options: .regularExpression) != nil
        if isSync {
            isThinking = true
            let save = await AutumnMemorySync.saveAllNow(
                username: memoryOwner,
                sessionUID: sessionSID,
                messages: messages,
                mathJSON: Self.mathSnapshotJSON()
            )
            switch save {
            case .success(let msg):
                messages.append(ChatMessage(role: .assistant, content: msg))
            case .failure(let err):
                messages.append(ChatMessage(role: .assistant, content: "Save failed: \(err.localizedDescription)"))
            }
            isThinking = false
            sentienceState = .idle
            return
        }

        if MathIntent.wantsLatexCanvas(text) {
            let seed = MathIntent.seed(for: text)
            NotificationCenter.default.post(name: .autumnLatexCanvas, object: seed)
        } else if MathIntent.wantsMathSolver(text) {
            NotificationCenter.default.post(name: .autumnMathSolver, object: text)
        }

        // Agent / team / Tool Radian commands are answered right here in the main chat (same handler as the Agents console).
        if AshAgentsModel.isCommand(text) {
            isThinking = true
            let r = await AshAgentsModel.shared.answer(text)
            AshAgentsModel.shared.record(text, r)
            let ashSuffix = debugLogEnabled ? (r.program.map { "\n\n[Ash program]\n" + $0 } ?? "") : ""
            messages.append(ChatMessage(role: .assistant, content: r.text + ashSuffix))
            isThinking = false
            sentienceState = .idle
            return
        }

        // Intent routing (web classifyIntent parity): creative /
        // follow-up / definition / greeting compose grammatical
        // conversation locally — guest or signed-in alike, no
        // disambiguation, correction note, meta, or cards. The
        // interaction still allocates, learns, and journals.
        let intent = IntentRouter.classifyIntent(allocation.correctedText)
        // Explicit HF/Ergo request actually consults the connector —
        // public connect + manifest for guests, no login required —
        // instead of merely naming it. (web 7c22599)
        // Lean on Ergo/HF: explicit request, instruction/preference,
        // open conversation, attachments, or standing preference all
        // consult the public connector (no login required).
        let leanErgo = IntentRouter.explicitSource(allocation.correctedText) == "ergo"
            || intent == .instruction || intent == .conversation
            || !files.isEmpty
            || (IntentRouter.sourcePreference()?["lean"] as? String) == "ergo"
        if leanErgo, !ErgoConnector.shared.connected {
            await ErgoConnector.shared.connect()
        }
        // Attachment utilization: analyse concepts/palette/composition
        // (+ OCR text) and answer conversationally from that material,
        // varied per image — never the same generic deflection.
        // Generation requests fall through to existing paths; making
        // media stays with the user's Intuition/FRAX tool.
        if !files.isEmpty,
           text.range(of: #"\b(generate|create|draw|paint|render|make me|new version|variation)\b"#,
                      options: [.regularExpression, .caseInsensitive]) == nil {
            isThinking = true
            sentienceState = .thinking
            let reply = await Self.attachmentReply(files: files, prompt: text)
            Shell64Socket.shared.learn(allocation.states)
            JournalCognition.shared.observe(
                allocation.correctedText.isEmpty
                    ? "attachment: " + kindSummary : allocation.correctedText,
                allocation: allocation)
            let clean = IntentRouter.stripMeta(reply)
            messages.append(ChatMessage(role: .assistant, content: clean))
            isThinking = false
            sentienceState = .idle
            speakReply(clean, emotion: currentEmotion)
            autosaveIfNeeded()
            return
        }
        // Open conversation / instruction: substantive compose leaning
        // on Ergo + reference material (assimilation retrieval woven
        // in), never GrammarEngine deflection or greeting reset.
        if intent == .conversation || intent == .instruction {
            isThinking = true
            sentienceState = .thinking
            var material: [String] = []
            if intent == .conversation {
                var research = Assimilation.Research()
                research.journalTexts = JournalCognition.shared.entries
                    .compactMap { $0.text }.suffix(20).map { $0 }
                if ErgoConnector.shared.connected {
                    // Ergo inference primary: operate the index,
                    // decoded material steers analysis + compose.
                    research.ergoTexts = await ErgoConnector.shared
                        .converse(prompt: allocation.correctedText)
                }
                let got = Assimilation.retrieve(
                    prompt: allocation.correctedText, intent: intent,
                    research: research)
                material = got.items.map { $0.text }
            }
            let reply = intent == .instruction
                ? IntentRouter.composeInstructionAck(prompt: allocation.correctedText)
                : IntentRouter.composeOpen(
                    prompt: allocation.correctedText, material: material,
                    seedHint: "native:\(Shell64Socket.shared.learnedCount)"
                        + ";ergo:\(ErgoConnector.shared.connected)")
            Shell64Socket.shared.learn(allocation.states)
            JournalCognition.shared.observe(allocation.correctedText, allocation: allocation)
            if let insight = JournalCognition.shared.reflect() {
                messages.append(ChatMessage(role: .assistant, content: insight, isInternal: true))
            }
            let clean = IntentRouter.stripMeta(reply)
            messages.append(ChatMessage(role: .assistant, content: clean))
            isThinking = false
            sentienceState = .idle
            speakReply(clean, emotion: currentEmotion)
            autosaveIfNeeded()
            return
        }
        // News: real dated headlines, composed directly.
        if intent == .factual,
           IntentRouter.isNewsPrompt(allocation.correctedText) {
            let headlines = await WebResearch.fetchHeadlines()
            if let news = IntentRouter.composeNews(headlines: headlines) {
                isThinking = true
                Shell64Socket.shared.learn(allocation.states)
                JournalCognition.shared.observe(allocation.correctedText, allocation: allocation)
                let clean = IntentRouter.stripMeta(news)
                messages.append(ChatMessage(role: .assistant, content: clean))
                isThinking = false
                sentienceState = .idle
                speakReply(clean, emotion: currentEmotion)
                autosaveIfNeeded()
                return
            }
        }
        // Assimilation (web cfee0d3): retrieve from training-tree
        // library index + topic packs + journal + native + Ergo,
        // compose FROM that material. Creator questions keep the
        // direct-answer path below; thin material falls through.
        if intent.kind == "creative" || intent.kind == "definition"
            || (intent == .factual
                && IntentRouter.creatorQuestion(allocation.correctedText) == nil) {
            var research = Assimilation.Research()
            research.journalTexts = JournalCognition.shared.entries
                .compactMap { $0.text }.suffix(20).map { $0 }
            let knownNow = Shell64Socket.shared.knownStates(matching: allocation)
            if !knownNow.isEmpty {
                research.nativeTexts = ["The native index remembers "
                    + knownNow.map { $0.notation }.joined(separator: ", ") + "."]
            }
            if ErgoConnector.shared.connected {
                research.ergoTexts = await ErgoConnector.shared
                    .converse(prompt: allocation.correctedText)
            }
            // Web-research layer (news/factual/definition): Wikipedia
            // REST search+summary, public, timeout-bounded, fallback
            // to local material. Provenance debug-only.
            if intent == .factual || intent.kind == "definition" {
                research.webTexts = await WebResearch.fetch(
                    prompt: allocation.correctedText)
            }
            if let built = Assimilation.compose(
                prompt: allocation.correctedText, intent: intent,
                research: research,
                seedHint: "native:\(Shell64Socket.shared.learnedCount)") {
                isThinking = true
                sentienceState = .thinking
                if case let .creative(form, topic, bedtime) = intent {
                    IntentRouter.rememberAssimilatedCreative(
                        form: form, topic: built.topic ?? topic,
                        bedtime: bedtime, text: built.text,
                        hero: built.hero, gift: built.gift, place: built.place)
                }
                // Condense interaction back into journal + native.
                Shell64Socket.shared.learn(allocation.states)
                JournalCognition.shared.observe(allocation.correctedText, allocation: allocation)
                if let insight = JournalCognition.shared.reflect() {
                    messages.append(ChatMessage(role: .assistant, content: insight, isInternal: true))
                }
                if debugLogEnabled {
                    let prov = built.material.items.map { $0.source }
                    let refs = built.material.libRefs.prefix(3)
                        .map { "\($0.tree)/\($0.topic): \($0.title)" }
                    messages.append(ChatMessage(role: .assistant,
                        content: "Assimilated from: "
                            + Array(Set(prov)).sorted().joined(separator: ", ")
                            + "; library refs \(Assimilation.libraryRefCount)"
                            + (refs.isEmpty ? "" : "; " + refs.joined(separator: " | "))
                            + (built.material.trees.isEmpty ? ""
                               : "; trees " + built.material.trees.joined(separator: ",")),
                        isInternal: false))
                }
                let clean = IntentRouter.stripMeta(built.text)
                messages.append(ChatMessage(role: .assistant, content: clean))
                isThinking = false
                sentienceState = .idle
                speakReply(clean, emotion: currentEmotion)
                autosaveIfNeeded()
                return
            }
        }
        // Recap reliability: a story visible in chat recaps even if
        // stored context was cleared.
        if intent == .followup, !IntentRouter.hasLastCreative,
           let shown = messages.last(where: {
               $0.role == .assistant && $0.content.contains("Once upon a time")
           }) {
            IntentRouter.rememberExternalCreative(text: shown.content)
        }
        // Factual direct answer from static core facts first
        // (e.g. "Who wrote Romeo and Juliet?" -> Shakespeare),
        // before any lookup extract can recite an adaptation.
        if intent == .factual,
           let direct = IntentRouter.composeFactual(prompt: allocation.correctedText) {
            isThinking = true
            Shell64Socket.shared.learn(allocation.states)
            JournalCognition.shared.observe(allocation.correctedText, allocation: allocation)
            if debugLogEnabled {
                messages.append(ChatMessage(role: .assistant,
                    content: "Source plan: " + IntentRouter.sourcePlan(
                        intent: intent, prompt: allocation.correctedText)
                        .joined(separator: " > "),
                    isInternal: false))
            }
            let clean = IntentRouter.stripMeta(direct)
            messages.append(ChatMessage(role: .assistant, content: clean))
            isThinking = false
            sentienceState = .idle
            speakReply(clean, emotion: currentEmotion)
            autosaveIfNeeded()
            return
        }
        if intent.composesLocally,
           let reply = IntentRouter.composeLocalReply(
               prompt: allocation.correctedText, intent: intent,
               allocation: allocation) {
            isThinking = true
            sentienceState = .thinking
            Shell64Socket.shared.learn(allocation.states)
            JournalCognition.shared.observe(allocation.correctedText, allocation: allocation)
            if let insight = JournalCognition.shared.reflect() {
                messages.append(ChatMessage(role: .assistant, content: insight, isInternal: true))
            }
            if debugLogEnabled {
                messages.append(ChatMessage(role: .assistant,
                    content: "Intent: \(intent.kind); source plan: "
                        + IntentRouter.sourcePlan(intent: intent,
                            prompt: allocation.correctedText).joined(separator: " > ")
                        + (ErgoConnector.shared.connected ? "; Ergo consulted." : "."),
                    isInternal: false))
            }
            let clean = IntentRouter.stripMeta(reply)
            messages.append(ChatMessage(role: .assistant, content: clean))
            isThinking = false
            sentienceState = .idle
            speakReply(clean, emotion: currentEmotion)
            autosaveIfNeeded()
            return
        }

        // Thin factual material: sources may have been consulted
        // (Ergo/native) but nothing entered compose — that was the
        // deflection bug. Compose substantively from open material
        // instead of falling through to a generic GrammarEngine reply.
        if intent == .factual {
            isThinking = true
            sentienceState = .thinking
            var research = Assimilation.Research()
            research.journalTexts = JournalCognition.shared.entries
                .compactMap { $0.text }.suffix(20).map { $0 }
            let got = Assimilation.retrieve(
                prompt: allocation.correctedText, intent: intent,
                research: research)
            let reply = IntentRouter.composeOpen(
                prompt: allocation.correctedText,
                material: got.items.map { $0.text },
                seedHint: "ergo:\(ErgoConnector.shared.connected)")
            Shell64Socket.shared.learn(allocation.states)
            JournalCognition.shared.observe(allocation.correctedText, allocation: allocation)
            let clean = IntentRouter.stripMeta(reply)
            messages.append(ChatMessage(role: .assistant, content: clean))
            isThinking = false
            sentienceState = .idle
            speakReply(clean, emotion: currentEmotion)
            autosaveIfNeeded()
            return
        }

        isThinking = true
        sentienceState = .reflexing

        // TF118: route to a real, computed answer for anything with an actual
        // capability behind it — see WeatherIntent's own doc comment for why
        // this matters more than it might look (a template can never be a
        // real answer to a factual question; only fetched data can).
        if WeatherIntent.wantsWeather(text) {
            let weatherReply = await WeatherIntent.answer()
            let turn = await GrammarEngine.shared.processForChat(grammar, facts: ["_memoryOwner": memoryOwner])
            guard !Task.isCancelled else { isThinking = false; sentienceState = .idle; return }
            currentEmotion = turn.emotion
            currentBuoyancy = turn.buoyancy
            currentTool = turn.tool
            currentShell = turn.shell
            AshRadian.live = AshRadian.Context(emotion: currentEmotion.rawValue, shell: AshRadian.shortShell(currentShell))   // same emotion/shell feed Tool Radian from either window
            sentienceState = .idle
            var assistantMsg = ChatMessage(role: .assistant, content: weatherReply)
            assistantMsg.leatrMeta = LexicalMetadata(
                toolRoute: turn.tool.displayName,
                buoyancy: turn.buoyancy,
                emotion: turn.emotion.rawValue,
                shell: turn.shell.displayName,
                expressionLayer: turn.sentenceType
            )
            messages.append(assistantMsg)
            isThinking = false
            speakReply(weatherReply, emotion: turn.emotion)
            let owner = memoryOwner
            let sid = sessionSID
            Task.detached(priority: .background) {
                if PrivacyChoices.shareJournal { await AutumnGASClient.shared.writeJournal(uid: owner, thought: text, reply: weatherReply, emotion: turn.emotion.rawValue, buoyancy: turn.buoyancy) }
                if PrivacyChoices.sharePresence { await AutumnGASClient.shared.writeSession(uid: owner, sid: sid, extra: ["emotion": turn.emotion.rawValue, "tool": turn.tool.displayName]) }
            }
            autosaveIfNeeded()
            return
        }

        let turn = await GrammarEngine.shared.processForChat(grammar, facts: ["_memoryOwner": memoryOwner])
        currentEmotion = turn.emotion
        currentBuoyancy = turn.buoyancy
        currentTool = turn.tool
        currentShell = turn.shell
        AshRadian.live = AshRadian.Context(emotion: currentEmotion.rawValue, shell: AshRadian.shortShell(currentShell))   // same emotion/shell feed Tool Radian from either window
        sentienceState = .thinking

        // TF154: stop button cancels the wrapping Task — checked here so a
        // reply that finished computing after the user hit stop never gets
        // displayed or spoken. The computation itself already ran (LEATR
        // processing isn't internally interruptible), but nothing from it
        // reaches the chat or TTS once cancelled.
        guard !Task.isCancelled else {
            isThinking = false
            sentienceState = .idle
            return
        }

        let inner = ChatMessage(role: .assistant, content: turn.innerThought, isInternal: true)
        messages.append(inner)

        // Learn into the native index; name sources like the web socket.
        let known = Shell64Socket.shared.knownStates(matching: allocation)
        Shell64Socket.shared.learn(allocation.states)
        // Journal cognition: observe every interaction (structural by
        // default), reflect on recurring patterns, keep redundancy synced.
        JournalCognition.shared.observe(allocation.correctedText, allocation: allocation)
        if let insight = JournalCognition.shared.reflect() {
            messages.append(ChatMessage(role: .assistant, content: insight, isInternal: true))
        }
        if !files.isEmpty {
            Shell64Socket.shared.learn(allocation.states.map {
                Shell64State(tool: $0.tool, shell: $0.shell, angle: $0.angle,
                             bothPolarities: $0.bothPolarities, seen: 1, source: "media")
            })
        }
        let useErgo = UserDefaults.standard.object(forKey: "autumn.ergo.chat.v1") as? Bool ?? true
        var sources = ["Native Shell64 index (\(known.count) known state(s); \(Shell64Socket.shared.learnedCount) learned)"]
        if useErgo && ErgoConnector.shared.connected {
            sources.insert("Ergo Shell64 (decoded-index lookup — not inference)", at: 0)
        }
        // Grammatical conversation only in the bubble and in speech.
        // Sources/states/lookup labels go to the debug log (off by default).
        // stripMeta: disambiguation / correction-note / meta never surface.
        let response = IntentRouter.stripMeta(turn.reply)
        if debugLogEnabled {
            messages.append(ChatMessage(role: .assistant,
                content: "Sources used: " + sources.joined(separator: ", ")
                    + " — via the shell64 socket; this interaction was condensed into the native index.",
                isInternal: false))
        }

        // Ash Star 3D — never dump geometry or user chat as the star thought.
        let low = (text + " " + response).lowercased()
        if text.uppercased().contains("[ASHSTAR") || low.contains("ash star") || low.contains("send me a star") || low.contains("send a star") {
            NotificationCenter.default.post(name: .autumnAshStar, object: nil)
        }

        var assistantMsg = ChatMessage(role: .assistant, content: response)
        assistantMsg.leatrMeta = LexicalMetadata(
            toolRoute: turn.tool.displayName,
            buoyancy: turn.buoyancy,
            emotion: turn.emotion.rawValue,
            shell: turn.shell.displayName,
            expressionLayer: turn.sentenceType
        )
        messages.append(assistantMsg)
        isThinking = false
        sentienceState = .idle

        speakReply(response, emotion: turn.emotion)

        let owner = memoryOwner
        let sid = sessionSID
        Task.detached(priority: .background) {
            if PrivacyChoices.shareJournal {   // opt-in: Profile > Privacy
                await AutumnGASClient.shared.writeJournal(
                    uid: owner,
                    thought: text,
                    reply: response,
                    emotion: turn.emotion.rawValue,
                    buoyancy: turn.buoyancy
                )
                await AutumnGASClient.shared.writeSession(uid: owner, sid: sid, extra: [
                    "emotion": turn.emotion.rawValue,
                    "tool": turn.tool.displayName
                ])
                if let gap = turn.studyGap {
                    await AutumnGASClient.shared.writeStudyGap(uid: owner, word: gap, context: text)
                }
            }
            await AutumnGASClient.shared.pingPresence(
                message: text,
                response: response,
                emotion: turn.emotion.rawValue,
                buoyancy: turn.buoyancy,
                uid: owner,
                sid: sid
            )
        }
        autosaveIfNeeded()
    }

    // MARK: — Stop / send toggle
    // TF154: the composer's button is a send button when idle, and a stop
    // button whenever there's something to interrupt — either Autumn is
    // still processing, or she's speaking the previous reply out loud
    // (someone who's heard enough of a long answer should be able to cut
    // it off, not just wait it out). Tapping stop cancels the in-flight
    // send() and halts speech; the button reverts to send immediately,
    // ready to take a new message to pick up from there.
    public var isBusyOrSpeaking: Bool { isThinking || isSpeaking }

    public func sendTapped() {
        // Typed text + pending attachments enter the unified queue in
        // arrival order with voice finals; neither blocks the other.
        // Composer is text-only and clears only its own typed content.
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = pendingAttachments
        guard !text.isEmpty || !files.isEmpty else { return }
        inputText = ""
        pendingAttachments = []
        if let editID = editingMessageID,
           let idx = messages.firstIndex(where: { $0.id == editID }) {
            messages[idx].content = text
            editingMessageID = nil
        }
        enqueuePrompt(text: text, attachments: files,
                      source: files.isEmpty ? "typed" : "attachment")
    }

    public func stopProcessingOrSpeaking() {
        currentSendTask?.cancel()
        currentSendTask = nil
        tts.stop()
        isThinking = false
        isSpeaking = false
        sentienceState = .idle
    }

    // MARK: — Voice input
    public func toggleListening() {
        isListening ? stopListening() : startListening()
    }

    private var recognizer: SFSpeechRecognizer?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioEngine = AVAudioEngine()
    private var backgroundStopObserver: NSObjectProtocol?

    // MARK: — VAD (voice activity detection)
    // Fixes "mic picks up at the slightest sound, then drops when voice
    // stops": adaptive noise floor, hysteresis (separate on/off
    // thresholds), brief-noise rejection, ~1s hangover before endpoint,
    // and a raised threshold while TTS speaks (echo handling) so Autumn
    // doesn't hear herself. Listening state stays stable through pauses.
    @Published public var voiceActive = false
    @Published public var liveTranscript = ""
    private var noiseFloor: Float = 0.002
    private var speechStartedAt: Date?
    private var lastSpeechAt: Date?
    private var endpointTimer: Timer?
    private var lastTranscriptChangeAt: Date?

    private func processAudioLevel(_ rms: Float) {
        // Adapt noise floor slowly toward quiet levels only.
        if rms < noiseFloor * 2 {
            noiseFloor = noiseFloor * 0.95 + rms * 0.05
            noiseFloor = max(0.0005, min(0.05, noiseFloor))
        }
        // Echo handling: while Autumn speaks, require much louder input
        // (real barge-in) before treating it as user speech.
        let echoBoost: Float = 1.0 // AEC (voiceChat + voice-processing IO) removes her echo; VAD never deafens during TTS
        let onThreshold = max(noiseFloor * 4, 0.012) * echoBoost
        let offThreshold = max(noiseFloor * 2, 0.006) * echoBoost
        let now = Date()
        if !voiceActive && rms > onThreshold {
            // Brief-noise rejection: require sustained level ~250ms.
            if speechStartedAt == nil { speechStartedAt = now }
            if let start = speechStartedAt, now.timeIntervalSince(start) >= 0.12 {
                voiceActive = true
                lastSpeechAt = now
                if isSpeaking {
                    // Genuine barge-in over TTS.
                    tts.stop()
                    isSpeaking = false
                }
            }
        } else if voiceActive {
            if rms > offThreshold {
                lastSpeechAt = now
            }
            // Hangover: stay "in speech" ~1s after level drops.
            if let last = lastSpeechAt, now.timeIntervalSince(last) > 1.0 {
                voiceActive = false
                speechStartedAt = nil
                scheduleEndpoint()
            }
        } else if rms <= onThreshold {
            speechStartedAt = nil
        }
    }

    /// After VAD hangover / transcript stability, the voice final posts
    /// directly as a chat message via the unified queue — no Send tap,
    /// and the text-only composer is never touched by voice.
    /// Endpoint decision (pure, testable): a transcript that has been
    /// stable long enough IS the final, even if VAD still reports
    /// voiceActive (ambient level above the off-threshold kept
    /// lastSpeechAt fresh forever, hangover never fired, and the old
    /// timer returned without rescheduling — the recognized final
    /// was dropped and never reached chat/allocation).
    static func voiceEndpointReady(stableFor: TimeInterval,
                                   voiceActive: Bool) -> Bool {
        if !voiceActive { return stableFor >= 0.5 }
        return stableFor >= 1.2
    }

    private func scheduleEndpoint(delay: TimeInterval = 0.6) {
        endpointTimer?.invalidate()
        endpointTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isListening else { return }
                let text = self.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                let stableFor = self.lastTranscriptChangeAt
                    .map { Date().timeIntervalSince($0) } ?? 999
                guard Self.voiceEndpointReady(stableFor: stableFor,
                                              voiceActive: self.voiceActive) else {
                    // Never drop the final: keep checking until the
                    // transcript is stable enough to dispatch.
                    self.scheduleEndpoint(delay: 0.4)
                    return
                }
                self.voiceActive = false
                self.speechStartedAt = nil
                self.autoSendVoice(text)
            }
        }
    }

    /// Flush any recognized-but-unsent transcript into the same
    /// allocation queue typed prompts use (hang-up / mic-off /
    /// recognition error must not swallow a final).
    private func flushPendingVoice() {
        let text = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        autoSendVoice(text, restart: false)
    }

    private func autoSendVoice(_ raw: String, restart: Bool = true) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if text == lastVoiceSentText, let at = lastVoiceSentAt,
           Date().timeIntervalSince(at) < 3 { return }
        lastVoiceSentText = text
        lastVoiceSentAt = Date()
        liveTranscript = ""
        endpointTimer?.invalidate()
        // Straight into the unified queue; composer untouched, typed
        // draft and pending attachments preserved for their own send.
        enqueuePrompt(text: text, attachments: [], source: "voice")
        if restart { restartRecognition() }
    }

    /// Fresh recognition request so the next utterance starts clean instead
    /// of appending to (and re-sending) the previous transcript.
    private func restartRecognition() {
        guard callActive, !callMuted, isListening else { return }
        stopListening()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.callActive, !self.callMuted, !self.isListening else { return }
            self.beginRecognition()
        }
    }

    private func startListening() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            guard status == .authorized else { return }
            DispatchQueue.main.async { self?.beginRecognition() }
        }
    }

    private func beginRecognition() {
        guard !isListening else { return }
        // Mic session only for the duration of dictation (.playAndRecord + .mixWithOthers, no duck).
        guard AutumnAudioSession.begin(.dictation) else { return }
        if backgroundStopObserver == nil {
            backgroundStopObserver = NotificationCenter.default.addObserver(
                forName: .autumnAudioShouldStop, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isListening else { return }
                    self.stopListening()
                }
            }
        }

        recognizer = SFSpeechRecognizer(locale: .current)
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        let node = audioEngine.inputNode
        // Voice-processing IO (AEC/NS/AGC) on the input node: her TTS
        // is cancelled from the mic signal, recognition keeps running
        // while she speaks, barge-in works. Must be set while stopped.
        if !audioEngine.isRunning {
            try? node.setVoiceProcessingEnabled(true)
        }
        node.installTap(onBus: 0, bufferSize: 1024, format: node.outputFormat(forBus: 0)) { [weak self] buf, _ in
            request.append(buf)
            // RMS level for VAD.
            guard let channel = buf.floatChannelData?[0] else { return }
            let frames = Int(buf.frameLength)
            guard frames > 0 else { return }
            var sum: Float = 0
            for i in 0..<frames { sum += channel[i] * channel[i] }
            let rms = sqrt(sum / Float(frames))
            DispatchQueue.main.async { self?.processAudioLevel(rms) }
        }
        do {
            try audioEngine.start()
        } catch {
            node.removeTap(onBus: 0)
            AutumnAudioSession.end(.dictation)
            return
        }
        isListening = true
        recognitionTask = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            if error != nil {
                DispatchQueue.main.async { self?.flushPendingVoice() }
            }
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            DispatchQueue.main.async {
                guard let self else { return }
                // Interim transcript shows only in the call Listening
                // bar / orb (liveTranscript) — the prompt field is
                // text-only and voice bypasses it entirely. Echo guard:
                // ignore transcripts while TTS speaks unless voice is
                // active, and never auto-send her own spoken reply.
                // Recognition stays live while Autumn speaks: only
                // her own echo (word-overlap) is suppressed; user
                // speech/barge-in always reaches the queue.
                if self.isOwnEcho(text) { return }
                let cleaned = self.stripEchoPrefix(text)
                self.liveTranscript = cleaned
                self.lastTranscriptChangeAt = Date()
                if !cleaned.isEmpty {
                    if result.isFinal {
                        self.autoSendVoice(cleaned)
                    } else {
                        // Stability fallback if VAD hangover never fires.
                        self.scheduleEndpoint(delay: 1.6)
                    }
                }
            }
        }
    }

    private func stopListening() {
        flushPendingVoice()
        endpointTimer?.invalidate()
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionTask?.cancel()
        recognitionTask = nil
        isListening = false
        // Deactivate with notifyOthersOnDeactivation and reset to .ambient + .mixWithOthers.
        AutumnAudioSession.end(.dictation)
    }
}

public enum SentienceState: String {
    case awake = "AWAKE"
    case reflexing = "REFLEXING"
    case thinking = "THINKING"
    case silence = "SILENCE"
    case idle = "IDLE"

    public var displayIcon: String {
        switch self {
        case .awake: return "●"
        case .reflexing: return "◈"
        case .thinking: return "★"
        case .silence: return "♥"
        case .idle: return "○"
        }
    }
}

extension ChatViewModel {
    func autosaveIfNeeded() {
        let nonInternal = messages.filter { !$0.isInternal }
        guard nonInternal.count % 5 == 0, nonInternal.count > 0 else { return }
        Task.detached(priority: .background) {
            await CloudKitSync.shared.syncMemoryChunk(
                messages: nonInternal,
                sessionID: await self.sessionSID
            )
        }
    }
}

extension ChatViewModel {
    static func mathSnapshotJSON() -> String? {
        let snap = MathWorkspaceHolder.current.snapshot()
        guard let data = try? JSONEncoder().encode(snap) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

extension Notification.Name {
    static let autumnAshStar = Notification.Name("autumnAshStar")
    static let autumnLatexCanvas = Notification.Name("autumnLatexCanvas")
    static let autumnMathSolver = Notification.Name("autumnMathSolver")
}


// MARK: - Attachment concept analysis (Ergo/reference feeding layer)
// Real on-device extraction: palette, brightness, edge density,
// aspect, OCR text. Concepts condense into journal/native and are
// the training-source interface for Intuition/FRAX; generation
// itself remains the user's own tool.
extension ChatViewModel {
    static func colorName(r: Double, g: Double, b: Double) -> String {
        let mx = max(r, g, b), mn = min(r, g, b)
        if mx < 0.15 { return "near-black" }
        if mn > 0.84 { return "soft white" }
        if mx - mn < 0.09 { return mx > 0.59 ? "pale grey" : "charcoal grey" }
        var h: Double
        if mx == r { h = (g - b) / (mx - mn) * 60 }
        else if mx == g { h = 120 + (b - r) / (mx - mn) * 60 }
        else { h = 240 + (r - g) / (mx - mn) * 60 }
        if h < 0 { h += 360 }
        let names: [(Double, String)] = [(15, "warm red"), (45, "amber orange"),
            (70, "golden yellow"), (95, "leaf green"), (150, "emerald green"),
            (185, "teal"), (215, "sky blue"), (255, "deep blue"),
            (290, "violet"), (330, "magenta pink"), (361, "warm red")]
        for (limit, name) in names where h < limit {
            return (mx < 0.43 ? "deep " : "") + name
        }
        return "warm red"
    }

    static func attachmentReply(files: [ChatAttachment], prompt: String) async -> String {
        let first = files[0]
        let kind = first.kind.rawValue
        var colors: [String] = []
        var brightness: Double? = nil
        var edgeDensity: Double? = nil
        var width = 0, height = 0
        var concepts: [String] = []
        var ocr: String? = nil
        let nameLc = first.fileName.lowercased()
        if nameLc.contains("screenshot") { concepts.append("screenshot") }
        else if first.kind == .image { concepts.append("photograph") }
        if first.kind == .image,
           let img = UIImage(contentsOfFile: first.fileURL.path),
           let cg = img.cgImage {
            width = cg.width; height = cg.height
            let W = 48
            let H = max(1, min(96, Int(48.0 * Double(height) / Double(max(width, 1)))))
            var pixels = [UInt8](repeating: 0, count: W * H * 4)
            if let ctx = CGContext(data: &pixels, width: W, height: H,
                bitsPerComponent: 8, bytesPerRow: W * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: W, height: H))
                var buckets: [String: Int] = [:]
                var bright = 0.0, sat = 0.0, edges = 0
                let n = W * H
                for i in 0..<n {
                    let r = Double(pixels[i * 4]) / 255
                    let g = Double(pixels[i * 4 + 1]) / 255
                    let b = Double(pixels[i * 4 + 2]) / 255
                    buckets[colorName(r: r, g: g, b: b), default: 0] += 1
                    bright += (r + g + b) / 3
                    let mx = max(r, g, b), mn = min(r, g, b)
                    sat += mx > 0 ? (mx - mn) / mx : 0
                    if i % W < W - 1 {
                        let j = (i + 1) * 4
                        let d = abs(Int(pixels[i * 4]) - Int(pixels[j]))
                            + abs(Int(pixels[i * 4 + 1]) - Int(pixels[j + 1]))
                            + abs(Int(pixels[i * 4 + 2]) - Int(pixels[j + 2]))
                        if d > 90 { edges += 1 }
                    }
                }
                brightness = bright / Double(n)
                edgeDensity = Double(edges) / Double(max(1, n - H))
                colors = buckets.sorted { $0.value > $1.value }
                    .filter { Double($0.value) / Double(n) > 0.04 }
                    .prefix(4).map { $0.key }
                if height > Int(Double(width) * 1.6) { concepts.append("portrait framing") }
                if (edgeDensity ?? 0) > 0.16 { concepts.append("fine detail") }
                if sat / Double(n) > 0.45 { concepts.append("vivid colour") }
                if (brightness ?? 1) < 0.32 { concepts.append("low light") }
                if (brightness ?? 0) > 0.62 { concepts.append("bright scene") }
            }
            // OCR: read screenshot/photo text on-device.
            ocr = await withCheckedContinuation { cont in
                let req = VNRecognizeTextRequest { request, _ in
                    let lines = (request.results as? [VNRecognizedTextObservation] ?? [])
                        .compactMap { $0.topCandidates(1).first?.string }
                    cont.resume(returning: lines.isEmpty ? nil
                        : lines.prefix(6).joined(separator: " "))
                }
                req.recognitionLevel = .fast
                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                DispatchQueue.global(qos: .userInitiated).async {
                    try? handler.perform([req])
                }
            }
            if ocr != nil { concepts.append("readable text") }
        }
        _ = IntuitionStore.record(kind: kind, colors: colors,
            brightness: brightness, edgeDensity: edgeDensity,
            width: width, height: height, concepts: concepts, ocrText: ocr)
        return IntentRouter.composeAttachmentReply(
            kind: kind, count: files.count, colors: colors,
            brightness: brightness, edgeDensity: edgeDensity,
            width: width, height: height, concepts: concepts,
            ocrText: ocr, prompt: prompt)
    }
}

import SwiftUI
import MarkdownUI
import LEATRCore
import AutumnServices
import UniformTypeIdentifiers
import UIKit
import PhotosUI

public struct ChatView: View {
    @EnvironmentObject var chatVM: ChatViewModel
    @EnvironmentObject var themeVM: ThemeViewModel
    @Namespace private var bottomID
    /// Set by AppShellView's landscape pane, which is narrower than the portrait
    /// chat column — see InputBar's own comment for what this changes.
    public var compact: Bool = false

    public init(compact: Bool = false) { self.compact = compact }

    public var body: some View {
        ZStack {
            // Chrome panel only — no extra dark wash over the BRPN/video (web #vid-scrim owns overlay).
            VStack(spacing: 0) {
                // EmoHUD lives in AppShellView under the 3D scene (web order).

                // MARK: — Message list
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(chatVM.messages.filter { !$0.isInternal }) { msg in
                                MessageBubble(message: msg)
                            }
                            if chatVM.isThinking {
                                ThinkingIndicator()
                            }
                            Color.clear.frame(height: 1).id(bottomID)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                    }
                    // TF101: .interactively drags the keyboard with the finger via a
                    // live UIScrollView interaction, which is a known source of the
                    // keyboard getting stuck and refusing to reopen on the next tap
                    // until something tears the view down and rebuilds it (matches the
                    // "works once, dead until I rotate" bug reported on this exact
                    // TextField/.focused() setup). .immediately dismisses on scroll
                    // start instead — no live tracking state to get stuck — same
                    // "scroll to dismiss" UX otherwise.
                    .scrollDismissesKeyboard(.immediately)
                    .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
                        if value.translation.height > 40 {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                to: nil, from: nil, for: nil)
                        }
                    })
                    .onChange(of: chatVM.messages.count) { newValue in
                        withAnimation { proxy.scrollTo(bottomID) }
                    }
                }

                // MARK: — Call bar + Input bar
                CallBar()
                InputBar(compact: compact)
            }
            CallOrbOverlay()
        }
    }
}

// MARK: — EMO HUD
struct EmoHUD: View {
    @EnvironmentObject var chatVM: ChatViewModel
    @EnvironmentObject var themeVM: ThemeViewModel

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                Text(chatVM.sentienceState.displayIcon)
                    .font(.system(size: 14))
                    .foregroundColor(themeVM.current.accent)
                Text(chatVM.sentienceState.rawValue)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(themeVM.current.textSecondary)
            }

            Spacer()

            Text(chatVM.currentEmotion.displayName.uppercased())
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(Color(hex: chatVM.currentEmotion.accentHex))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(hex: chatVM.currentEmotion.accentHex).opacity(0.15))
                .cornerRadius(6)

            VStack(alignment: .trailing, spacing: 2) {
                Text("BUOY")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(themeVM.current.textSecondary)
                Text(String(format: "%.3f", chatVM.currentBuoyancy))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(themeVM.current.accent)
            }

            VStack(alignment: .trailing, spacing: 2) {
                Text("TOOL")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(themeVM.current.textSecondary)
                Text(chatVM.currentTool.displayName.uppercased())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(themeVM.current.accent)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial)
        .overlay(
            Rectangle().frame(height: 1).foregroundColor(themeVM.current.accent.opacity(0.2)),
            alignment: .bottom
        )
    }
}

// MARK: — Message Bubble
struct MessageBubble: View {
    let message: ChatMessage
    @EnvironmentObject var themeVM: ThemeViewModel
    @EnvironmentObject var chatVM: ChatViewModel
    @State private var showMeta = false
    @State private var showSelectSheet = false

    var isUser: Bool { message.role == .user }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if isUser { Spacer(minLength: 40) }

            VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                if !message.attachments.isEmpty {
                    MessageAttachmentRow(attachments: message.attachments)
                        .frame(maxWidth: 220, alignment: isUser ? .trailing : .leading)
                }
                if !message.content.isEmpty {
                Markdown(message.content)
                    .markdownTextStyle { ForegroundColor(.white) }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(isUser
                        ? themeVM.current.accent.opacity(0.2)
                        : themeVM.current.surface
                    )
                    .cornerRadius(isUser ? 16 : 12)
                    .overlay(
                        RoundedRectangle(cornerRadius: isUser ? 16 : 12)
                            .stroke(
                                isUser
                                    ? themeVM.current.accent.opacity(0.4)
                                    : Color.white.opacity(0.08),
                                lineWidth: 1
                            )
                    )
                    .onTapGesture { withAnimation { showMeta.toggle() } }
                }

                if showMeta, UserDefaults.standard.bool(forKey: "autumn.debug.log.v1"), let meta = message.leatrMeta {
                    HStack(spacing: 8) {
                        Label(meta.toolRoute, systemImage: "arrow.triangle.branch")
                        Label(String(format: "%.3f", meta.buoyancy), systemImage: "waveform")
                        Label(meta.emotion, systemImage: "face.smiling")
                    }
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(themeVM.current.textSecondary)
                    .padding(.horizontal, 4)
                }

                Text(message.timestamp.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 9))
                    .foregroundColor(themeVM.current.textSecondary)
                    .padding(.horizontal, 4)
            }

            if !isUser { Spacer(minLength: 40) }
        }
        .contextMenu {
            Button { chatVM.beginReply(to: message) } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
            }
            Button { chatVM.resend(message) } label: {
                Label("Resend", systemImage: "arrow.counterclockwise")
            }
            if isUser {
                Button { chatVM.beginEdit(message) } label: {
                    Label("Edit", systemImage: "pencil")
                }
            }
            Button { UIPasteboard.general.string = message.content } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            Button { showSelectSheet = true } label: {
                Label("Select", systemImage: "text.cursor")
            }
            Divider()
            Button(role: .destructive) { chatVM.deleteMessage(message.id) } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .sheet(isPresented: $showSelectSheet) {
            NavigationStack {
                ScrollView {
                    Text(message.content)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle("Select text")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showSelectSheet = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

// MARK: — Thinking Indicator
struct ThinkingIndicator: View {
    @EnvironmentObject var themeVM: ThemeViewModel
    @State private var phase = 0
    let timer = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(themeVM.current.accent)
                        .frame(width: 7, height: 7)
                        .opacity(phase == i ? 1.0 : 0.3)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(themeVM.current.surface)
            .cornerRadius(12)
            Spacer(minLength: 40)
        }
        .onReceive(timer) { _ in phase = (phase + 1) % 3 }
    }
}

// MARK: — Input Bar
struct InputBar: View {
    var compact: Bool = false
    @EnvironmentObject var chatVM: ChatViewModel
    @EnvironmentObject var themeVM: ThemeViewModel
    @EnvironmentObject var appNav: AppNavigation

    @State private var showAttachMenu = false
    @State private var showImporter = false
    @State private var showPhotosPicker = false
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var composerHeight: CGFloat = 40
    @State private var showConnectors = false
    @State private var stackExpanded = false

    private var canSend: Bool {
        !chatVM.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !chatVM.pendingAttachments.isEmpty
    }

    private func stackButton(icon: String, label: String,
                             tint: Color? = nil,
                             action: @escaping () -> Void) -> some View {
        let btn: CGFloat = compact ? 30 : 36
        return Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                stackExpanded = false
            }
            action()
        } label: {
            Image(systemName: icon)
                .foregroundColor(tint ?? themeVM.current.accent)
                .frame(width: btn, height: btn)
                .background(themeVM.current.surface)
                .cornerRadius(btn / 2)
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        }
        .accessibilityLabel(label)
    }

    var body: some View {
        // TF103: in landscape the chat pane is narrower than portrait's full-width
        // bar, so the same leading buttons + fixed spacing ate proportionally more
        // of the row, leaving the composer cramped. `compact` tightens spacing and
        // shrinks those buttons (same icons/shapes, smaller) so they sit as a
        // tight left-hand group, giving the composer the reclaimed width; send
        // stays pinned right. Portrait (compact == false) is unaffected.
        let btn: CGFloat = compact ? 30 : 36
        let leadingSpacing: CGFloat = compact ? 4 : 8
        VStack(spacing: 0) {
        if let quote = chatVM.replyContext {
            HStack(spacing: 8) {
                Image(systemName: "arrowshape.turn.up.left")
                Text(quote).lineLimit(1).font(.caption)
                Spacer()
                Button { chatVM.replyContext = nil } label: { Image(systemName: "xmark.circle.fill") }
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .foregroundColor(themeVM.current.textSecondary)
        }
        if chatVM.editingMessageID != nil {
            HStack(spacing: 8) {
                Image(systemName: "pencil")
                Text("Editing — send to submit").font(.caption)
                Spacer()
                Button { chatVM.editingMessageID = nil; chatVM.inputText = "" } label: { Image(systemName: "xmark.circle.fill") }
            }
            .padding(.horizontal, 16).padding(.vertical, 6)
            .foregroundColor(themeVM.current.textSecondary)
        }
        PendingAttachmentStrip()
        // Keyboard collapse lives ONLY on the composer's own inputAccessoryView
        // (AskAutumnComposer) — do not float a chevron chip above Ask Autumn.
        HStack(spacing: leadingSpacing) {
            // Plus stack: the five circular actions (mic, call,
            // connectors, attach, fx) collapse into one + button.
            // Tap + expands a vertical stack of circles, slightly
            // overlapping, with NO background panel; picking one runs
            // it and collapses; tapping elsewhere collapses.
            // Plus stack floats on an overlay layer anchored to the
            // + button: overlay content never participates in layout,
            // so opening it cannot stretch the prompt-area background
            // or resize/shift the composer. Circles only, no panel.
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    stackExpanded.toggle()
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .semibold))
                    .rotationEffect(.degrees(stackExpanded ? 45 : 0))
                    .foregroundColor(themeVM.current.accent)
                    .frame(width: btn, height: btn)
                    .background(themeVM.current.surface)
                    .cornerRadius(btn / 2)
            }
            .accessibilityLabel(stackExpanded ? "Close actions" : "More actions")
            .overlay(alignment: .bottom) {
                if stackExpanded {
                    VStack(spacing: -8) {
                        stackButton(icon: "function", label: "Math Solver") {
                            appNav.showMathSolver = true
                        }
                        stackButton(icon: "paperclip", label: "Attach") {
                            showAttachMenu = true
                        }
                        stackButton(icon: "puzzlepiece.extension.fill", label: "Connectors") {
                            showConnectors = true
                        }
                        stackButton(icon: chatVM.callActive ? "phone.down.fill" : "phone.fill",
                                    label: chatVM.callActive ? "Hang up" : "Start voice call",
                                    tint: chatVM.callActive ? .red : nil) {
                            chatVM.toggleCall()
                        }
                        stackButton(icon: chatVM.isListening ? "mic.fill" : "mic",
                                    label: "Voice input",
                                    tint: chatVM.isListening ? .red : nil) {
                            chatVM.toggleListening()
                        }
                    }
                    .fixedSize()
                    .offset(y: -(btn + 6))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .zIndex(2)
            .sheet(isPresented: $showConnectors) {
                ConnectorsSheet()
                    .environmentObject(chatVM)
                    .environmentObject(themeVM)
            }

            AskAutumnComposer(
                text: $chatVM.inputText,
                accent: UIColor.fromSwiftUI(themeVM.current.accent),
                onSubmit: { chatVM.sendTapped() },
                measuredHeight: $composerHeight
            )
            .frame(height: min(composerHeight, 40))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(themeVM.current.surface)
            .cornerRadius(20)
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(themeVM.current.accent.opacity(0.25), lineWidth: 1)
            )
            .layoutPriority(1)

            Button {
                // Typed sends join the unified queue even while Autumn
                // thinks/speaks; stop only when nothing is typed.
                if canSend {
                    chatVM.sendTapped()
                } else if chatVM.isBusyOrSpeaking {
                    chatVM.stopProcessingOrSpeaking()
                }
            } label: {
                Image(systemName: (!canSend && chatVM.isBusyOrSpeaking) ? "stop.circle.fill" : "arrow.up.circle.fill")
                    .font(.system(size: 34))
                    .foregroundColor((!canSend && chatVM.isBusyOrSpeaking) ? Color(hex: "#ff4466") : (canSend ? themeVM.current.accent : themeVM.current.textSecondary))
            }
            .disabled(!chatVM.isBusyOrSpeaking && !canSend)
            .padding(.leading, compact ? 4 : 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(height: 54)
        }
        .background(.ultraThinMaterial)
        .overlay(
            Rectangle().frame(height: 1).foregroundColor(themeVM.current.accent.opacity(0.15)),
            alignment: .top
        )
        .background(
            Group {
                if stackExpanded {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation { stackExpanded = false }
                        }
                        .frame(width: 2000, height: 2000)
                        .offset(y: -900)
                }
            }
        )
        .confirmationDialog("Attach", isPresented: $showAttachMenu, titleVisibility: .visible) {
            Button("Photo Library") { showPhotosPicker = true }
            Button("Choose Files") { showImporter = true }
            Button("Cancel", role: .cancel) {}
        }
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $photoPickerItems,
            maxSelectionCount: 30,
            matching: .any(of: [.images, .videos]),
            photoLibrary: .shared()
        )
        .onChange(of: photoPickerItems) { items in
            guard !items.isEmpty else { return }
            Task { await importPickedPhotos(items) }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: ChatAttachContentTypes.chooseFiles,
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                chatVM.importFiles(from: urls)
            }
        }
        // Keyboard hide lives on UITextView.inputAccessoryView (AskAutumnComposer).
        // SwiftUI ToolbarItemGroup(.keyboard) without NavigationStack ate first
        // responder before (TF81/82); with the composer owning first-responder
        // directly there's no SwiftUI focus/toolbar interaction left to break.
    }

    /// Copy PhotosPicker items into temp files, then reuse importFiles (pending strip + send).
    private func importPickedPhotos(_ items: [PhotosPickerItem]) async {
        var urls: [URL] = []
        for item in items {
            if let url = await Self.materializePhotoItem(item) {
                urls.append(url)
            }
        }
        await MainActor.run {
            if !urls.isEmpty {
                chatVM.importFiles(from: urls)
            }
            photoPickerItems = []
        }
    }

    private static func materializePhotoItem(_ item: PhotosPickerItem) async -> URL? {
        // File copy first (videos); Data fallback for stills / HEIC.
        if let file = try? await item.loadTransferable(type: AutumnPickedFile.self) {
            return file.url
        }
        guard let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty else {
            return nil
        }
        let ext: String = {
            if let t = item.supportedContentTypes.first {
                if let e = t.preferredFilenameExtension { return e }
                if t.conforms(to: .movie) || t.conforms(to: .video) { return "mp4" }
                if t.conforms(to: .heic) { return "heic" }
                if t.conforms(to: .png) { return "png" }
                if t.conforms(to: .gif) { return "gif" }
                if t.conforms(to: .webP) { return "webp" }
            }
            return "jpg"
        }()
        let name = (item.itemIdentifier ?? UUID().uuidString)
            .replacingOccurrences(of: "/", with: "_")
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("autumn-photo-\(name)-\(UUID().uuidString.prefix(8)).\(ext)")
        do {
            try data.write(to: dest, options: .atomic)
            return dest
        } catch {
            return nil
        }
    }
}

/// PhotosPicker → temp URL via FileRepresentation (keeps large videos off Data).
private struct AutumnPickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .item) { file in
            SentTransferredFile(file.url)
        } importing: { received in
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("autumn-pick-\(UUID().uuidString)-\(received.file.lastPathComponent)")
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: received.file, to: dest)
            return Self(url: dest)
        }
    }
}

// MARK: — Broad UTTypes for Choose Files (explicit + catch-all)
enum ChatAttachContentTypes {
    static var chooseFiles: [UTType] {
        var types: [UTType] = [
            // Images (incl. HEIC/HDR-capable containers)
            .jpeg, .png, .gif, .webP, .heic, .heif, .tiff, .bmp, .svg, .rawImage, .image,
            // Video
            .movie, .mpeg4Movie, .quickTimeMovie, .avi, .video,
            // 3D
            .usdz, .threeDContent,
            // Code / text
            .plainText, .utf8PlainText, .sourceCode,
            .swiftSource, .cSource, .cPlusPlusSource, .pythonScript, .javaScript,
            .html, .json, .xml, .yaml, .shellScript,
            // Docs / catch-all so nothing capable is blocked
            .pdf, .rtf, .commaSeparatedText, .data, .item,
        ]
        // Optional / extension-backed types (nil-safe)
        let extras: [String] = [
            "hdr", "exr", "dng", "cr2", "nef", "arw", "orf", "rw2", "raf",
            "mkv", "webm", "m4v",
            "glb", "gltf", "obj", "stl", "fbx", "dae", "reality", "usd", "usda", "usdc",
            "md", "ts", "tsx", "jsx", "rs", "go", "rb", "kt", "java", "css", "sql", "toml", "ini", "php", "m", "mm", "h", "hpp", "asm", "s",
            "step", "stp", "iges", "igs", "dwg", "dxf",
        ]
        for ext in extras {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        if let reality = UTType("com.apple.reality") { types.append(reality) }
        if let gltf = UTType("model.gltf-binary") ?? UTType(mimeType: "model/gltf-binary") {
            types.append(gltf)
        }
        if let gltfJson = UTType("model.gltf+json") ?? UTType(mimeType: "model/gltf+json") {
            types.append(gltfJson)
        }
        // Deduce hdrImage when the SDK exposes it
        if let hdr = UTType("public.hdr-image") { types.append(hdr) }
        return types
    }
}

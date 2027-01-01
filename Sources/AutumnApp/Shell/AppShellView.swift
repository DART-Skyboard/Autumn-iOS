import SwiftUI
import UniformTypeIdentifiers
import UIKit
import AutumnServices
import LEATRCore

/// Native shell matching live leatr.xyz:
/// Z-order: theme video/solid → scrim (hit-test off) → chrome/scene/chat/sheets.
/// Portrait: scene top, chat bottom, left GEO/MAR/AERO+ADMIN, right MIST/STAR/SHARD/SYS.
/// Landscape: header left, 3D scene over Ash Canvas in the middle, full chat right. Portrait restores the stacked chrome.
/// GEO/MAR/AERO live only as the left stack — never also as a top row.
public struct AppShellView: View {
    @EnvironmentObject var themeVM: ThemeViewModel
    @EnvironmentObject var authVM: AuthViewModel
    @EnvironmentObject var chatVM: ChatViewModel
    @EnvironmentObject var sceneVM: BRPNSceneViewModel
    @EnvironmentObject var appNav: AppNavigation
    @EnvironmentObject var circuit: AdminCircuitMonitor
    @EnvironmentObject var journalVM: JournalViewModel
    @State private var keyboardUp = false
    @State private var showArtDialog = false
    @State private var showArtImporter = false
    @State private var artMessage: String?
    /// Whether Ask Autumn (which has its own accessory button) owns focus.
    @State private var askAutumnFocused = false

    private static var artTypes: [UTType] {
        [.movie, .image, .mpeg4Movie, .quickTimeMovie] + ["tga", "bmp", "gif", "tiff", "heic"].compactMap { UTType(filenameExtension: $0) }
    }

    public var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            ZStack {
                // 1. Theme video or solid (web #backdrop-video z-index:-2)
                // Theme default atmosphere (web css/theme-backdrops.css) — always there;
                // the user's ART image/video sits on top when set (flow unchanged).
                ThemeBackdropView(theme: themeVM.chrome).ignoresSafeArea()
                if themeVM.showsArt, let art = themeVM.art {
                    if art.kind == .video {
                        ThemeVideoBackground(fileURL: themeVM.artURL, videoOn: true)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    } else {
                        ArtImageBackground(url: themeVM.artURL)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                }

                // 2. Scrim ON the video, BEHIND all UI (web #vid-scrim z-index:-1)
                scrimWash.allowsHitTesting(false)

                // 3. All chrome / scene HUD / chat / sheets
                Group {
                    if landscape {
                        landscapeChrome(size: geo.size)
                    } else {
                        portraitChrome(size: geo.size)
                    }
                }

                if appNav.showProfile { ProfileSheet().transition(.move(edge: .trailing)) }
                if appNav.showFeedback { FeedbackSheet().transition(.opacity) }
                if appNav.showAdmin, circuit.allows(authVM) { AdminDrawerView().transition(.move(edge: .leading)) }
                if appNav.showMantis { studioWrap { MantisNavWebView() } }
                if appNav.showRadar { MantisRadarOverlayCard() }
                if let studio = appNav.studio { StudioHostView(kind: studio) }
                if appNav.showMathSolver { MathSolverOverlay() }
                if appNav.showAgents { AgentsOverlay() }
                if appNav.showPalette { PaletteEditorOverlay() }
                if appNav.showLatexCanvas { LatexCanvasOverlay() }

                // Right-side tab windows (MIST/STAR/SHARD/SYS) sit on a
                // layer ABOVE chat/app like the left side. The keyboard
                // must not push up or hide them: this layer ignores the
                // keyboard safe area, so the user can type with the
                // keyboard open and still use the menu.
                ModuleOverlayHost()
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .zIndex(50)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Chat/input stack must NOT ignore the keyboard. Removing this lets the
        // Ask Autumn bar rest directly above the system keyboard.
        .preferredColorScheme(themeVM.current == .day ? .light : .dark)
        .sheet(isPresented: $appNav.showSupport) {
            SupportSheet(accentColor: themeVM.chrome.accent, appName: "Autumn")
                .presentationDragIndicator(.visible)
        }
        .confirmationDialog(themeVM.art.map { "ART — \($0.name)" } ?? "ART — no art set", isPresented: $showArtDialog, titleVisibility: .visible) {
            Button(themeVM.art == nil ? "Choose a video or image…" : "Choose a different file…") { showArtImporter = true }
            if themeVM.art != nil { Button("Remove art (palette background only)", role: .destructive) { themeVM.clearArt() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("MP4 / MOV video, or a PNG, JPEG, HEIC, TGA, BMP, GIF or TIFF image. It is remembered and loads every time.")
        }
        .fileImporter(isPresented: $showArtImporter, allowedContentTypes: Self.artTypes, allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { artMessage = await themeVM.importArt(from: url) }
            case .failure(let err):
                artMessage = err.localizedDescription
            }
        }
        .alert("Art", isPresented: Binding(get: { artMessage != nil }, set: { if !$0 { artMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(artMessage ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardUp = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { _ in askAutumnFocused = false }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { note in
            askAutumnFocused = note.object is AskAutumnTextView
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidEndEditingNotification)) { _ in askAutumnFocused = false }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardUp = false
        }
        .animation(.easeInOut(duration: 0.25), value: appNav.showProfile)
        .animation(.easeInOut(duration: 0.25), value: appNav.showAdmin)
        .animation(.easeInOut(duration: 0.25), value: appNav.rightTab)
        .animation(.easeInOut(duration: 0.2), value: appNav.showHUDTools)
        .animation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.35), value: appNav.showAshCanvas)
        .onReceive(NotificationCenter.default.publisher(for: .autumnLatexCanvas)) { note in
            if let seed = note.object as? String { appNav.latexSeed = seed }
            appNav.showLatexCanvas = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .autumnMathSolver)) { note in
            if let seed = note.object as? String { appNav.mathSeed = seed }
            appNav.showMathSolver = true
        }
        .onAppear { circuit.start(); KeyboardDismissWindow.shared.accent = UIColor(themeVM.chrome.accent) }
        .onChange(of: circuit.live) { _ in
            if !circuit.allows(authVM) { appNav.showAdmin = false }
        }
        .onChange(of: authVM.adminEnabled) { _ in
            if !circuit.allows(authVM) { appNav.showAdmin = false }
        }
        // SIWA at root window (Ashtree/Welcome pattern) — not nested under Profile overlay.
        .fullScreenCover(isPresented: $appNav.showAppleSignIn) {
            RootAppleSignInCover()
                .environmentObject(authVM)
                .environmentObject(themeVM)
                .environmentObject(appNav)
        }
    }

    // MARK: — Portrait: top bar / scene / EmoHUD / ash trigger / chat
    private func portraitChrome(size: CGSize) -> some View {
        VStack(spacing: 0) {
            topBar
            sceneStage
            // Scene/chat rebalance: banner + Ash Canvas bar sit higher,
            // chat gets ~46% of height (was 34%/320 cap); sceneStage is
            // flexible so the 3D scene shrinks to share — controls keep
            // their size, nothing overlaps or cramps.
            belowSceneStack(chatMax: min(460, max(300, size.height * 0.46)))
        }
    }

    // MARK: — Landscape: header left, scene+canvas middle, full chat right.
    /// Portrait stack is restored by portraitChrome — do not change that layout.
    private func landscapeChrome(size: CGSize) -> some View {
        HStack(spacing: 0) {
            leftDrawer
                .frame(width: min(176, max(132, size.width * 0.18)), height: size.height)

            // Middle: HUD on the 3D scene (top); Ash Canvas (bottom) when open. Both stay in view.
            // TF102: previously both sceneStage and AshCanvasView asked for
            // maxHeight: .infinity in the same VStack with nothing capping either —
            // when Ash Canvas opened it overflowed past the bottom of the screen,
            // and since nothing clipped the column, the whole HStack row grew taller
            // than the actual geometry too, which is what was pushing the right
            // pane's chat input/footer off-screen as well. Now Ash Canvas gets an
            // explicit bounded height (matching portrait's belowSceneStack pattern)
            // and the scene shrinks to share the remaining space instead of both
            // competing for the same infinite height.
            VStack(spacing: 0) {
                landscapeTopHUD
                sceneStage(includeSideHUD: false)
                    .frame(maxWidth: .infinity, maxHeight: appNav.showAshCanvas ? max(80, size.height * 0.32) : .infinity)
                AshCanvasTrigger()
                if appNav.showAshCanvas {
                    AshCanvasView()
                        .frame(maxWidth: .infinity, maxHeight: min(420, size.height * 0.6), alignment: .top)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: size.height)
            .background(themeVM.chrome.surface.opacity(0.35))

            // Right: entire pane is chat (messages + paperclip/send).
            VStack(spacing: 0) {
                EmoHUD()
                ChatView(compact: true)
                    .frame(maxHeight: .infinity)
                    .background(themeVM.scrim == .clear ? Color.black.opacity(0.18) : themeVM.chrome.surface)
                if !keyboardUp {
                    footerBar
                }
            }
            .frame(width: min(400, max(280, size.width * 0.36)), height: size.height)
        }
        .frame(height: size.height)
    }

    /// HUD tabs sit on TOP of the chat/scene strip in landscape so they don't clip off the edge.
    /// TF139: was sized purely by content — a horizontal ScrollView should
    /// keep a stable height regardless of how many buttons are in the row
    /// (only width should be affected, since overflow scrolls rather than
    /// wraps), but nothing pinned that height explicitly. Adding MUSIC/NAV
    /// (build 138) was reported to push the Ash Canvas bottom menu off
    /// screen in landscape specifically — sceneStage and AshCanvasView are
    /// both height-bounded already (see the TF102 comment below), so this
    /// row was the one remaining unconstrained element in that VStack.
    /// Pinning its height removes any possibility of it being the cause,
    /// regardless of exactly how the small variance was creeping in.
    private var landscapeTopHUD: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 3) {
                LeftHUDView(axis: .horizontal)
                HUDToolsTab()
                RightRailView(axis: .horizontal)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
        .frame(height: 44)
        .background(themeVM.chrome.surface.opacity(0.9))
    }

    /// Web order under #brpn-region: EmoHUD, ash-canvas-trigger, drawer (over chat).
    /// Drawer expands DOWN and overlays chat; it does not push the 3D scene up.
    private func belowSceneStack(chatMax: CGFloat) -> some View {
        VStack(spacing: 0) {
            EmoHUD()
            AshCanvasTrigger()
            ZStack(alignment: .top) {
                ChatView()
                    .frame(maxHeight: .infinity)
                    .background(themeVM.scrim == .clear ? Color.black.opacity(0.18) : themeVM.chrome.surface)
                if appNav.showAshCanvas {
                    AshCanvasView()
                        .frame(maxWidth: .infinity, alignment: .top)
                }
            }
            .frame(maxHeight: appNav.showAshCanvas ? 520 : chatMax)
            if !keyboardUp {
                footerBar
            }
        }
    }

    /// BRPN + optional side HUD. Overlays live at the shell so landscape can squeeze them on-screen.
    private var sceneStage: some View { sceneStage(includeSideHUD: true) }

    private func sceneStage(includeSideHUD: Bool) -> some View {
        ZStack {
            BRPNSceneView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if includeSideHUD {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        LeftHUDView()
                        HUDToolsTab()
                        Spacer()
                    }
                    Spacer()
                    RightRailView()
                }
                .padding(.horizontal, 4)
                .padding(.top, 6)
                .padding(.bottom, 8)
            }


            if appNav.showHUDTools {
                HUDToolsPanel()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.leading, includeSideHUD ? 52 : 8)
                    .padding(.top, 8)
                    .padding(.trailing, 8)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var topBar: some View {
        let chrome = themeVM.chrome
        return HStack(spacing: 6) {
            AutumnLogoMark(size: 22)
            VStack(alignment: .leading, spacing: 0) {
                Text("Autumn")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(chrome.accent)
                    .lineLimit(1)
                Text("LEATR v2.1")
                    .font(.system(size: 7, design: .monospaced))
                    .foregroundColor(chrome.textSecondary)
                    .lineLimit(1)
            }
            .layoutPriority(0)
            Spacer(minLength: 4)
            scrimPill
            artPill
            palettePill
            livePill
            profileChip
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(chrome.surface.opacity(0.92))
        .overlay(Rectangle().frame(height: 1).foregroundColor(chrome.accent.opacity(0.2)), alignment: .bottom)
    }

    /// Web landscape: header becomes a left nav column.
    private var leftDrawer: some View {
        let chrome = themeVM.chrome
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                AutumnLogoMark(size: 22)
                Text("Autumn")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(chrome.accent)
            }
            .padding(.top, 10)
            scrimPill
            artPill
            palettePill
            livePill
            profileChip
            Divider().background(chrome.accent.opacity(0.2))
            ScrollView(.vertical, showsIndicators: false) {
                HUDToolsPanel(compact: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(chrome.surface.opacity(0.94))
        .overlay(Rectangle().frame(width: 1).foregroundColor(chrome.accent.opacity(0.2)), alignment: .trailing)
    }

    /// One-line capsule. Never a circle, never wraps letters inside a word.
    private func headerChip(text: String, color: Color, dot: Bool = false) -> some View {
        HStack(spacing: 4) {
            if dot { Circle().fill(color).frame(width: 5, height: 5) }
            Text(text)
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .tracking(0.3)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundColor(color)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(color.opacity(0.10))
        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 1))
        .clipShape(Capsule())
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
    }

    /// ART: the one background video/image the user supplies (remembered; shown instead of the old named video themes).
    private var artPill: some View {
        let chrome = themeVM.chrome
        let has = themeVM.art != nil
        return Button { showArtDialog = true } label: {
            headerChip(text: "ART", color: has ? chrome.accent : Color.white.opacity(0.6), dot: has)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
        .accessibilityLabel("Art background")
    }

    /// PALETTE: a single tap opens the palette menu (presets, your saved palettes, create/edit).
    /// It never cycles themes, so a short press can't change the theme by accident.
    private var palettePill: some View {
        let chrome = themeVM.chrome
        return Button { appNav.showPalette = true } label: {
            headerChip(text: themeVM.paletteLabel, color: chrome.accent)
        }
        .buttonStyle(.plain)
        .contentShape(Capsule())
        .accessibilityLabel("Palette \(themeVM.paletteLabel)")
        .accessibilityHint("Opens the palette menu")
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
    }

    private var scrimPill: some View {
        let pct = Int((1.0 - themeVM.scrim.alpha) * 100)
        let label = "\(pct)% \(themeVM.scrim.label)"
        return Button { themeVM.cycleScrim() } label: {
            headerChip(text: label, color: themeVM.scrim.color)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
    }

    private var livePill: some View {
        Button {
            sceneVM.liveFeedEnabled.toggle()
        } label: {
            headerChip(
                text: sceneVM.liveFeedEnabled ? "LIVE FEED" : "FEED OFF",
                color: sceneVM.liveFeedEnabled ? Color(hex: "#00ff88") : Color.white.opacity(0.45),
                dot: sceneVM.liveFeedEnabled
            )
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
    }

    private var footerBar: some View {
        let chrome = themeVM.chrome
        return HStack(spacing: 10) {
            HStack(spacing: 4) {
                Circle().fill(chrome.accent).frame(width: 5, height: 5)
                Text("LEATR")
            }
            Spacer()
            Text("© 2026 DART MEADOW")
                .opacity(0.55)
        }
        .font(.system(size: 9, design: .monospaced))
        .foregroundColor(chrome.accent.opacity(0.7))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(chrome.surface.opacity(0.92))
        .overlay(Rectangle().frame(height: 1).foregroundColor(chrome.accent.opacity(0.15)), alignment: .top)
    }

    private var profileChip: some View {
        let chrome = themeVM.chrome
        return Button { appNav.showProfile = true } label: {
            GitHubAvatarView(
                url: authVM.githubAvatarURL,
                letter: authVM.username,
                size: 26,
                accent: chrome.accent
            )
        }
    }

    @ViewBuilder
    private var scrimWash: some View {
        let s = themeVM.scrim
        let chrome = themeVM.chrome
        switch s {
        case .clear:
            Color.clear.ignoresSafeArea()
        case .voidOverlay:
            chrome.voidGradient.ignoresSafeArea()
        case .steam:
            ZStack {
                VideoBlur(radius: s.blur).ignoresSafeArea()
                Color(red: 8/255.0, green: 20/255.0, blue: 12/255.0).opacity(s.alpha).ignoresSafeArea()
            }
        default:
            ZStack {
                if s.blur > 0 { VideoBlur(radius: s.blur).ignoresSafeArea() }
                chrome.washColor.opacity(s.alpha).ignoresSafeArea()
            }
        }
    }

    private func studioWrap<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        ZStack(alignment: .topTrailing) {
            content()
            Button { appNav.showMantis = false; appNav.showRadar = false } label: {
                Text("✕ CLOSE")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Color.black.opacity(0.55))
                    .clipShape(Capsule())
            }
            .padding(12)
        }
        .transition(.opacity)
    }
}

/// Dark root SIWA host — AppleSignInButton tap starts auth (same gesture). Profile only opens this cover.
struct RootAppleSignInCover: View {
    @EnvironmentObject var authVM: AuthViewModel
    @EnvironmentObject var themeVM: ThemeViewModel
    @EnvironmentObject var appNav: AppNavigation
    @State private var reopenProfileOnSuccess = true

    var body: some View {
        let chrome = themeVM.chrome
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 20) {
                HStack {
                    Text("SIGN IN WITH APPLE")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .tracking(2)
                        .foregroundColor(chrome.accent)
                    Spacer()
                    Button("Cancel") {
                        authVM.error = nil
                        appNav.showAppleSignIn = false
                    }
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.7))
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)

                Spacer()

                Text("Use the Apple button below. Auth starts from this root cover — same as Welcome.")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                AppleSignInButton(
                    onRequest: { req in
                        authVM.error = nil
                        authVM.prepareAppleRequest(req)
                    },
                    onCompletion: { result in
                        authVM.handleAppleCompletion(result)
                        switch result {
                        case .success:
                            appNav.showAppleSignIn = false
                            authVM.error = nil
                            if reopenProfileOnSuccess {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    appNav.showProfile = true
                                }
                            }
                        case .failure:
                            // Canceled → applyAppleError leaves error nil → dismiss. Failure keeps cover + banner.
                            if authVM.error == nil {
                                appNav.showAppleSignIn = false
                            }
                        }
                    }
                )
                .frame(maxWidth: 360)
                .frame(height: 52)
                .cornerRadius(12)
                .padding(.horizontal, 28)
                .accessibilityLabel("Sign in with Apple")

                if let err = authVM.error {
                    Text(err)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color(hex: "#ff6688"))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                        .accessibilityLabel("Sign in error")
                    if authVM.appleErrorOffersSettings {
                        Button("Open Settings → Apple ID") {
                            authVM.openAppleIDSettings()
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(Color(hex: "#7ecfff"))
                        .padding(.top, 4)
                    }
                }

                Spacer()
            }
        }
        .preferredColorScheme(.dark)
    }
}

@MainActor
public final class AppNavigation: ObservableObject {
    @Published public var showProfile = false
    @Published public var showFeedback = false
    @Published public var showAdmin = false
    @Published public var showPalette = false
    @Published public var showSupport = false
    /// Root fullScreenCover for SIWA — Profile must not host AppleSignInButton nested.
    @Published public var showAppleSignIn = false
    /// When true, RootView shows WelcomeView (fresh Apple/GitHub/Guest) instead of shell.
    @Published public var showWelcome = false
    @Published public var leftTab: LeftTab = .none
    @Published public var rightTab: RightTab = .none
    @Published public var adminTab: AdminTab = .data
    @Published public var showHUDTools = false
    @Published public var showMantis = false
    @Published public var showRadar = false
    @Published public var showAshCanvas = false
    @Published public var showMathSolver = false
    @Published public var showAgents = false
    @Published public var showLatexCanvas = false
    @Published public var latexSeed = ""
    @Published public var mathSeed = ""
    @Published public var ashApplied = false
    @Published public var ashStatusLabel = "NEURAL INFLUENCE"
    @Published public var studio: StudioKind? = nil

    public enum LeftTab { case none, geo, mar, aero }
    public enum RightTab { case none, mist, star, shard, sys }
    /// Match web admin chrome: DATA / ASH / FEED / MSG.
    public enum AdminTab: String, CaseIterable { case data = "DATA", ash = "ASH", messages = "MESSAGES", analytics = "ANALYTICS", agents = "AGENTS" }
    public enum StudioKind: String, Identifiable {
        case arcForge, worldStudio, nate, movement, help, privacy, arcLake, arcEdge, calc, emoMap, alc, mathSolver, latexCanvas
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .arcForge: return "ARC FORGE"
            case .worldStudio: return "WORLD STUDIO"
            case .nate: return "N.A.T.E"
            case .movement: return "MOVEMENT CONJECTURE"
            case .help: return "HELP"
            case .privacy: return "PRIVACY"
            case .arcLake: return "ARCLAKE STUDIO"
            case .arcEdge: return "ARC EDGE"
            case .calc: return "CALC"
            case .emoMap: return "EMO MAP"
            case .alc: return "ALC · AFTERLIFE CROSSING"
            case .mathSolver: return "MATH SOLVER"
            case .latexCanvas: return "LATEX CANVAS"
            }
        }
    }
}

/// MANTIS RADAR as draggable themed overlay card (Math Solver
/// reference): rounded glass, theme accent/opacity, close X,
/// app visible behind — not a fullscreen takeover.
struct MantisRadarOverlayCard: View {
    @EnvironmentObject var themeVM: ThemeViewModel
    @EnvironmentObject var appNav: AppNavigation
    @State private var offset: CGSize = .zero
    @State private var dragStart: CGSize = .zero
    var body: some View {
        GeometryReader { geo in
            let w = min(920, geo.size.width * 0.95)
            let h = min(680, geo.size.height * 0.84)
            ZStack {
                Color.black.opacity(0.25).ignoresSafeArea()
                    .onTapGesture { appNav.showRadar = false }
                VStack(spacing: 0) {
                    HStack {
                        Text("📡 MANTIS RADAR")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .tracking(2).foregroundColor(themeVM.chrome.accent)
                        Spacer()
                        Button("✕") { appNav.showRadar = false }
                            .foregroundColor(.white.opacity(0.7))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .gesture(DragGesture()
                        .onChanged { v in
                            offset = CGSize(width: dragStart.width + v.translation.width,
                                            height: dragStart.height + v.translation.height)
                        }
                        .onEnded { _ in dragStart = offset })
                    MantisRadarView()
                }
                .frame(width: w, height: h)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14).fill(.ultraThinMaterial)
                        RoundedRectangle(cornerRadius: 14)
                            .fill(themeVM.chrome.surface.opacity(0.55))
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 14)
                    .stroke(themeVM.chrome.accent.opacity(0.35), lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                .offset(offset)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
        }
    }
}

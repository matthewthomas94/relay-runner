import RelayRemoteKit
import SwiftUI

/// The app after onboarding: the selected tab's content above the glass tab
/// bar. Each tab is its own view in its own file; this file only switches
/// between them.
struct MainTabView: View {
    let model: AppModel
    @State private var selection: MainTab
    /// The pages on screen: the selected one, and while a swipe runs every
    /// page it passes through.
    @State private var pages: [MainTab]
    /// Where the pages are, in pages: the selected page's index at rest.
    @State private var pagePosition: Double
    /// RR-602: how far a tab edge swipe has carried the tab bar's pill, in
    /// tabs, while the finger is down.
    @State private var pillShift: Double = 0
    /// The tab bar steps aside while the keyboard is up (user, 2026-11-27).
    @State private var keyboardShown = false
    /// The tab whose panel is out above the tab bar, or sinking into it on
    /// the way to Settings (user, 2026-11-28).
    @State private var panelTab: MainTab?
    /// How far that panel is out of the tab bar (`PanelPop`).
    @State private var panelOut: Double
    @State private var popCache = PanelPopCache()
    /// Debug only: the voice beam `--sample-glow` shows (`LaunchOptions`).
    @State private var beamSample: AppGlowState?
    /// The tabs' panels and the tab bar share one glass container (RR-552, RR-553).
    @Namespace private var glassMorph
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Under the 12 pt gap between a panel and the tab bar, so the two stay
    /// apart at rest and flow together as the panel nears the bar.
    private static let morphSpacing: CGFloat = 8
    /// The panels' corner radius (Figma Final 21 and 26).
    private static let panelRadius: CGFloat = 20

    /// Debug only: sample Workspace data for a screenshot (`LaunchOptions`).
    private let workspaceSample: String?
    private let ticketSample: TicketSample?
    private let notesSample: NotesSample?

    init(model: AppModel, initialTab: MainTab = .agents, workspaceSample: String? = nil, ticketSample: String? = nil,
         notesSample: NotesSample? = nil) {
        self.model = model
        self.workspaceSample = workspaceSample
        self.notesSample = notesSample
        self.ticketSample = TicketSample.debugSample(ticketSample, unreachable: workspaceSample == "unreachable")
        _selection = State(initialValue: initialTab)
        _pages = State(initialValue: [initialTab])
        _pagePosition = State(initialValue: Self.index(initialTab))
        let hasPanel = Self.panelTabs.contains(initialTab)
        _panelTab = State(initialValue: hasPanel ? initialTab : nil)
        _panelOut = State(initialValue: hasPanel ? 1 : 0)
    }

    var body: some View {
        ZStack {
            // The pages swipe through in the direction the tab bar's pill
            // moves, with every page between the two (Agents to Settings
            // passes Workspace and Notetaker), at the pill's speed (user, 2026-11-28).
            // No blur: the pages read as they pass (user, 2026-11-28).
            ForEach(pages, id: \.self) { tab in
                page(tab)
                    .modifier(PageSwipe(position: pagePosition, index: Self.index(tab)))
                    .allowsHitTesting(tab == selection)
                    .transition(reduceMotion ? .opacity : .identity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Content scrolling up passes under black behind the status bar,
        // which fades out just below it, so the clock never sits on text.
        .overlay(alignment: .top) { StatusBarScrim() }
        .environment(\.hostsPanels, true)
        // The content ends at the tab bar's top; with the keyboard up the bar
        // steps aside and the content sits on the keyboard.
        .safeAreaPadding(.bottom, keyboardShown ? 0 : GlassTabBar.contentInset)
        // The voice beam rises from the base of the whole app: on Agents over
        // the chat; on the other tabs behind the tickets, the notes and the
        // Settings panel (user, 2026-11-28 and 2026-12-13). Both stay alive
        // so a tab switch keeps the beam where it is.
        .background { VoiceBeamLayer(model: model, sample: beam).opacity(selection == .agents ? 0 : 1) }
        .overlay { VoiceBeamLayer(model: model, sample: beam).opacity(selection == .agents ? 1 : 0) }
        .overlayPreferenceValue(HostedPanelKey.self) { panels in
            glassLayer(panels)
        }
        // RR-602: in from the right edge, one tab right; from the left, one
        // tab left. Off while the ticket modal or a note is up.
        .gesture(edgeSwipe(.leading))
        .gesture(edgeSwipe(.trailing))
        .onChange(of: selection) { old, tab in
            swipe(from: old, to: tab)
            movePanel(to: tab)
        }
        // The project tabs come up once the Workspace has loaded.
        .onChange(of: workspaceReady) {
            if selection == .workspace { movePanel(to: .workspace) }
        }
        .animation(RelayMotion.enter, value: keyboardShown)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            keyboardShown = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardShown = false
        }
        // RR-551: the ticket modal covers the tab bar too, as an open note
        // does (RR-670), and what is behind them is out of reach.
        .disabled(isCovered)
        .accessibilityHidden(isCovered)
        .overlay { TicketModalView(model: model, sample: ticketSample) }
        // A slash command's menu, as a sheet over the chat and the tab bar.
        .overlayPreferenceValue(CommandMenuSheetKey.self) { menu in
            CommandMenuSheetHost(presentation: selection == .agents && !model.isTicketOpen ? menu : nil)
        }
        .overlay {
            NoteSheetHost(model: model, sample: notesSample?.feed, startsFocused: notesSample?.startsFocused ?? false,
                          startsArmed: notesSample?.startsArmed ?? false)
        }
        // Banners float over the modal and its scrim, so they are drawn here, last.
        .overlayPreferenceValue(FloatingBannerKey.self) { banner in
            Color.clear.ignoresSafeArea().relayBanner(banner)
        }
        .onAppear { if let ticketSample, LaunchOptions.current.cycleTicketEvery == nil { model.showSampleTicket(ticketSample.row) } }
        // RR-545: a tapped reply notification opens the Agents tab on its agent.
        .onChange(of: model.agentsTabRequests) { withAnimation(RelayMotion.move) { tabSelection.wrappedValue = .agents } }
        #if DEBUG
        .onAppear { notesSample?.show(in: model.notes) }
        .task { await playBeamSample() }
        .task { await cycleTabsForRecording() }
        .task { await edgeSwipesForRecording() }
        .task { await cycleTicketForRecording() }
        .task { await cycleNoteRecording() }
        #endif
    }

    /// The debug beam: `--sample-glow`'s, or a sample recording's.
    private var beam: AppGlowState? {
        beamSample ?? (notesSample?.dock?.phase == .recording ? .listening : nil)
    }

    /// The ticket modal or a note is up over the tabs.
    private var isCovered: Bool { model.isTicketOpen || model.notes.isOpen }

    /// Between Agents, Workspace and Notetaker one tab's panel morphs straight
    /// into the next one's (user, 2026-11-28). To or from Settings, which has
    /// no panel, the panel sinks into the tab bar, or pushes out of it, as the
    /// desktop wheel's submenus do (`PanelPop`).
    private func movePanel(to tab: MainTab) {
        let hasPanel = hasPanel(tab)
        if reduceMotion {
            panelTab = hasPanel ? tab : nil
            panelOut = hasPanel ? 1 : 0
        } else if !hasPanel {
            withAnimation(PanelPop.animation) { panelOut = 0 }
        } else if panelTab != nil, panelOut == 1 {
            withAnimation(Self.morph) { panelTab = tab }
        } else {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { panelTab = tab }
            withAnimation(PanelPop.animation) { panelOut = 1 }
        }
    }

    /// No Liquid Glass under the jet black bars: its refracted edge and
    /// shadow showed round them, which the Figma doesn't have (user,
    /// 2026-11-28). They keep their place in the glass container, so the
    /// panels still move with the bar.
    static let barGlass = Glass.identity

    /// The dock reshaping into the project tabs and back: no bounce.
    private static let morph = Animation.spring(duration: 0.44, bounce: 0)
    /// The tabs with a panel above the tab bar.
    private static let panelTabs: Set<MainTab> = [.agents, .workspace, .notetaker]

    /// Whether `tab` has its panel up now. The Workspace has its project
    /// tabs only once its list has loaded; until then the dock sinks into
    /// the tab bar, as on the way to Settings, rather than vanishing, and
    /// the project tabs push out when the list arrives (user, 2026-11-28).
    private func hasPanel(_ tab: MainTab) -> Bool {
        Self.panelTabs.contains(tab) && (tab != .workspace || workspaceReady)
    }

    /// The Workspace's list has loaded, so it shows its project tabs
    /// (`WorkspaceTabView`).
    private var workspaceReady: Bool {
        let feed = WorkspaceFeed.debugSample(workspaceSample) ?? WorkspaceFeed(session: model.session)
        guard let workspace = feed.workspace else { return false }
        return workspace.error == nil
    }

    /// The tabs' panels and the tab bar in one `GlassEffectContainer`
    /// (RR-552, RR-553), so the panel's glass and the bar's merge as the
    /// panel pushes out of the bar or sinks back into it (`movePanel`). The
    /// panel is drawn from its page's live copy; only once the page has gone
    /// (sinking on the way to Settings) from the last copy it handed up. With
    /// Reduce Motion the selected tab's panel crossfades instead.
    private func glassLayer(_ panels: [MainTab: HostedPanel]) -> some View {
        GeometryReader { proxy in
            let bar = CGRect(x: RelayMetrics.barMargin,
                             y: proxy.size.height - GlassTabBar.bottomOffset - GlassTabBar.height,
                             width: proxy.size.width - 2 * RelayMetrics.barMargin,
                             height: GlassTabBar.height)
            let _ = panels.values.forEach { popCache.remember($0, at: $0.place(in: proxy)) }
            GlassEffectContainer(spacing: Self.morphSpacing) {
                ZStack(alignment: .bottom) {
                    if reduceMotion {
                        if let panel = panels[selection] {
                            panelGlass(panel, frame: panel.place(in: proxy))
                                .id(panel.tab)
                                .transition(.opacity)
                        }
                    }
                    if !keyboardShown {
                        GlassTabBar.MorphGlass(morph: glassMorph)
                            .padding(.bottom, GlassTabBar.bottomOffset)
                            .transition(.opacity.combined(with: .offset(y: 16)))
                    }
                    // Over the bar's black, so the two can flow together as one.
                    if !reduceMotion, let panelTab, let entry = panels[panelTab].map({
                        PanelPopCache.Entry(panel: $0, frame: $0.place(in: proxy))
                    }) ?? popCache.entries[panelTab] {
                        poppingPanel(entry.panel, place: entry.frame, bar: bar,
                                     interactive: panelTab == selection)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .environment(\.relayGlassFlat, true)
            // The tabs above every glass in the container, so a panel's glass
            // sinking into the bar passes under them, not over them.
            .overlay(alignment: .bottom) {
                if !keyboardShown {
                    GlassTabBar(selection: tabSelection, morph: glassMorph, shift: pillShift)
                        .padding(.bottom, GlassTabBar.bottomOffset)
                        .transition(.opacity.combined(with: .offset(y: 16)))
                }
            }
        }
        .ignoresSafeArea()
    }

    /// The panel `panelOut` of the way out of the bar (`PanelPop`). When it
    /// morphs into the other tab's panel, its contents fade out quickly and
    /// the new ones fade in once the glass has nearly arrived, so only the
    /// glass morphs.
    private func poppingPanel(_ panel: HostedPanel, place: CGRect, bar: CGRect, interactive: Bool) -> some View {
        ZStack {
            panel.content
                .id(panel.tab)
                .transition(.asymmetric(
                    insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.2)),
                    removal: .opacity.animation(.easeOut(duration: 0.08))))
        }
        .modifier(PanelPop(progress: panelOut, place: place, bar: bar, radius: Self.panelRadius))
        .allowsHitTesting(interactive)
        // When the text box grows or shrinks (talking, the transcript, a
        // draft, a message sent), the place the Agents screen holds jumps to
        // its new size at once; move the glass with the dock's own animation.
        .animation(RelayMotion.move, value: panel.textKey)
    }

    /// With Reduce Motion: the selected tab's panel glass at `frame`.
    private func panelGlass(_ panel: HostedPanel?, frame: CGRect) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.panelRadius, style: .continuous)
        return ZStack {
            if let panel {
                panel.content
                    .id(panel.tab)
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.2)),
                        removal: .opacity.animation(.easeOut(duration: 0.08))))
            }
        }
        // Bottom-anchored, so while the dock's own height animates (the
        // text box after talking) its buttons stay put inside the glass.
        .frame(width: frame.width, height: frame.height, alignment: .bottom)
        // Contents leaving a glass that is shrinking stay inside it.
        .clipShape(shape)
        // Sinking into the tab bar with no panel, it is untinted: the bar's
        // tint over its own read as a dark band as the two merged.
        .background { if panel != nil { RelayJetBackground(shape: shape) } }
        .glassEffect(Self.barGlass, in: shape)
        .position(x: frame.midX, y: frame.midY)
        // When the text box grows or shrinks (talking, the transcript, a
        // draft, a message sent), the place the Agents screen holds jumps to
        // its new size at once; move the glass with the dock's own animation
        // instead. Only then: between tabs the glass follows the page as it
        // moves, and chasing it with an animation made it lurch.
        .animation(RelayMotion.move, value: panel?.textKey ?? "")
    }

    /// Black behind the status bar, fading out over `fade` points below it.
    private struct StatusBarScrim: View {
        static let fade: CGFloat = 20

        var body: some View {
            GeometryReader { proxy in
                let inset = proxy.safeAreaInsets.top
                let height = inset + Self.fade
                LinearGradient(stops: [.init(color: RelayColor.neutral1, location: 0),
                                       .init(color: RelayColor.neutral1, location: inset / max(height, 1)),
                                       .init(color: RelayColor.neutral1.opacity(0), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: height)
                    .offset(y: -inset)
            }
            .frame(height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    #if DEBUG
    /// `--sample-glow=listening|playing` holds that beam; `cycle` raises
    /// listening, lets it go, raises playback and lets it go, over and over.
    private func playBeamSample() async {
        switch LaunchOptions.current.sampleGlow {
        case "listening": beamSample = .listening
        case "playing": beamSample = .playing
        case "cycle":
            while !Task.isCancelled {
                for (state, hold) in [(AppGlowState.listening, 2.0), (.none, 1.5), (.playing, 2.0), (.none, 1.5)] {
                    beamSample = state
                    try? await Task.sleep(for: .seconds(hold))
                }
            }
        default: break
        }
    }

    /// `--cycle-tabs=<seconds>`: steps through every pair of tabs both ways on
    /// its own, so the glass morphs can be recorded in the simulator.
    /// Debug: opens the sample ticket from the first card and closes it again.
    private func cycleTicketForRecording() async {
        guard let every = LaunchOptions.current.cycleTicketEvery, let ticketSample else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(every))
            model.showSampleTicket(ticketSample.row, from: CGRect(x: 16, y: 170, width: 370, height: 84))
            try? await Task.sleep(for: .seconds(every))
            model.closeTicket()
        }
    }

    /// `--edge-swipes=<seconds>`: plays scripted edge swipes through the
    /// same handler as a finger (RR-602), so the tracking, a cancelled swipe
    /// and committed ones both ways can be recorded in the simulator, which
    /// cannot swipe on its own: right edge part way and back, right edge to
    /// Workspace, Notetaker and Settings, left edge back again to Agents.
    private func edgeSwipesForRecording() async {
        guard let every = LaunchOptions.current.edgeSwipesEvery else { return }
        let width = 402.0
        let swipes: [(HorizontalEdge, Double)] = [(.trailing, 0.35), (.trailing, 0.7), (.trailing, 0.7),
                                                  (.trailing, 0.7), (.leading, 0.7), (.leading, 0.7), (.leading, 0.7)]
        while !Task.isCancelled {
            for (edge, distance) in swipes {
                try? await Task.sleep(for: .seconds(every))
                let sign = edge == .trailing ? -1.0 : 1.0
                // The finger moves in over 0.6 s, pauses, then lets go.
                for step in 1...36 {
                    let eased = 1 - pow(1 - Double(step) / 36, 2)
                    followEdgeSwipe(edge, .changed(translation: sign * eased * distance * width, width: width))
                    try? await Task.sleep(for: .milliseconds(16))
                }
                try? await Task.sleep(for: .milliseconds(300))
                followEdgeSwipe(edge, .ended(translation: sign * distance * width, velocity: 0, width: width))
            }
        }
    }

    /// `--cycle-recording=<seconds>`: works the Notetaker dock by itself, since
    /// the simulator cannot be tapped from a script.
    private func cycleNoteRecording() async {
        guard let every = LaunchOptions.current.cycleRecordingEvery else { return }
        let recorder = model.recorder
        while !Task.isCancelled {
            for step in [{ recorder.start() }, { recorder.pause() }, { recorder.resume() }, { recorder.save() }] {
                try? await Task.sleep(for: .seconds(every))
                await step().value
            }
            try? await Task.sleep(for: .seconds(14))
        }
    }

    private func cycleTabsForRecording() async {
        guard let every = LaunchOptions.current.cycleTabsEvery else { return }
        let order: [MainTab] = [.workspace, .agents, .notetaker, .agents, .settings, .workspace, .notetaker, .workspace,
                                .settings, .notetaker, .settings, .agents]
        while !Task.isCancelled {
            for tab in order {
                try? await Task.sleep(for: .seconds(every))
                withAnimation(RelayMotion.move) { tabSelection.wrappedValue = tab }
            }
        }
    }
    #endif

    @ViewBuilder
    private func page(_ tab: MainTab) -> some View {
        switch tab {
        case .agents: AgentsTabView(model: model)
        case .workspace: WorkspaceTabView(model: model, sample: WorkspaceFeed.debugSample(workspaceSample))
        case .notetaker: NotetakerTabView(model: model, sample: notesSample)
        case .settings: SettingsTabView(model: model)
        }
    }

    static func index(_ tab: MainTab) -> Double {
        Double(MainTab.allCases.firstIndex(of: tab) ?? 0)
    }

    /// Swipes the pages from `old` to `new` on the tab bar pill's own
    /// animation, so they travel with it: one page to the next, or several
    /// pages across. With Reduce Motion the pages crossfade.
    private func swipe(from old: MainTab, to new: MainTab) {
        let target = Self.index(new)
        guard !reduceMotion else {
            withAnimation(RelayMotion.enter) { pages = [new] }
            pagePosition = target
            return
        }
        let start = Self.index(old)
        let range = min(start, target)...max(start, target)
        pages = MainTab.allCases.filter { pages.contains($0) || range.contains(Self.index($0)) }
        withAnimation(RelayMotion.move) {
            pagePosition = target
        } completion: {
            if selection == new { pages = [new] }
        }
    }

    private func edgeSwipe(_ edge: HorizontalEdge) -> TabEdgeSwipeGesture {
        TabEdgeSwipeGesture(edge: edge, isEnabled: !isCovered,
                            canBegin: { TabEdgeSwipe.target(from: selection, edge: edge) != nil },
                            onPhase: { followEdgeSwipe(edge, $0) })
    }

    /// RR-602: a swipe in from `edge`. While the finger is down the pages
    /// and the tab bar's pill follow it towards the next tab; letting go
    /// past halfway, or with a fling, turns the page on the tab bar's own
    /// animation, from where the finger left it, with a light tap; otherwise
    /// they slide back. With Reduce Motion nothing follows the finger: a
    /// committed swipe crossfades as a tap on the tab bar does.
    private func followEdgeSwipe(_ edge: HorizontalEdge, _ phase: TabEdgeSwipePhase) {
        guard let target = TabEdgeSwipe.target(from: selection, edge: edge) else { return }
        let rest = Self.index(selection)
        switch phase {
        case let .changed(translation, width):
            guard !reduceMotion else { return }
            let shift = TabEdgeSwipe.shift(translation: translation, width: width, edge: edge)
            if !pages.contains(target) {
                pages = MainTab.allCases.filter { pages.contains($0) || $0 == target }
            }
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                pagePosition = rest + shift
                pillShift = shift
            }
        case let .ended(translation, velocity, width)
            where TabEdgeSwipe.commits(translation: translation, velocity: velocity, width: width, edge: edge):
            RelayHaptics.tap()
            withAnimation(RelayMotion.move) {
                pillShift = 0
                tabSelection.wrappedValue = target
            }
        case .ended, .cancelled:
            guard pagePosition != rest || pillShift != 0 else { return }
            withAnimation(RelayMotion.move) {
                pagePosition = rest
                pillShift = 0
            } completion: {
                if pagePosition == Self.index(selection) { pages = [selection] }
            }
        }
    }

    /// The selected tab, for the tab bar and the requests that switch tabs.
    private var tabSelection: Binding<MainTab> {
        Binding(get: { selection }, set: {
            if $0 != selection { RelayPerf.untilFrame("TabSwitch") }
            selection = $0
        })
    }
}

/// One page of the tab swipe: `index - position` page widths from centre.
private struct PageSwipe: ViewModifier, Animatable {
    var position: Double
    let index: Double

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    func body(content: Content) -> some View {
        let shift = index - position
        content
            // The page's bounds, inside the offset as the panel's place is,
            // so the tab view can take the offset back out of the panel's.
            .transformAnchorPreference(key: HostedPanelKey.self, value: .bounds) { panels, page in
                for tab in panels.keys { panels[tab]?.page = page }
            }
            .visualEffect { page, geometry in page.offset(x: shift * geometry.size.width) }
    }
}

/// The voice beam along the base of the app, fed by the live voice layer
/// (or, in Debug, `--sample-glow`): listening while the user talks or a note
/// is recorded (RR-671), playing while a reply plays on the phone. Its own view, so the voice layer's
/// changes redraw only it.
private struct VoiceBeamLayer: View {
    let model: AppModel
    var sample: AppGlowState?

    var body: some View {
        VoiceBeam(state: state, cornerRadius: 0, fullView: true)
            .ignoresSafeArea()
    }

    private var state: AppGlowState {
        if let sample { return sample }
        if model.recorder.phase == .recording { return .listening }
        guard let voice = model.voice else { return .none }
        let listening = voice.isListening || voice.activity == .listening || voice.activity == .hearing
        return .resolve(listening: listening, playing: voice.isSpeaking)
    }
}

import Foundation

/// Debug-only launch arguments that open the app on a given screen, for
/// simulator screenshots:
/// - `--gallery` shows the design-system reference gallery, and
///   `--gallery=<page>` opens it on one of its pages,
/// - `--stage=<splash|permissions|pairing|tutorial|app>` starts at a stage,
/// - `--pairing-step=<scan|check>` opens the pairing flow on a step,
/// - `--tab=<agents|workspace|notetaker|settings>` opens the app on a tab,
/// - `--permission-step=<microphone|localNetwork|camera|notifications>` opens the
///   permissions stage on that step even if it was already decided,
/// - `--workspace-sample=<list|empty|error|unreachable|truncated|stale>` fills the Workspace tab
///   with sample data instead of the Mac's,
/// - `--agents-sample=<ready|holding|playing|not-running|unreachable|long-draft>`
///   shows the Agents tab with sample data in one of its states (RR-540),
/// - `--tutorial-step=<basics|hold|release|play|stop|done>` shows a tutorial step with
///   sample data (RR-542),
/// - `--ticket-sample=<short|long|loading|error|truncated|unsupported|done>` opens the Workspace
///   tab's ticket modal on sample data (add `--workspace-sample=unreachable` for the banner),
/// - `--notes-sample=<list|empty|loading|error|stale|unreachable|unsupported|truncated>` fills the
///   Notetaker tab with sample data (RR-670),
/// - `--note-sample=<open|empty|long|loading|error|pending|summary-failed|no-transcript|no-duration|waiting|failed|failing|refused|copied|confirm|keyboard>`
///   opens a sample note over it (add `--notes-sample=unreachable` for the banner),
/// - `--dock-sample=<rest|recording|long|confirm|paused|interrupted|stopped|recovered|microphone-off|microphone-in-use|nothing-recorded>`
///   shows the Notetaker dock in one of its states (RR-671),
/// - `--recording-sample=<waiting|old-mac|sending|queued|transcribing|failed>` puts a saved
///   recording that is not a note yet at the top of the list,
/// - `--synthetic-microphone` records notes from a synthetic voice instead of the microphone,
/// - `--cycle-recording=<seconds>` starts, pauses, resumes and saves a note on its own, each
///   after so many seconds (with `--synthetic-microphone` and `--scripted-mac`),
/// - `--sample-settings` fills the Settings tab with sample data, unpaired,
/// - `--open-dropdown=<title>` opens the dropdown with that title (such as
///   `Model`) once it shows (RR-600, screenshots of the open menu),
/// - `--cycle-tabs=<seconds>` switches between the tabs on its own (RR-552, recording the glass morphs),
/// - `--edge-swipes=<seconds>` plays scripted edge swipes between the tabs (RR-602),
/// - `--sample-glow=<listening|playing|cycle>` shows a state glow behind every screen, or
///   raises and sinks them in turn (RR-553, recording the glows on each tab),
/// - `--scroll-bottom` opens scrolling screens at their end,
/// - `--reset-onboarding` forgets that onboarding finished, as a fresh install,
/// - `--scripted-mac=<seconds>` connects to a scripted Mac inside the app that
///   sends a reply from George every `seconds`, and `--scripted-mac-drop=<seconds>`
///   makes it unreachable after `seconds` (RR-545, reply notifications);
///   `--scripted-mac-voiced` voices its replies on the phone (RR-568). It also
///   has notes, and makes one of each recording it is sent (RR-671),
/// - `--recording-note` says this phone is recording a note without recording
///   one, so nothing speaks here or on the Mac (RR-673).
/// Release builds ignore them.
struct LaunchOptions: Equatable {
    var showsGallery = false
    var galleryPage: String?
    var stage: AppStage?
    var tab: MainTab?
    var pairingStep: String?
    var workspaceSample: String?
    var agentsSample: String?
    var tutorialSample: String?
    var ticketSample: String?
    var notesSample: String?
    var noteSample: String?
    var dockSample: String?
    var recordingSample: String?
    var syntheticMicrophone = false
    var resetsOnboarding = false
    var permissionStep: PermissionStep?
    var sampleSettings = false
    var scrollsToBottom = false
    var scriptedMacReplyEvery: Double?
    var scriptedMacDropAfter: Double?
    var scriptedMacVoiced = false
    var recordsNote = false
    var cycleTabsEvery: Double?
    var edgeSwipesEvery: Double?
    /// Debug: switches the sample agent every so many seconds, or opens and
    /// closes the sample ticket, to record those transitions.
    var cycleAgentsEvery: Double?
    var cycleTicketEvery: Double?
    var cycleRecordingEvery: Double?
    var sampleGlow: String?
    var openDropdown: String?

    init(arguments: [String]) {
        for argument in arguments {
            if argument == "--gallery" { showsGallery = true }
            if let value = Self.value(of: "--gallery", in: argument) {
                showsGallery = true
                galleryPage = value
            }
            if argument == "--reset-onboarding" { resetsOnboarding = true }
            if argument == "--scroll-bottom" { scrollsToBottom = true }
            if argument == "--sample-settings" { sampleSettings = true }
            if argument == "--scripted-mac-voiced" { scriptedMacVoiced = true }
            if argument == "--recording-note" { recordsNote = true }
            if argument == "--synthetic-microphone" { syntheticMicrophone = true }
            if let value = Self.value(of: "--stage", in: argument) { stage = AppStage(rawValue: value) }
            if let value = Self.value(of: "--pairing-step", in: argument) { pairingStep = value }
            if let value = Self.value(of: "--permission-step", in: argument) { permissionStep = PermissionStep(rawValue: value) }
            if let value = Self.value(of: "--workspace-sample", in: argument) { workspaceSample = value }
            if let value = Self.value(of: "--ticket-sample", in: argument) { ticketSample = value }
            if let value = Self.value(of: "--notes-sample", in: argument) { notesSample = value }
            if let value = Self.value(of: "--note-sample", in: argument) { noteSample = value }
            if let value = Self.value(of: "--dock-sample", in: argument) { dockSample = value }
            if let value = Self.value(of: "--recording-sample", in: argument) { recordingSample = value }
            if let value = Self.value(of: "--tab", in: argument) { tab = MainTab(rawValue: value) }
            if let value = Self.value(of: "--agents-sample", in: argument) { agentsSample = value }
            if let value = Self.value(of: "--tutorial-step", in: argument) { tutorialSample = value }
            if let value = Self.value(of: "--scripted-mac", in: argument) { scriptedMacReplyEvery = Double(value) }
            if let value = Self.value(of: "--scripted-mac-drop", in: argument) { scriptedMacDropAfter = Double(value) }
            if let value = Self.value(of: "--cycle-tabs", in: argument) { cycleTabsEvery = Double(value) }
            if let value = Self.value(of: "--edge-swipes", in: argument) { edgeSwipesEvery = Double(value) }
            if let value = Self.value(of: "--cycle-agents", in: argument) { cycleAgentsEvery = Double(value) }
            if let value = Self.value(of: "--cycle-ticket", in: argument) { cycleTicketEvery = Double(value) }
            if let value = Self.value(of: "--cycle-recording", in: argument) { cycleRecordingEvery = Double(value) }
            if let value = Self.value(of: "--sample-glow", in: argument) { sampleGlow = value }
            if let value = Self.value(of: "--open-dropdown", in: argument) { openDropdown = value }
        }
    }

    /// The tab asked for, or the one whose sample opens over it.
    var initialTab: MainTab {
        tab ?? (ticketSample != nil ? .workspace
                : noteSample != nil || dockSample != nil || recordingSample != nil ? .notetaker : .agents)
    }

    static var current: LaunchOptions {
        #if DEBUG
        LaunchOptions(arguments: ProcessInfo.processInfo.arguments)
        #else
        LaunchOptions(arguments: [])
        #endif
    }

    private static func value(of name: String, in argument: String) -> String? {
        let prefix = name + "="
        return argument.hasPrefix(prefix) ? String(argument.dropFirst(prefix.count)) : nil
    }
}

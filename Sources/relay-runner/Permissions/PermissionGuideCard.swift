import AppKit
import SwiftUI

/// macOS 27.3 (user, 2026-12-21): System Settings no longer takes an app
/// dragged into a permission list, and Accessibility became System & App
/// Protection Override, granted through its + button, a choice between
/// Choose Apps and Override System Protections, and five warnings. Beside
/// System Settings, Relay Runner shows what to click and why instead of the
/// "Drag me" tile.
enum PermissionGuide {
    /// The first macOS that adds apps only through the + button.
    static let firstVersion = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)

    static func applies(to kind: PermissionKind,
                        operatingSystem: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> Bool {
        content(for: kind) != nil && isAtLeast(operatingSystem, firstVersion)
    }

    static func isAtLeast(_ version: OperatingSystemVersion, _ minimum: OperatingSystemVersion) -> Bool {
        (version.majorVersion, version.minorVersion, version.patchVersion)
            >= (minimum.majorVersion, minimum.minorVersion, minimum.patchVersion)
    }

    /// A miniature of the System Settings control a step points at.
    enum Control: Equatable {
        case plusButton
        case recentlyRequested
        case button(String, Tone)
        case fiveOKs
        case appSwitch
        /// The file picker + opens: Applications, Relay Runner, Open.
        case openPanel

        enum Tone: Equatable { case plain, warning, accent }
    }

    struct Step: Equatable {
        let title: String
        let control: Control
        var note: String? = nil
    }

    struct Content: Equatable {
        let title: String
        let reason: String
        let steps: [Step]
        let granted: String
        /// The five warnings' reasons, shown under step 4.
        var explainsWarnings = false
    }

    static let kicker = "Relay Runner needs"
    static let waiting = "Waiting for you in System Settings"
    static let warningsDisclosure = "What Relay does with each"

    /// The five warnings of Override System Protections, in macOS's order,
    /// each with what Relay Runner does with it.
    static let warnings: [(title: String, reason: String)] = [
        ("Read, change, delete and export all your data", "Relay acts only when you or an agent ask."),
        ("View hidden and recently deleted photos", "Relay doesn’t use this. macOS bundles it in."),
        ("View history and browse as you on websites", "Only when you ask an agent to use a site."),
        ("Control your Mac, apps and settings", "Types your dictation and clicks for agents."),
        ("Read and monitor everything", "Hears your Talk keys and lets agents read windows."),
    ]

    /// macOS 27.3 lists an app here only once it has been granted before, so
    /// a new install is added through + and the file picker (user, 2026-12-21).
    static let plusStep = Step(title: "Click + under the list, then enter your password if asked",
                               control: .plusButton)
    static let pickStep = Step(title: "Click Applications, choose Relay Runner, then click Open",
                               control: .openPanel,
                               note: "If a menu opens instead, choose Relay Runner under Recently Requested.")
    static let switchStep = Step(title: "Check the switch next to Relay Runner is on", control: .appSwitch)

    static func content(for kind: PermissionKind) -> Content? {
        switch kind {
        case .accessibility:
            return Content(
                title: "Control of your Mac",
                reason: "macOS asks you to add Relay Runner by hand now.",
                steps: [
                    Step(title: "Click + under the list", control: .plusButton),
                    Step(title: "Choose Relay Runner under Recently Requested", control: .recentlyRequested),
                    Step(title: "Click Override System Protections",
                         control: .button("Override System Protections", .plain),
                         note: "Not Choose Apps: Relay types and clicks in whichever app you’re using."),
                    Step(title: "Click OK on all five warnings", control: .fiveOKs),
                    Step(title: "Click Allow System & App Protection Override, then enter your password",
                         control: .button("Allow System & App Protection Override", .warning)),
                ],
                granted: "Relay Runner can control your Mac",
                explainsWarnings: true
            )
        case .screenRecording:
            return Content(
                title: "Screen recording",
                reason: "So agents can see the window you’re working in.",
                steps: [
                    plusStep,
                    pickStep,
                    switchStep,
                    Step(title: "Click Quit & Reopen", control: .button("Quit & Reopen", .accent),
                         note: "Relay Runner opens again right where you left off."),
                ],
                granted: "Screen recording is on"
            )
        case .inputMonitoring:
            return Content(
                title: "Input monitoring",
                reason: "So your Talk and Dictate keys work in any app.",
                steps: [
                    plusStep,
                    pickStep,
                    switchStep,
                ],
                granted: "Input monitoring is on"
            )
        case .microphone, .camera:
            return nil
        }
    }
}

enum PermissionGuideStyle {
    static let width: CGFloat = 360
    static let padding: CGFloat = 20
    static let cornerRadius: CGFloat = 16
    static let numberSize: CGFloat = 22
    static let macAccent = Color(red: 10 / 255, green: 132 / 255, blue: 255 / 255)
    static let macWarning = Color(red: 255 / 255, green: 69 / 255, blue: 58 / 255)
    static let macControl = Color(red: 58 / 255, green: 58 / 255, blue: 60 / 255)
    static let macMenu = Color(red: 44 / 255, green: 44 / 255, blue: 46 / 255)
    static let relayIcon = Color(red: 43 / 255, green: 17 / 255, blue: 232 / 255)
}

/// The card beside System Settings: what to click, in order, and why.
struct PermissionGuideCard: View {
    let content: PermissionGuide.Content
    let isGranted: Bool
    var onSizeChange: (CGSize) -> Void = { _ in }
    @State private var showsWarnings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(PermissionGuide.kicker)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(SettingsSurfaceColor.secondaryText)
                Text(content.title)
                    .font(AppTypography.font(.cardHeading, size: 18))
                    .foregroundStyle(.white)
                Text(content.reason)
                    .font(AppTypography.font(.caption))
                    .foregroundStyle(SettingsSurfaceColor.secondaryText)
            }
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(content.steps.enumerated()), id: \.offset) { index, step in
                    stepRow(number: index + 1, step: step)
                }
            }
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
            status
        }
        .padding(PermissionGuideStyle.padding)
        .frame(width: PermissionGuideStyle.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: PermissionGuideStyle.cornerRadius, style: .continuous)
                .fill(Color.black)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PermissionGuideStyle.cornerRadius, style: .continuous)
                .gradientStroke(BoardDarkSurfaceStyle.glassRim)
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { onSizeChange(proxy.size) }
                    .onChange(of: proxy.size) { _, size in onSizeChange(size) }
            }
        )
        .animation(RelayMotion.change(reduceMotion: reduceMotion), value: showsWarnings)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(PermissionGuide.kicker) \(content.title)")
    }

    private func stepRow(number: Int, step: PermissionGuide.Step) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(AppTypography.font(.caption))
                .foregroundStyle(.white)
                .frame(width: PermissionGuideStyle.numberSize, height: PermissionGuideStyle.numberSize)
                .background(Circle().fill(Color(nsColor: GraphicalTheme.neutral2NSColor)))
                .overlay(Circle().gradientStroke(BoardDarkSurfaceStyle.glassRim))
            VStack(alignment: .leading, spacing: 8) {
                Text(step.title)
                    .font(AppTypography.font(.body, size: 14))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                control(step.control)
                if let note = step.note {
                    Text(note)
                        .font(AppTypography.font(.caption))
                        .foregroundStyle(SettingsSurfaceColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if step.control == .fiveOKs, content.explainsWarnings {
                    warningsDisclosure
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func control(_ control: PermissionGuide.Control) -> some View {
        switch control {
        case .plusButton:
            HStack(spacing: 0) {
                Text("+")
                    .padding(.horizontal, 10).padding(.vertical, 2)
                    .foregroundStyle(.white)
                    .background(RoundedRectangle(cornerRadius: 6).fill(PermissionGuideStyle.macAccent))
                Text("\u{2212}")
                    .padding(.horizontal, 10).padding(.vertical, 2)
                    .foregroundStyle(SettingsSurfaceColor.secondaryText)
            }
            .font(.system(size: 14, weight: .medium))
            .background(RoundedRectangle(cornerRadius: 6).fill(PermissionGuideStyle.macMenu))
            .accessibilityHidden(true)
        case .recentlyRequested:
            VStack(alignment: .leading, spacing: 2) {
                Text("Choose App\u{2026}")
                    .foregroundStyle(SettingsSurfaceColor.secondaryText)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                Text("Recently Requested")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(SettingsSurfaceColor.secondaryText)
                    .padding(.horizontal, 8).padding(.top, 4)
                HStack(spacing: 6) {
                    Circle().fill(PermissionGuideStyle.relayIcon).frame(width: 12, height: 12)
                    Text("Relay Runner").foregroundStyle(.white)
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5).fill(PermissionGuideStyle.macAccent))
            }
            .font(.system(size: 12, weight: .medium))
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(PermissionGuideStyle.macMenu))
            .accessibilityHidden(true)
        case .button(let title, let tone):
            macButton(title, tone: tone)
        case .fiveOKs:
            HStack(spacing: 6) {
                ForEach(0..<5, id: \.self) { _ in macButton("OK", tone: .warning) }
            }
            .accessibilityHidden(true)
        case .appSwitch:
            HStack(spacing: 8) {
                Circle().fill(PermissionGuideStyle.relayIcon).frame(width: 14, height: 14)
                Text("Relay Runner")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                Spacer(minLength: 24)
                Capsule()
                    .fill(PermissionGuideStyle.macAccent)
                    .frame(width: 30, height: 18)
                    .overlay(alignment: .trailing) {
                        Circle().fill(.white).frame(width: 14, height: 14).padding(.trailing, 2)
                    }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(width: 210)
            .background(RoundedRectangle(cornerRadius: 6).fill(PermissionGuideStyle.macMenu))
            .accessibilityHidden(true)
        case .openPanel:
            openPanel
        }
    }

    /// A miniature of the file picker: Applications in the sidebar, Relay
    /// Runner selected, Open lit.
    private var openPanel: some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recents").foregroundStyle(SettingsSurfaceColor.secondaryText)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                    Text("Applications").foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(PermissionGuideStyle.macControl))
                    Text("Desktop").foregroundStyle(SettingsSurfaceColor.secondaryText)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                }
                .frame(width: 92, alignment: .leading)
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1, height: 62)
                VStack(alignment: .leading, spacing: 2) {
                    appRow("Preview", selected: false)
                    appRow("Relay Runner", selected: true)
                    appRow("Safari", selected: false)
                }
                .padding(.leading, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 6) {
                macButton("Cancel", tone: .plain)
                macButton("Open", tone: .accent)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .padding(8)
        .frame(width: 250)
        .background(RoundedRectangle(cornerRadius: 8).fill(PermissionGuideStyle.macMenu))
        .accessibilityHidden(true)
    }

    private func appRow(_ name: String, selected: Bool) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(selected ? PermissionGuideStyle.relayIcon : PermissionGuideStyle.macControl)
                .frame(width: 10, height: 10)
            Text(name).foregroundStyle(selected ? .white : SettingsSurfaceColor.secondaryText)
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 4).fill(selected ? PermissionGuideStyle.macAccent : .clear))
    }

    private func macButton(_ title: String, tone: PermissionGuide.Control.Tone) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(tone == .warning ? PermissionGuideStyle.macWarning : .white)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(tone == .accent ? PermissionGuideStyle.macAccent : PermissionGuideStyle.macControl)
            )
            .accessibilityHidden(true)
    }

    private var warningsDisclosure: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                showsWarnings.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(PermissionGuide.warningsDisclosure)
                    LucideImage(showsWarnings ? .chevronDown : .chevronRight, size: 12)
                }
                .font(AppTypography.font(.caption))
                .foregroundStyle(.white)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsWarnings ? "Expanded" : "Collapsed")
            if showsWarnings {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(PermissionGuide.warnings, id: \.title) { warning in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(warning.title)
                                .font(AppTypography.font(.cardHeading, size: 12))
                                .foregroundStyle(.white)
                            Text(warning.reason)
                                .font(AppTypography.font(.caption))
                                .foregroundStyle(SettingsSurfaceColor.secondaryText)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: GraphicalTheme.neutral1NSColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .gradientStroke(BoardDarkSurfaceStyle.glassRim)
                )
                .transition(.relayElement)
            }
        }
    }

    private var status: some View {
        RelaySwap(isGranted) { isGranted in
            HStack(spacing: 8) {
                if isGranted {
                    LucideImage(.circleCheck, size: 14)
                        .foregroundStyle(.green)
                    Text(content.granted)
                        .foregroundStyle(.white)
                } else {
                    HStack(spacing: 2) {
                        ForEach(0..<4, id: \.self) { _ in
                            Circle().fill(.white).frame(width: 3, height: 3)
                        }
                    }
                    Text(PermissionGuide.waiting)
                        .foregroundStyle(SettingsSurfaceColor.secondaryText)
                }
            }
            .font(AppTypography.font(.caption))
        }
    }
}

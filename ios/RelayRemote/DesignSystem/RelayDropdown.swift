import SwiftUI

/// The app's dropdown, as the Mac's Settings dropdowns (`SettingsMenuOptions`
/// in a `SettingsDropdownPresenter` panel): a field pill with the value and a
/// chevron that drops a glass menu from the pill. Each option's name leads
/// and the selected one's check sits at the trailing edge, so no name moves
/// when the selection does (user, 2026-11-28). No popover: its pointer and
/// callout read as a different app (user, 2026-12-01, RR-600).
///
/// The menu is drawn by `relayDropdownHost()` at the app's root, so it floats
/// over scroll views, their masks and the tab bar. It opens below the pill,
/// or above it when there is more room there; past `maxHeight` the options
/// scroll. A touch anywhere outside closes it, as VoiceOver's escape does.
struct RelayDropdown: View {
    /// What the options are: VoiceOver's name for the pill and the open menu.
    let title: String
    let label: String
    let options: [(value: String, label: String)]
    let selection: String?
    /// A heading above the options, when the pill alone does not say what they are.
    var heading: String? = nil
    let choose: (String) -> Void
    @State private var isPresented = false

    var body: some View {
        Button { setPresented(!isPresented) } label: {
            HStack(spacing: 6) {
                Text(label).relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .contentTransition(.opacity)
                    .animation(RelayMotion.enter, value: label)
                LucideImage(.chevronDown, size: 16).foregroundStyle(RelayColor.neutral7)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: RelayMetrics.controlHeight)
            // While open the hairline brightens, as the Mac's select shows its ring.
            .modifier(FieldSurface(stroke: isPresented ? RelayColor.neutral6 : RelayColor.neutral4.opacity(0.5)))
            .animation(RelayMotion.press, value: isPresented)
            .contentShape(Rectangle())
        }
        .buttonStyle(.relayPlain)
        .accessibilityLabel(title)
        .accessibilityValue(label)
        .anchorPreference(key: RelayDropdownKey.self, value: .bounds) { anchor in
            guard isPresented else { return nil }
            let presented = $isPresented
            return RelayDropdownMenu(title: title, heading: heading, options: options, selection: selection,
                                     anchor: anchor, choose: choose,
                                     dismiss: { withAnimation(RelayDropdownMetrics.close) { presented.wrappedValue = false } })
        }
        #if DEBUG
        .task {
            guard LaunchOptions.current.openDropdown == title else { return }
            try? await Task.sleep(for: .seconds(1.5))
            setPresented(true)
        }
        #endif
    }

    private func setPresented(_ presented: Bool) {
        withAnimation(presented ? RelayDropdownMetrics.open : RelayDropdownMetrics.close) { isPresented = presented }
    }
}

/// The menu's sizes and motion, from the Mac's (`SettingsMenuOptions`,
/// `RelayWindowMotion`) with the phone's 44 pt rows.
enum RelayDropdownMetrics {
    /// The Mac's select popover radius (`radiusS`).
    static let radius: CGFloat = 12
    /// Around the rows and between them, as the Mac's `spaceXXS`.
    static let padding: CGFloat = 4
    static let rowSpacing: CGFloat = 2
    /// The pressed row's fill, inset in the panel (the Mac's `radiusXS`).
    static let rowRadius: CGFloat = 8
    static let headingHeight: CGFloat = 32
    /// Between the pill and the menu, as on the Mac.
    static let gap: CGFloat = 8
    /// Kept clear of the screen's edges.
    static let margin: CGFloat = 8
    static let minWidth: CGFloat = 200
    /// At most this tall; past it the options scroll.
    static let maxHeight: CGFloat = 360

    /// The Mac's popup entrance: 0.2 s on the kit's ease-out (0.16, 1, 0.3, 1),
    /// growing from 96% and sharpening from a 12 pt blur.
    static let open = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.2)
    /// The Mac's exit, quicker: 0.16 s accelerating away (0.4, 0, 1, 1).
    static let close = Animation.timingCurve(0.4, 0, 1, 1, duration: 0.16)
    static let hiddenScale: CGFloat = 0.96
    static let hiddenBlur: CGFloat = 12
}

/// An open dropdown, handed up to `relayDropdownHost()`.
struct RelayDropdownMenu {
    let title: String
    let heading: String?
    let options: [(value: String, label: String)]
    let selection: String?
    let anchor: Anchor<CGRect>
    let choose: (String) -> Void
    let dismiss: () -> Void

    /// The rows' full height, before any limit.
    var contentHeight: CGFloat {
        let rows = CGFloat(options.count)
        return rows * RelayMetrics.controlHeight + max(0, rows - 1) * RelayDropdownMetrics.rowSpacing
            + 2 * RelayDropdownMetrics.padding + (heading == nil ? 0 : RelayDropdownMetrics.headingHeight)
    }
}

struct RelayDropdownKey: PreferenceKey {
    static var defaultValue: RelayDropdownMenu? { nil }

    static func reduce(value: inout RelayDropdownMenu?, nextValue: () -> RelayDropdownMenu?) {
        value = nextValue() ?? value
    }
}

extension View {
    /// Draws the open `RelayDropdown`'s menu over this view. Apply it once, to
    /// the app's root.
    func relayDropdownHost() -> some View {
        overlayPreferenceValue(RelayDropdownKey.self) { menu in
            RelayDropdownLayer(menu: menu)
        }
    }
}

/// Where the menu goes: under the pill, or over it when there is more room
/// above; its leading edge on the pill's, or its trailing edge for a pill in
/// the screen's right half; inside the screen.
struct RelayDropdownPlacement: Equatable {
    let frame: CGRect
    /// True when it opens above the pill.
    let above: Bool

    init(pill: CGRect, bounds: CGRect, contentHeight: CGFloat) {
        let m = RelayDropdownMetrics.self
        let width = min(max(pill.width, m.minWidth), bounds.width - 2 * m.margin)
        let x = pill.midX > bounds.midX ? pill.maxX - width : pill.minX
        let clampedX = min(max(x, bounds.minX + m.margin), bounds.maxX - m.margin - width)
        let wanted = min(contentHeight, m.maxHeight)
        let below = bounds.maxY - m.margin - (pill.maxY + m.gap)
        let over = pill.minY - m.gap - (bounds.minY + m.margin)
        above = wanted > below && over > below
        let height = max(0, min(wanted, above ? over : below))
        let y = above ? pill.minY - m.gap - height : pill.maxY + m.gap
        frame = CGRect(x: clampedX, y: y, width: width, height: height)
    }

    /// The point the menu grows from and shrinks into: the edge by the pill,
    /// under the pill's middle.
    func unitAnchor(pill: CGRect) -> UnitPoint {
        let x = frame.width > 0 ? min(max((pill.midX - frame.minX) / frame.width, 0), 1) : 0.5
        return UnitPoint(x: x, y: above ? 1 : 0)
    }
}

/// The open menu and, behind it, a clear layer that closes it on any touch.
private struct RelayDropdownLayer: View {
    let menu: RelayDropdownMenu?

    var body: some View {
        ZStack {
            if let menu {
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    // Closes as the finger lands, as the Mac's menu does on mouse down.
                    .gesture(DragGesture(minimumDistance: 0).onChanged { _ in menu.dismiss() })
                    .accessibilityHidden(true)
            }
            GeometryReader { proxy in
                if let menu {
                    let pill = proxy[menu.anchor]
                    let placement = RelayDropdownPlacement(pill: pill, bounds: CGRect(origin: .zero, size: proxy.size),
                                                           contentHeight: menu.contentHeight)
                    RelayDropdownPanel(menu: menu)
                        .frame(width: placement.frame.width, height: placement.frame.height)
                        .transition(.relayDropdown(anchor: placement.unitAnchor(pill: pill)))
                        .offset(x: placement.frame.minX, y: placement.frame.minY)
                }
            }
        }
    }
}

/// The glass panel and its rows.
private struct RelayDropdownPanel: View {
    let menu: RelayDropdownMenu
    @AccessibilityFocusState private var focused: String?

    var body: some View {
        let m = RelayDropdownMetrics.self
        let shape = RoundedRectangle(cornerRadius: m.radius, style: .continuous)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: m.rowSpacing) {
                    if let heading = menu.heading {
                        Text(heading).relayTextStyle(.caption).foregroundStyle(RelayColor.neutral7)
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(height: m.headingHeight - m.rowSpacing, alignment: .bottomLeading)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(menu.options, id: \.value) { option in
                        row(option)
                    }
                }
                .padding(m.padding)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .onAppear {
                if let selection = menu.selection { proxy.scrollTo(selection, anchor: .center) }
                focused = menu.selection ?? menu.options.first?.value
            }
        }
        .clipShape(shape)
        .background {
            RelayGlassBackground(glass: .bar, shape: shape)
                .overlay(RelayGlassRim(shape: shape, light: RelayGlass.bar.rimLight))
                .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(menu.title)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, menu.dismiss)
    }

    private func row(_ option: (value: String, label: String)) -> some View {
        let selected = option.value == menu.selection
        return Button {
            RelayHaptics.tap()
            menu.choose(option.value)
            menu.dismiss()
        } label: {
            HStack(spacing: 12) {
                Text(option.label).relayTextStyle(.body).foregroundStyle(RelayColor.neutral10)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity, alignment: .leading)
                LucideImage(.check, size: 16).foregroundStyle(RelayColor.neutral10)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(height: RelayMetrics.controlHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(RelayDropdownRowStyle())
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityFocused($focused, equals: option.value)
        .id(option.value)
    }
}

/// The Mac's highlighted option (`cardActiveFill`, #212529 at 75%), shown
/// while the finger is down. No scale: the rows sit still, as on the Mac.
private struct RelayDropdownRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: RelayDropdownMetrics.rowRadius, style: .continuous)
                    .fill(RelayColor.neutral4.opacity(0.75))
                    .opacity(configuration.isPressed ? 1 : 0)
            }
            .animation(RelayMotion.press, value: configuration.isPressed)
    }
}

/// The menu's hidden state: the Mac's popup at rest, faded, at 96% and
/// blurred 12 pt. Reduce Motion keeps only the fade.
private struct RelayDropdownPresence: ViewModifier {
    let hidden: Bool
    let anchor: UnitPoint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let move = hidden && !reduceMotion
        content
            .opacity(hidden ? 0 : 1)
            .blur(radius: move ? RelayDropdownMetrics.hiddenBlur : 0)
            .scaleEffect(move ? RelayDropdownMetrics.hiddenScale : 1, anchor: anchor)
    }
}

extension AnyTransition {
    /// The dropdown menu opening out of its pill and closing back into it,
    /// with the Mac's popup timing.
    static func relayDropdown(anchor: UnitPoint) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(active: RelayDropdownPresence(hidden: true, anchor: anchor),
                                 identity: RelayDropdownPresence(hidden: false, anchor: anchor))
                .animation(RelayDropdownMetrics.open),
            removal: .modifier(active: RelayDropdownPresence(hidden: true, anchor: anchor),
                               identity: RelayDropdownPresence(hidden: false, anchor: anchor))
                .animation(RelayDropdownMetrics.close))
    }
}

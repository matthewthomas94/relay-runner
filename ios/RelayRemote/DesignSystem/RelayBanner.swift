import SwiftUI

/// An alert or status banner from the styles board ("Mac unreachable",
/// "Reconnecting" and so on): an outline icon, a title, a short message and
/// an optional secondary action, on a glass panel.
struct RelayBanner: Equatable, Identifiable {
    struct Action: Equatable {
        let title: String
        /// Compared by title only, so an unchanged banner does not re-animate.
        let perform: () -> Void

        static func == (lhs: Action, rhs: Action) -> Bool { lhs.title == rhs.title }
    }

    var id: String { title }
    let icon: LucideIcon
    let title: String
    var message: String?
    /// Error banners draw their icon in the error colour.
    var isError = false
    /// Draws shimmering skeleton dots in the icon's place, for a banner that
    /// says work is under way (RR-604: no spinners).
    var isBusy = false
    var action: Action?
    /// A text link under the message, such as Get Tailscale (RR-555).
    var link: Action?

    /// Tailscale in the App Store (id checked against Apple's lookup, 2026-11-28).
    static let tailscaleAppStoreURL = URL(string: "https://apps.apple.com/app/tailscale/id1470499037")!
}

struct RelayBannerView: View {
    let banner: RelayBanner

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            if banner.isBusy {
                SkeletonField {
                    Color.clear.frame(width: 24, height: 24).skeletonBone(radius: 6)
                }
                .accessibilityHidden(true)
            } else {
                LucideImage(banner.icon, size: 24)
                    .foregroundStyle(banner.isError ? RelayColor.error : RelayColor.neutral10)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(banner.title)
                    .relayTextStyle(.body)
                    .foregroundStyle(RelayColor.neutral10)
                if let message = banner.message {
                    Text(message)
                        .relayTextStyle(.caption)
                        .foregroundStyle(RelayColor.neutral7)
                }
                if let link = banner.link {
                    Button(link.title, action: link.perform)
                        .buttonStyle(RelayBannerLinkStyle())
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let action = banner.action {
                Button(action.title, action: action.perform)
                    .buttonStyle(.relaySecondary)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, banner.action == nil ? 16 : 12)
        .padding(.vertical, 12)
        .frame(minHeight: RelayBannerMetrics.height)
        .relayGlass(.panel)
        .accessibilityElement(children: .contain)
    }
}

/// A banner's text link: underlined caption, the shared press feedback and tap haptic.
private struct RelayBannerLinkStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .relayTextStyle(.caption)
            .underline()
            .foregroundStyle(RelayColor.neutral10)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
            .relayPressed(configuration.isPressed)
    }
}

/// Where a floating banner sits: in the Agents header's place, just below the
/// status bar (the safe area's top, plus the header's 2 pt), 12 pt in from
/// each side. 47 pt from the screen's top, as in `25-agents-mac-unreachable.jpg`,
/// crowded the status bar on the phone (user, 2026-11-28).
enum RelayBannerMetrics {
    static let top: CGFloat = 2
    static let sideMargin: CGFloat = 12
    /// The least height of a banner (a title and one line).
    static let height: CGFloat = 64
}

/// A banner a screen asks its container to float, for a screen whose container
/// draws something over it, such as the Workspace's ticket modal (RR-551). The
/// container shows it with `overlayPreferenceValue`, last, so it sits above.
struct FloatingBannerKey: PreferenceKey {
    static var defaultValue: RelayBanner? { nil }

    static func reduce(value: inout RelayBanner?, nextValue: () -> RelayBanner?) {
        value = nextValue() ?? value
    }
}

extension View {
    /// Hands `banner` to the container that floats banners (`FloatingBannerKey`).
    func floatingBanner(_ banner: RelayBanner?) -> some View {
        preference(key: FloatingBannerKey.self, value: banner)
    }

    /// Floats `banner` over this view, below the status bar. It never pushes
    /// content down. Apply it to a full-screen view.
    func relayBanner(_ banner: RelayBanner?) -> some View {
        overlay(alignment: .top) {
            ZStack {
                if let banner {
                    RelayBannerView(banner: banner)
                        .padding(.horizontal, RelayBannerMetrics.sideMargin)
                        .padding(.top, RelayBannerMetrics.top)
                        // Drops in from the top and leaves the way it came, faster.
                        .transition(.asymmetric(
                            insertion: .offset(y: -16).combined(with: .opacity).combined(with: .scale(scale: 0.97, anchor: .top)),
                            removal: .offset(y: -12).combined(with: .opacity).animation(.easeOut(duration: 0.18))))
                }
            }
            .animation(RelayMotion.enter, value: banner)
        }
    }
}

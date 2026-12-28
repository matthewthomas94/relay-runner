import SwiftUI

/// The autoplay tile's icon: a play triangle inside a circular arrow. The tile
/// colours it.
struct SessionWheelAutoPlayGlyph: View {
    let size: CGFloat

    /// Two icons in one, so it is drawn larger than the others.
    static let scale: CGFloat = 1.4

    var body: some View {
        SessionWheelAutoPlayShape()
            .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            .frame(width: size * Self.scale, height: size * Self.scale)
            .accessibilityHidden(true)
    }
}

/// Rune Icons has no autoplay icon, so this puts its `play` inside an arrow drawn
/// for the app in the bundled icons' 24×24 viewBox and outline style. Rune's own
/// circular arrows leave no room for it.
struct SessionWheelAutoPlayShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: 12, y: 12.75)
        let radius: CGFloat = 9.75
        let tipAngle = Angle.degrees(-108)
        // CGFloat throughout: Swift 6.1 on CI finds cos of a Double ambiguous here.
        let tipRadians = CGFloat(tipAngle.radians)
        let tip = CGPoint(x: center.x + radius * cos(tipRadians), y: center.y + radius * sin(tipRadians))
        var path = Path()
        // Clockwise from the gap at the top, round to the arrow's tip.
        path.addArc(center: center, radius: radius, startAngle: .degrees(-62), endAngle: tipAngle, clockwise: false)
        for arm in [-45, 45] as [CGFloat] {
            let angle = tipRadians - .pi / 2 + arm * .pi / 180
            path.move(to: tip)
            path.addLine(to: CGPoint(x: tip.x + 4 * cos(angle), y: tip.y + 4 * sin(angle)))
        }
        // Set right of centre by eye: a triangle's weight is on its left.
        path.addPath(LucideIcon.play.geometry.stroke,
                     transform: CGAffineTransform(translationX: 12.75, y: 13).scaledBy(x: 0.36, y: 0.36).translatedBy(x: -12.5, y: -12))
        return path.applying(LucideShape.viewBoxTransform(into: rect))
    }
}

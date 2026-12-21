import AppKit

/// The Mailbell mark as a menu bar template image, one variant per connection state.
///
/// The geometry is the mark from `Resources/logo.svg` on its original 48-unit grid.
/// Drawing it here keeps the icon sharp at every scale and visible in unbundled `make run` builds.
enum MenuBarIcon {
    enum Style: CaseIterable {
        /// Filled bell: connected.
        case solid
        /// Outlined bell: signed out.
        case outline
        /// Filled bell with a dot: connecting or reconnecting.
        case badge
        /// Filled bell with a slash: needs attention.
        case slash

        /// What VoiceOver reads for the status item, so each state stays distinguishable.
        var accessibilityDescription: String {
            switch self {
            case .solid: return "Mailbell, connected"
            case .outline: return "Mailbell, not connected"
            case .badge: return "Mailbell, connecting"
            case .slash: return "Mailbell, needs attention"
            }
        }
    }

    static func style(for status: MonitorStatus) -> Style {
        switch status {
        case .connected: return .solid
        case .connecting, .reconnecting: return .badge
        case .reauthRequired, .error: return .slash
        case .signedOut: return .outline
        }
    }

    static func image(for status: MonitorStatus) -> NSImage {
        images[style(for: status)] ?? makeImage(.solid)
    }

    private static let images: [Style: NSImage] = Dictionary(
        uniqueKeysWithValues: Style.allCases.map { ($0, makeImage($0)) }
    )

    private static let pointSize: CGFloat = 18
    /// Points per grid unit. The mark is 34.74 units tall, so it stands 16 pt high.
    private static let scale: CGFloat = 0.46
    private static let markCenter = CGPoint(x: 24, y: 25.37)
    private static let lineWidth: CGFloat = 2.6

    static func makeImage(_ style: Style) -> NSImage {
        let size = NSSize(width: pointSize, height: pointSize)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: pointSize / 2, y: pointSize / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -markCenter.x, y: -markCenter.y)
            draw(style, in: context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = style.accessibilityDescription
        return image
    }

    private static func draw(_ style: Style, in context: CGContext) {
        context.setFillColor(NSColor.black.cgColor)
        context.setStrokeColor(NSColor.black.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        switch style {
        case .solid:
            drawFilledBell(in: context)
        case .outline:
            drawOutlinedBell(in: context)
        case .badge:
            let center = CGPoint(x: 37, y: 12.5)
            context.saveGState()
            cut(circle(center: center, radius: 8.6), from: context)
            drawFilledBell(in: context)
            context.restoreGState()
            context.addPath(circle(center: center, radius: 5.6))
            context.fillPath()
        case .slash:
            let slash = CGMutablePath()
            slash.move(to: CGPoint(x: 8.5, y: 8.5))
            slash.addLine(to: CGPoint(x: 40.5, y: 42.5))
            context.saveGState()
            cut(stroked(slash, width: lineWidth * 3), from: context)
            drawFilledBell(in: context)
            context.restoreGState()
            context.addPath(slash)
            context.strokePath()
        }
    }

    private static func drawFilledBell(in context: CGContext) {
        context.saveGState()
        for edge in flapEdges {
            cut(stroked(edge, width: lineWidth), from: context)
        }
        context.addPath(bell)
        context.fillPath()
        context.restoreGState()
        context.addPath(clapper)
        context.fillPath()
    }

    private static func drawOutlinedBell(in context: CGContext) {
        context.saveGState()
        let bell = Self.bell
        context.addPath(bell)
        context.clip()
        // A double-width stroke clipped to the bell keeps the outline inside the filled shape's bounds.
        context.setLineWidth(lineWidth * 2)
        context.addPath(bell)
        context.strokePath()
        context.setLineWidth(lineWidth)
        for edge in flapEdges {
            context.addPath(edge)
        }
        context.strokePath()
        context.restoreGState()
        context.addPath(clapper)
        context.fillPath()
    }

    /// Removes `path` from the area that later drawing can reach, until the graphics state is restored.
    private static func cut(_ path: CGPath, from context: CGContext) {
        context.addRect(CGRect(x: -48, y: -48, width: 144, height: 144))
        context.addPath(path)
        context.clip(using: .evenOdd)
    }

    private static func stroked(_ path: CGPath, width: CGFloat) -> CGPath {
        path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
    }

    private static func circle(center: CGPoint, radius: CGFloat) -> CGPath {
        CGPath(
            ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2),
            transform: nil
        )
    }

    private static func point(_ horizontal: CGFloat, _ vertical: CGFloat) -> CGPoint {
        CGPoint(x: horizontal, y: vertical)
    }

    private static var bell: CGPath {
        let path = CGMutablePath()
        path.move(to: point(24, 8))
        path.addCurve(to: point(34, 18), control1: point(29.52, 8), control2: point(34, 12.48))
        path.addCurve(to: point(39, 33.5), control1: point(34, 26), control2: point(36, 30))
        path.addCurve(to: point(38, 36), control1: point(40, 34.8), control2: point(39.3, 36))
        path.addLine(to: point(10, 36))
        path.addCurve(to: point(9, 33.5), control1: point(8.7, 36), control2: point(8, 34.8))
        path.addCurve(to: point(14, 18), control1: point(12, 30), control2: point(14, 26))
        path.addCurve(to: point(24, 8), control1: point(14, 12.48), control2: point(18.48, 8))
        path.closeSubpath()
        return path
    }

    /// The envelope flap that cuts across the bell, as its two edges.
    /// Each edge is cut on its own: one even-odd cut of both would fill the overlap at the tip again.
    private static var flapEdges: [CGPath] {
        [6, 42].map { horizontal in
            let path = CGMutablePath()
            path.move(to: point(horizontal, 15))
            path.addLine(to: point(24, 28))
            return path
        }
    }

    private static var clapper: CGPath {
        let path = CGMutablePath()
        path.move(to: point(19.4, 39))
        path.addLine(to: point(28.6, 39))
        path.addCurve(to: point(24, 42.74), control1: point(28.15, 41.18), control2: point(26.23, 42.74))
        path.addCurve(to: point(19.4, 39), control1: point(21.77, 42.74), control2: point(19.85, 41.18))
        path.closeSubpath()
        return path
    }
}

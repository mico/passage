import AppKit
import PassageCore
import SwiftUI

extension Color {
    static let routeBlue = Color(red: 0.30, green: 0.61, blue: 0.96)
    static let chartBlue = Color(red: 0.55, green: 0.78, blue: 1.0)
    static let routeOrange = Color(red: 0.95, green: 0.64, blue: 0.29)
    static let fair = Color(red: 1.0, green: 0.78, blue: 0.34)
    static let poor = Color(red: 1.0, green: 0.60, blue: 0.38)
    static let lost = Color(red: 1.0, green: 0.54, blue: 0.50)

    static func bar(_ score: Int) -> Color {
        score == 0 ? .lost : score >= 8 ? .chartBlue : score >= 5 ? .fair : .poor
    }
}

extension Level {
    var color: Color {
        switch self {
        case .good, .off: .primary
        case .fair: .fair
        case .poor: .poor
        case .lost: .lost
        }
    }
}

/// The Pulse: six bars, taller is better. Each state also has its own shape.
enum PulseIcon {
    static let height: CGFloat = 18

    static func width(_ level: Level) -> CGFloat { level == .lost ? 27 : 28 }

    static func draw(level: Level, scores: [Int], color: NSColor, failed: NSColor, scale k: CGFloat = 1) {
        color.setFill()
        color.setStroke()
        func bar(_ x: CGFloat, _ h: CGFloat, _ c: NSColor) {
            c.setFill()
            NSBezierPath(roundedRect: NSRect(x: x * k, y: (height - h) / 2 * k, width: 3 * k, height: h * k), xRadius: 1.5 * k, yRadius: 1.5 * k).fill()
        }
        func size(_ score: Int) -> CGFloat { score == 0 ? 3 : 3 + CGFloat(score) * 1.35 }
        switch level {
        case .off:
            NSBezierPath(roundedRect: NSRect(x: 0, y: (height - 3) / 2 * k, width: 28 * k, height: 3 * k), xRadius: 1.5 * k, yRadius: 1.5 * k).fill()
        case .lost:
            for (i, s) in [6, 3, 1].enumerated() { bar(CGFloat(i) * 5, size(s), color) }
            let cross = NSBezierPath()
            cross.lineWidth = 2.4 * k
            cross.lineCapStyle = .round
            for (a, b) in [((17, 5), (25, 13)), ((25, 5), (17, 13))] {
                cross.move(to: NSPoint(x: CGFloat(a.0) * k, y: CGFloat(a.1) * k))
                cross.line(to: NSPoint(x: CGFloat(b.0) * k, y: CGFloat(b.1) * k))
            }
            cross.stroke()
        default:
            // Right after connecting there are fewer than six checks, so earlier ones stay as faint dots.
            let recent = Array(scores.suffix(6)), empty = 6 - recent.count
            for i in 0..<6 {
                if i < empty { bar(CGFloat(i) * 5, 3, color.withAlphaComponent(0.4)) } else {
                    let s = recent[i - empty]
                    bar(CGFloat(i) * 5, size(s), s == 0 ? failed : color)
                }
            }
        }
    }

    static func menuBar(level: Level, scores: [Int], note: String?) -> NSImage {
        let plain = (level == .good || level == .off) && note == nil
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let noteWidth = note.map { ($0 as NSString).size(withAttributes: [.font: font]).width + 6 } ?? 0
        let w = width(level)
        let image = NSImage(size: NSSize(width: w + noteWidth, height: height), flipped: false) { _ in
            // Bright shades for a dark menu bar, deep ones for a light one.
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let amber = dark ? NSColor(Color.fair) : NSColor(red: 0.55, green: 0.35, blue: 0, alpha: 1)
            let red = dark ? NSColor(red: 1, green: 0.62, blue: 0.58, alpha: 1) : NSColor(red: 0.75, green: 0.1, blue: 0.08, alpha: 1)
            let warning: NSColor = switch level {
            case .fair: amber
            case .poor: dark ? NSColor(red: 1, green: 0.68, blue: 0.45, alpha: 1) : NSColor(red: 0.72, green: 0.27, blue: 0, alpha: 1)
            case .lost: red
            default: dark ? .white : .black
            }
            draw(level: level, scores: scores, color: plain ? .black : warning, failed: plain ? .black : red)
            if let note {
                let text = NSAttributedString(string: note, attributes: [.font: font, .foregroundColor: amber])
                text.draw(at: NSPoint(x: w + 6, y: (height - text.size().height) / 2))
            }
            return true
        }
        // A template lets macOS pick black or white to suit the menu bar.
        image.isTemplate = plain
        return image
    }
}

struct Pulse: View {
    var level: Level
    var scores: [Int]
    var scale: CGFloat = 1

    var body: some View {
        Canvas { context, _ in
            context.withCGContext { cg in
                let old = NSGraphicsContext.current
                NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
                let color: NSColor = level == .off ? NSColor(white: 0.62, alpha: 1) : level == .good ? .white : NSColor(level.color)
                PulseIcon.draw(level: level, scores: scores, color: color, failed: NSColor(Color.lost), scale: scale)
                NSGraphicsContext.current = old
            }
        }
        .frame(width: 28 * scale, height: PulseIcon.height * scale)
        .accessibilityLabel(level.word)
    }
}

/// Bars for a stretch of time. Nil slots are drawn as faint dots.
struct QualityChart: View {
    var scores: [Int?]
    var spacing: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(Array(scores.enumerated()), id: \.offset) { _, s in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(s.map(Color.bar) ?? Color.white.opacity(0.18))
                        .frame(maxWidth: .infinity)
                        .frame(height: s.map { max(8, geo.size.height * CGFloat($0) / 10) } ?? 4)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

struct AllowanceBar: View {
    var allowance: Allowance
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(allowance.isLow ? Color.fair : .white).frame(width: max(allowance.used > 0 ? 6 : 0, geo.size.width * allowance.fraction))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

func rate(_ bytesPerSecond: Int64) -> String { formatBytes(bytesPerSecond) + "/s" }

@MainActor
struct Explanation {
    let model: AppModel

    var word: String { model.phase == .checking ? "Checking" : model.level.word }

    /// Says what is happening and, when something is wrong, whose fault it looks like.
    var detail: String {
        guard let name = model.selected?.name else { return "Add a server to get started." }
        if model.phase == .checking { return "Loading a real page through \(name)." }
        if model.phase == .off { return model.problem ?? "Your Mac is using its normal connection." }
        let cause = switch model.ownInternet {
        case true?: " Your own internet is fine."
        case false?: " Your own internet isn't answering either."
        case nil: ""
        }
        switch model.level {
        case .good: return "Fast and steady."
        case .fair: return "Slower than it could be." + cause
        case .poor: return "Slow, or dropping requests." + cause
        case .lost: return "Pages won't load until you switch or disconnect." + cause
        case .off: return ""
        }
    }
}

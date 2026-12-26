import SwiftUI

/// Outlines use staff coordinates with ten points between adjacent lines.
enum ScoreSymbols {
    private struct Rhythm {
        let base: Int
        let flags: Int
        let dotted: Bool

        init(_ duration: Int) {
            let quarter = MIDIComposition.ticksPerBeat
            var length = quarter * 4
            var divisions = 0
            while length > duration && divisions < 6 {
                length /= 2
                divisions += 1
            }
            base = length
            flags = max(0, divisions - 2)
            dotted = duration == length * 3 / 2
        }
    }

    static func clef(in context: inout GraphicsContext, x: CGFloat, top: CGFloat, bass: Bool, ink: Color) {
        var pen = context
        pen.translateBy(x: x, y: top)
        pen.fill(bass ? bassClef : trebleClef, with: .color(ink))
    }

    static func note(in context: inout GraphicsContext, center: CGPoint, duration: Int,
                     stemUp: Bool, showStem: Bool, ink: Color) {
        let rhythm = Rhythm(duration)
        let quarter = MIDIComposition.ticksPerBeat
        let whole = rhythm.base == 4 * quarter
        let head = whole ? wholeHead : rhythm.base == 2 * quarter ? halfHead : solidHead
        var pen = context
        pen.translateBy(x: center.x, y: center.y)
        pen.fill(head, with: .color(ink), style: FillStyle(eoFill: true))
        if rhythm.dotted {
            dot(in: &pen, x: whole ? 12 : 10.5, y: -2.5, ink: ink)
        }
        guard showStem, !whole else { return }

        // Both stem directions carry flags to the right of the stem.
        let length = 35 + CGFloat(max(0, rhythm.flags - 2)) * 6.5
        pen.translateBy(x: stemUp ? 5.55 : -5.55, y: 0)
        if !stemUp { pen.scaleBy(x: 1, y: -1) }
        pen.fill(Path(CGRect(x: -0.65, y: -length, width: 1.3, height: length - 1)), with: .color(ink))
        pen.translateBy(x: 0, y: -length)
        for index in 0..<rhythm.flags {
            pen.fill(index == rhythm.flags - 1 ? lastFlag : innerFlag, with: .color(ink))
            pen.translateBy(x: 0, y: 6.5)
        }
    }

    /// Center is on the middle staff line. Whole rests hang from the line above it.
    static func rest(in context: inout GraphicsContext, center: CGPoint, duration: Int, ink: Color) {
        let rhythm = Rhythm(duration)
        let quarter = MIDIComposition.ticksPerBeat
        var pen = context
        pen.translateBy(x: center.x, y: center.y)
        if rhythm.dotted { dot(in: &pen, x: 10, y: -5, ink: ink) }
        switch rhythm.base {
        case 4 * quarter:
            pen.fill(Path(CGRect(x: -6.5, y: -10, width: 13, height: 5)), with: .color(ink))
        case 2 * quarter:
            pen.fill(Path(CGRect(x: -6.5, y: -5, width: 13, height: 5)), with: .color(ink))
        case quarter:
            pen.fill(quarterRest, with: .color(ink))
        default:
            // Each extra hook descends one staff space along the same sloping stem.
            let extra = CGFloat(rhythm.flags - 1)
            pen.translateBy(x: 1.4 * extra, y: -10 * (extra / 2).rounded(.down))
            let tail = 10 + 10 * extra
            var shaft = Outline()
            shaft.move(4.4, -7.6)
            shaft.line(5.6, -7.6)
            shaft.line(0.6 - 2.8 * extra, tail)
            shaft.line(-1.4 - 2.8 * extra, tail)
            pen.fill(shaft.path, with: .color(ink))
            for _ in 0..<rhythm.flags {
                pen.fill(restHook, with: .color(ink))
                pen.translateBy(x: -2.8, y: 10)
            }
        }
    }

    private static func dot(in pen: inout GraphicsContext, x: CGFloat, y: CGFloat, ink: Color) {
        pen.fill(Path(ellipseIn: CGRect(x: x - 1.65, y: y - 1.65, width: 3.3, height: 3.3)), with: .color(ink))
    }

    private static let solidHead: Path = {
        var path = Path()
        path.addEllipse(in: CGRect(x: -6.6, y: -4.5, width: 13.2, height: 9),
                        transform: CGAffineTransform(rotationAngle: -0.42))
        return path
    }()

    private static let halfHead: Path = {
        var path = solidHead
        path.addEllipse(in: CGRect(x: -5.6, y: -1.95, width: 11.2, height: 3.9),
                        transform: CGAffineTransform(rotationAngle: -0.56))
        return path
    }()

    private static let wholeHead: Path = {
        var path = Path(ellipseIn: CGRect(x: -7.5, y: -5, width: 15, height: 10))
        path.addEllipse(in: CGRect(x: -2.8, y: -4.6, width: 5.6, height: 9.2),
                        transform: CGAffineTransform(rotationAngle: -0.55))
        return path
    }()

    private static let lastFlag: Path = {
        var p = Outline()
        p.move(-0.65, 0)
        p.line(0.65, 0)
        p.curve(1.6, 6.1, 13.9, 9.6, 6.1, 21.8)
        p.line(5.2, 21.3)
        p.curve(9.7, 11.5, 3.2, 10.1, -0.65, 7)
        return p.path
    }()

    private static let innerFlag: Path = {
        var p = Outline()
        p.move(-0.65, 0)
        p.line(0.65, 0)
        p.curve(2, 4.9, 10.9, 7.7, 7.1, 16.1)
        p.line(6.2, 15.8)
        p.curve(7.6, 10.7, 3.7, 8.8, -0.65, 6.2)
        return p.path
    }()

    private static let restHook: Path = {
        var p = Outline()
        p.move(5.4, -7.4)
        p.curve(2.6, -3.2, -5.8, -0.3, -5.8, -6.3)
        p.curve(-5.8, -10.8, 0.7, -10.6, 0.2, -6.3)
        p.curve(0.2, -4.2, 3, -6.2, 4.5, -7.9)
        return p.path
    }()

    private static let quarterRest: Path = {
        var p = Outline()
        p.move(-3.4, -15)
        p.line(4.9, -5.5)
        p.curve(0.2, 0.4, -1.1, 1.5, 5.5, 8.1)
        p.line(4.8, 9)
        p.curve(-0.3, 5.6, -6.7, 6.1, -0.6, 15.3)
        p.curve(-9, 10.6, -7.2, 2, 1.2, 5.6)
        p.line(-5.2, -1.7)
        p.curve(-1.1, -6.6, 0.2, -8.3, -4.2, -14.3)
        return p.path
    }()

    private static let bassClef: Path = {
        var p = Outline()
        p.move(2.7, 32.7)
        p.curve(12.6, 27.2, 19.1, 20.3, 18.6, 10.3)
        p.curve(18.2, -2, 6.8, -0.4, 5.1, 7.2)
        p.curve(7.9, 4.3, 12.6, 6.3, 12, 10.7)
        p.curve(11.3, 16.1, 2.5, 15.8, 3.2, 8.7)
        p.curve(4.5, -4.6, 24.8, -4.3, 24, 10.7)
        p.curve(23.6, 20.8, 14, 28.8, 3.2, 33.8)
        p.path.addEllipse(in: CGRect(x: 27.2, y: 2.9, width: 4.2, height: 4.2))
        p.path.addEllipse(in: CGRect(x: 27.2, y: 12.9, width: 4.2, height: 4.2))
        return p.path
    }()

    private static let trebleClef: Path = {
        var p = Outline()
        p.move(13.4, 35.4)
        p.curve(2.5, 30.6, 8.4, 18.1, 17.2, 18.6)
        p.curve(31.3, 18.5, 32.6, 41.4, 15.4, 41.8)
        p.curve(2, 42.1, -3.9, 26.2, 7.5, 15)
        p.curve(15.9, 6.8, 24.8, -1.7, 20.7, -9.6)
        p.curve(14.9, -8.3, 13.2, -0.2, 14.4, 7.9)
        p.line(20.9, 44.1)
        p.curve(23.4, 59.3, 4, 57.1, 6.4, 47.4)
        p.curve(7.6, 42.3, 15.2, 43.9, 14.1, 48.9)
        p.curve(13.7, 51, 11.9, 52, 9.8, 51.8)
        p.curve(14.2, 56.3, 21.5, 52.3, 19.5, 44.2)
        p.line(12.8, 7.9)
        p.curve(11.1, -1.4, 13, -10, 19.4, -14.2)
        p.curve(31.7, -2, 19.6, 11.4, 11.2, 18.5)
        p.curve(-1.3, 29.1, 4.7, 40.7, 15.4, 40.3)
        p.curve(28, 40, 28.3, 22, 17, 22.8)
        p.curve(11.1, 23.1, 8.4, 30.9, 14, 34.4)
        return p.path
    }()

    private struct Outline {
        var path = Path()

        mutating func move(_ x: CGFloat, _ y: CGFloat) { path.move(to: CGPoint(x: x, y: y)) }
        mutating func line(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: CGPoint(x: x, y: y)) }

        mutating func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat,
                            _ x: CGFloat, _ y: CGFloat) {
            path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
        }
    }
}

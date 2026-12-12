import Foundation

struct MIDIControlPoint: Codable, Equatable, Sendable {
    enum Kind: Int, Codable, CaseIterable, Sendable {
        case bend, modulation

        var range: ClosedRange<Int> {
            self == .bend ? -8192...8191 : 0...127
        }
    }

    var tick: Int
    var kind: Kind
    var value: Int

    static func precedes(_ a: Self, _ b: Self) -> Bool {
        (a.tick, a.kind.rawValue) < (b.tick, b.kind.rawValue)
    }

    // Keep the last write for a lane at a given tick, including explicit resets.
    static func ordered(_ points: [Self]) -> [Self] {
        var result = [Self]()
        for point in points.sorted(by: precedes) {
            if let last = result.last, last.kind == point.kind && last.tick == point.tick {
                result[result.count - 1] = point
            } else {
                result.append(point)
            }
        }
        return result
    }

    static func clip(_ points: [Self], to range: Range<Int>) -> [Self] {
        guard !range.isEmpty, !points.isEmpty else { return [] }
        var state = [Kind: Int]()
        var result = [Self]()
        for point in points {
            if point.tick >= range.upperBound { break }
            if point.tick < range.lowerBound {
                state[point.kind] = point.value
            } else {
                if point.tick == range.lowerBound { state[point.kind] = nil }
                result.append(Self(tick: point.tick - range.lowerBound, kind: point.kind, value: point.value))
            }
        }
        let initial = Kind.allCases.compactMap { kind -> Self? in
            guard let value = state[kind], value != 0 else { return nil }
            return Self(tick: 0, kind: kind, value: value)
        }
        return initial.isEmpty ? result : ordered(initial + result)
    }
}

extension MIDITrack {
    var controls: [MIDIControlPoint] {
        get { controlEvents ?? [] }
        set { controlEvents = newValue.isEmpty ? nil : MIDIControlPoint.ordered(newValue) }
    }

    func validControls(limit: Int) -> Bool {
        guard (sourceChannel ?? 0) < 16 else { return false }
        guard let controlEvents else { return true }
        var previous: MIDIControlPoint?
        for point in controlEvents {
            guard (0...limit).contains(point.tick), point.kind.range.contains(point.value) else { return false }
            if let previous, !MIDIControlPoint.precedes(previous, point) { return false }
            previous = point
        }
        return true
    }

    func clippedControls(to range: Range<Int>) -> [MIDIControlPoint] {
        MIDIControlPoint.clip(playbackControls, to: range)
    }
}

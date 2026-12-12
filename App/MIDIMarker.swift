import Foundation

struct MIDIMarker: Codable, Equatable, Sendable, Identifiable {
    let tick: Int
    let name: String
    var id: Int { tick }

    func title(index: Int) -> String {
        name.isEmpty ? "Marker \(index + 1)" : name
    }

    private static let byteLimit = 255

    static func clean(_ name: String) -> String {
        // Preserve joiners in emoji and truncate only at whole character boundaries.
        var text = ""
        for scalar in name.unicodeScalars {
            if CharacterSet.newlines.contains(scalar) || scalar == "\t" {
                text.append(" ")
            } else if scalar.properties.generalCategory != .control {
                text.unicodeScalars.append(scalar)
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count > byteLimit else { return trimmed }
        var prefix = ""
        for character in trimmed {
            guard prefix.utf8.count + character.utf8.count <= byteLimit else { break }
            prefix.append(character)
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func valid(_ markers: [Self], limit: Int) -> Bool {
        var previous = -1
        for marker in markers {
            guard marker.tick > previous, marker.tick < limit,
                  marker.name.utf8.count <= byteLimit, marker.name == clean(marker.name) else { return false }
            previous = marker.tick
        }
        return true
    }
}

extension MIDIComposition {
    private func markerIndex(atOrAfter tick: Int) -> Int {
        var low = 0
        var high = markers.count
        while low < high {
            let mid = (low + high) / 2
            if markers[mid].tick < tick { low = mid + 1 } else { high = mid }
        }
        return low
    }

    @discardableResult
    mutating func setMarker(_ name: String?, at tick: Int) -> Bool {
        guard (0..<endTick).contains(tick) else { return false }
        let index = markerIndex(atOrAfter: tick)
        let existing = index < markers.count && markers[index].tick == tick
        if let name {
            let marker = MIDIMarker(tick: tick, name: MIDIMarker.clean(name))
            if existing { markers[index] = marker }
            else { markers.insert(marker, at: index) }
        } else {
            guard existing else { return false }
            markers.remove(at: index)
        }
        return true
    }

    @discardableResult
    mutating func moveMarker(from source: Int, to tick: Int, copy: Bool = false) -> Bool {
        guard (0..<endTick).contains(tick) else { return false }
        let index = markerIndex(atOrAfter: source)
        let target = markerIndex(atOrAfter: tick)
        guard index < markers.count, markers[index].tick == source,
              target == markers.count || markers[target].tick != tick else { return false }
        let moved = MIDIMarker(tick: tick, name: markers[index].name)
        if !copy { markers.remove(at: index) }
        markers.insert(moved, at: !copy && target > index ? target - 1 : target)
        return true
    }

    func markerRange(at tick: Int) -> Range<Int>? {
        guard (0..<endTick).contains(tick) else { return nil }
        let next = markerIndex(atOrAfter: tick + 1)
        guard next > 0 else { return nil }
        let end = next == markers.count ? endTick : markers[next].tick
        return markers[next - 1].tick..<end
    }

    func markerTarget(_ offset: Int, at anchor: Int, looping: Bool) -> Int? {
        let current = markerRange(at: anchor)
        if offset == 0 { return current?.lowerBound }
        if offset > 0 {
            let next = current?.upperBound ?? markers.first?.tick
            return next == endTick ? nil : next
        }
        // Previous seeks back to the current marker from inside its range.
        // Cycling always switches to the preceding range.
        let boundary = looping ? current?.lowerBound ?? anchor : anchor
        return boundary > 0 ? markerRange(at: boundary - 1)?.lowerBound : nil
    }

    func markers(in range: Range<Int>) -> [MIDIMarker] {
        let start = markerIndex(atOrAfter: range.lowerBound)
        let end = markerIndex(atOrAfter: range.upperBound)
        return markers[start..<end].map { MIDIMarker(tick: $0.tick - range.lowerBound, name: $0.name) }
    }
}

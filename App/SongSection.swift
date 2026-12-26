import Foundation

struct SongSection: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var start: Int
    var length: Int
    var end: Int { start + length }

    func ticks(_ meter: MIDIMeter) -> Range<Int> {
        meter.tick(atBar: start)..<meter.tick(atBar: end)
    }

    static func valid(_ sections: [Self], bars: Int) -> Bool {
        var ids = Set<UUID>()
        var next = 0
        for section in sections {
            guard section.start == next, section.length > 0, section.length <= bars - next,
                  !section.name.isEmpty, section.name == MIDIMarker.clean(section.name),
                  ids.insert(section.id).inserted else { return false }
            next += section.length
        }
        return true
    }
}

enum SectionEdit {
    case add
    case rename(UUID, String)
    case resize(UUID, Int)
    case remove(UUID)
    case delete(UUID)
    case move(UUID, Int, copy: Bool)

    var changesContent: Bool {
        switch self {
        case .move, .delete: true
        default: false
        }
    }
}

struct SectionSlice: Equatable {
    let source: Range<Int>
    let start: Int
    var projectEnd: Int? = nil
    var delta: Int { start - source.lowerBound }
}

enum SectionFailure: LocalizedError {
    case missing, boundary, limit, meter, tempo, events, audio

    var errorDescription: String? {
        switch self {
        case .missing: "Select an existing arrangement section."
        case .boundary: "Leave at least one bar per section and drop at a section boundary."
        case .limit: "The arrangement must fit within 1–1024 bars."
        case .meter: "This edit would leave an incomplete final measure. Add a full bar at the end first."
        case .tempo: "The tempo transitions cannot be preserved at this boundary."
        case .events: "The resulting regions or automation cannot be represented safely."
        case .audio: "An audio region cannot be split at this boundary without changing its timing."
        }
    }
}

extension MIDIComposition {
    @discardableResult
    mutating func editSection(_ edit: SectionEdit) throws -> UUID? {
        func index(_ id: UUID) throws -> Int {
            guard let i = sections.firstIndex(where: { $0.id == id }) else { throw SectionFailure.missing }
            return i
        }
        switch edit {
        case .add:
            let names = ["Intro", "Verse", "Chorus", "Verse", "Chorus", "Bridge", "Chorus", "Outro"]
            let start = sections.last?.end ?? 0
            guard start < 1024 else { throw SectionFailure.limit }
            let section = SongSection(name: names[min(sections.count, names.count - 1)], start: start,
                                      length: min(8, start == bars ? 1024 - start : bars - start))
            bars = max(bars, section.end)
            sections.append(section)
            return section.id
        case .rename(let id, let value):
            let i = try index(id)
            let name = MIDIMarker.clean(value)
            if !name.isEmpty { sections[i].name = name }
            return id
        case .resize(let id, let length):
            let i = try index(id)
            let next = i + 1
            let start = sections[i].start
            let stop = next < sections.count ? sections[next].end - 1 : bars
            guard length > 0, length <= stop - start else { throw SectionFailure.boundary }
            if next < sections.count {
                sections[next].length = stop + 1 - start - length
                sections[next].start = start + length
            }
            sections[i].length = length
            return id
        case .remove(let id):
            let i = try index(id)
            let section = sections.remove(at: i)
            if i > 0 && i < sections.count { sections[i - 1].length += section.length }
            else if i == 0 && !sections.isEmpty {
                sections[0].start = 0
                sections[0].length += section.length
            }
            return nil
        case .delete(let id):
            var order = sections
            order.remove(at: try index(id))
            self = try rearranged(order)
            return nil
        case .move(let id, let bar, let copy):
            let i = try index(id)
            var order = sections
            guard let destination = order.firstIndex(where: { $0.start == bar }) ??
                    (bar == order.last?.end ? order.count : nil) else { throw SectionFailure.boundary }
            if !copy && (destination == i || destination == i + 1) { return id }
            var placed = order[i]
            if copy { placed.id = UUID() } else { order.remove(at: i) }
            order.insert(placed, at: destination - (!copy && destination > i ? 1 : 0))
            self = try rearranged(order)
            return placed.id
        }
    }

    private func rearranged(_ order: [SongSection]) throws -> MIDIComposition {
        let tail = sections.last?.end ?? 0
        let count = order.reduce(bars - tail) { $0 + $1.length }
        guard (1...1024).contains(count) else { throw SectionFailure.limit }
        var slices = [SectionSlice]()
        var cursor = 0
        func append(_ source: Range<Int>) {
            guard !source.isEmpty else { return }
            if let last = slices.last, last.source.upperBound == source.lowerBound {
                slices.removeLast()
                slices.append(SectionSlice(source: last.source.lowerBound..<source.upperBound, start: last.start, projectEnd: endTick))
            } else {
                slices.append(SectionSlice(source: source, start: cursor, projectEnd: endTick))
            }
            cursor += source.count
        }
        for section in order { append(section.ticks(meter)) }
        append(meter.tick(atBar: tail)..<endTick)
        guard let grid = arrangedMeter(slices), grid.tick(atBar: count) == cursor else { throw SectionFailure.meter }
        guard let tempo = arrangedTempo(slices) else { throw SectionFailure.tempo }
        var result = MIDIComposition(bpm: tempo.bpm, bars: count, meter: grid)
        result.tempoEvents = tempo.events
        result.outputVolume = outputVolume
        result.outputEQ = outputEQ
        result.projectNotes = projectNotes
        result.markers = arrangedMarkers(slices)
        result.keyChanges = arrangedKeys(slices)
        result.chords = arrangedChords(slices)
        var bar = 0
        result.sections = order.map { item in
            var section = item
            section.start = bar
            bar += item.length
            return section
        }
        result.tracks = try tracks.map { track in
            guard var part = track.arranged(slices, meter: grid) else { throw SectionFailure.events }
            part.restoreSectionLinks(from: track, slices: slices, chords: result.chords)
            return part
        }
        result.active = active
        do {
            result.stems = try stems.map { stem in
                if let projected = try stem.arranged(slices, from: tempoMap, to: result.tempoMap) { return projected }
                var empty = stem
                empty.regions = []
                return empty
            }
        } catch { throw SectionFailure.audio }
        do { try MIDIProject(result).validate() }
        catch { throw SectionFailure.events }
        return result
    }
}

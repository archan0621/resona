import Foundation

enum ScoreXML {
    enum Failure: LocalizedError {
        case invalidRange, invalidNote
        var errorDescription: String? {
            switch self {
            case .invalidRange: "Select a track and at least one measure within the project."
            case .invalidNote: "The track contains an invalid note."
            }
        }
    }

    private struct Group {
        let start: Int
        let end: Int
        var pitches: [Int]
    }

    static func data(song: MIDIComposition, title: String, bars: Range<Int>, preferFlats: Bool) throws -> Data {
        guard song.tracks.indices.contains(song.active), !bars.isEmpty,
              bars.lowerBound >= 0, bars.upperBound <= song.bars else { throw Failure.invalidRange }
        let range = song.meter.tick(atBar: bars.lowerBound)..<song.meter.tick(atBar: bars.upperBound)
        let track = song.current
        let notes = track.clipped(to: range).sorted {
            ($0.startTick, $0.durationTicks, $0.pitch) < ($1.startTick, $1.durationTicks, $1.pitch)
        }
        var groups = [Group]()
        for note in notes {
            guard (0...127).contains(note.pitch), note.durationTicks > 0 else { throw Failure.invalidNote }
            let start = range.lowerBound + note.startTick
            let end = start + note.durationTicks
            if let last = groups.last, last.start == start, last.end == end,
               (last.pitches[0] < 60) == (note.pitch < 60) {
                groups[groups.count - 1].pitches.append(note.pitch)
            } else {
                groups.append(Group(start: start, end: end, pitches: [note.pitch]))
            }
        }

        // Assign a voice before splitting at barlines so a tie never jumps voices.
        var ends = [[Int](), [Int]()]
        var measures = [Int: [Int: [Group]]]()
        for group in groups {
            try Task.checkCancellation()
            let staff = group.pitches[0] >= 60 ? 0 : 1
            let lane = ends[staff].firstIndex(where: { $0 <= group.start }) ?? ends[staff].count
            if lane == ends[staff].count { ends[staff].append(group.end) } else { ends[staff][lane] = group.end }
            let voice = lane * 2 + staff + 1
            for bar in song.meter.bar(at: group.start)...song.meter.bar(at: group.end - 1) {
                measures[bar, default: [:]][voice, default: []].append(group)
            }
        }

        // Written octaves must be 0...9. Shift only the bass staff when keys below C0 occur.
        let lowBass = notes.contains { $0.pitch < 12 }
        var xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <score-partwise version="4.0">
        <work><work-title>\(escape(title))</work-title></work>
        <part-list><score-part id="P1"><part-name>\(escape(track.title))</part-name></score-part></part-list>
        <part id="P1">
        """
        let authored = Set(song.tempoEvents.map(\.tick))
        // Number from the project origin even when the export starts partway through it.
        let hasPickup = song.meter.tick(atBar: 1) < song.meter.barTicks
        var previousMeter: MIDIMeter?
        for bar in bars {
            try Task.checkCancellation()
            let span = song.meter.range(ofBar: bar)
            let start = span.lowerBound
            let meter = song.meter.at(start)
            let first = bar == bars.lowerBound
            let number = hasPickup ? bar : bar + 1
            let implicit = number == 0 ? " implicit=\"yes\"" : ""
            xml += "\n<measure number=\"\(number)\"\(implicit)>"
            var attributes = first ? "<divisions>\(MIDIComposition.ticksPerBeat)</divisions>" : ""
            if let key = song.key(at: start), first || song.key(at: start - 1) != key {
                attributes += keyElement(key)
            }
            if meter != previousMeter {
                attributes += "<time><beats>\(meter.numerator)</beats><beat-type>\(meter.denominator)</beat-type></time>"
                previousMeter = meter
            }
            if first {
                attributes += "<staves>2</staves><clef number=\"1\"><sign>G</sign><line>2</line></clef>"
                attributes += "<clef number=\"2\"><sign>F</sign><line>4</line></clef>"
                if lowBass {
                    attributes += "<transpose number=\"2\"><chromatic>0</chromatic><octave-change>-1</octave-change></transpose>"
                }
            }
            if !attributes.isEmpty { xml += "<attributes>\(attributes)</attributes>" }

            // Attach directions relative to the measure start before advancing any voice.
            let micros = song.tempoMap.microseconds(at: start)
            if first || authored.contains(start) || song.tempoMap.microseconds(at: start - 1) != micros {
                xml += tempo(.init(tick: 0, microseconds: micros), visible: first || authored.contains(start))
            }
            for change in song.tempoMap.changes(in: span) {
                xml += tempo(change, visible: authored.contains(start + change.tick))
            }
            for block in song.chords where span.contains(block.startTick) || (first && block.ticks.contains(start)) {
                xml += harmony(block.chord, offset: max(0, block.startTick - start), flats: preferFlats)
            }
            var cursor = start
            for change in song.keyChanges where change.tick > start && change.tick < span.upperBound {
                xml += "<forward><duration>\(change.tick - cursor)</duration></forward>"
                xml += "<attributes>\(keyElement(change.key))</attributes>"
                cursor = change.tick
            }
            if cursor > start { xml += backup(cursor - start) }

            var voices = measures[bar] ?? [:]
            if !voices.keys.contains(where: { $0 % 2 == 1 }) { voices[1] = [] }
            if !voices.keys.contains(where: { $0 % 2 == 0 }) { voices[2] = [] }
            for (position, voice) in voices.keys.sorted().enumerated() {
                let staff = voice.isMultiple(of: 2) ? 2 : 1
                if position > 0 { xml += backup(span.count) }
                cursor = start
                for group in voices[voice] ?? [] {
                    let onset = max(start, group.start)
                    xml += rests(onset - cursor, voice: voice)
                    let end = min(span.upperBound, group.end)
                    cursor = onset
                    for length in lengths(end - onset) {
                        var ties = [String]()
                        if cursor > group.start { ties.append("stop") }
                        if cursor + length < group.end { ties.append("start") }
                        for (index, pitch) in group.pitches.enumerated() {
                            xml += "<note>" + (index == 0 ? "" : "<chord/>")
                            xml += "<pitch>" + spelling(pitch, prefix: "", flats: preferFlats)
                            let octave = pitch / 12 - (lowBass && staff == 2 ? 0 : 1)
                            xml += "<octave>\(octave)</octave></pitch><duration>\(length)</duration>"
                            for tie in ties { xml += "<tie type=\"\(tie)\"/>" }
                            xml += "<voice>\(voice)</voice>" + type(length) + "<staff>\(staff)</staff>"
                            if !ties.isEmpty {
                                xml += "<notations>"
                                for tie in ties { xml += "<tied type=\"\(tie)\"/>" }
                                xml += "</notations>"
                            }
                            xml += "</note>"
                        }
                        cursor += length
                    }
                }
                xml += rests(span.upperBound - cursor, voice: voice, fullBar: cursor == start)
            }
            xml += "</measure>"
        }
        xml += "\n</part></score-partwise>\n"
        return Data(xml.utf8)
    }

    private static func escape(_ text: String) -> String {
        String(text.unicodeScalars.filter {
            [9, 10, 13].contains($0.value) || (32...0xD7FF).contains($0.value) ||
            (0xE000...0xFFFD).contains($0.value) || $0.value >= 0x10000
        }).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func keyElement(_ key: MIDIKeySignature) -> String {
        "<key><fifths>\(key.fifths)</fifths><mode>\(key.minor ? "minor" : "major")</mode></key>"
    }

    private static func backup(_ length: Int) -> String {
        "<backup><duration>\(length)</duration></backup>"
    }

    private static func tempo(_ point: MIDITempoPoint, visible: Bool) -> String {
        let bpm = point.isCanonical ? String(point.bpm) : String(point.exactBPM)
        let offset = point.tick == 0 ? "" : "<offset sound=\"yes\">\(point.tick)</offset>"
        if !visible { return "<sound tempo=\"\(bpm)\">\(offset)</sound>" }
        return "<direction placement=\"above\"><direction-type><metronome><beat-unit>quarter</beat-unit>" +
            "<per-minute>\(bpm)</per-minute></metronome></direction-type>\(offset)<sound tempo=\"\(bpm)\"/></direction>"
    }

    private static func spelling(_ pitch: Int, prefix: String, flats: Bool) -> String {
        let index = pitch % 12
        let step = (flats ? ["C","D","D","E","E","F","G","G","A","A","B","B"]
                          : ["C","C","D","D","E","F","F","G","G","A","A","B"])[index]
        var result = "<\(prefix)step>\(step)</\(prefix)step>"
        if [1, 3, 6, 8, 10].contains(index) {
            result += "<\(prefix)alter>\(flats ? -1 : 1)</\(prefix)alter>"
        }
        return result
    }

    private static let types: [(Int, String)] = [
        (1920, "whole"), (960, "half"), (480, "quarter"), (240, "eighth"),
        (120, "16th"), (60, "32nd"), (30, "64th"), (15, "128th")
    ]

    private static func type(_ ticks: Int) -> String {
        for (length, name) in types {
            let tag = "<type>\(name)</type>"
            if ticks == length { return tag }
            if ticks * 2 == length * 3 { return tag + "<dot/>" }
            if ticks * 3 == length * 2 {
                return tag + "<time-modification><actual-notes>3</actual-notes><normal-notes>2</normal-notes></time-modification>"
            }
        }
        return ""
    }

    // Keep arbitrary performance timing in divisions. Decompose grid-aligned
    // compound lengths into standard notation, without quantizing recorded notes.
    private static func lengths(_ ticks: Int) -> [Int] {
        guard ticks > 0 else { return [] }
        if !type(ticks).isEmpty || ticks % 15 != 0 { return [ticks] }
        guard let first = types.first(where: { $0.0 <= ticks })?.0 else { return [ticks] }
        return [first] + lengths(ticks - first)
    }

    private static func rests(_ ticks: Int, voice: Int, fullBar: Bool = false) -> String {
        let staff = "<staff>\(voice.isMultiple(of: 2) ? 2 : 1)</staff>"
        if fullBar { return "<note><rest measure=\"yes\"/><duration>\(ticks)</duration><voice>\(voice)</voice>\(staff)</note>" }
        return lengths(ticks).map {
            "<note><rest/><duration>\($0)</duration><voice>\(voice)</voice>" + type($0) + staff + "</note>"
        }.joined()
    }

    private static func harmony(_ chord: MIDIChord, offset: Int, flats: Bool) -> String {
        let kind: String = switch chord.quality {
        case .major, .add9: "major"
        case .minor, .minorAdd9: "minor"
        case .diminished: "diminished"
        case .augmented: "augmented"
        case .sus2: "suspended-second"
        case .sus4, .sevenSus4: "suspended-fourth"
        case .dominant7, .sevenFlat5, .sevenSharp5, .flat9, .sharp9: "dominant"
        case .major7: "major-seventh"
        case .minor7: "minor-seventh"
        case .diminished7: "diminished-seventh"
        case .halfDiminished: "half-diminished"
        case .minorMajor7: "major-minor"
        case .sixth, .sixNine: "major-sixth"
        case .minor6: "minor-sixth"
        case .ninth: "dominant-ninth"
        case .major9: "major-ninth"
        case .minor9: "minor-ninth"
        case .minor11: "minor-11th"
        case .thirteenth: "dominant-13th"
        }
        var xml = "<harmony><root>" + spelling(chord.root, prefix: "root-", flats: flats)
        xml += "</root><kind>\(kind)</kind>"
        if chord.bass != chord.root {
            xml += "<bass>" + spelling(chord.bass, prefix: "bass-", flats: flats) + "</bass>"
        }
        let degree: (Int, Int, String)? = switch chord.quality {
        case .sevenSus4: (7, -1, "add")
        case .sevenFlat5: (5, -1, "alter")
        case .sevenSharp5: (5, 1, "alter")
        case .add9, .minorAdd9, .sixNine: (9, 0, "add")
        case .flat9: (9, -1, "add")
        case .sharp9: (9, 1, "add")
        default: nil
        }
        if let (number, alter, mode) = degree {
            xml += "<degree><degree-value>\(number)</degree-value><degree-alter>\(alter)</degree-alter>"
            xml += "<degree-type>\(mode)</degree-type></degree>"
        }
        if offset > 0 { xml += "<offset>\(offset)</offset>" }
        return xml + "</harmony>"
    }
}

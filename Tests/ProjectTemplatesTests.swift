import XCTest
@testable import Resona

final class ProjectTemplatesTests: XCTestCase {
    private func store() -> ProjectTemplateStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return ProjectTemplateStore(directory: url)
    }

    func testNewProjectFromTemplateKeepsSetupButNoPerformanceOrSourceIDs() throws {
        var source = MIDIComposition(bpm: 97, bars: 8, notes: [.init(pitch: 60, startTick: 0)], meter: MIDIMeter(3, 4))
        source.current.rename("Lead")
        source.current.volume = 0.41
        source.current.pan = 0.25
        source.current.controls = [.init(tick: 0, kind: .modulation, value: 23)]
        source.current.regionLayout = [MIDIRegion(start: 0, bars: 2, meter: source.meter)]
        source.current.equalizer = ChannelEQ()
        source.tracks.append(MIDITrack(program: 33, solo: true))
        source.active = 1
        source.outputVolume = 0.7
        source.outputEQ = ChannelEQ()
        source.tempoEvents = [.init(tick: 960, bpm: 104)]
        source.setKey(.init(fifths: 2, minor: true), at: 0)
        source.markers = [.init(tick: 0, name: "Section")]
        source.chords = [.init(chord: try XCTUnwrap(MIDIChord(symbol: "G")), startTick: 0, durationTicks: 960)]
        source.current.follow(source.chords, using: .bass)
        source.stems = [.init(name: "Take", bookmark: Data([1]), scoped: false, rate: 44100,
                              frames: 200, peaks: Data([1]), regions: [])]

        let original = source
        let library = store()
        try library.save(source, as: "  재즈 • 키보드  ")
        XCTAssertEqual(source, original)
        let entry = try XCTUnwrap(library.list().templates.first)
        XCTAssertEqual(entry.name, "재즈 • 키보드")
        let fresh = try library.instantiate(entry)
        let again = try library.instantiate(entry)
        XCTAssertEqual(fresh.tracks.count, 2)
        XCTAssertEqual(fresh.active, 1)
        XCTAssertEqual(fresh.bpm, 97)
        XCTAssertEqual(fresh.bars, 8)
        XCTAssertEqual(fresh.tempoEvents, original.tempoEvents)
        XCTAssertEqual(fresh.meter, original.meter)
        XCTAssertEqual(fresh.keyChanges, original.keyChanges)
        XCTAssertEqual(fresh.outputEQ, original.outputEQ)
        XCTAssertEqual(fresh.outputVolume, original.outputVolume)
        XCTAssertTrue(fresh.markers.isEmpty && fresh.chords.isEmpty && fresh.stems.isEmpty)
        XCTAssertEqual(fresh.tracks[0].title, "Lead")
        XCTAssertEqual(fresh.tracks[0].volume, 0.41)
        XCTAssertEqual(fresh.tracks[0].pan, 0.25)
        XCTAssertEqual(fresh.tracks[0].equalizer, original.tracks[0].equalizer)
        XCTAssertTrue(fresh.current.solo)
        XCTAssertEqual(fresh.current.program, 33)
        XCTAssertTrue(fresh.tracks.allSatisfy {
            $0.accompaniment == nil && $0.performance == nil && $0.notes.isEmpty && $0.controls.isEmpty &&
                $0.regionLayout == nil && $0.regionBars == nil
        })
        let ids = Set(fresh.tracks.map(\.id))
        XCTAssertTrue(ids.isDisjoint(with: original.tracks.map(\.id)))
        XCTAssertTrue(ids.isDisjoint(with: again.tracks.map(\.id)))
        XCTAssertEqual(try MIDIProject.read(MIDIProject(fresh).data()).composition, fresh)
        try library.delete(entry)
        XCTAssertTrue(try library.list().templates.isEmpty)
        XCTAssertEqual(source, original)
    }

    func testNamesCannotEscapeTemplateFolderOrOverwriteExistingSetup() throws {
        let library = store()
        let source = MIDIComposition()
        for name in ["", " ", "../Main", ".hidden", "A:B", "A/B", "A\nB", String(repeating: "X", count: 65)] {
            XCTAssertThrowsError(try library.save(source, as: name))
        }
        try library.save(source, as: "Keys")
        XCTAssertThrowsError(try library.save(MIDIComposition(bpm: 115), as: "keys"))
        let items = try library.list()
        XCTAssertEqual(items.templates.count, 1)
        XCTAssertEqual(try library.instantiate(XCTUnwrap(items.templates.first)).bpm, 120)
    }

    func testDamagedFilesForeignProjectsAndStaleDeletionAreRejected() throws {
        let library = store()
        try library.save(MIDIComposition(), as: "Mix")
        let entry = try XCTUnwrap(library.list().templates.first)
        let location = library.directory.appendingPathComponent("Mix.resonatemplate")
        try MIDIProject(MIDIComposition(bpm: 103)).data().write(to: location, options: .atomic)
        XCTAssertThrowsError(try library.instantiate(entry))
        XCTAssertThrowsError(try library.delete(entry))
        let updated = try XCTUnwrap(library.list().templates.first)
        XCTAssertEqual(try library.instantiate(updated).bpm, 103)
        let source = MIDIComposition(notes: [.init(pitch: 43, startTick: 10)])
        try MIDIProject(source).data().write(to: library.directory.appendingPathComponent("Song.resonatemplate"))
        try Data([0xff]).write(to: library.directory.appendingPathComponent("Invalid.resonatemplate"))
        try FileManager.default.createSymbolicLink(at: library.directory.appendingPathComponent("Alias.resonatemplate"),
                                                   withDestinationURL: location)
        let result = try library.list()
        XCTAssertEqual(result.unreadable, 3)
        XCTAssertEqual(result.templates.map(\.name), ["Mix"])
    }
}

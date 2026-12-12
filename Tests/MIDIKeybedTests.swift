import SwiftUI
import XCTest
@testable import Resona

final class MIDIKeybedTests: XCTestCase {
    @MainActor
    func testFloatingKeyboardRestoresMovedAndResizedFrameWhenReopened() throws {
        let screen = try XCTUnwrap(NSScreen.main).visibleFrame
        let document = NSWindow(contentRect: screen, styleMask: .borderless, backing: .buffered, defer: false)
        document.isReleasedWhenClosed = false
        defer { document.close() }
        let view = MIDIPianoPanel(title: "Keyboard", dismiss: {}, content: EmptyView())
        let first = MIDIPianoPanel<EmptyView>.Anchor()
        document.contentView?.addSubview(first)
        first.update(view)
        let panel = try XCTUnwrap(document.childWindows?.first)
        let moved = CGRect(x: screen.minX + 12, y: screen.minY + 10, width: 755, height: 330)
        panel.setFrame(moved, display: true)
        XCTAssertEqual(panel.frame, moved)
        first.removeFromSuperview()
        first.detach()
        XCTAssertTrue(document.childWindows?.isEmpty ?? true)

        let next = MIDIPianoPanel<EmptyView>.Anchor()
        defer { next.detach() }
        next.update(view)
        document.contentView?.addSubview(next)
        let reopened = try XCTUnwrap(document.childWindows?.first)
        XCTAssertEqual(reopened.frame, moved)
        XCTAssertFalse(reopened.canBecomeKey)
    }

    @MainActor
    func testTypingKeysAndHighestOctave() {
        let codes: [UInt16] = [0, 13, 1, 14, 2, 3, 17, 5, 16, 4, 32, 38, 40, 31, 37, 35, 41]
        XCTAssertEqual(codes.compactMap { MIDIKeybed.pitch(keyCode: $0, basePitch: 60) }, Array(60...76))
        XCTAssertNil(MIDIKeybed.pitch(keyCode: 6, basePitch: 60))
        XCTAssertNil(MIDIKeybed.pitch(keyCode: 41, basePitch: 120))
        XCTAssertEqual(MIDIKeyLayout.range(basePitch: 108, typing: true), 108...124)
        XCTAssertEqual(MIDIKeyLayout.range(basePitch: 108, typing: false), 108...127)
        XCTAssertEqual(MIDIKeyLayout.range(basePitch: 60, typing: false), 60...96)
    }

    func testBlackKeysTakePriorityAndVelocityUsesEachKeysDepth() throws {
        let keys = MIDIKeyLayout(range: 60...76, size: CGSize(width: 800, height: 140))
        let sharp = try XCTUnwrap(keys.keys.first { $0.pitch == 61 })
        XCTAssertEqual(keys.hit(CGPoint(x: 80, y: 0))?.pitch, 61)
        XCTAssertEqual(keys.hit(CGPoint(x: 78, y: sharp.frame.maxY - 1))?.velocity, 127)
        XCTAssertEqual(keys.hit(CGPoint(x: 78, y: sharp.frame.maxY + 1))?.pitch, 60)
        XCTAssertEqual(keys.hit(CGPoint(x: 82, y: 139))?.pitch, 62)
        XCTAssertEqual(keys.hit(CGPoint(x: 40, y: 0))?.velocity, 1)
        XCTAssertEqual(keys.hit(CGPoint(x: 40, y: 139))?.velocity, 127)
        XCTAssertEqual(keys.hit(CGPoint(x: 239, y: 4))?.pitch, 64)
        XCTAssertEqual(keys.hit(CGPoint(x: 241, y: 4))?.pitch, 65)
        XCTAssertNil(keys.hit(CGPoint(x: -1, y: 40)))
        XCTAssertNil(keys.hit(CGPoint(x: 40, y: 141)))
    }

    func testFastGlissandoAndRangeDragging() {
        let keys = MIDIKeyLayout(range: 60...96, size: CGSize(width: 778, height: 155))
        let sweep = keys.sweep(from: CGPoint(x: 1, y: 20), to: CGPoint(x: 777, y: 20))
        XCTAssertEqual(Set(sweep.compactMap { keys.hit($0)?.pitch }), Set(60...96))
        let navigator = MIDIKeyLayout(range: 0...127, size: CGSize(width: 375, height: 26))
        XCTAssertEqual(navigator.highlight(shift: 0, typing: true).width, 50)
        let rect = navigator.highlight(shift: 0, typing: false)
        XCTAssertEqual(rect.width, 110)
        XCTAssertEqual(navigator.shift(at: rect.minX + 36, initial: rect.minX + 1, shift: 0, typing: false), 1)
        XCTAssertEqual(navigator.shift(at: 0, initial: 0, shift: 0, typing: true), -5)
        XCTAssertEqual(navigator.shift(at: 374, initial: 374, shift: 0, typing: false), 4)
        XCTAssertEqual(navigator.highlight(shift: 4, typing: false).maxX, 375)
    }
}

extension MIDIKeybedTests {
    @MainActor
    func testSweptNotesReachSamplerAndRetriggerSurvivesPendingRelease() async throws {
        let piano = MIDILivePiano()
        let song = MIDIComposition()
        try piano.prepare(song.current, mix: song.monitorMix)
        defer { piano.close() }
        for pitch: UInt8 in [60, 62, 64, 65] {
            try piano.noteOn(pitch, velocity: 110, pointer: true)
            piano.noteOff(pitch)
        }
        var peak: Float = 0
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(20))
            piano.levels.update()
            peak = max(peak, piano.levels.master.left)
        }
        XCTAssertGreaterThan(peak, 0.001)
        try piano.noteOn(72, velocity: 115, pointer: true)
        piano.noteOff(72)
        try piano.noteOn(72, velocity: 115)
        try await Task.sleep(for: .milliseconds(300))
        piano.levels.update()
        XCTAssertGreaterThan(piano.levels.master.left, 0.001)
        piano.noteOff(72)
    }
}

import Combine
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

struct MIDIEditorView: View {
    @ObservedObject var handoff: MasterHandoff
    @State private var checkingMedia = false
    @State private var templates = false
    @State private var previousSaves = false
    @State private var projectID = UUID()
    @State private var exportingMarkers = false
    @State private var exportFormat: TrackExport.Format?
    @AppStorage("resona.midi.groove") private var grooveData = Data()
    @State private var selectingNotes = false
    @State private var showsEvents = false
    private struct TrackBounceRequest: Identifiable {
        let id = UUID()
        let projectID: UUID
        let song: MIDIComposition
        let index: Int
        let range: Range<Int>?
    }
    @State private var trackBounce: TrackBounceRequest?
    @State private var bounceRequest: BounceRequest?
    @State private var wavName = ""
    private static let storageKey = "resona.midi.composition"
    private static let rulerHeight = 28.0
    private static let arrangementRulerHeight = 40.0
    @AppStorage("resona.trackHeight") private var laneHeight = TrackZoom.defaultHeight
    @AppStorage("resona.trackHeaderWidth") private var preferredHeaderWidth = Double(TrackHeaderLayout.standard)
    @State private var trackViewportHeight = 0.0
    @State private var arrangementZoom = 0.0
    @State private var pendingCommand: String?
    @State private var showsCommands = false
    @AppStorage("resona.controlBar.visible") private var showControlBar = true
    @AppStorage("resona.controlBar.items") private var barItems = BarItem.defaults
    @AppStorage("resona.controlBar.position") private var positionMode = PositionMode.beats
    @State private var customizingControlBar = false
    @State private var showBeats = false
    @State private var showTime = false
    @State private var showsPosition = false
    @State private var rollDestination: Int?
    @State private var arrangementStart = 0.0
    @State private var followsPlayhead = false
    @State private var zoomRecall: (range: Range<Int>, previous: ArrangementViewport)?
    private let lowestPitch = 0
    private let highestPitch = 127
    @AppStorage("resona.midi.metronome") private var metronome = false
    @AppStorage("resona.midi.countIn") private var countIn = false
    @AppStorage("resona.midi.countInBeats") private var countInLength = 0
    private var countInBeats: Int {
        if countInLength > 0 { return countInLength }
        let grid = composition.meter
        let bar = grid.bar(at: signatureCursor)
        let from = grid.tick(atBar: bar - (countInLength == -2 ? 2 : 1))
        return grid.beat(at: grid.tick(atBar: bar)) - grid.beat(at: from)
    }
    @State private var customMeter = false
    @State private var editingSignatureTick = 0
    @State private var showsSignatures = false
    @State private var showsSections = false
    @State private var sectionFocus: UUID?
    @State private var showsMarkers = false
    @State private var selectedMarker: Int?
    @State private var cycle: Range<Int>?
    @State private var recordingTrack: MIDITrack?
    @State private var take: MIDITake?
    @State private var flashbacks = [UUID: MIDIFlashback]()
    @AppStorage("resona.midi.timedFlashback") private var timedFlashback = true
    @State private var importing = false
    @State private var tempoImportNotice: UUID?
    @State private var collectionJob: Task<Void, Never>?
    @State private var collectionStatus = ""
    @State private var collectedFolder: URL?
    @State private var readingAudio = false
    @State private var editingTempo = false
    @State private var tempoDrag: (tick: Int, value: Int)?
    @State private var showsTempo = false
    @State private var tempoSelection: TempoSelection?
    @State private var editingStem = false
    @State private var renamingTrack = false
    @State private var trackTitle = ""
    @State private var didRestore = false

    @Environment(\.undoManager) private var undoManager
    @StateObject private var workspace = MIDIWorkspace({
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode(MIDIComposition.self, from: data), saved.hasSafeLoopExpansion else {
            return MIDIComposition()
        }
        return saved
    }())
    private var composition: MIDIComposition {
        get { workspace.composition }
        nonmutating set { workspace.composition = newValue }
    }
    @State private var clipboard: MIDIPhrase?
    @State private var rollClipboard: RollNotes?
    @State private var rollScope = RollScope.track
    @State private var previousScope: RollScope?
    private var layered: Bool { editorPane != .score && rollScope != .track }
    @State private var savedScoreSelection: (track: UUID, visible: Set<UUID>, all: Set<UUID>)?
    private var scoreNotes: Set<UUID> {
        Set(composition.current.notes.lazy.map(\.id)).intersection(selectedNotes)
    }
    private var rollLayers: [RollScope.Layer] { (editorPane == .score ? RollScope.track : rollScope).layers(in: composition) }
    private var rollEvents: [MIDINote] { layered ? rollLayers.flatMap(\.notes) : composition.notes }
    @State private var pastedSpan: (ids: Set<UUID>, time: Range<Int>)?
    @State private var selectedNotes: Set<UUID> = []
    @State private var pitchDrag: PitchDrag?
    @AppStorage("resona.midi.voiceTolerance") private var voiceTolerance = 0
    @State private var selectedTime: Range<Int>?
    @State private var audioSelection: UUID?
    @State private var showsChords = false
    @State private var chordSelection: UUID?
    @State private var chordFrame = CGRect.zero
    @State private var droppingChords = false
    @State private var chordProposal = [ChordBlock]()
    @State private var confirmChords = false
    @State private var selectedRegions: Set<RegionKey> = []
    @State private var regionSolo = MIDIRegionSolo()

    // Compare the source values before building a temporary solo mix. The playhead
    // redraws at 20 Hz even when the song and its monitored selection are unchanged.
    private struct MonitorState: Equatable {
        let song: MIDIComposition
        let solo: MIDIRegionSolo
        let selection: Set<RegionKey>
        var expiredLock: Bool {
            solo.mode == .locked && solo.targets(in: song, selection: selection).isEmpty
        }

        var mix: MIDIComposition {
            expiredLock ? song : solo.monitoring(song, selection: selection)
        }

        // The live keyboard redraws with the playhead. Only its active strip needs projecting.
        var previewMix: InstrumentMix {
            guard solo.mode != .off else { return song.monitorMix }
            let targets = solo.targets(in: song, selection: selection)
            if solo.mode == .locked && targets.isEmpty { return song.monitorMix }
            var part = song.current
            if !targets.contains(where: { $0.track == part.id }) { part.muted = true }
            return InstrumentMix(part, output: song.outputVolume, outputEQ: song.outputEQ)
        }
    }

    private var monitorState: MonitorState {
        MonitorState(song: composition, solo: regionSolo,
                     selection: regionSolo.mode == .follow ? selectedRegions : [])
    }

    @State private var regionClipboard: MIDIRegionGroup?
    @State private var copiedFromTrack: UUID?
    @State private var draggingRegions: MIDIRegionGroup?
    @State private var togglingRegion = false
    @State private var marquee: RegionMarquee?
    private var regionSelected: Bool { !selectedRegions.isEmpty }
    private var regionGroup: MIDIRegionGroup? { MIDIRegionGroup(composition, selection: selectedRegions) }
    @State private var focusedRegionID: UUID?
    @State private var placement: RegionPlacement?
    @State private var resizingRegionFrom: Int?
    @State private var togglingNote = false
    @State private var selectionBox: CGRect?
    @State private var transform: TransformInput?
    @State private var noteStroke: MIDINoteStroke?
    @State private var extendingMuteStroke = false
    @State private var cutPreview: NoteCut?
    @State private var brush: MIDIBrush?
    @State private var brushPattern: MIDIBrushPattern?
    @State private var editorTool: EditorTool = .draw
    @State private var drag: NoteDrag?
    @State private var midiExport: MIDIExport?
    @State private var wavExport: MasteredWav?
    @State private var exportingMIDI = false
    @State private var exportingWAV = false
    @State private var rendering = false
    @State private var errorMessage: String?
    @State private var showsLivePiano = false
    @AppStorage("resona.piano.docked") private var pianoDocked = false
    @State private var inputNotes = ChordInput()
    private enum SidePane { case library, help, notes, files }
    @State private var sidePane: SidePane?
    private var showsLibrary: Bool {
        get { sidePane == .library }
        nonmutating set { sidePane = newValue ? .library : nil }
    }

    private func togglePane(_ pane: SidePane) {
        sidePane = sidePane == pane ? nil : pane
    }
    @State private var showsMixer = false
    private enum EditorPane: String, CaseIterable {
        case roll = "Piano Roll", score = "Score", steps = "Step Sequencer", session = "Session Player"
    }
    @State private var editorPane = EditorPane.roll
    @AppStorage("resona.score.flats") private var scoreFlats = false
    @State private var editingMixer = false
    @State private var eqTarget: EQTarget?
    @State private var showsInspector = true
    @State private var isFocused = false
    @State private var beatWidth = 36.0
    @State private var rowHeight = 16.0
    private enum RegionTool: String, CaseIterable {
        case pointer = "Pointer", marquee = "Marquee", scissors = "Scissors", mute = "Mute"
        var symbol: String {
            switch self {
            case .pointer: "cursorarrow"
            case .marquee: "rectangle.dashed"
            case .scissors: "scissors"
            case .mute: "speaker.slash"
            }
        }
    }
    @FocusedValue(\.trackHeaderControlFocused) private var trackHeaderControlFocused: Bool?
    @State private var regionTool = RegionTool.pointer
    @State private var arrangementSnap = ArrangementSnap.smart
    @State private var quantization = QuantizeSettings()
    @State private var keyAnalysis: KeyAnalysis?
    @State private var audioHarmony: AudioHarmonyRequest?
    @State private var snapTicks = MIDIComposition.gridTicks
    @StateObject private var project = MIDIProjectSession()
    @StateObject private var transport = MIDITransport()
    @StateObject private var preview = MIDINotePreview()
    @State private var piano = MIDILivePiano()
    @StateObject private var midiInput = MIDIInput()
    @AppStorage("resona.midi.audition") private var audition = true
    @AppStorage("resona.midi.velocityLane") private var showsVelocity = false
    @AppStorage("resona.midi.laneParameter") private var laneParameter = MIDILaneParameter.velocity
    @State private var scrollX = 0.0
    @State private var editingVelocity = false
    @State private var velocityDrag: MIDIVelocityEdit?
    @State private var velocitySlider: MIDIVelocityEdit?
    @State private var lastVelocityPreview = Date.distantPast
    @State private var lastDragPitches: Set<Int> = []

    private let surface = Color(white: 0.078)
    private let panel = Color(white: 0.147)
    private let accent = Color(red: 0.65, green: 0.79, blue: 0.95)

    private var rollGrid: MIDIRollGrid { MIDIRollGrid(song: composition, beatWidth: beatWidth) }
    private var gridWidth: Double { rollGrid.width }
    private var gridHeight: Double {
        Double(highestPitch - lowestPitch + 1) * rowHeight
    }
    private var selectedIndex: Int? {
        guard selectedNotes.count == 1 else { return nil }
        return composition.notes.firstIndex { selectedNotes.contains($0.id) }
    }

    private var focusedRegion: MIDIRegion? {
        let regions = composition.current.regions
        return regions.first { $0.id == focusedRegionID } ?? regions.first
    }

    private var regionTicks: Range<Int> {
        focusedRegion?.ticks ?? 0..<composition.endTick
    }

    private var canExportNotes: Bool {
        !selectedNotes.isEmpty && rollLayers.contains { layer in
            layer.notes.contains { selectedNotes.contains($0.id) && !composition.tracks[layer.index].isSilenced($0) }
        }
    }

    private var muteSummary: (count: Int, allMuted: Bool) {
        if regionSelected {
            var count = 0
            var muted = true
            for part in composition.tracks where selectedRegions.contains(where: { $0.track == part.id }) {
                for region in part.regions where selectedRegions.contains(RegionKey(track: part.id, region: region.id)) {
                    count += 1
                    muted = muted && region.isMuted
                }
            }
            return (count, count > 0 && muted)
        }
        if let selectedTime { return composition.current.muteRangeSummary(selectedTime) }
        guard !selectedNotes.isEmpty else { return (0, false) }
        let notes = rollEvents.filter { selectedNotes.contains($0.id) }
        return (notes.count, !notes.isEmpty && notes.allSatisfy(\.isMuted))
    }

    private var selectionMuted: Bool { muteSummary.allMuted }
    private var canMute: Bool {
        take == nil && !rendering && audioSelection == nil && chordSelection == nil &&
            noteStroke == nil && drag == nil && brush == nil && placement == nil &&
            resizingRegionFrom == nil && !editingVelocity && muteSummary.count > 0
    }

    private func muteSelection(_ muted: Bool) {
        guard canMute else { return }
        preview.stop()
        if regionSelected {
            composition.setRegionsMuted(selectedRegions, muted: muted)
        } else if let selectedTime {
            composition.current.setRangeMuted(selectedTime, muted: muted)
        } else {
            composition.setNotesMuted(selectedNotes, muted: muted, across: layered)
        }
    }

    private var muteCommand: some View {
        let title = regionSelected ? "Regions" : (selectedTime == nil ? "Notes" : "Notes in Range")
        return Button((selectionMuted ? "Unmute " : "Mute ") + title + "    ⌃M") {
            muteSelection(!selectionMuted)
        }.disabled(!canMute)
    }

    private func exportSelectedNotes() {
        guard let selection = RollNotes(composition, ids: selectedNotes),
              let excerpt = selection.excerpt(in: composition) else { return }
        exportMIDI(excerpt, filename: "Resona MIDI Notes", endTick: selection.ticks.count)
    }
    private var minimumBars: Int { composition.requiredBars(at: composition.bpm) }

    private func activate(_ index: Int) {
        sectionFocus = nil
        selectedMarker = nil
        previousScope = nil
        if rollScope != .project { rollScope = .track }
        chordSelection = nil
        audioSelection = nil
        preview.stop()
        pastedSpan = nil
        composition.active = index
        focusedRegionID = nil
        selectedNotes.removeAll()
        selectedTime = nil
        selectedRegions.removeAll()
        drag = nil
    }

    private var projectActions: ProjectActions {
        ProjectActions(new: newProject, open: openProject, save: { _ = saveProject() },
                       saveAs: { _ = saveProject(asCopy: true) }, importMIDI: { importing = true }, insertMIDI: insertMIDI,
                       importAudio: { chooseAudio() }, templates: { templates = true },
                       openCollected: { chooseCollection(open: true) }, openRecent: openDocument,
                       previous: project.url == nil ? nil : { previousSaves = true },
                       health: { stopPlayback(); checkingMedia = true }, collect: { chooseCollection(open: false) },
                       controlBar: $showControlBar, customizeControlBar: { customizingControlBar = true },
                       largeBeats: $showBeats, largeTime: $showTime)
    }

    private func confirmReplacement() -> Bool {
        guard project.hasChanges(composition) else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(project.title)”?"
        alert.informativeText = "If you don’t save, your current edits will be discarded."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Don’t Save")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveProject()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    private func checkpoint() {
        do { try project.checkpoint(composition) }
        catch { errorMessage = "Recovery copy failed. " + error.localizedDescription }
    }

    private func restoreDraft() {
        didRestore = true
        guard FileManager.default.fileExists(atPath: MIDIProjectSession.recoveryFile.path) else { return }
        do {
            workspace.replaceProject(try project.recover())
            if project.recoveredWithoutFile {
                errorMessage = "Recovered a separate copy because the original project changed or is unavailable."
            }
        } catch { errorMessage = "Could not restore the last project. " + error.localizedDescription }
    }

    private func loadProject(_ song: MIDIComposition) {
        projectID = UUID()
        rollDestination = nil
        regionSolo.reset()
        rollScope = .track
        rollClipboard = nil
        eqTarget = nil
        transport.stop()
        cycle = nil
        showsLivePiano = false
        arrangementZoom = 0
        arrangementStart = 0
        zoomRecall = nil
        showsChords = !song.chords.isEmpty
        showsTempo = !song.tempoEvents.isEmpty
        showsSignatures = !song.meter.changes.isEmpty
        showsSections = !song.sections.isEmpty
        showsMarkers = !song.markers.isEmpty
        flashbacks.removeAll()
        workspace.replaceProject(song)
        activate(song.active)
        isFocused = false
        errorMessage = nil
        checkpoint()
    }

    private func newProject() {
        guard confirmReplacement() else { return }
        project.reset()
        loadProject(MIDIComposition())
    }

    private func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.resonaProject]
        panel.allowsMultipleSelection = false
        panel.title = "Open Project"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openDocument(url)
    }

    private func openCopy(_ song: MIDIComposition) {
        guard confirmReplacement() else { return }
        project.reset()
        loadProject(song)
    }

    private func openDocument(_ url: URL) {
        guard confirmReplacement() else { return }
        do {
            let song = try project.open(url)
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            loadProject(song)
        } catch { errorMessage = error.localizedDescription }
    }

    private func saveProject(asCopy: Bool = false) -> Bool {
        let destination: URL
        let chooseLocation = asCopy || project.url == nil
        if let url = project.url, !chooseLocation {
            destination = url
        } else {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.resonaProject]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = project.title + ".resona"
            panel.title = "Save Project"
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            destination = url
        }
        do {
            try project.write(composition, to: destination, replacing: chooseLocation, history: .local)
            NSDocumentController.shared.noteNewRecentDocumentURL(destination)
            errorMessage = nil
            checkpoint()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private var projectMenu: some View {
        Menu {
            Button("New MIDI Project…", action: newProject)
            Button("Open Project…", action: openProject)
            ProjectOpenMenu(actions: projectActions)
            Divider()
            Button("Save Project") { _ = saveProject() }
            Button("Save Project As…") { _ = saveProject(asCopy: true) }
            ProjectMediaMenu(actions: projectActions)
            Divider()
            Button("Import MIDI…") { importing = true }
            Button("Import MIDI at Playhead…", action: insertMIDI)
            Button("Import Audio Files…") { chooseAudio() }
        } label: {
            Label(project.title + (project.hasChanges(composition) ? " •" : ""), systemImage: "folder")
                .lineLimit(1)
        }
        .frame(minWidth: 96, maxWidth: 164)
        .disabled(take != nil || rendering)
        .help("New, open, or save a project")
    }

    private func chooseCollection(open: Bool) {
        guard take == nil, !rendering, !readingAudio else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = !open
        panel.title = open ? "Open Collected Project" : "Collect Project and Media"
        panel.prompt = open ? "Open Copy" : "Collect"
        panel.message = open ? "Choose a project folder containing Collection.json."
            : "Create a new folder with the project, audio files and custom sound banks. Audio Units must be installed separately."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        if open { stopPlayback() }
        let song = composition
        let title = project.title
        errorMessage = nil
        readingAudio = true
        collectionStatus = open ? "Checking project and media…" : "Collecting project and media…"
        collectionJob = Task {
            defer { readingAudio = false; collectionJob = nil }
            do {
                try await NativeAudioJobs.shared.run {
                    if open {
                        let loaded = try await CollectedProject.open(folder)
                        try Task.checkCancellation()
                        openCopy(loaded)
                    } else {
                        collectedFolder = try await CollectedProject.export(song, title: title, into: folder)
                    }
                }
            } catch is CancellationError {
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func chooseAudio(replacing id: UUID? = nil) {
        guard !readingAudio, take == nil, !rendering else { return }
        let panel = NSOpenPanel()
        panel.title = id == nil ? "Import Audio Files" : "Relink Audio File"
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = id == nil
        guard panel.runModal() == .OK else { return }
        importAudio(panel.urls, replacing: id)
    }

    private func importAudio(_ urls: [URL], replacing id: UUID? = nil) {
        guard !urls.isEmpty, !readingAudio, !rendering, take == nil else { return }
        let tick = transport.tick(bpm: composition.bpm)
        errorMessage = nil
        readingAudio = true
        Task {
            defer { readingAudio = false }
            do {
                let audio = try await Task.detached(priority: .userInitiated) {
                    try urls.map { try AudioStem.read($0, at: tick) }
                }.value
                try composition.addStems(audio, replacing: id)
                isFocused = false
                if !transport.isPlaying { cycle = nil }
                if id == nil && !transport.isPlaying {
                    arrangementStart = 0
                    arrangementZoom = 0
                    zoomRecall = nil
                }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func insertMIDI() {
        guard take == nil, !rendering, !readingAudio else { return }
        stopPlayback()
        let tick = transport.tick(bpm: composition.bpm)
        let panel = NSOpenPanel()
        panel.title = "Import MIDI at Playhead"
        panel.message = "Add new tracks at \(composition.meter.position(tick)) using this project’s tempo and meter."
        panel.allowedContentTypes = [.midi]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let imported = try MIDIComposition.readMIDI(Data(contentsOf: url))
            let first = composition.tracks.count
            let keys = try composition.insertMIDITracks(imported, at: tick)
            selectRegions(keys, track: first)
            cycle = nil
            isFocused = false
            showsMixer = false
            tempoImportNotice = UUID()
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    private func importFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            tempoImportNotice = nil
            let imported = try MIDIComposition.readMIDI(Data(contentsOf: url))
            if !transport.isPlaying {
                transport.stop()
                cycle = nil
                arrangementZoom = 0
                arrangementStart = 0
                zoomRecall = nil
            }
            if !transport.isPlaying && composition.meter.changes.isEmpty && composition.tempoEvents.isEmpty && composition.keyChanges.isEmpty && composition.markers.isEmpty && composition.sections.isEmpty &&
                composition.chords.isEmpty && composition.stems.isEmpty &&
                composition.projectNotes == nil && composition.current.trackNotes == nil &&
                composition.tracks.count == 1 && composition.notes.isEmpty && composition.current.controls.isEmpty {
                flashbacks.removeAll()
                regionSolo.reset()
                composition = imported
                showsTempo = !imported.tempoEvents.isEmpty
                showsSignatures = !imported.meter.changes.isEmpty
                showsMarkers = !imported.markers.isEmpty
                activate(0)
            } else {
                let first = composition.tracks.count
                try composition.appendMIDI(imported)
                if imported.meter != composition.meter || imported.tempoEvents != composition.tempoEvents || imported.bpm != composition.bpm {
                    tempoImportNotice = UUID()
                }
                activate(first)
            }
            isFocused = false
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    @ViewBuilder private func transformEditor(_ input: TransformInput) -> some View {
        switch input.kind {
        case .arpeggiate:
            MIDIArpeggiateView(song: input.song, ids: input.ids) { applyTransform($0, input: input, ids: $1) }
        case .voicing:
            MIDIVoicingView(song: input.song, ids: input.ids) { applyTransform($0, input: input) }
        case .time:
            MIDITimeTransformView(song: input.song, ids: input.ids) { applyTransform($0, input: input) }
        case .humanize:
            MIDIHumanizeView(song: input.song, ids: input.ids) { applyTransform($0, input: input) }
        case .strum:
            MIDIStrumView(song: input.song, ids: input.ids) { applyTransform($0, input: input) }
        }
    }

    @ViewBuilder private var rightPane: some View {
        if sidePane == .notes {
            ProjectNotes(song: $workspace.composition, audioSelection: audioSelection,
                         editing: workspace.editing, close: { sidePane = nil })
                .id(projectID).frame(width: 260)
                .disabled(take != nil || rendering || readingAudio)
        } else if sidePane == .files {
            MediaBrowser(playbackActive: transport.isPlaying || take != nil || rendering || readingAudio,
                         importFile: { url in
                             if MediaBrowser.isMIDI(url) { importFile(url) } else { importAudio([url]) }
                         }, close: { sidePane = nil })
                .frame(width: 274)
        }
    }

    private var editorMinimumWidth: CGFloat {
        sidePane == nil ? 740 : (sidePane == .notes || sidePane == .files ? 1015 : 960)
    }

    private var projectView: some View {
        VStack(spacing: 0) {
            transportBar
            HStack(spacing: 0) {
                if sidePane == .help {
                    QuickHelpPane(song: composition, notes: selectedNotes, regions: selectedRegions.count,
                                  range: selectedTime, audio: audioSelection != nil, recording: take != nil,
                                  playing: transport.isPlaying) { sidePane = nil }
                    Divider()
                }
                if showsLibrary {
                    MIDIInstrumentLibrary(part: composition.current, choose: chooseInstrument) {
                        showsLibrary = false
                    }
                    .disabled(take != nil)
                    Divider()
                }
                if isFocused {
                    lowerPane.disabled(take != nil)
                } else {
                    VSplitView {
                        trackArea.frame(minHeight: trackAreaMinimum, idealHeight: max(180, trackAreaMinimum), maxHeight: .infinity)
                        lowerPane.frame(minHeight: showsMixer ? (showsLivePiano && pianoDocked ? 240 : 330) : (showsLivePiano && pianoDocked ? 146 : 260))
                    }
                    .disabled(take != nil)
                }
                if sidePane == .notes || sidePane == .files {
                    Divider()
                    rightPane
                }
            }
            LivePianoView(accent: accent, panel: panel, part: composition.current,
                          visible: showsLivePiano, midi: midiInput, piano: piano,
                          mix: monitorState.previewMix, input: $inputNotes,
                          canStep: !transport.isPlaying && take == nil && !rendering,
                          insert: insertStep, tie: tieStep, receive: capture, dismiss: closeKeyboard)
            if let notice = tempoImportNotice {
                Label("MIDI tracks added using the current project tempo and time signatures.", systemImage: "info.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(5))
                        if !Task.isCancelled && notice == tempoImportNotice { tempoImportNotice = nil }
                    }
            }
            if let message = errorMessage ?? handoff.warning {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
        }
        .background(surface)
        .foregroundStyle(.white)
        .frame(minWidth: editorMinimumWidth, minHeight: 520)
        .overlay {
            if let eqTarget, let title = eqTarget.title(in: composition) {
                ChannelEQEditor(title: title, target: eqTarget,
                                sources: { [transport.levels, piano.levels, preview.player.levels] },
                                eq: eqTarget.binding(in: $workspace.composition), editing: editMixer) { self.eqTarget = nil }
                    .id(eqTarget).disabled(take != nil)
            }
        }
        .onChange(of: editorPane) {
            if editorPane == .score {
                let visible = scoreNotes
                savedScoreSelection = (composition.current.id, visible, selectedNotes)
                selectScoreNotes(visible)
            } else {
                if editorPane == .roll, let saved = savedScoreSelection, saved.track == composition.current.id,
                   saved.visible == selectedNotes, !regionSelected, selectedTime == nil, audioSelection == nil,
                   chordSelection == nil, selectedMarker == nil {
                    selectedNotes = saved.all.intersection(rollEvents.map(\.id))
                }
                savedScoreSelection = nil
                if editorPane == .roll && !selectedNotes.isEmpty { revealRollSelection() }
            }
        }
        .onChange(of: showsMixer) { if !showsMixer { eqTarget = nil } }
        .disabled(readingAudio)
        .overlay {
            if readingAudio {
                VStack(spacing: 12) {
                    ProgressView(collectionJob == nil ? "Reading audio files…" : collectionStatus)
                    if let collectionJob {
                        Button("Cancel") { collectionJob.cancel() }
                    }
                }.padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .alert("Project Collected", isPresented: Binding(get: { collectedFolder != nil }, set: { if !$0 { collectedFolder = nil } })) {
            Button("Show in Finder") {
                if let collectedFolder { NSWorkspace.shared.activateFileViewerSelecting([collectedFolder]) }
            }
            Button("Done", role: .cancel) {}
        } message: {
            Text((collectedFolder?.path ?? "") + "\nMove the entire folder together and choose Open Collected Project to load a copy.")
        }
        .focusedSceneValue(\.projectActions, take == nil && !rendering && !readingAudio ? projectActions : nil)
        .background(WorkspaceProjectBridge(actions: take == nil && !rendering && !readingAudio ? projectActions : nil,
                                           minimumWidth: editorMinimumWidth))
        .onAppear {
            workspace.undoManager = undoManager
            midiInput.start()
            // Returning from Auto Master should preserve the edit selection and visible lanes.
            guard !didRestore else { return }
            restoreDraft()
            showsChords = !composition.chords.isEmpty
            showsTempo = !composition.tempoEvents.isEmpty
            showsSignatures = !composition.meter.changes.isEmpty
            showsSections = !composition.sections.isEmpty
            showsMarkers = !composition.markers.isEmpty
            activate(composition.active)
        }
        .onChange(of: workspace.restoration) { _, _ in
            if take != nil { stopPlayback() }
            let scope = rollScope
            let previous = previousScope
            let following: Set<RegionKey> = regionSolo.mode == .follow
                ? regionSolo.targets(in: composition, selection: selectedRegions) : []
            activate(composition.active)
            if !following.isEmpty {
                selectedRegions = following
                focusedRegionID = composition.current.regions.first {
                    following.contains(RegionKey(track: composition.current.id, region: $0.id))
                }?.id
            }
            if case .regions(let keys) = scope, MIDIRegionGroup(composition, selection: keys) != nil {
                rollScope = scope
                previousScope = previous
            }
        }
    }

    private var projectDialogs: some View {
        projectFiles
        .sheet(isPresented: $showsCommands, onDismiss: runCommand) {
            EditorCommandPalette(commands: paletteItems.map(\.command)) { id in
                pendingCommand = id
                showsCommands = false
            }
        }
        .largeTimeDisplays(song: composition, transport: transport, beats: $showBeats, time: $showTime)
        .sheet(isPresented: $customizingControlBar) {
            ControlBarSettings(items: barItems, mode: positionMode) { items, mode in
                barItems = items
                positionMode = mode
                showControlBar = true
            }
        }
        .sheet(isPresented: $showsPosition) {
            GoToPositionSheet(song: composition, tick: signatureCursor, go: goToPosition)
        }
        .sheet(isPresented: $checkingMedia) {
            ProjectHealthSheet(song: composition) { updated in composition = updated }
        }
    }

    private var projectFiles: some View {
        projectView
        .sheet(isPresented: $templates) {
            ProjectTemplatesSheet(song: composition, apply: openCopy)
        }
        .sheet(isPresented: $previousSaves) {
            if let file = project.url { PreviousSavesSheet(file: file, openCopy: openCopy) }
        }
        .sheet(isPresented: $exportingMarkers) {
            MarkerBounceSheet(song: monitorState.mix, title: project.title)
        }
        .sheet(item: $exportFormat) { format in
            TrackExportSheet(song: composition, title: project.title, selection: cycle ?? sectionRange ?? selectedTime ?? bounceRegions, format: format)
        }
        .sheet(isPresented: $selectingNotes) {
            MIDISelectNotes(song: composition, selected: selectedNotes) { ids in
                activate(composition.active)
                rollScope = .track
                setNoteSelection(ids)
            }
        }
        .sheet(isPresented: $showsEvents) {
            MIDIEventListView(song: composition, selected: selectedNotes) { original, track in
                guard original == composition else {
                    errorMessage = "The project changed. Reopen the event list."
                    return
                }
                composition.current = track
                selectedNotes.formIntersection(Set(composition.tracks.flatMap { $0.notes.map(\.id) }))
            }
        }
        .sheet(item: $trackBounce) { item in
            InPlaceBounceSheet(song: item.song, index: item.index, selection: item.range) { result in
                guard item.projectID == projectID, item.song == composition else {
                    errorMessage = "The project changed. Import the saved WAV to add it."
                    return
                }
                composition = result
                activate(item.index)
                audioSelection = result.stems.last?.regions.first?.id
                isFocused = false
            }
        }
        .sheet(item: $bounceRequest) { request in
            BounceSheet(request: request) { range, tail in
                bounce(request, range: range, tail: tail)
            }
        }
        .sheet(item: $tempoSelection) { selection in
            MIDITempoOperationsView(input: selection) { next in
                guard selection.song == composition else {
                    errorMessage = "The project changed. Reopen Tempo Operations to update the preview."
                    return
                }
                showsTempo = true
                composition = next
            }
        }
        .sheet(isPresented: $customMeter) {
            MeterEditor(meter: composition.meter.at(editingSignatureTick)) {
                setSignature($0, at: editingSignatureTick)
            }
        }
        .sheet(item: $transform, content: transformEditor)
        .sheet(item: $keyAnalysis) { analysis in
            KeySignatureEditor(analysis: analysis) { key, tick in
                composition.setKey(key, at: tick)
            } guide: { useScale($0) }
        }
        .sheet(item: $audioHarmony) { input in
            let existingKey = composition.keyChanges.first { $0.tick == input.region.startTick }?.key
            AudioHarmonyEditor(request: input, existing: composition.chords, existingKey: existingKey, guide: useScale) { blocks, key in
                var next = composition
                if let key { next.setKey(key, at: input.region.startTick) }
                if !blocks.isEmpty, !next.writeChords(blocks) { return }
                composition = next
                if let first = blocks.first {
                    showsChords = true
                    selectChord(first)
                }
            }
        }
        .alert("Replace overlapping chords?", isPresented: $confirmChords) {
            Button("Cancel", role: .cancel) { chordProposal = [] }
            Button("Replace") { applyAnalysis(chordProposal) }
        } message: {
            Text("Only the detected spans will change. MIDI notes will stay intact.")
        }
        .alert("Rename Track", isPresented: $renamingTrack) {
            TextField("Track Name", text: $trackTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { composition.current.rename(trackTitle) }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("Leave the name blank to use the instrument name.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.midi]) { result in
            do { importFile(try result.get()) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    var body: some View {
        projectDialogs
        .onChange(of: composition) { _, _ in
            if noteStroke == nil && brush == nil && drag == nil && resizingRegionFrom == nil && !editingVelocity && !editingStem && !editingTempo && !editingMixer { checkpoint() }
        }
        .onChange(of: monitorState) { previous, value in
            if value.expiredLock { regionSolo.reset() }
            let mix = value.mix
            preview.player.apply(mix.monitorMix)
            do { try transport.synchronize(from: previous.mix, to: mix) }
            catch { errorMessage = error.localizedDescription }
        }
        .onChange(of: workspace.rejectedLoopEdits) { errorMessage = loopLimitMessage }
        .onChange(of: composition.meter) { old, new in
            arrangementStart *= Double(old.tick(atBar: composition.bars)) / Double(new.tick(atBar: composition.bars))
            zoomRecall = nil
        }
        .onChange(of: composition.endTick) { _, end in
            if let selectedTime, selectedTime.upperBound > end {
                self.selectedTime = nil
            }
            if let cycle, cycle.upperBound > end { self.cycle = nil }
        }
        .onChange(of: selectedNotes) { _, notes in
            if !notes.isEmpty { audioSelection = nil; chordSelection = nil; selectedMarker = nil }
        }
        .onChange(of: showsSections) { if !showsSections { sectionFocus = nil } }
        .onChange(of: focusedSection?.id) { if focusedSection == nil { sectionFocus = nil } }
        .onChange(of: showsMarkers) { if !showsMarkers { selectedMarker = nil } }
        .onChange(of: audioSelection) { if audioSelection != nil { selectedMarker = nil } }
        .onChange(of: chordSelection) { if chordSelection != nil { selectedMarker = nil } }
        .onChange(of: selectedTime) { _, time in if time != nil { audioSelection = nil; chordSelection = nil } }
        .onChange(of: selectedRegions) { _, ids in if !ids.isEmpty { audioSelection = nil; chordSelection = nil; selectedMarker = nil } }
        .onExitCommand {
            if eqTarget != nil { eqTarget = nil; return }
            sectionFocus = nil
            selectedMarker = nil
            audioSelection = nil
            chordSelection = nil
            selectedNotes.removeAll()
            selectedTime = nil
            selectedRegions.removeAll()
        }
        .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in
            let playing = transport.isPlaying
            transport.update()
            piano.levels.update()
            preview.player.levels.update()
            if playing && !transport.isPlaying { finishFlashbacks(at: composition.endTick) }
            if !transport.isPlaying, let take { finishRecording(at: take.endTick) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            preview.stop()
        }
        .onDisappear { workspace.editing(false); stopPlayback(); midiInput.stop(); preview.close() }
        .onDeleteCommand { if canDeleteSelection { deleteSelected() } }
        .fileExporter(isPresented: $exportingMIDI, item: midiExport,
                      contentTypes: [.midi], defaultFilename: midiExport?.filename ?? "Resona MIDI") { result in
            midiExport = nil
            if case let .failure(error) = result { errorMessage = error.localizedDescription }
        }
        .fileExporter(isPresented: $exportingWAV, item: wavExport,
                      contentTypes: [.wav], defaultFilename: wavName) { result in
            wavExport = nil
            if case let .failure(error) = result { errorMessage = error.localizedDescription }
        } onCancellation: { wavExport = nil }
    }

    private func editVelocity(_ started: Bool) {
        editingVelocity = started
        workspace.editing(started)
        if !started { checkpoint() }
    }

    private func editMixer(_ started: Bool) {
        editingMixer = started
        workspace.editing(started)
        if !started { checkpoint() }
    }

    private func selectScoreNotes(_ ids: Set<UUID>) {
        audioSelection = nil
        chordSelection = nil
        selectedMarker = nil
        setNoteSelection(ids)
    }

    private func deleteScoreNotes() {
        let ids = scoreNotes
        guard !ids.isEmpty, canDeleteSelection else { return }
        composition.editRollNotes(across: false) { ids.contains($0.id) ? nil : $0 }
        selectScoreNotes([])
    }

    private func outputScore(_ format: ScoreOutput, bars: Range<Int>) {
        guard !rendering, !readingAudio, take == nil else { return }
        stopPlayback()
        do { try format.perform(song: composition, title: project.title, bars: bars, flats: scoreFlats) }
        catch { errorMessage = error.localizedDescription }
    }

    @ViewBuilder private var lowerPane: some View {
        if showsMixer {
            MixerView(song: $workspace.composition, transport: transport, piano: piano, preview: preview.player,
                      editing: editMixer, activate: activate, openEQ: { eqTarget = $0 }) { showsMixer = false }
                .id(projectID)
        } else {
            VStack(spacing: 0) {
                Picker("Editor", selection: $editorPane) {
                    ForEach(EditorPane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 560, height: 36)
                .frame(maxWidth: .infinity).background(panel)
                Divider()
                if editorPane == .score {
                    ScoreEditor(song: $workspace.composition, tick: transport.tick(bpm: composition.bpm),
                                selection: scoreNotes, select: selectScoreNotes,
                                play: { if audition { previewKey($0, held: false) } },
                                seek: goToPosition, remove: deleteScoreNotes, output: outputScore, flats: $scoreFlats)
                        .id(projectID)
                        .disabled(rendering)
                } else if editorPane == .session {
                    SessionEditor(song: composition, selection: sectionRange ?? selectedTime ?? regionGroup?.ticks ?? cycle,
                                  tick: transport.tick(bpm: composition.bpm), playing: transport.isPlaying,
                                  showChords: { showsChords = true }, commit: commitSession)
                        .id(projectID)
                        .disabled(rendering || take != nil)
                } else if editorPane == .steps {
                    StepSequencerView(song: $workspace.composition, tick: transport.tick(bpm: composition.bpm),
                                      playing: transport.isPlaying, audition: { previewKey($0, held: false) },
                                      editing: { began in
                        workspace.editing(began)
                        if !began {
                            selectedNotes.formIntersection(composition.notes.map(\.id))
                            checkpoint()
                        }
                    })
                    .id(projectID)
                    .disabled(rendering)
                } else {
                    editorArea
                }
            }
        }
    }

    private func commitSession(_ arrangement: SessionArrangement, notes: [MIDINote], replace: Bool) {
        guard !rendering, take == nil else { return }
        var next = composition
        guard next.commitSession(arrangement, notes: notes, replace: replace) else {
            errorMessage = "Could not apply this performance. Check the selected range and track."
            return
        }
        composition = next
        focusRegion(next.current.regions.first?.id, track: next.active)
    }

    private var editorArea: some View {
        HStack(spacing: 0) {
            if showsInspector && !isFocused { inspector }
            VStack(spacing: 0) {
                editorBar
                pianoRoll
                if showsVelocity, let kind = laneParameter.controller {
                    MIDIControllerLane(song: $workspace.composition, parameter: $laneParameter, kind: kind,
                                       beatWidth: beatWidth, scrollX: scrollX,
                                       playhead: playheadFraction * gridWidth,
                                       recording: take?.controls ?? [], editing: editVelocity,
                                       selection: selectedTime, grid: snapTicks)
                        .id(kind)
                } else if showsVelocity {
                    MIDIVelocityLane(song: $workspace.composition, parameter: $laneParameter, scope: rollScope, selected: selectedNotes,
                                     beatWidth: beatWidth, scrollX: scrollX,
                                     playhead: playheadFraction * gridWidth,
                                     trackColor: rollColor, editing: editVelocity)
                }
                statusBar
            }
        }
    }

    private func paneButton(_ pane: SidePane, _ icon: String, _ title: String) -> some View {
        Button { togglePane(pane) } label: {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 28)
                .background(sidePane == pane ? Color.blue : Color.black.opacity(0.18),
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
            .accessibilityValue(sidePane == pane ? "Shown" : "Hidden")
    }

    private var transportBar: some View {
        GeometryReader { geometry in
            let layout = BarLayout(width: geometry.size.width, items: barItems, mode: positionMode)
            HStack(spacing: 5) {
                Button { showsLibrary.toggle() } label: { Image(systemName: "books.vertical") }
                    .keyboardShortcut("y", modifiers: [])
                    .tint(showsLibrary ? .blue : nil)
                    .accessibilityLabel("Instrument Library")
                    .help("Instrument Library (Y when the keyboard is closed)")
                Button {
                    if showsMixer || editorPane != .roll { showsMixer = false; editorPane = .roll; showsInspector = true; isFocused = false }
                    else { showsInspector.toggle() }
                } label: { Image(systemName: "sidebar.left") }
                    .tint(showsInspector && !showsMixer && editorPane == .roll ? .blue : nil)
                    .accessibilityLabel("Inspector")
                    .help("Toggle Inspector")
                if geometry.size.width >= 900 { paneButton(.help, "questionmark.circle", "Quick Help") }
                Button { showsMixer.toggle() } label: { Image(systemName: "slider.vertical.3") }
                    .keyboardShortcut("x", modifiers: [])
                    .tint(showsMixer ? .blue : nil)
                    .accessibilityLabel("Mixer")
                    .help("Mixer (X when the keyboard is closed)")
                if layout.shows(.project) { projectMenu.frame(width: 102) }
                Button(action: requestCommands) { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(take != nil || rendering)
                    .accessibilityLabel("Find Command")
                    .help("Find Command (⇧⌘P) · Search tools, tracks and markers")
                if layout.shows(.imports) {
                    Menu {
                        Button("Import MIDI…") { importing = true }
                        Button("Import MIDI at Playhead…", action: insertMIDI)
                        Button("Import Audio Files…") { chooseAudio() }
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                    }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Import")
                    .disabled(take != nil)
                    .help("Import MIDI (⌘I) or audio files (⇧⌘I)")
                }
                Spacer(minLength: 0)
                playbackButtons(shuttle: layout.shows(.shuttle))
                positionDisplay(layout)
                clickButtons
                if layout.shows(.output) {
                    ControlBarOutput(transport: transport, piano: piano, preview: preview.player,
                                     volume: $workspace.composition.outputVolume,
                                     showVolume: layout.shows(.volume), editing: editMixer)
                        .id(projectID)
                }
                Spacer(minLength: 0)
                Menu {
                    Menu("Score") {
                        ForEach(ScoreOutput.allCases, id: \.self) { type in
                            Button(type.rawValue) { outputScore(type, bars: 0..<composition.bars) }
                        }
                    }
                    Button("MIDI File…") { exportMIDI(composition, filename: "Resona MIDI") }
                        .disabled(!composition.tracks.contains(where: \.hasExportableMIDI))
                    Button("Tracks as Separate MIDI Files…") {
                        stopPlayback()
                        exportFormat = .midi
                    }.disabled(!composition.tracks.contains(where: \.hasExportableMIDI))
                    if !selectedNotes.isEmpty {
                        Button("Selected Notes as MIDI…", action: exportSelectedNotes).disabled(!canExportNotes)
                    }
                    Divider()
                    let audible = monitorState.mix.hasAudibleContent
                    Button("Bounce Track in Place…") {
                        bounceTrack(composition.active, range: selectedTime ?? cycle)
                    }.disabled(!composition.current.hasPlayingNotes)
                    Button("Audio WAV…") { chooseBounce(mastering: false) }
                        .disabled(!audible)
                    Button("Tracks as Separate WAV Files…") {
                        stopPlayback()
                        exportFormat = .wav
                    }
                    Button("Markers as Separate WAV Files…") {
                        stopPlayback()
                        exportingMarkers = true
                    }.disabled(!audible || composition.markers.isEmpty)
                    Button("Send to Auto Master…") { chooseBounce(mastering: true) }
                        .disabled(!audible)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Export")
                .help("Export MIDI or WAV, or send to Auto Master")
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(take != nil || (composition.stems.isEmpty && !composition.tracks.contains(where: { !$0.notes.isEmpty || !$0.controls.isEmpty })) || rendering)
                Button {
                    if showsLivePiano { closeKeyboard() } else { showsLivePiano = true }
                } label: { Image(systemName: "pianokeys") }
                .tint(showsLivePiano ? accent : nil)
                .keyboardShortcut("k", modifiers: .command)
                .accessibilityLabel("Piano")
                .help("Play the selected instrument (⌘K) · Right-click for MIDI inputs")
                .contextMenu { MIDIInputOptions(midi: midiInput) }
                if geometry.size.width >= 900 {
                    paneButton(.notes, "note.text", "Note Pads")
                    paneButton(.files, "folder", "File Browser")
                } else {
                    Menu {
                        Button("Quick Help") { togglePane(.help) }
                        Button("Note Pads") { togglePane(.notes) }
                        Button("File Browser") { togglePane(.files) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuIndicator(.hidden).fixedSize().accessibilityLabel("Side Panels")
                }
                Button { isFocused.toggle() } label: {
                    Image(systemName: isFocused ? "arrow.down.right.and.arrow.up.left" : "viewfinder")
                }
                .accessibilityLabel(isFocused ? "Show Track Area" : (showsMixer ? "Focus Mixer" : "Focus " + editorPane.rawValue))
                .help(isFocused ? "Show Track Area" : (showsMixer ? "Focus Mixer" : "Focus " + editorPane.rawValue))
            }
            .controlSize(.small)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .contextMenu { barMenu }
            .frame(height: geometry.size.height)
        }
        .frame(height: showControlBar ? 56 : 0)
        .background(panel)
        .clipped()
        .opacity(showControlBar ? 1 : 0)
        .background(MIDIKeyInput { event in
            guard !readingAudio, !headerHandles(event) else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if event.type == .keyDown, [43, 47].contains(event.keyCode),
               modifiers.isEmpty || modifiers == .option, take == nil, !rendering,
               !(event.window?.firstResponder is NSTextView) {
                seek(to: composition.shuttleTick(from: transport.tick(bpm: composition.bpm),
                                                 forward: event.keyCode == 47, byBeat: modifiers == .option))
                return true
            }
            // Canvas selections can outlive the SwiftUI focus that receives delete commands.
            if event.type == .keyDown, modifiers.isEmpty, event.keyCode == 51 || event.keyCode == 117,
               !(event.window?.firstResponder is NSTextView), canDeleteSelection {
                if !event.isARepeat { deleteSelected() }
                return true
            }
            if event.type == .keyDown, event.keyCode == 1, !showsLivePiano,
               (modifiers.isEmpty || modifiers == .option), !(event.window?.firstResponder is NSTextView) {
                if !event.isARepeat { toggleRegionSolo(lock: modifiers == .option) }
                return true
            }
            if event.type == .keyDown, event.keyCode == 46, !(event.window?.firstResponder is NSTextView) {
                if modifiers == .control, canMute {
                    if !event.isARepeat { muteSelection(!selectionMuted) }
                    return true
                }
                if modifiers.isEmpty, !showsLivePiano, take == nil, !rendering,
                   audioSelection == nil, chordSelection == nil {
                    if !event.isARepeat { composition.current.muted.toggle() }
                    return true
                }
            }
            if event.type == .keyDown, modifiers == .command, event.keyCode == 38,
               !(event.window?.firstResponder is NSTextView), selectedRegions.count > 1 {
                if !event.isARepeat { joinSelection() }
                return true
            }
            if event.type == .keyDown, modifiers == .command, event.keyCode == 17 || event.keyCode == 38,
               !(event.window?.firstResponder is NSTextView), canSplice {
                if !event.isARepeat {
                    splice(event.keyCode == 17 ? .split(at: transport.tick(bpm: composition.bpm)) : .join)
                }
                return true
            }
            if event.type == .keyDown, modifiers == .shift, event.keyCode == 125 || event.keyCode == 126,
               !(event.window?.firstResponder is NSTextView), canSelectVoice {
                if !event.isARepeat { selectVoice(highest: event.keyCode == 126) }
                return true
            }
            if event.type == .keyDown, event.keyCode == 42, modifiers.isEmpty || modifiers == .shift,
               !(event.window?.firstResponder is NSTextView), canQuantize {
                if !event.isARepeat {
                    applyCorrection(.trim(modifiers.isEmpty ? .removeOverlap(.following) : .legato(.following, offset: 0)))
                }
                return true
            }
            if event.type == .keyDown, event.keyCode == 15, modifiers == .shift,
               !(event.window?.firstResponder is NSTextView) {
                if !event.isARepeat { recallPerformance() }
                return true
            }
            if event.type == .keyDown, !(event.window?.firstResponder is NSTextView),
               modifiers == .option || modifiers == [.option, .shift],
               event.keyCode == 125 || event.keyCode == 126, !selectedNotes.isEmpty {
                let step = modifiers.contains(.shift) ? 12 : 1
                transpose(event.keyCode == 126 ? step : -step)
                return true
            }
            if event.type == .keyDown, !(event.window?.firstResponder is NSTextView),
               modifiers == .command,
               let action = PhraseAction(rawValue: event.keyCode) {
                if let audioSelection, action == .repeatNotes {
                    if !event.isARepeat { performAudio(audioSelection, .duplicate) }
                    return true
                }
                if !event.isARepeat { editPhrase(action) }
                return true
            }
            guard event.keyCode == 40, event.type == .keyDown,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  !(event.window?.firstResponder is NSTextView) else { return false }
            if event.modifierFlags.contains(.shift) {
                if !event.isARepeat && take == nil { countIn.toggle() }
                return true
            }
            guard !showsLivePiano else { return false }
            if !event.isARepeat { toggleMetronome() }
            return true
        })
        .background(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.18)],
                                   startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.1)).frame(height: 1).allowsHitTesting(false) }
    }

    private func toggleRegionSolo(lock: Bool) {
        guard take == nil, !rendering else { return }
        if lock && selectedRegions.isEmpty && regionSolo.mode != .locked { NSSound.beep(); return }
        regionSolo.toggle(lock: lock, selection: selectedRegions)
    }

    private var soloButton: some View {
        let active = regionSolo.mode != .off
        let locked = regionSolo.mode == .locked
        return Button {
            toggleRegionSolo(lock: NSEvent.modifierFlags.contains(.option))
        } label: {
            controlIcon(locked ? "lock.fill" : "s.square", active: active ? .yellow : nil)
                .foregroundStyle(active ? Color.black : .white)
        }
        .accessibilityLabel("Region Solo")
        .accessibilityValue(locked ? "Locked" : active ? "Follow Selection" : "Off")
        .help("Solo regions (S) · Option-click to lock the selection (⌥S)")
        .disabled(take != nil || rendering)
        .contextMenu {
            Button(locked ? "Disable Locked Solo" : "Lock Solo to Selected Regions") { toggleRegionSolo(lock: true) }
                .disabled(!locked && selectedRegions.isEmpty)
        }
    }

    private func playbackButtons(shuttle: Bool) -> some View {
        HStack(spacing: 1) {
            if shuttle {
                TransportShuttle(song: composition, transport: transport, seek: seek)
                    .disabled(take != nil || rendering)
            }
            Button { seek(to: 0) } label: { controlIcon("backward.end.fill") }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(take != nil || rendering)
                .help("Go to Beginning (Return)")
                .accessibilityLabel("Go to Beginning")
            Button {
                if transport.isPlaying { stopPlayback() } else { play() }
            } label: {
                controlIcon(transport.isPlaying ? "stop.fill" : "play.fill",
                            active: transport.isPlaying ? .green : nil)
            }
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(transport.isPlaying ? "Stop" : "Play")
            .help(transport.isPlaying ? "Stop (Space)" : "Play (Space)")
            .disabled(!transport.isPlaying && !metronome && !composition.hasAudibleContent || rendering)
            Button(action: toggleRecord) {
                controlIcon("circle.fill", active: take == nil ? nil : .red)
                    .foregroundStyle(take == nil ? Color.red : .white)
            }
            .disabled(rendering)
            .keyboardShortcut("r", modifiers: [])
            .accessibilityLabel(take == nil ? "Record MIDI" : "Finish Recording")
            .help("Record on the selected track (R)")
            .contextMenu {
                Button("Flashback Capture", action: recallPerformance).disabled(!canRecall)
            }
            Button(action: recallPerformance) {
                controlIcon("arrow.counterclockwise.circle.fill")
                    .foregroundStyle(canRecall ? Color.red : Color.secondary)
            }
            .accessibilityLabel("Flashback Capture")
            .help("Flashback Capture (⇧R) · Restore recent MIDI notes · Right-click for timing")
            .disabled(!canRecall)
            .contextMenu {
                Toggle("Flashback Capture MIDI in Stop Mode", isOn: $timedFlashback)
            }
            soloButton
            Button(action: toggleCycle) { controlIcon("repeat", active: cycle == nil ? nil : .yellow) }
                .disabled(take != nil || rendering)
                .accessibilityLabel(cycle == nil ? "Cycle Selection" : "Disable Cycle")
                .keyboardShortcut("l", modifiers: .command)
                .help("Cycle selected time, bars or region (⌘L)")
        }
        .buttonStyle(.plain)
        .padding(3)
        .background(Color(white: 0.23), in: Capsule())
        .overlay { Capsule().strokeBorder(.black.opacity(0.46)).allowsHitTesting(false) }
    }

    private func controlIcon(_ name: String, active: Color? = nil) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 32, height: 29)
            .background(active?.opacity(0.76) ?? .clear, in: Capsule())
            .contentShape(Rectangle())
    }

    private func toggleMetronome() {
        metronome.toggle()
        transport.setMetronome(metronome)
    }

    private var clickButtons: some View {
        HStack(spacing: 1) {
            Button { countIn.toggle() } label: {
                Text(countInBeats == 4 ? "1234" : "\(countInBeats)×")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .frame(width: 36, height: 29)
                    .background(countIn ? Color.purple : .clear, in: Capsule())
                    .contentShape(Rectangle())
            }
            .disabled(take != nil)
            .accessibilityLabel("Count-in")
            .accessibilityValue(countIn ? "\(countInBeats) beats" : "Off")
            .help("Count in before recording (⇧K) · Right-click for length")
            .contextMenu {
                Button("1 Bar") { countInLength = 0; countIn = true }
                Button("2 Bars") { countInLength = -2; countIn = true }
                Divider()
                ForEach([1, 2, 4, 8], id: \.self) { beats in
                    Button(beats == 1 ? "1 Beat" : "\(beats) Beats") {
                        countInLength = beats
                        countIn = true
                    }
                }
            }
            Button(action: toggleMetronome) {
                controlIcon("metronome", active: metronome ? .purple : nil)
            }
            .accessibilityLabel("Metronome")
            .accessibilityValue(metronome ? "On" : "Off")
            .help("Toggle click (K when the keyboard is closed)")
        }
        .buttonStyle(.plain)
        .padding(3)
        .background(Color(white: 0.23), in: Capsule())
        .overlay { Capsule().strokeBorder(.black.opacity(0.46)).allowsHitTesting(false) }
    }

    private var selectionChords: [MIDIChord] {
        guard !layered || composition.notes.filter({ selectedNotes.contains($0.id) }).count == selectedNotes.count else { return [] }
        return composition.current.selectedChords(selectedNotes)
    }

    private var harmonyDisplay: (source: String, title: String) {
        if !inputNotes.velocities.isEmpty, !composition.current.drums {
            return ("MIDI IN", inputNotes.label)
        }
        if let id = chordSelection, !transport.isPlaying, let block = composition.chords.first(where: { $0.id == id }) {
            return ("CHORD", block.chord.name)
        }
        if transport.isPlaying {
            let chord = transport.remainingBeats == 0 ? composition.current.chord(at: transport.tick(bpm: composition.bpm)) : nil
            return ("CHORD", chord?.name ?? "—")
        }
        if let chord = selectionChords.first { return ("SELECTION", chord.name) }
        return ("CHORD", composition.current.chord(at: transport.tick(bpm: composition.bpm))?.name ?? "—")
    }

    private func useScale(_ key: MIDIKeySignature) {
        quantization.pitches.root = key.root
        quantization.pitches.scale = key.minor ? .minor : .major
        quantization.guide = true
        showsInspector = true
        showsMixer = false
        isFocused = false
    }

    private func editKey(at tick: Int) {
        keyAnalysis = KeyAnalysis(song: composition, playhead: signatureCursor, notes: selectedNotes,
                                  time: selectedTime, regions: selectedRegions, target: tick)
    }

    private var keyDisplay: some View {
        let now = min(transport.tick(bpm: composition.bpm), composition.endTick - 1)
        let key = composition.key(at: now)
        return Button {
            keyAnalysis = KeyAnalysis(song: composition, playhead: transport.tick(bpm: composition.bpm),
                                      notes: selectedNotes, time: selectedTime, regions: selectedRegions)
        } label: {
            VStack(spacing: 1) {
                Text("KEY").font(.system(size: 9, weight: .semibold))
                Text(key?.shortName ?? "—").font(.system(size: 16, weight: .medium, design: .rounded))
            }
            .frame(width: 38).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(accent)
        .disabled(take != nil || rendering)
        .accessibilityLabel("Key Signature").accessibilityValue(key?.name ?? "Unset")
        .help("Analyze MIDI, set a key change or choose a piano roll scale")
    }

    private var signatureCursor: Int {
        min(composition.endTick - 1, max(0, transport.tick(bpm: composition.bpm)))
    }

    private func setSignature(_ value: MIDIMeter?, at tick: Int) {
        guard composition.setSignature(value, at: tick) else {
            errorMessage = "This time signature change cannot fit within 1024 bars."
            return
        }
        if tick > 0 { showsSignatures = true }
    }

    private func moveSignature(_ original: Int, to tick: Int) {
        guard original != tick else { return }
        if !composition.moveSignature(from: original, to: tick) {
            errorMessage = "Choose a free bar within the project for this time signature."
        }
    }

    @ViewBuilder private func meterChoices(at tick: Int, checked: Bool) -> some View {
        ForEach(MIDIMeter.presets, id: \.self) { meter in
            Button { setSignature(meter, at: tick) } label: {
                if checked && composition.meter.at(tick) == meter { Label(meter.title, systemImage: "checkmark") }
                else { Text(meter.title) }
            }
        }
        Divider()
        Button("Custom…") {
            editingSignatureTick = tick
            customMeter = true
        }
    }

    private var meterMenu: some View {
        let cursor = signatureCursor
        let grid = composition.meter
        let current = grid.changes.last { $0.tick <= cursor }?.tick ?? 0
        let bar = grid.bar(at: cursor)
        let start = grid.tick(atBar: bar)
        let signature = grid.at(cursor)
        return Menu {
            Button(showsSignatures ? "Hide Signature Track" : "Show Signature Track") { showsSignatures.toggle() }
            if start != current {
                Menu("Add Change at Bar \(bar + 1)") { meterChoices(at: start, checked: false) }
            }
            if current > 0 {
                Button("Delete Change at Bar \(grid.bar(at: current) + 1)") { setSignature(nil, at: current) }
            }
            Divider()
            if !grid.changes.isEmpty {
                Text("Edit from Bar \(grid.bar(at: current) + 1)")
            }
            meterChoices(at: current, checked: true)
        } label: {
            Text(signature.title)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(accent).fixedSize()
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Time Signature").accessibilityValue(signature.title)
        .help("Edit the active time signature or add a change at this bar")
        .disabled(take != nil || rendering)
    }

    @ViewBuilder private var barMenu: some View {
        Picker("Position", selection: $positionMode) {
            ForEach(PositionMode.allCases, id: \.self) { Text($0.rawValue) }
        }.pickerStyle(.inline)
        Divider()
        Toggle("Large Beats Display", isOn: $showBeats)
        Toggle("Large Time Display", isOn: $showTime)
        Divider()
        Button("Customize Control Bar…") { customizingControlBar = true }
        Button("Hide Control Bar") { showControlBar = false }
    }

    private func positionDisplay(_ layout: BarLayout) -> some View {
        let elapsed = LargeTimeReading.clock(composition.tempoMap.seconds(at: Double(transport.tick(bpm: composition.bpm))))
        return HStack(spacing: 8) {
            Button { showsPosition = true } label: {
                VStack(alignment: .leading, spacing: 1) {
                Text(transport.remainingBeats > 0 ? "COUNT IN" : take != nil ? "● REC" : positionMode == .both ? elapsed : positionMode == .time ? "TIME" : "BAR / BEAT")
                    .font(.system(size: 9, weight: .semibold))
                Text(transport.remainingBeats > 0 ? "\(transport.remainingBeats)" : positionMode == .time ? elapsed : playheadLabel)
                    .font(.system(size: 17, weight: .medium, design: .monospaced))
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            .frame(width: positionMode == .beats ? 82 : 120, alignment: .leading)
            .foregroundStyle(take == nil ? accent : Color.red)
            .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Go to Position").accessibilityValue(positionMode == .time ? elapsed : playheadLabel)
            .disabled(take != nil || rendering)
            .help("Go to Position (⌥⌘G) · Bar, beat, time or marker")
            .keyboardShortcut("g", modifiers: [.command, .option])
            Divider().frame(height: 28)
            tempoControl
                .disabled(take != nil || rendering)
            Divider().frame(height: 28)
            meterMenu
            Divider().frame(height: 28)
            keyDisplay
            if layout.shows(.chord) {
                let display = harmonyDisplay
                Divider().frame(height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(display.source).font(.system(size: 9, weight: .semibold))
                    Text(display.title).font(.system(size: 16, weight: .medium, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.65)
                }
                .frame(width: 84, alignment: .leading).foregroundStyle(accent)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Chord Display").accessibilityValue(display.title)
                .help("Live MIDI input, or the chord on the selected instrument track")
            }
            if layout.shows(.activity) {
                Divider().frame(height: 28)
                MIDIActivityDisplay(input: midiInput, piano: piano.activity, preview: preview.player.activity,
                                    track: composition.current, tick: transport.tick(bpm: composition.bpm),
                                    playing: transport.isPlaying && (!composition.soloing || composition.current.solo))
            }
            if layout.shows(.performance) {
                Divider().frame(height: 28)
                PerformanceDisplay()
            }
            Menu { barMenu } label: { Image(systemName: "chevron.down").font(.caption2) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Display Options")
        }
        .padding(.horizontal, 8)
        .frame(height: 46)
        .background(Color(white: 0.055), in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.16)).allowsHitTesting(false) }
    }

    private var playheadLabel: String {
        let meter = composition.meter
        let tick = signatureCursor
        let bar = meter.bar(at: tick)
        let beat = (tick - meter.tick(atBar: bar)) / meter.at(tick).beatTicks
        return String(format: "%03d . %d", bar + 1, beat + 1)
    }

    private func openTempoOperations() {
        let scope: (Range<Int>, String)
        if let selectedTime { scope = (selectedTime, "Selection") }
        else if let regions = regionGroup { scope = (regions.ticks, "Regions") }
        else if let cycle { scope = (cycle, "Cycle") }
        else { scope = (0..<composition.endTick, "Project") }
        let ticks = scope.0.clamped(to: 0..<composition.endTick)
        guard !ticks.isEmpty else { return }
        tempoSelection = TempoSelection(song: composition, ticks: ticks, title: scope.1)
    }

    private var tempoControl: some View {
        let cursor = min(composition.endTick - 1, transport.tick(bpm: composition.bpm))
        let index = composition.tempoIndex(after: cursor)
        let events = composition.tempoEvents
        let tick = index > 0 ? events[index - 1].tick : 0
        let inCurve = index < events.count && events[index].curve != nil
        let target = inCurve ? cursor : tick
        let value = composition.tempoMap.bpm(at: cursor)
        return TempoControl(bpm: Binding(get: { tempoDrag?.value ?? value }, set: { next in
            if tempoDrag != nil { tempoDrag?.value = next }
            else if next != value { changeTempo(next, at: target) }
        })) { started in
            if started && !composition.tempoEvents.isEmpty { tempoDrag = (target, value) }
            if !started, let drag = tempoDrag {
                tempoDrag = nil
                if drag.value != composition.tempoMap.bpm(at: drag.tick) { changeTempo(drag.value, at: drag.tick) }
            }
            editTempo(started)
        }
        .contextMenu {
            Button(showsTempo ? "Hide Tempo Track" : "Show Tempo Track") { showsTempo.toggle() }
            Button("Tempo Operations…", action: openTempoOperations)
            Button("Add Tempo Point at Playhead") {
                showsTempo = true
                if !composition.insertTempoPoint(at: cursor) {
                    errorMessage = AudioStem.Failure.tooLong.localizedDescription
                }
            }.disabled(cursor <= tick)
            Button("Delete Current Tempo Point") { changeTempo(nil, at: tick) }.disabled(tick == 0 || target != tick)
        }
    }

    private func editTempo(_ started: Bool) {
        editingTempo = started
        workspace.editing(started)
        if !started { checkpoint() }
    }

    private func changeTempo(_ value: Int?, at tick: Int) {
        var song = composition
        guard song.setTempo(value, at: tick) else {
            errorMessage = AudioStem.Failure.tooLong.localizedDescription
            return
        }
        composition = song
    }

    private var playheadFraction: Double {
        Double(transport.tick(bpm: composition.bpm)) / Double(composition.endTick)
    }

    private var playheadBar: Double {
        playheadFraction * Double(composition.bars)
    }

    private func navigate(_ view: ArrangementViewport) {
        zoomRecall = nil
        arrangementZoom = view.zoom
        arrangementStart = view.start
    }

    private func zoomSelection(_ view: ArrangementViewport) {
        let range = sectionRange ?? selectedTime ?? regionGroup?.ticks
            ?? selectedPhrase?.range ?? 0..<composition.endTick
        if let recall = zoomRecall, recall.range == range, recall.previous.bars == composition.bars {
            navigate(recall.previous)
        } else {
            navigate(view.fitting(range))
            zoomRecall = (range, view)
        }
    }

    private func zoomTracks(_ view: ArrangementViewport, to value: Double) {
        let head = view.xForTick(transport.tick(bpm: composition.bpm))
        navigate(view.zoomed(to: value, at: (0...view.width).contains(head) ? head : view.width / 2))
    }

    private var focusedSection: SongSection? {
        guard showsSections, !isFocused, selectedTime == nil, selectedNotes.isEmpty, !regionSelected,
              selectedMarker == nil, chordSelection == nil, audioSelection == nil, let sectionFocus else { return nil }
        return composition.sections.first { $0.id == sectionFocus }
    }

    private var sectionRange: Range<Int>? { focusedSection?.ticks(composition.meter) }

    private func selectSection(_ id: UUID, looping: Bool) {
        guard let section = composition.sections.first(where: { $0.id == id }), take == nil else { return }
        let ticks = section.ticks(composition.meter)
        activate(composition.active)
        sectionFocus = id
        if looping {
            let resume = transport.isPlaying
            if let time = transport.performanceTick(bpm: composition.bpm) { finishFlashbacks(at: time) }
            transport.seek(to: ticks.lowerBound, in: composition)
            cycle = ticks
            if resume { play() }
        }
    }

    private func editSection(_ edit: SectionEdit) {
        guard take == nil, !rendering, !readingAudio else { return }
        var next = composition
        do {
            let selected = try next.editSection(edit)
            let changed = next != composition
            if changed && edit.changesContent {
                stopPlayback()
                cycle = nil
                regionSolo.reset()
                zoomRecall = nil
                activate(composition.active)
            }
            if changed { composition = next }
            showsSections = true
            isFocused = false
            if let selected {
                selectSection(selected, looping: false)
                if let start = next.sections.first(where: { $0.id == selected })?.ticks(next.meter).lowerBound {
                    let view = ArrangementViewport(bars: next.bars, width: 1, zoom: arrangementZoom,
                                                   start: arrangementStart, meter: next.meter)
                    navigate(view.following(tick: start))
                    if changed && edit.changesContent { transport.seek(to: start, in: next) }
                }
            } else {
                sectionFocus = nil
                selectedTime = nil
                if changed && edit.changesContent { transport.seek(to: min(signatureCursor, next.endTick - 1), in: next) }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func selectMarker(_ tick: Int) {
        selectedMarker = tick
        selectedNotes.removeAll()
        selectedRegions.removeAll()
        selectedTime = nil
        audioSelection = nil
        chordSelection = nil
    }

    private func addMarker(at tick: Int) {
        showsMarkers = true
        if composition.markerRange(at: tick)?.lowerBound == tick { selectMarker(tick) }
        else { setMarker("", at: tick) }
    }

    private func setMarker(_ name: String?, at tick: Int) {
        guard composition.setMarker(name, at: tick) else { return }
        if name == nil { selectedMarker = nil }
        else { selectMarker(tick) }
    }

    private func moveMarker(_ from: Int, _ to: Int, _ copy: Bool) {
        guard from != to else { return }
        guard composition.moveMarker(from: from, to: to, copy: copy) else {
            errorMessage = "Choose an empty marker position inside the project."
            return
        }
        selectMarker(to)
    }

    private func markerTarget(_ offset: Int, looping: Bool) -> Int? {
        let anchor = looping ? (selectedMarker ?? cycle?.lowerBound ?? signatureCursor) : signatureCursor
        return composition.markerTarget(offset, at: anchor, looping: looping)
    }

    private func selectMarkerRange(_ tick: Int) {
        selectMarker(tick)
        selectedTime = composition.markerRange(at: tick)
    }

    private func exportMarker(_ tick: Int) {
        guard let range = composition.markerRange(at: tick),
              let excerpt = composition.markerExcerpt(at: tick) else {
            errorMessage = "No MIDI notes or controller events in this marker range."
            return
        }
        exportMIDI(excerpt, filename: "Resona MIDI Section", endTick: range.count)
    }

    private func jumpToMarker(_ tick: Int, view: ArrangementViewport, looping: Bool = false) {
        guard take == nil, !rendering, let range = composition.markerRange(at: tick) else { return }
        let resume = transport.isPlaying
        if let time = transport.performanceTick(bpm: composition.bpm) { finishFlashbacks(at: time) }
        transport.seek(to: range.lowerBound, in: composition)
        cycle = looping ? range : nil
        selectMarker(range.lowerBound)
        navigate(view.following(tick: range.lowerBound))
        if resume { play() }
    }

    @ViewBuilder private func markerCommands(_ view: ArrangementViewport) -> some View {
        let tick = selectedTime?.lowerBound ?? signatureCursor
        Button(selectedTime == nil ? "Add Marker at Playhead    ⌥⌘’" : "Add Marker at Selection Start") { addMarker(at: tick) }
        if !composition.markers.isEmpty {
            Menu("Go to Marker") {
                ForEach(composition.markers.indices, id: \.self) { i in
                    let item = composition.markers[i]
                    Button("\(item.title(index: i))    \(beatPosition(item.tick))") { jumpToMarker(item.tick, view: view) }
                }
            }
            if let tick = markerTarget(-1, looping: false) {
                Button("Previous Marker    ⌃,") { jumpToMarker(tick, view: view) }
            }
            if let tick = markerTarget(1, looping: false) {
                Button("Next Marker    ⌃.") { jumpToMarker(tick, view: view) }
            }
            Divider()
            if let tick = markerTarget(0, looping: true) {
                Button("Cycle Marker    ⌃⌥C") { jumpToMarker(tick, view: view, looping: true) }
                Button("Select Marker Range") { selectMarkerRange(tick) }
                Button("Export Marker as MIDI…") { exportMarker(tick) }
            }
            if let tick = markerTarget(-1, looping: true) {
                Button("Cycle Previous Marker    ⌃⌥,") { jumpToMarker(tick, view: view, looping: true) }
            }
            if let tick = markerTarget(1, looping: true) {
                Button("Cycle Next Marker    ⌃⌥.") { jumpToMarker(tick, view: view, looping: true) }
            }
        }
    }

    private func headerHandles(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        return trackHeaderControlFocused == true && event.type == .keyDown && (flags.isEmpty || flags == .shift) &&
            (event.keyCode == 36 || (123...126).contains(event.keyCode))
    }

    private func arrangementShortcut(_ event: NSEvent, view: ArrangementViewport) -> Bool {
        if headerHandles(event) { return false }
        guard event.type == .keyDown, !(event.window?.firstResponder is NSTextView),
              placement == nil, resizingRegionFrom == nil, noteStroke == nil, brush == nil, drag == nil else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if take == nil && !rendering && !readingAudio && !event.isARepeat {
            if modifiers == [.control, .option] && [8, 43, 47].contains(event.keyCode) {
                let offset = event.keyCode == 8 ? 0 : (event.keyCode == 43 ? -1 : 1)
                if let tick = markerTarget(offset, looping: true) { jumpToMarker(tick, view: view, looping: true) }
                return true
            }
            if modifiers == .control && [43, 47].contains(event.keyCode) {
                if let tick = markerTarget(event.keyCode == 43 ? -1 : 1, looping: false) { jumpToMarker(tick, view: view) }
                return true
            }
            if modifiers == [.option, .command] && event.keyCode == 39 {
                addMarker(at: signatureCursor)
                return true
            }
        }
        if modifiers.isEmpty, event.keyCode == 37, !showsLivePiano, regionSelected, take == nil {
            if !event.isARepeat { toggleSelectedLoops() }
            return true
        }
        if modifiers.isEmpty, event.keyCode == 6, !showsLivePiano {
            if !event.isARepeat { zoomSelection(view) }
            return true
        }
        guard modifiers == .command else { return false }
        switch event.keyCode {
        case 17:
            guard let audioSelection else { return false }
            if !event.isARepeat { performAudio(audioSelection, .split(transport.tick(bpm: composition.bpm))) }
        case 123, 124:
            let step = 1 / max(1, log2(Double(view.meter.beat(at: composition.endTick))))
            zoomTracks(view, to: view.zoom + (event.keyCode == 124 ? step : -step))
        case 125: laneHeight = TrackZoom.adjusted(laneHeight, by: 1)
        case 126: laneHeight = TrackZoom.adjusted(laneHeight, by: -1)
        default: return false
        }
        return true
    }

    private var trackAreaMinimum: CGFloat {
        let base: CGFloat = showsLivePiano && pianoDocked ? 100 : 130
        return base + 36 + (showsTempo ? 78 : 0) + (showsChords ? 42 : 0) + (showsSignatures ? 34 : 0) + (showsMarkers ? 28 : 0) + (showsSections ? 34 : 0)
    }

    private var trackArea: some View {
        GeometryReader { proxy in
            let headerWidth = TrackHeaderLayout.width(preferred: preferredHeaderWidth, available: proxy.size.width)
            let view = ArrangementViewport(bars: composition.bars, width: proxy.size.width - headerWidth,
                                           zoom: arrangementZoom, start: arrangementStart, meter: composition.meter)
            VStack(spacing: 0) {
                arrangementControls(view, headerWidth: headerWidth)
                Divider()
                arrangementRuler(view, headerWidth: headerWidth)
                if showsSections {
                    SectionLane(song: composition, view: view, selected: focusedSection?.id,
                                select: { selectSection($0, looping: false) },
                                cycle: { selectSection($0, looping: true) }, edit: editSection)
                        .disabled(take != nil || rendering || readingAudio)
                }
                if showsMarkers {
                    MIDIMarkerTrackView(song: composition, view: view, playhead: signatureCursor,
                                        selected: selectedMarker, snap: arrangementSnap, division: snapTicks,
                                        select: selectMarker, seek: { jumpToMarker($0, view: view) },
                                        cycle: { jumpToMarker($0, view: view, looping: true) },
                                        set: setMarker, move: moveMarker,
                                        selectRange: selectMarkerRange, export: exportMarker)
                        .disabled(take != nil || rendering)
                }
                if showsSignatures {
                    MIDISignatureTrackView(song: composition, view: view, playhead: signatureCursor,
                                           set: setSignature, move: moveSignature, editKey: editKey,
                                           setKey: { composition.setKey($0, at: $1) },
                                           moveKey: { composition.moveKey(from: $0, to: $1) })
                        .disabled(take != nil || rendering)
                }
                if showsTempo {
                    TempoTrackView(song: $workspace.composition, view: view,
                                   snap: arrangementSnap, division: snapTicks,
                                   playhead: transport.tick(bpm: composition.bpm), editing: editTempo, operations: openTempoOperations)
                        .disabled(take != nil || rendering)
                }
                if showsChords {
                    chordLane(view)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { chordFrame = $0 }
                }
                ScrollViewReader { rows in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(composition.tracks.indices, id: \.self) { index in
                                trackRow(index, view: view, headerWidth: headerWidth).id(composition.tracks[index].id)
                            }
                            ForEach(composition.stems) { stem in
                                audioRow(stem, view: view).id(stem.id)
                            }
                        }
                    }
                    .background {
                        Canvas { context, size in
                            drawArrangementGrid(in: &context, size: size, view: view, ruler: false)
                        }
                        .padding(.leading, headerWidth)
                    }
                    .overlay {
                        Canvas { context, size in
                            drawPlayhead(in: &context, x: view.xForTick(transport.tick(bpm: composition.bpm)), height: size.height, ruler: 0)
                        }
                        .padding(.leading, headerWidth)
                        .allowsHitTesting(false)
                    }
                    .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { trackViewportHeight = $0 }
                    .onChange(of: composition.stems.count) { old, new in
                        if new > old, let id = composition.stems.last?.id { rows.scrollTo(id, anchor: .bottom) }
                    }
                    .onChange(of: composition.active) { _, _ in rows.scrollTo(composition.current.id) }
                    .onChange(of: composition.current.id) { _, id in rows.scrollTo(id) }
                    .onAppear { rows.scrollTo(composition.current.id) }
                }
                if view.zoom > 0 {
                    ArrangementScrollBar(viewport: view) { start in
                        followsPlayhead = false
                        navigate(view.scrolled(to: start))
                    }
                    .padding(.leading, headerWidth).frame(height: 14).background(panel)
                }
            }
            .environment(\.trackHeaderWidth, headerWidth)
            .overlay(alignment: .topLeading) {
                TrackWidthHandle(width: headerWidth, available: proxy.size.width, preferred: $preferredHeaderWidth)
                    .offset(x: headerWidth - 6)
            }
            .onChange(of: playheadBar) { _, bar in
                if followsPlayhead && placement == nil && resizingRegionFrom == nil && marquee == nil {
                    let next = view.following(bar)
                    if next.start != view.start { navigate(next) }
                }
            }
            .background(MIDIKeyInput { event in arrangementShortcut(event, view: view) })
            .background(ArrangementInput { event, x in
                guard x >= headerWidth, placement == nil, resizingRegionFrom == nil else { return false }
                let pointer = x - headerWidth
                let head = view.xForTick(transport.tick(bpm: composition.bpm))
                let anchor = abs(pointer - head) < 14 ? head : pointer
                if event.type == .magnify {
                    navigate(view.zoomed(to: view.zoom + event.magnification / 2, at: anchor))
                } else if event.modifierFlags.contains(.option) {
                    let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.002 : 0.04)
                    navigate(view.zoomed(to: view.zoom + delta, at: anchor))
                } else {
                    let delta = event.scrollingDeltaX
                    guard abs(delta) > abs(event.scrollingDeltaY), view.zoom > 0 else { return false }
                    followsPlayhead = false
                    navigate(view.scrolled(to: view.start - delta * (event.hasPreciseScrollingDeltas ? 1 : 24) / view.barWidth))
                }
                return true
            })
        }
        .background(surface)
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, !readingAudio, !rendering, take == nil,
                  urls.allSatisfy({ $0.isFileURL && UTType(filenameExtension: $0.pathExtension)?.conforms(to: .audio) == true }) else {
                return false
            }
            importAudio(urls)
            return true
        }
    }

    private func chordLane(_ view: ArrangementViewport) -> some View {
        ChordTrackView(song: $workspace.composition, view: view,
                       snap: arrangementSnap, division: snapTicks,
                       playhead: transport.tick(bpm: composition.bpm),
                       suggested: MIDIChord.matches(inputNotes.velocities.keys).first ?? selectionChords.first,
                       selection: chordSelection, dropTarget: droppingChords, select: selectChord,
                       analyze: {
            let keys = Set(composition.current.regions.map { RegionKey(track: composition.current.id, region: $0.id) })
            analyzeChords(keys)
        }, createTrack: createChordInstrument, accompany: { pattern in
            composition.addAccompaniment(pattern)
            focusRegion(composition.current.regions.first?.id, track: composition.active)
        }, export: exportChords)
    }

    private func selectChord(_ block: ChordBlock?) {
        selectAudio(nil)
        chordSelection = block?.id
        guard let block, audition, !transport.isPlaying else { return }
        let instrument = composition.current.drums ? MIDITrack() : composition.current
        do { try preview.play(block.notes(), on: instrument, mix: monitorState.previewMix) }
        catch { errorMessage = error.localizedDescription }
    }

    private func analyzeChords(_ keys: Set<RegionKey>) {
        guard let group = MIDIRegionGroup(composition, selection: keys) else { return }
        let events = composition.analyzedChords(group)
        guard !events.isEmpty else {
            errorMessage = "No supported chords found. Select a region with overlapping pitched notes."
            return
        }
        if composition.chords.contains(where: { old in events.contains { $0.ticks.overlaps(old.ticks) } }) {
            chordProposal = events
            confirmChords = true
        } else {
            applyAnalysis(events)
        }
    }

    private func applyAnalysis(_ events: [ChordBlock]) {
        chordProposal = []
        guard composition.writeChords(events) else { return }
        errorMessage = nil
        showsChords = true
        selectChord(events.first)
    }

    private func createChordInstrument() {
        guard !composition.chords.isEmpty else { return }
        var next = composition
        var track = next.chordInstrument(next.chords)
        track.solo = next.soloing
        next.tracks.append(track)
        next.active = next.tracks.count - 1
        composition = next
        focusRegion(track.regions.first?.id, track: next.active)
    }

    private func exportChords(_ blocks: [ChordBlock]) {
        guard let first = blocks.first, let last = blocks.last, !rendering else { return }
        let length = last.endTick - first.startTick
        let grid = composition.meter.excerpt(in: first.startTick..<last.endTick)
        var song = MIDIComposition(bpm: composition.bpm, bars: grid.bars(covering: length), meter: grid)
        song.copyTempo(from: composition, in: first.startTick..<last.endTick)
        song.keyChanges = composition.keys(in: first.startTick..<last.endTick)
        song.markers = composition.markers(in: first.startTick..<last.endTick)
        song.current = composition.chordInstrument(blocks, offset: first.startTick)
        exportMIDI(song, filename: "Chord Progression", endTick: length)
    }

    private func selectAudio(_ id: UUID?) {
        chordSelection = nil
        selectedNotes.removeAll()
        selectedTime = nil
        selectedRegions.removeAll()
        audioSelection = id
    }

    private func performAudio(_ id: UUID, _ action: MIDIComposition.AudioAction) {
        guard take == nil, !rendering, !editingStem, !readingAudio else { return }
        do { selectAudio(try composition.editAudio(id, action)) }
        catch { errorMessage = error.localizedDescription }
    }

    private func audioRow(_ stem: AudioStem, view: ArrangementViewport) -> some View {
        let binding = Binding<AudioStem>(
            get: { composition.stems.first { $0.id == stem.id } ?? stem },
            set: { value in
                if let index = composition.stems.firstIndex(where: { $0.id == stem.id }) {
                    composition.stems[index] = value
                }
            })
        let number = composition.tracks.count + (composition.stems.firstIndex { $0.id == stem.id } ?? 0) + 1
        return AudioStemRow(stem: binding, number: number, peak: { TrackFader.peak(for: stem.id, transport: transport) },
                            tempoMap: composition.tempoMap, view: view, height: laneHeight,
                            snap: arrangementSnap, division: snapTicks,
                            editing: { started in
                                editingStem = started
                                workspace.editing(started)
                                if !started { checkpoint() }
                            }, selection: audioSelection, select: selectAudio,
                            playhead: transport.tick(bpm: composition.bpm), perform: performAudio,
                            chordTarget: showsChords ? chordFrame : nil, hovering: $droppingChords,
                            analyze: { region in
                                guard take == nil, !readingAudio, !rendering else { return }
                                selectAudio(region.id)
                                audioHarmony = AudioHarmonyRequest(stem: stem, region: region, tempoMap: composition.tempoMap, meter: composition.meter)
                            },
                            relink: { chooseAudio(replacing: stem.id) },
                            remove: {
                                audioSelection = nil
                                composition.stems.removeAll { $0.id == stem.id }
                            })
    }

    private func arrangementControls(_ view: ArrangementViewport, headerWidth: CGFloat) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Menu("Edit") {
                    Button("Select All Regions on Track") { selectTrackRegions(composition.active) }
                    joinCommand
                    muteCommand
                    if selectedTime != nil {
                        Divider()
                        timeActions(composition.active, includeSharedCommands: false)
                    }
                    Divider()
                    Button("Delete Selection", action: deleteSelected).disabled(!canDeleteSelection)
                }
                Divider().frame(height: 14)
                Menu("Functions") {
                    Menu("Track") { trackCommands(composition.active) }
                    Menu("Markers") { markerCommands(view) }
                    Button("Tempo Operations…", action: openTempoOperations)
                    Button("Toggle Region Loops") { toggleSelectedLoops() }.disabled(!regionSelected)
                }
                Divider().frame(height: 14)
                Menu("View") {
                    Toggle("Arrangement Track", isOn: $showsSections)
                    Toggle("Marker Track", isOn: $showsMarkers)
                    Toggle("Signature Track", isOn: $showsSignatures)
                    Toggle("Tempo Track", isOn: $showsTempo)
                    Toggle("Chord Track", isOn: $showsChords)
                    Divider()
                    Button("Zoom to Selection") { zoomSelection(view) }
                    Button("Reset Track Header Width") { preferredHeaderWidth = TrackHeaderLayout.standard }
                    Button("Show Piano Roll") { editorPane = .roll; showsMixer = false }
                    Button("Show Score") { editorPane = .score; showsMixer = false }
                    Button("Show Session Player") { editorPane = .session; showsMixer = false }
                    Button("Show Step Sequencer") { editorPane = .steps; showsMixer = false }
                }
            }
            .menuStyle(.borderlessButton).fixedSize()
            .padding(.horizontal, 7).frame(height: 24)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
            Spacer(minLength: 0)
            Menu {
                Picker("MIDI Region Tool", selection: $regionTool) {
                    ForEach(RegionTool.allCases, id: \.self) { tool in
                        Label(tool.rawValue, systemImage: tool.symbol).tag(tool)
                    }
                }.pickerStyle(.inline)
            } label: { Image(systemName: regionTool.symbol) }
            .fixedSize().accessibilityLabel("MIDI Region Tool").accessibilityValue(regionTool.rawValue)
            .help("MIDI regions · " + regionTool.rawValue)
            Picker("Snap", selection: $arrangementSnap) {
                ForEach(ArrangementSnap.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
            }
            .accessibilityLabel("Region Snap")
            .help("Smart follows zoom · Division uses the piano roll grid")
            .frame(width: 118)
            Divider().frame(height: 18)
            Button {
                navigate(view.zoomed(to: 0, at: 0))
                laneHeight = TrackZoom.defaultHeight
            } label: { Image(systemName: "arrow.left.and.right.square") }
            .accessibilityLabel("Fit project")
            .help("Show all bars and reset track height")
            TrackZoomControl(height: $laneHeight, availableHeight: trackViewportHeight,
                             trackCount: composition.tracks.count + composition.stems.count)
                .frame(width: view.width + headerWidth < 900 ? 110 : 134)
            HStack(spacing: 5) {
                Image(systemName: "arrow.left.and.right")
                Slider(value: Binding(get: { view.zoom }, set: { zoomTracks(view, to: $0) }), in: 0...1)
                    .accessibilityLabel("Arrangement zoom")
                    .help("Horizontal zoom · Pinch or Option-scroll over the tracks")
            }
            .frame(width: view.width + headerWidth < 900 ? 88 : 120)
        }
        .padding(.horizontal, 10)
        .controlSize(.small)
        .font(.system(size: 12))
        .frame(height: 38)
        .background(panel)
    }

    private func arrangementRuler(_ view: ArrangementViewport, headerWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 3) {
                Button {
                    composition.tracks.append(MIDITrack())
                    activate(composition.tracks.count - 1)
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add Instrument Track")
                if headerWidth >= 215 {
                    Button { duplicateSettings(composition.active) } label: { Image(systemName: "plus.square.on.square") }
                        .help("New Track with Duplicate Settings")
                        .accessibilityLabel("New Track with Duplicate Settings")
                        .disabled(composition.tracks.count >= 65_534 || rendering || take != nil)
                }
                Button {
                    showsChords.toggle()
                    if !showsChords { chordSelection = nil }
                } label: { Image(systemName: "music.note.list") }
                .keyboardShortcut("g", modifiers: [])
                .foregroundStyle(showsChords ? Color.purple : .primary)
                .accessibilityLabel("Chord Track")
                .accessibilityValue(showsChords ? "On" : "Off")
                .help("Show Chord Track (G when the keyboard is closed)")
                if headerWidth >= 240 {
                    Button { showsSections.toggle() } label: { Image(systemName: "rectangle.split.3x1") }
                        .foregroundStyle(showsSections ? Color.indigo : .primary)
                        .accessibilityLabel("Arrangement Track")
                        .accessibilityValue(showsSections ? "On" : "Off")
                        .help("Show arrangement sections · Right-click to add a section")
                        .contextMenu { Button("Add Arrangement Section") { editSection(.add) } }
                }
                Button { showsMarkers.toggle() } label: { Image(systemName: "flag.fill") }
                    .foregroundStyle(showsMarkers ? Color.orange : .primary)
                    .accessibilityLabel("Marker Track")
                    .accessibilityValue(showsMarkers ? "On" : "Off")
                    .help("Show markers · Right-click for navigation and cycle commands")
                    .contextMenu { markerCommands(view) }
                Button { showsSignatures.toggle() } label: { Image(systemName: "number") }
                    .foregroundStyle(showsSignatures ? Color.cyan : .primary)
                    .accessibilityLabel("Signature Track")
                    .accessibilityValue(showsSignatures ? "On" : "Off")
                    .help("Show time and key signatures")
                Button { showsTempo.toggle() } label: { Image(systemName: "metronome") }
                    .keyboardShortcut("t", modifiers: [.option, .command])
                    .foregroundStyle(showsTempo ? Color.cyan : .primary)
                    .accessibilityLabel("Tempo Track")
                    .accessibilityValue(showsTempo ? "On" : "Off")
                    .help("Show Tempo Track (⌥⌘T)")
                Spacer(minLength: 0)
                Button { zoomSelection(view) } label: {
                    Image(systemName: "magnifyingglass").foregroundStyle(zoomRecall == nil ? Color.secondary : accent)
                }
                .accessibilityLabel("Zoom to selection")
                .help("Fit selection or all bars · Press Z again to return")
                Button {
                    followsPlayhead.toggle()
                    if followsPlayhead { navigate(view.following(playheadBar)) }
                } label: {
                    Image(systemName: "arrow.right.to.line").foregroundStyle(followsPlayhead ? accent : .secondary)
                }
                .accessibilityLabel("Follow playhead")
                .accessibilityValue(followsPlayhead ? "On" : "Off")
                .help("Scroll the arrangement with the playhead")
            }
            .controlSize(.small)
            .buttonStyle(TrackHeaderButtonStyle())
            .padding(.horizontal, 6)
            .frame(width: headerWidth)
            Canvas { context, size in
                drawArrangementGrid(in: &context, size: size, view: view, ruler: true)
                drawArrangementOverlay(in: &context, size: size, view: view, active: true, ruler: true)
            }
            .contentShape(Rectangle())
            .gesture(arrangementGesture(view, track: nil))
            .contextMenu {
                timeActions(composition.active)
                Menu("Markers") { markerCommands(view) }
            }
            .accessibilityLabel("Arrangement ruler")
            .accessibilityValue("Bars \(view.visible.lowerBound + 1)–\(view.visible.upperBound)")
            .help("Click to seek · Drag to select time · Right-click to create or split")
        }
        .frame(height: Self.arrangementRulerHeight)
        .background(panel)
    }

    private func arrangementGesture(_ view: ArrangementViewport, track: Int?) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { value in
            selectedMarker = nil
            if let track {
                let shift = (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.shift)
                let initial = marquee?.initial ?? (shift ? selectedRegions : [])
                let box = RegionMarquee(from: value.startLocation, to: value.location, track: track,
                                        height: laneHeight, view: view, song: composition, initial: initial)
                marquee = box
                selectedRegions = box.selection
                selectedTime = nil
                selectedNotes.removeAll()
                return
            }
            if abs(value.translation.width) < 3 { return }
            selectedRegions.removeAll()
            selectedTime = view.selection(from: value.startLocation.x, to: value.location.x, snap: arrangementSnap, division: snapTicks)
            selectedNotes.removeAll()
        }.onEnded { value in
            if let track, let box = marquee {
                marquee = nil
                if box.selection.isEmpty {
                    activate(track)
                    selectedTime = view.selection(from: value.startLocation.x, to: value.location.x, snap: arrangementSnap, division: snapTicks)
                } else {
                    selectRegions(box.selection, track: track)
                }
            } else if track == nil && abs(value.translation.width) < 3 {
                let snap: ArrangementSnap = arrangementSnap == .bar ? .beat : arrangementSnap
                seek(to: view.snappedTick(at: value.location.x, snap: snap, division: snapTicks))
            }
        }
    }

    private func chooseInstrument(_ voice: MIDIInstrument) {
        voice.apply(to: &composition.current)
        guard !transport.isPlaying, audition else { return }
        let pitch = voice.drums ? 38 : (voice.family == "Bass" ? 40 : 60)
        if selectedNotes.isEmpty { previewKey(pitch, held: false) }
        else { previewSelection() }
    }

    private func bounceTrack(_ index: Int, range: Range<Int>?) {
        guard take == nil, !rendering, !readingAudio else { return }
        stopPlayback()
        preview.stop()
        trackBounce = TrackBounceRequest(projectID: projectID, song: composition, index: index, range: range)
    }

    private func splitTrack(_ index: Int, by mode: MIDIPitchSplit) {
        var song = composition
        do {
            let keys = try song.splitPitches(track: index, by: mode)
            stopPlayback()
            composition = song
            selectRegions(keys, track: index)
        } catch { errorMessage = error.localizedDescription }
    }

    private func duplicateSettings(_ index: Int) {
        guard take == nil, !rendering, composition.duplicateTrackSettings(index) else { return }
        activate(composition.active)
    }

    @ViewBuilder
    private func trackCommands(_ index: Int) -> some View {
        if composition.tracks[index].accompaniment != nil {
            Button("Convert to Independent MIDI") { composition.tracks[index].accompaniment = nil }
            Divider()
        }
        Button("MIDI Event List…") {
            if composition.active != index { activate(index) }
            showEvents()
        }.disabled(take != nil || rendering)
        Button("Bounce Track in Place…") { bounceTrack(index, range: selectedTime ?? cycle) }
            .disabled(take != nil || rendering || !composition.tracks[index].hasPlayingNotes)
        Menu("Split Track") {
            Button("By Note Pitch") { splitTrack(index, by: .individual) }
            if composition.tracks[index].drums {
                Button("By Drum Family") { splitTrack(index, by: .drumFamilies) }
            } else {
                let pivot = composition.tracks[index].notes.filter { selectedNotes.contains($0.id) }.map(\.pitch).min()
                Button("At Middle C") { splitTrack(index, by: .keyboard(at: 60)) }
                if let pivot, pivot != 60 {
                    Button("At Selected Pitch (\(MIDINote.name(pivot)))") { splitTrack(index, by: .keyboard(at: pivot)) }
                }
            }
        }.disabled(take != nil || rendering || composition.tracks[index].notes.count < 2)
        let part = composition.tracks[index]
        TrackColorMenu(title: "Track Color", selected: part.trackColor) { color in
            if let i = composition.tracks.firstIndex(where: { $0.id == part.id }) {
                composition.tracks[i].trackColor = color
            }
        }
        Button("Select All Regions on Track") { selectTrackRegions(index) }
        Button("Rename Track…") {
            activate(index)
            trackTitle = composition.current.title
            renamingTrack = true
        }
        Button("Move Track Up") { composition.moveTrack(index, to: index - 1) }.disabled(index == 0)
        Button("Move Track Down") { composition.moveTrack(index, to: index + 1) }
            .disabled(index + 1 >= composition.tracks.count)
        Divider()
        Button("New Track with Duplicate Settings") { duplicateSettings(index) }
            .disabled(composition.tracks.count >= 65_534 || rendering || take != nil)
        Button("Duplicate Track") {
            composition.duplicateTrack(index)
            activate(composition.active)
        }
        Button("Delete Track", role: .destructive) {
            composition.deleteTrack(index)
            activate(composition.active)
        }
    }

    private func instrumentMenu(_ index: Int, header: Bool = false) -> some View {
        Menu {
            Button("Browse Library…") {
                activate(index)
                showsLibrary = true
            }
            Divider()
            ForEach(MIDITrack.voices, id: \.0) { program, name in
                Button(name) {
                    activate(index)
                    if let voice = MIDIInstrument.lookup(program, drums: false, bank: 0) {
                        chooseInstrument(voice)
                    }
                }
            }
            Button("Drum Kit") {
                activate(index)
                if let voice = MIDIInstrument.lookup(0, drums: true, bank: 0) { chooseInstrument(voice) }
            }
            Divider()
            trackCommands(index)
        } label: {
            let part = composition.tracks[index]
            Text(header ? part.title : part.instrument).lineLimit(1)
        }
        .controlSize(header && laneHeight < 60 ? .mini : .small)
    }

    private func instrumentHeader(_ index: Int, part: MIDITrack, binding: Binding<MIDITrack>, width: CGFloat) -> some View {
        let compact = laneHeight < 60
        let tint = part.trackColor?.color ?? (part.drums ? Color.orange : Color.mint)
        return HStack(spacing: 7) {
            Button("\(index + 1)") { selectTrackRegions(index) }
                .buttonStyle(.plain).font(.caption.monospacedDigit())
                .frame(minWidth: 18, maxHeight: .infinity)
                .overlay(alignment: .trailing) { Divider() }
                .help("Select all regions on this track")
            if width >= 230 {
                Button { activate(index); showsLibrary = true } label: {
                    Image(systemName: part.drums ? "square.grid.3x3.fill" : "pianokeys")
                        .font(.system(size: width >= 280 ? 22 : 17)).foregroundStyle(tint)
                        .frame(width: width >= 280 ? 36 : 26, height: 30)
                }.buttonStyle(.plain).accessibilityLabel("Browse instruments for " + part.title)
            }
            VStack(alignment: .leading, spacing: compact ? 0 : 4) {
                HStack(spacing: 4) {
                    if let pattern = part.accompaniment {
                        Image(systemName: "link").foregroundStyle(.purple)
                            .accessibilityLabel("Following chords · " + pattern.rawValue)
                            .help("Follows the chord track · Editing notes or regions unlinks this track")
                    }
                    instrumentMenu(index, header: true)
                        .menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .font(.system(size: compact ? 11 : 13, weight: .medium))
                    Spacer(minLength: 0)
                }
                HStack(spacing: 3) {
                    Toggle("M", isOn: binding.muted).toggleStyle(TrackSwitchStyle(tint: .blue)).help("Mute Track (M)")
                    Toggle("S", isOn: binding.solo).toggleStyle(TrackSwitchStyle(tint: .yellow)).help("Solo")
                    TrackFader(volume: binding.volume,
                               peak: TrackFader.peak(for: part.id, transport: transport, piano: piano, preview: preview.player),
                               editing: editMixer)
                    if !compact {
                        TrackPanKnob(pan: binding.pan, editing: editMixer)
                    }
                }
                if laneHeight >= 96 {
                    Text(part.instrument).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if laneHeight >= 120, let notes = part.trackNotes {
                    Text(notes).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .controlSize(compact ? .mini : .small)
        .padding(.trailing, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.1)).frame(height: 1).allowsHitTesting(false) }
    }

    private func trackRow(_ index: Int, view: ArrangementViewport, headerWidth: CGFloat) -> some View {
        let part = composition.tracks[index]
        let binding = Binding<MIDITrack>(
            get: { composition.tracks.first { $0.id == part.id } ?? part },
            set: { value in
                if let target = composition.tracks.firstIndex(where: { $0.id == part.id }) {
                    composition.tracks[target] = value
                }
            })
        let active = index == composition.active
        return HStack(spacing: 0) {
            instrumentHeader(index, part: part, binding: binding, width: headerWidth)
                .frame(width: headerWidth - 1, height: laneHeight)
                .background {
                    (active ? Color(white: 0.245) : panel)
                        .contentShape(Rectangle())
                        .onTapGesture { selectTrackRegions(index) }
                }
                .contextMenu { trackCommands(index) }
            Rectangle().fill(.white.opacity(0.09)).frame(width: 1)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    drawArrangement(in: &context, size: size, view: view, part: part, active: active)
                    drawArrangementOverlay(in: &context, size: size, view: view, active: active, ruler: false)
                }
                .contentShape(Rectangle())
                .gesture(arrangementGesture(view, track: index))
                .contextMenu { timeActions(index) }
                .help("Drag across regions to select · Shift-drag to add · Drag the ruler to select time")
                .accessibilityLabel("Arrangement overview, \(composition.bars) bars")
                ForEach(part.regions.filter { view.visible.overlaps($0.range(in: view.meter)) }) { region in
                    regionControl(region, track: index, view: view)
                }
                if let marquee {
                    Rectangle()
                        .fill(accent.opacity(0.12))
                        .overlay { Rectangle().stroke(accent, lineWidth: 1) }
                        .frame(width: marquee.box.width, height: marquee.box.height)
                        .offset(x: marquee.box.minX, y: marquee.box.minY - Double(index) * laneHeight)
                        .allowsHitTesting(false)
                }
                if let placement, let lane = placement.group.lanes.first(where: { $0.index + placement.rows == index }) {
                    ForEach(lane.regions) { block in
                        let tick = block.startTick + placement.delta
                        RoundedRectangle(cornerRadius: 5)
                            .fill((placement.valid ? Color.green : .red).opacity(0.45))
                            .overlay {
                                Text((placement.copy ? "Copy  " : "Move  ") + beatPosition(tick))
                                    .font(.caption.bold()).lineLimit(1)
                            }
                            .frame(width: view.tickWidth(block.durationTicks), height: laneHeight - 16)
                            .offset(x: view.xForTick(tick), y: 8)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(width: view.width, height: laneHeight, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
        }
        .frame(height: laneHeight)
    }

    private func focusRegion(_ id: UUID?, track: Int) {
        activate(track)
        focusedRegionID = id
        if let id { selectedRegions = [RegionKey(track: composition.current.id, region: id)] }
    }

    private func selectTrackRegions(_ index: Int) {
        let track = composition.tracks[index]
        selectRegions(Set(track.regions.map { RegionKey(track: track.id, region: $0.id) }), track: index)
    }

    private func selectRegions(_ selection: Set<RegionKey>, track: Int) {
        let target = selection.contains { $0.track == composition.tracks[track].id } ? track :
            composition.tracks.firstIndex { part in selection.contains { $0.track == part.id } } ?? track
        activate(target)
        selectedRegions = selection
        if selection.count > 1 { rollScope = .regions(selection) }
        focusedRegionID = composition.current.regions.first {
            selection.contains(RegionKey(track: composition.current.id, region: $0.id))
        }?.id
    }

    private func joinSelection() {
        guard take == nil, !rendering, placement == nil, resizingRegionFrom == nil else { return }
        guard let keys = composition.joinRegions(selectedRegions) else {
            errorMessage = "Select consecutive regions with the same mute setting on each instrument."
            return
        }
        selectRegions(keys, track: composition.active)
    }

    private var joinCommand: some View {
        Button("Join Regions per Track    ⌘J", action: joinSelection)
            .disabled(!composition.canJoinRegions(selectedRegions))
    }

    private func placeRegions(_ group: MIDIRegionGroup, delta: Int, rows: Int, copy: Bool) {
        guard let keys = composition.placeGroup(group, delta: delta, rows: rows, copy: copy) else {
            NSSound.beep()
            return
        }
        selectRegions(keys, track: composition.active)
    }

    private func regionDrag(_ region: MIDIRegion, track: Int, view: ArrangementViewport) -> some Gesture {
        let key = RegionKey(track: composition.tracks[track].id, region: region.id)
        return DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                guard !togglingRegion else { return }
                let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
                if draggingRegions == nil {
                    if flags.contains(.shift) {
                        togglingRegion = true
                        selectRegions(selectedRegions.symmetricDifference([key]), track: track)
                        return
                    }
                    if regionTool == .mute && !flags.contains(.option) {
                        togglingRegion = true
                        if !selectedRegions.contains(key) { focusRegion(region.id, track: track) }
                        muteSelection(!selectionMuted)
                        return
                    }
                    if !selectedRegions.contains(key) { focusRegion(region.id, track: track) }
                    draggingRegions = regionGroup
                }
                guard let group = draggingRegions else { return }
                droppingChords = showsChords && chordFrame.contains(value.location)
                if droppingChords { placement = nil; return }
                let delta = view.tickDelta(value.translation.width, from: region.startTick, snap: arrangementSnap, division: snapTicks)
                let rows = Int((value.translation.height / laneHeight).rounded())
                let copy = flags.contains(.option)
                if delta == 0 && rows == 0 {
                    placement = nil
                } else {
                    placement = RegionPlacement(group: group, delta: delta, rows: rows, copy: copy,
                        valid: group.canPlace(in: composition, delta: delta, rows: rows, copy: copy))
                }
            }
            .onEnded { value in
                defer {
                    togglingRegion = false
                    droppingChords = false
                    draggingRegions = nil
                    placement = nil
                }
                guard !togglingRegion else { return }
                if showsChords && chordFrame.contains(value.location) {
                    analyzeChords(selectedRegions)
                    return
                }
                if let placement {
                    guard placement.valid else { return }
                    placeRegions(placement.group, delta: placement.delta, rows: placement.rows, copy: placement.copy)
                } else if abs(value.translation.width) < 3 && abs(value.translation.height) < 3 {
                    focusRegion(region.id, track: track)
                }
            }
    }

    @ViewBuilder
    private func timeActions(_ index: Int, includeSharedCommands: Bool = true) -> some View {
        if composition.active == index, let ticks = selectedTime {
            if includeSharedCommands { muteCommand }
            Button("Create MIDI Region") {
                let id = composition.current.createRegion(ticks: ticks, limit: composition.bars)
                focusRegion(id, track: index)
            }
            .disabled(!composition.current.canCreateRegion(ticks: ticks, limit: composition.bars))
            let source = composition.current.enclosingRegion(for: ticks)
            Button("Split at Selection Borders") {
                let id = composition.current.isolateRegion(ticks)
                focusRegion(id, track: index)
            }
            .disabled(source == nil || source?.ticks == ticks)
            Button("Split at \(beatPosition(ticks.lowerBound))") {
                let id = composition.current.splitRegion(atTick: ticks.lowerBound)
                focusRegion(id, track: index)
            }
            .disabled(!composition.current.regions.contains { $0.startTick < ticks.lowerBound && $0.endTick > ticks.lowerBound })
            if includeSharedCommands {
                transformMenu(.init(time: ticks), title: "Transform Selected Range")
            }
            Button("Tempo Operations…", action: openTempoOperations).disabled(take != nil || rendering)
            let excerpt = composition.excerpt(in: ticks)
            Button("Export Selected Range as MIDI…") {
                if let excerpt { exportMIDI(excerpt, filename: "Resona MIDI Range", endTick: ticks.count) }
            }
            .disabled(excerpt == nil || rendering)
        }
    }

    private func regionControl(_ region: MIDIRegion, track: Int, view: ArrangementViewport) -> some View {
        let active = composition.active == track && focusedRegion?.id == region.id
        let width = view.tickWidth(region.durationTicks)
        return ZStack(alignment: .trailing) {
            Group {
                switch regionTool {
                case .marquee:
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                            if composition.active != track || focusedRegionID != region.id || regionSelected || !selectedNotes.isEmpty {
                                activate(track)
                                focusedRegionID = region.id
                            }
                            selectedTime = RegionRangeSelection.ticks(from: drag.startLocation.x, to: drag.location.x,
                                                                      region: region, view: view, snap: arrangementSnap,
                                                                      division: snapTicks)
                        })
                        .help("Drag inside this region to select a range · Right-click to split or export")
                case .scissors:
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { point in
                            let x = view.xForTick(region.startTick) + point.x
                            let mode = RegionRangeSelection.interiorSnap(arrangementSnap, region: region,
                                                                            view: view, division: snapTicks)
                            let tick = view.snappedTick(at: x, snap: mode, division: snapTicks)
                            guard tick > region.startTick, tick < region.endTick,
                                  let id = composition.tracks[track].splitRegion(atTick: tick) else { return }
                            focusRegion(id, track: track)
                        }
                        .help("Click inside the MIDI region to split at the snap position")
                case .pointer, .mute:
                    Color.clear.contentShape(Rectangle())
                        .gesture(regionDrag(region, track: track, view: view))
                        .help(regionTool == .mute ? "Click to mute or unmute this region" : "Shift-click to toggle · Drag to move · Option-drag to copy")
                }
            }
            .accessibilityLabel("Region at \(beatPosition(region.startTick)), \(beatLength(region.durationTicks, from: region.startTick))")
            .accessibilityValue(region.isMuted ? "Muted" : "Unmuted")
            if active && selectedRegions.count <= 1 && regionTool == .pointer {
                HStack(spacing: 0) {
                    if region.loopPeriod == nil {
                        regionEdge(region, view: view, leading: true)
                    }
                    Spacer(minLength: 0)
                    ZStack(alignment: .top) {
                        regionEdge(region, view: view, leading: false)
                        loopHandle(region, view: view)
                    }
                }
            }
        }
        .frame(width: width, height: laneHeight - 16)
        .contextMenu {
            if composition.active == track, let ticks = selectedTime, region.ticks.overlaps(ticks) {
                timeActions(track)
                Divider()
            }
            regionActions(region, track: track)
        }
        .offset(x: view.xForTick(region.startTick), y: 8)
    }

    private func loopHandle(_ region: MIDIRegion, view: ArrangementViewport) -> some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(region.loopPeriod == nil ? Color.white.opacity(0.8) : .yellow)
            .frame(width: min(14, view.tickWidth(region.durationTicks) / 3), height: 15)
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    workspace.editing(true)
                    let original = resizingRegionFrom ?? region.endTick
                    resizingRegionFrom = original
                    let end = original + view.tickDelta(value.translation.width, from: original, snap: arrangementSnap, division: snapTicks)
                    focusRegion(region.id, track: composition.active)
                    if !composition.current.setLoop(region.id, until: end, limit: composition.bars) {
                        errorMessage = loopLimitMessage
                    }
                }
                .onEnded { _ in resizingRegionFrom = nil; workspace.editing(false); checkpoint() })
            .accessibilityLabel("Region Loop")
            .accessibilityValue(region.loopPeriod == nil ? "Off" : beatPosition(region.endTick))
            .help("Drag to repeat the source · L toggles looping up to the next region")
    }

    private func regionEdge(_ region: MIDIRegion, view: ArrangementViewport, leading: Bool) -> some View {
        let fixed = leading ? region.endTick - 1 : region.startTick
        let step = view.step(at: fixed, snap: arrangementSnap, division: snapTicks)
        let minimum = view.meter.trimMinimum(in: region.ticks, leading: leading, step: step)
        let width = view.tickWidth(region.durationTicks)
        let original = leading ? region.startTick : region.durationTicks
        return Capsule()
            .fill(accent.opacity(regionSelected ? 1 : 0.65))
            .frame(width: min(3, width / 4), height: 22)
            .frame(width: min(14, width / 3), height: laneHeight - 16)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    workspace.editing(true)
                    let start = resizingRegionFrom ?? original
                    resizingRegionFrom = start
                    let edge = leading ? start : region.startTick + start
                    let delta = view.tickDelta(value.translation.width, from: edge, snap: arrangementSnap, division: snapTicks)
                    resizeRegion(region, value: start + delta, leading: leading, minimum: minimum)
                }
                .onEnded { _ in resizingRegionFrom = nil; workspace.editing(false); checkpoint() })
            .accessibilityLabel(leading ? "MIDI Region Start" : "MIDI Region Length")
            .accessibilityValue(leading ? beatPosition(original) : beatLength(original, from: region.startTick))
            .accessibilityAdjustableAction { direction in
                let edge = leading ? region.startTick : region.endTick
                let tick = max(0, direction == .increment ? edge : edge - 1)
                let localStep = view.step(at: tick, snap: arrangementSnap, division: snapTicks)
                let cell = view.meter.cell(at: tick, step: localStep)
                let target = direction == .increment ? cell.upperBound : cell.lowerBound
                resizeRegion(region, value: original + target - edge, leading: leading, minimum: minimum)
            }
            .help(leading ? "Drag to adjust the start without moving notes" : "Drag to adjust the end")
    }

    @ViewBuilder
    private func regionActions(_ region: MIDIRegion, track: Int) -> some View {
        if selectedRegions.count > 1,
           selectedRegions.contains(RegionKey(track: composition.tracks[track].id, region: region.id)),
           let group = regionGroup {
            muteCommand
            joinCommand
            Button("Toggle Region Loops") { toggleSelectedLoops() }
            Button("Duplicate Selected Regions") { editPhrase(.repeatNotes) }
                .disabled(!group.canPlace(in: composition, delta: group.ticks.count, rows: 0, copy: true))
            let ids = Set(selectedRegions.map(\.track))
            let colors = Set(composition.tracks.filter { ids.contains($0.id) }.map(\.trackColor))
            TrackColorMenu(title: "Color Selected Tracks", selected: colors.first ?? nil, mixed: colors.count > 1) { color in
                var song = composition
                for i in song.tracks.indices where ids.contains(song.tracks[i].id) { song.tracks[i].trackColor = color }
                composition = song
            }
            Button("Copy Selected Regions") { editPhrase(.copy) }
            Button("Cut Selected Regions") { editPhrase(.cut) }
            separationMenu(selectedRegions)
            transformMenu(.init(regions: selectedRegions))
            Button("Analyze Chords from Selected Regions") { analyzeChords(selectedRegions) }
            Button("Export Selected Regions as MIDI…") {
                if let excerpt = group.excerpt(in: composition) {
                    exportMIDI(excerpt, filename: "Resona MIDI Regions", endTick: group.ticks.count)
                }
            }
            .disabled(rendering || !group.hasMIDIContent)
            Divider()
            Button("Delete Selected Regions", role: .destructive, action: deleteSelected)
        } else {
            singleRegionActions(region, track: track)
        }
    }

    @ViewBuilder
    private func singleRegionActions(_ region: MIDIRegion, track: Int) -> some View {
        let part = composition.tracks[track]
        let destination = region.endTick..<(region.endTick + region.durationTicks)
        let isTarget = selectedRegions == [RegionKey(track: part.id, region: region.id)]
        if part.session != nil {
            Button("Edit in Session Player") {
                focusRegion(region.id, track: track)
                showsMixer = false
                editorPane = .session
            }.disabled(take != nil || rendering)
            Button("Convert to Independent MIDI") {
                composition.tracks[track].session = nil
                focusRegion(region.id, track: track)
                showsMixer = false
                editorPane = .roll
            }.disabled(take != nil || rendering)
            Divider()
        }
        Button((region.isMuted ? "Unmute Region" : "Mute Region") + (isTarget ? "    ⌃M" : "")) {
            focusRegion(region.id, track: track)
            muteSelection(!region.isMuted)
        }
        Button("Bounce Region in Place…") { bounceTrack(track, range: region.ticks) }
            .disabled(take != nil || rendering || region.isMuted)
        separationMenu([RegionKey(track: part.id, region: region.id)])
        transformMenu(.init(regions: [RegionKey(track: part.id, region: region.id)]))
        Button(region.loopPeriod == nil ? "Loop Region" : "Remove Loop") {
            focusRegion(region.id, track: track)
            toggleSelectedLoops()
        }
        if region.loopPeriod != nil {
            Button("Convert Loop to Editable Notes") {
                composition.tracks[track].makeLoopEditable(region.id)
                focusRegion(region.id, track: track)
            }
        }
        Divider()
        Button("Duplicate Region") {
            let id = composition.tracks[track].placeRegion(region.id, atTick: region.endTick, copy: true,
                                                           limit: composition.bars)
            focusRegion(id, track: track)
        }
        .disabled(!part.canPlaceTicks(destination, limit: composition.bars))
        if composition.tracks.count > 1 {
            Menu("Copy to Track") {
                ForEach(composition.tracks.indices, id: \.self) { destination in
                    if destination != track {
                        Button("\(destination + 1)  \(composition.tracks[destination].title)") {
                            if let id = composition.transfer(region, from: track, to: destination,
                                                             atTick: region.startTick, copy: true) {
                                focusRegion(id, track: destination)
                            }
                        }
                        .disabled(!composition.canTransfer(region, from: track, to: destination,
                                                           atTick: region.startTick, copy: true))
                    }
                }
            }
        }
        let playhead = transport.tick(bpm: composition.bpm)
        Button("Split at Playhead") {
            let id = composition.tracks[track].splitRegion(atTick: playhead)
            focusRegion(id, track: track)
        }
        .disabled(playhead <= region.startTick || playhead >= region.endTick)
        Button("Split in Half") {
            let id = composition.tracks[track].splitRegion(atTick: region.startTick + region.durationTicks / 2)
            focusRegion(id, track: track)
        }
        .disabled(region.durationTicks < 2)
        Button("Analyze Chords to Chord Track") {
            analyzeChords([RegionKey(track: part.id, region: region.id)])
        }.disabled(part.drums || !part.notes.contains { region.ticks.contains($0.startTick) })
        Button("Export Region as MIDI…") {
            let key = RegionKey(track: part.id, region: region.id)
            if let excerpt = MIDIRegionGroup(composition, selection: [key])?.excerpt(in: composition) {
                exportMIDI(excerpt, filename: "Resona MIDI Region", endTick: region.durationTicks)
            }
        }
        .disabled(rendering || region.isMuted || (!part.notes.contains { !$0.isMuted && region.ticks.contains($0.startTick) } &&
                                !part.controls.contains { region.ticks.contains($0.tick) }))
        Divider()
        Button("Delete Region", role: .destructive) {
            composition.tracks[track].removeRegion(region.id)
            activate(track)
        }
    }

    private func resizeRegion(_ region: MIDIRegion, value: Int, leading: Bool, minimum: Int) {
        focusRegion(region.id, track: composition.active)
        if leading {
            let latest = region.endTick - minimum
            composition.current.resizeRegionStart(region.id, to: min(latest, value))
        } else if !composition.current.resizeRegion(region.id, durationTicks: max(minimum, value),
                                                    limit: composition.bars) {
            errorMessage = loopLimitMessage
        }
    }

    private func drawArrangementGrid(in context: inout GraphicsContext, size: CGSize,
                                     view: ArrangementViewport, ruler: Bool) {
        let interval = view.labelInterval
        let splitRuler = ruler && !showsSignatures && !composition.keyChanges.isEmpty
        let labelY = splitRuler ? 8.0 : 11.0
        var nextLabel = -Double.infinity
        for bar in view.visible {
            let ticks = view.meter.range(ofBar: bar)
            let local = view.meter.at(ticks.lowerBound)
            let x = view.xForTick(ticks.lowerBound)
            let labeled = bar.isMultiple(of: interval)
            if labeled || view.tickWidth(ticks.count) > 5 {
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                             with: .color(.white.opacity(labeled ? 0.16 : 0.06)))
            }
            if ruler && labeled && x >= nextLabel {
                nextLabel = x + 34
                context.draw(Text("\(bar + 1)").font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white.opacity(0.8)),
                             at: CGPoint(x: x + 5, y: labelY), anchor: .leading)
            }
            let step = view.step(at: ticks.lowerBound, snap: arrangementSnap, division: snapTicks)
            if step < local.beatTicks && view.tickWidth(step) >= 6 {
                for tick in stride(from: step, to: ticks.count, by: step)
                where !tick.isMultiple(of: local.beatTicks) {
                    let y = ruler ? size.height - 4 : 0
                    let line = CGRect(x: x + view.tickWidth(tick), y: y, width: 1, height: size.height - y)
                    context.fill(Path(line), with: .color(.white.opacity(ruler ? 0.24 : 0.04)))
                }
            }
            let beatWidth = view.tickWidth(local.beatTicks)
            if beatWidth >= 12 {
                for beat in 1..<local.numerator where beat * local.beatTicks < ticks.count {
                    let bx = x + Double(beat) * beatWidth
                    let y = ruler ? size.height - 7 : 0
                    context.fill(Path(CGRect(x: bx, y: y, width: 1, height: size.height - y)),
                                 with: .color(.white.opacity(ruler ? 0.4 : 0.065)))
                    let room = view.tickWidth(ticks.count - beat * local.beatTicks)
                    let labelWidth = bar < 99 && beat < 9 ? 32.0 : 46.0
                    if ruler && beatWidth >= labelWidth && room >= labelWidth && bx >= nextLabel {
                        nextLabel = bx + labelWidth
                        context.draw(Text("\(bar + 1).\(beat + 1)").font(.system(size: 9, design: .monospaced))
                            .foregroundColor(.white.opacity(0.52)),
                                     at: CGPoint(x: bx + 3, y: labelY), anchor: .leading)
                    }
                }
            }
        }
        if splitRuler {
            var lastLabel = -Double.infinity
            for change in composition.keyChanges {
                let x = view.xForTick(change.tick)
                guard x >= 0 && x < size.width else { continue }
                context.fill(Path(CGRect(x: x, y: 15, width: 2, height: size.height - 15)), with: .color(accent))
                guard x >= lastLabel + 30 else { continue }
                context.draw(Text(change.key.shortName).font(.system(size: 10, weight: .semibold))
                    .foregroundColor(accent), at: CGPoint(x: x + 5, y: 22), anchor: .leading)
                lastLabel = x
            }
        }
    }

    private func drawArrangement(in context: inout GraphicsContext, size: CGSize, view: ArrangementViewport,
                                 part: MIDITrack, active: Bool) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(active ? 0.05 : 0.025)))
        context.fill(Path(CGRect(x: 0, y: laneHeight - 1, width: size.width, height: 1)),
                     with: .color(.white.opacity(0.08)))
        let soloTargets = regionSolo.targets(in: composition, selection: selectedRegions)
        for block in part.regions where view.visible.overlaps(block.range(in: view.meter)) {
            let width = view.tickWidth(block.durationTicks)
            let rect = CGRect(x: view.xForTick(block.startTick) + 1, y: 8,
                              width: max(1, width - 2), height: laneHeight - 16)
            let path = Path(roundedRect: rect, cornerRadius: 5)
            let focused = selectedRegions.contains(RegionKey(track: part.id, region: block.id))
            let index = composition.tracks.firstIndex { $0.id == part.id } ?? 0
            let defaultColor: Color? = part.session == nil ? nil : TrackColor.gold.color
            let trackColor = part.trackColor?.color ?? defaultColor ?? (layered ? rollColor(index) : Color(red: 0.28, green: 0.83, blue: 0.47))
            let soloed = soloTargets.contains(RegionKey(track: part.id, region: block.id))
            let trackMuted = part.muted || (regionSolo.mode == .off ? composition.soloing && !part.solo : !soloed)
            let color = block.isMuted || trackMuted ? Color.gray : trackColor
            context.fill(path, with: .color(color.opacity(focused ? 0.57 : 0.33)))
            context.stroke(path, with: .color(soloed ? .yellow : focused ? .white : color.opacity(0.75)),
                           lineWidth: soloed ? 2 : 1)
            if let period = block.loopPeriod {
                let start = view.xForTick(block.sourceEnd)
                let tail = CGRect(x: start, y: rect.minY, width: max(0, rect.maxX - start), height: rect.height)
                context.fill(Path(tail), with: .color(.black.opacity(0.23)))
                let spacing = view.tickWidth(period)
                let skip = max(1, Int(ceil(4 / spacing)))
                let first = max(0, Int(floor(-start / spacing)))
                var x = start + Double(first) * spacing
                while x < min(size.width, rect.maxX) {
                    let line = Path(CGRect(x: x, y: rect.minY, width: 1, height: rect.height))
                    context.fill(line, with: .color(.white.opacity(0.4)))
                    var notch = Path()
                    notch.move(to: CGPoint(x: x - 4, y: rect.minY))
                    notch.addLine(to: CGPoint(x: x, y: rect.minY + 5))
                    notch.addLine(to: CGPoint(x: x + 4, y: rect.minY))
                    context.fill(notch, with: .color(.white.opacity(0.75)))
                    x += spacing * Double(skip)
                }
            }
            let left = max(0, rect.minX)
            let visibleWidth = min(size.width, rect.maxX) - left
            if visibleWidth > 48 && laneHeight >= 54 {
                let label = Text((block.isMuted ? "• " : "") + part.title).font(.system(size: 10, weight: .semibold))
                let ink: Color = block.isMuted ? .white.opacity(0.64) : (trackMuted ? trackColor : .white)
                context.draw(label.foregroundColor(ink), in: CGRect(x: left + 6, y: rect.minY + 3,
                                                                      width: visibleWidth - 18, height: 13))
            }
        }
        for section in part.performance?.sections ?? [] {
            let start = max(0, view.xForTick(section.ticks.lowerBound))
            let end = min(size.width, view.xForTick(section.ticks.upperBound))
            guard start < end else { continue }
            let band = CGRect(x: start, y: laneHeight - 12, width: end - start, height: 4)
            context.fill(Path(band), with: .color(.purple))
            context.fill(Path(CGRect(x: start, y: 8, width: 1, height: laneHeight - 16)),
                         with: .color(.purple.opacity(0.9)))
        }
        let low = part.notes.map(\.pitch).min() ?? 0
        let spread = max(12, (part.notes.map(\.pitch).max() ?? 0) - low)
        for note in part.notes {
            let x = view.xForTick(note.startTick)
            let width = view.tickWidth(note.durationTicks)
            guard x < size.width, x + width > 0 else { continue }
            let y = laneHeight - 15 - Double(note.pitch - low) / Double(spread) * (laneHeight - (laneHeight < 54 ? 26 : 44))
            context.fill(Path(CGRect(x: x, y: y, width: max(1, width), height: 2)),
                         with: .color(.white.opacity(part.isSilenced(note) ? 0.28 : 0.85)))
        }
    }

    private func drawArrangementOverlay(in context: inout GraphicsContext, size: CGSize,
                                        view: ArrangementViewport, active: Bool, ruler: Bool) {
        if active, let range = selectedTime {
            let x = view.xForTick(range.lowerBound)
            let width = view.tickWidth(range.count)
            let selection = Path(CGRect(x: x, y: 0, width: width, height: size.height))
            context.fill(selection, with: .color(accent.opacity(0.14)))
            context.stroke(selection, with: .color(accent.opacity(0.75)))
        }
        if let cycle {
            let x = view.xForTick(cycle.lowerBound)
            let width = view.tickWidth(cycle.count)
            context.fill(Path(CGRect(x: x, y: 0, width: width, height: ruler ? size.height : 3)),
                         with: .color(.yellow.opacity(0.35)))
        }
        if ruler {
            drawPlayhead(in: &context, x: view.xForTick(transport.tick(bpm: composition.bpm)), height: size.height, ruler: size.height)
        }
    }

    private func drawPlayhead(in context: inout GraphicsContext, x: Double, height: Double, ruler: Double) {
        let color = take == nil ? Color.white : .red
        context.fill(Path(CGRect(x: x, y: 0, width: 1, height: height)), with: .color(color))
        guard ruler > 0 else { return }
        var marker = Path()
        marker.move(to: CGPoint(x: x - 5, y: 0))
        marker.addLine(to: CGPoint(x: x + 5, y: 0))
        marker.addLine(to: CGPoint(x: x + 5, y: 8))
        marker.addLine(to: CGPoint(x: x, y: 13))
        marker.addLine(to: CGPoint(x: x - 5, y: 8))
        marker.closeSubpath()
        context.fill(marker, with: .color(color))
    }

    private var inspector: some View {
        ScrollView {
            inspectorFields
        }
        .frame(width: 184)
        .background(panel)
        .overlay(alignment: .trailing) { Rectangle().fill(.white.opacity(0.13)).frame(width: 1) }
    }

    private var inspectorFields: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("INSPECTOR")
                .font(.caption2.bold())
                .tracking(1.5)
                .foregroundStyle(.secondary)
            Text(inspectorTitle)
                .font(.headline)
            if regionSelected || !selectedNotes.isEmpty || selectedTime != nil {
                Toggle("Mute", isOn: Binding(get: { selectionMuted }, set: muteSelection))
                    .disabled(!canMute)
                    .accessibilityLabel(regionSelected ? "Mute Regions" : "Mute Notes")
                    .help("Mute or unmute selection (⌃M)")
            }
            if showsVelocity {
                Picker("MIDI Parameter", selection: $laneParameter) {
                    ForEach(MIDILaneParameter.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }.labelsHidden()
            }
            Divider()
            if composition.current.accompaniment == nil {
                quantizeInspector
                Divider()
            }
            Stepper("Bars  \(composition.bars)", value: $workspace.composition.bars, in: minimumBars...1024)
            LabeledContent("Time signature") { meterMenu }
            instrumentMenu(composition.active)
            if let map = composition.current.playingMap {
                let scope = selectedTime.map { "Section  \(beatPosition($0.lowerBound)) – \(beatPosition($0.upperBound))" }
                PerformanceInspector(map: map, selection: selectedTime, scope: scope ?? "Track Defaults") { next in
                    guard next != map else { return }
                    var track = composition.current
                    if track.name == map.base.pattern.rawValue { track.name = next.base.pattern.rawValue }
                    track.perform(next, over: composition.chords)
                    composition.current = track
                    selectedNotes = []
                } editing: { started in
                    editingVelocity = started
                    workspace.editing(started)
                    if !started { checkpoint() }
                } unlink: {
                    composition.current.accompaniment = nil
                }
                .disabled(take != nil || rendering)
                quantizeInspector
            }
            Slider(value: $workspace.composition.current.pan, in: -1...1) { Text("Pan") } onEditingChanged: { workspace.editing($0) }
            Button("Center Pan") { composition.current.pan = 0 }.controlSize(.small)
            if regionSelected, let region = focusedRegion {
                Toggle("Loop", isOn: Binding(get: { region.loopPeriod != nil }, set: { _ in
                    toggleSelectedLoops()
                }))
                .help("Loop selected regions (L)")
                if region.loopPeriod != nil {
                    LabeledContent("Source", value: beatLength(region.sourceLength, from: region.startTick))
                    LabeledContent("Total", value: beatLength(region.durationTicks, from: region.startTick))
                }
            }
            if selectedNotes.count > 1 {
                Divider()
                groupVelocity
            }
            if let index = selectedIndex {
                Divider()
                LabeledContent("Pitch", value: MIDINote.name(composition.notes[index].pitch))
                LabeledContent("Position", value: beatPosition(composition.notes[index].startTick))
                LabeledContent("Length", value: beatLength(composition.notes[index].durationTicks, from: composition.notes[index].startTick))
                VStack(alignment: .leading) {
                    Text("Velocity  \(composition.notes[index].velocity)")
                    Slider(value: Binding(
                        get: { Double(selectedIndex.map { composition.notes[$0].velocity } ?? 96) },
                        set: { if let selectedIndex { composition.notes[selectedIndex].velocity = Int($0) } }), in: 1...127, onEditingChanged: workspace.editing)
                        .tint(accent)
                }
                let root = composition.notes[index]
                Menu("Build Chord") {
                    ForEach(ChordQuality.allCases, id: \.self) { quality in
                        Button("\(MIDINote.name(root.pitch))  \(quality.rawValue)") {
                            selectedNotes = composition.buildChord(from: root, quality: quality)
                            previewSelection()
                        }
                        .disabled(root.pitch + (quality.intervals.last ?? 0) > 127)
                    }
                }
                Button("Delete Note", action: deleteSelected)
                    .disabled(rendering)
            } else if let chord = selectionChords.first {
                Divider()
                LabeledContent("Chord", value: chord.name).foregroundStyle(accent)
                let alternatives = selectionChords.dropFirst().map(\.name)
                if !alternatives.isEmpty {
                    Text("Also  " + alternatives.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Invert ↓") { invertSelection(up: false) }.help("Move the top voice below the chord")
                    Button("Invert ↑") { invertSelection(up: true) }.help("Move the bass above the chord")
                }.controlSize(.small)
            } else if selectedNotes.isEmpty {
                Text("Select a note to edit its velocity.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var groupVelocity: some View {
        if let current = MIDIVelocityEdit(composition, scope: rollScope, selection: selectedNotes) {
            let range = current.range
            let summary = range.lowerBound == range.upperBound ? String(range.lowerBound) : "\(range.lowerBound)–\(range.upperBound)"
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Velocity", value: summary).monospacedDigit()
                Slider(value: Binding(
                    get: { Double(current.anchor.velocity) },
                    set: { value in
                        let original = velocitySlider ?? current
                        original.adjust(&composition, to: Int(value.rounded()), equal: false)
                    }), in: 1...127, step: 1) { started in
                        velocitySlider = started ? current : nil
                        editVelocity(started)
                    }
                    .tint(accent)
                    .accessibilityLabel("Selected Note Velocity")
                    .help("Adjust selected notes together while preserving their differences")
                Button("Set Equal Velocity") {
                    current.adjust(&composition, to: current.anchor.velocity, equal: true)
                }
                .disabled(range.lowerBound == range.upperBound)
                .controlSize(.small)
                .help("Set all selected notes to \(current.anchor.velocity)")
            }
        }
    }

    private var inspectorTitle: String {
        if selectedRegions.count > 1 { return "\(selectedRegions.count) Regions Selected" }
        if selectedNotes.count > 1 { return "\(selectedNotes.count) Notes Selected" }
        return selectedIndex == nil ? "MIDI Region" : "Selected Note"
    }

    private func rollColor(_ index: Int) -> Color {
        if composition.tracks.indices.contains(index), let tag = composition.tracks[index].trackColor { return tag.color }
        let palette = [accent, Color.green, .purple, .pink, .yellow, .indigo, .mint]
        return palette[index % palette.count]
    }

    private func changeScope(_ scope: RollScope, track: Int, remember: Bool = false) {
        let old = rollScope
        activate(track)
        rollScope = scope
        if remember { previousScope = old }
        if case .regions(let regions) = scope {
            focusedRegionID = composition.current.regions.first {
                regions.contains(RegionKey(track: composition.current.id, region: $0.id))
            }?.id
        }
    }

    private var layerMenu: some View {
        Menu {
            if let previousScope {
                Button("Back to Multiple Regions") { changeScope(previousScope, track: composition.active) }
                Divider()
            }
            if layered, previousScope == nil, let id = focusedRegionID {
                Button("Show Only This Region") { isolateRollRegion(id) }
            }
            Button("Current Track") { changeScope(.track, track: composition.active) }
            Button("All MIDI Tracks") { changeScope(.project, track: composition.active) }
            if case .regions(let keys) = rollScope, keys.count > 1 {
                Button("Selected Regions (\(keys.count))") { changeScope(.regions(keys), track: composition.active) }
            }
            Divider()
            ForEach(composition.tracks.indices, id: \.self) { index in
                Button {
                    let visible = rollLayers.contains { $0.index == index }
                    changeScope(visible ? rollScope : .project, track: index)
                } label: {
                    Label("\(index + 1)  \(composition.tracks[index].title)",
                          systemImage: index == composition.active ? "checkmark.circle.fill" : "circle")
                }
            }
        } label: {
            Image(systemName: "square.3.layers.3d").foregroundStyle(layered ? rollColor(composition.active) : .secondary)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Piano Roll Layers")
        .accessibilityValue("\(rollLayers.count) \(rollLayers.count == 1 ? "track" : "tracks") · \(composition.current.title)")
        .help("Show multiple MIDI tracks · In Select mode, double-click a note to isolate its region or the grid to return")
    }

    private var editorBar: some View {
        HStack(spacing: 10) {
            if let chord = selectionChords.first {
                Text(chord.name).foregroundStyle(accent).font(.headline)
                    .lineLimit(1).accessibilityLabel("Selected Chord").accessibilityValue(chord.name)
            } else {
                Text("PIANO ROLL").font(.caption.bold()).tracking(1)
            }
            Menu("Edit") { phraseMenu }.fixedSize()
            layerMenu
            Picker("Piano Roll Tool", selection: $editorTool) {
                Image(systemName: "pencil").accessibilityLabel("Draw Notes").tag(EditorTool.draw)
                Image(systemName: brushPattern == nil ? "paintbrush" : "paintbrush.fill")
                    .accessibilityLabel("Brush Tool").tag(EditorTool.brush)
                Image(systemName: "rectangle.dashed").accessibilityLabel("Select Notes").tag(EditorTool.select)
                Image(systemName: "dial.low").accessibilityLabel("Velocity Tool").tag(EditorTool.velocity)
                Image(systemName: "speaker.slash").accessibilityLabel("Mute Tool").tag(EditorTool.mute)
                Image(systemName: "eraser").accessibilityLabel("Eraser Tool").tag(EditorTool.eraser)
                Image(systemName: "scissors").accessibilityLabel("Scissors Tool").tag(EditorTool.scissors)
                Image(systemName: "link").accessibilityLabel("Glue Tool").tag(EditorTool.glue)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Draw · Brush · Select · Velocity (⌃⌘ drag) · Mute · Eraser · Scissors · Glue")
            Button {
                audition.toggle()
                if !audition { preview.close() }
            } label: {
                Image(systemName: audition ? "speaker.wave.2.fill" : "speaker.slash")
                    .foregroundStyle(audition ? accent : .secondary)
            }
            .accessibilityLabel("Audition Notes")
            .accessibilityValue(audition ? "On" : "Off")
            .help("Hear notes when adding, selecting or moving them")
            Button {
                showsVelocity.toggle()
            } label: {
                Image(systemName: "chart.bar.fill")
                    .foregroundStyle(showsVelocity ? accent : .secondary)
            }
            .accessibilityLabel("Automation and MIDI Lane")
            .accessibilityValue(showsVelocity ? "On" : "Off")
            .keyboardShortcut("v", modifiers: [.command, .option])
            .help("Velocity, pitch bend and MIDI controllers (⌥⌘V)")
            .contextMenu {
                ForEach(MIDILaneParameter.allCases, id: \.self) { item in
                    Button(item.rawValue) {
                        laneParameter = item
                        showsVelocity = true
                    }
                }
            }
            Spacer(minLength: 0)
            Button("Quantize", action: quantizeSelected)
                .disabled(!canQuantize)
                .help("Apply the inspector’s timing grid, strength and swing")
            Text("Snap")
                .foregroundStyle(.secondary)
            Picker("Snap", selection: $snapTicks) {
                NoteDivisions()
            }
            .labelsHidden()
            .frame(width: 67)
            zoomSlider("Time Zoom", icon: "arrow.left.and.right", value: $beatWidth, range: 24...80)
            zoomSlider("Pitch Zoom", icon: "arrow.up.and.down", value: $rowHeight, range: 12...28)
        }
        .font(.caption)
        .controlSize(.small)
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(panel.opacity(0.75))
    }

    private func zoomSlider(_ label: String, icon: String, value: Binding<Double>,
                            range: ClosedRange<Double>) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).foregroundStyle(.secondary)
            Slider(value: value, in: range) { Text(label) }
                .labelsHidden()
                .frame(width: 56)
                .tint(accent)
        }
        .help(label)
    }

    private var canQuantize: Bool {
        take == nil && !rendering && noteStroke == nil && brush == nil && drag == nil && audioSelection == nil && chordSelection == nil &&
            (!selectedNotes.isEmpty || selectedTime != nil || regionSelected)
    }

    private var pitchedSelection: Bool {
        if layered && !selectedNotes.isEmpty {
            return rollLayers.contains { !composition.tracks[$0.index].drums && $0.notes.contains { selectedNotes.contains($0.id) } }
        }
        if !regionSelected { return !composition.current.drums }
        return composition.tracks.contains { part in
            !part.drums && selectedRegions.contains { $0.track == part.id }
        }
    }

    private var quantizeInspector: some View {
        QuantizeInspector(settings: $quantization, snap: snapTicks, canEdit: canQuantize,
                          pitched: pitchedSelection, apply: applyCorrection)
    }

    private func applyCorrection(_ correction: NoteCorrection) {
        guard canQuantize else { return }
        let selection = QuantizeSelection(notes: selectedNotes, time: selectedTime, regions: selectedRegions)
        let changed = composition.correct(correction, selection: selection, across: layered)
        if case .pitch = correction, changed > 0, !transport.isPlaying, selectedNotes.count == 1 {
            previewSelection()
        }
    }

    @ViewBuilder
    private var grooveMenu: some View {
        Menu("Groove") {
            ForEach([240, 120], id: \.self) { step in
                Button("Capture Selection at 1/\(1920 / step)") {
                    let selection = QuantizeSelection(notes: selectedNotes, time: selectedTime, regions: selectedRegions)
                    guard let groove = MIDIGroove(song: composition, selection: selection, step: step),
                          let data = try? JSONEncoder().encode(groove) else {
                        errorMessage = "Select unmuted source notes to capture a groove."
                        return
                    }
                    grooveData = data
                }
            }
            if let groove = MIDIGroove.read(grooveData) {
                Divider()
                Text("1/\(1920 / groove.step) · Positions per bar  \(groove.pulses.count)")
                ForEach([50, 75, 100], id: \.self) { strength in
                    Button("Apply Timing \(strength)%") { applyCorrection(.groove(groove, strength, false)) }
                }
                Button("Apply Timing and Velocity") { applyCorrection(.groove(groove, 100, true)) }
                Button("Clear Groove") { grooveData = Data() }
            }
        }.disabled(!canQuantize)
    }

    private func quantizeSelected() {
        applyCorrection(.time(quantization.timing(snap: snapTicks)))
    }

    private var scaleGuide: Bool {
        !composition.current.drums && quantization.guide
    }

    private var centerPitch: Int {
        let pitches = rollEvents.filter { selectedNotes.isEmpty || selectedNotes.contains($0.id) }.map(\.pitch)
        if let low = pitches.min(), let high = pitches.max() { return (low + high) / 2 }
        if composition.current.drums { return 42 }
        return (32...39).contains(composition.current.program) ? 40 : 60
    }

    private var pianoRoll: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Button {
                        proxy.scrollTo(centerPitch, anchor: .center)
                    } label: {
                        Image(systemName: "scope").frame(width: 52, height: Self.rulerHeight)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Center Pitch")
                    .help("Center on selected notes or the current instrument")
                    timeRuler
                }
                .frame(height: Self.rulerHeight)
                .background(panel)
                pitchGrid
            }
            .onAppear { proxy.scrollTo(centerPitch, anchor: .center) }
            .onChange(of: rollScope) { _, _ in proxy.scrollTo(centerPitch, anchor: .center) }
            .onChange(of: composition.current.id) { _, _ in if !layered { proxy.scrollTo(centerPitch, anchor: .center) } }
            .onChange(of: composition.current.instrument) { _, _ in if !layered { proxy.scrollTo(centerPitch, anchor: .center) } }
            .onChange(of: rowHeight) { _, _ in proxy.scrollTo(centerPitch, anchor: .center) }
        }
    }

    private var timeRuler: some View {
        Canvas { context, size in
            let grid = rollGrid
            var previousLabel = -Double.infinity
            for beat in grid.visibleBeats(scrollX: scrollX, width: size.width) {
                let x = grid.x(at: beat) - scrollX
                let isBar = grid.isBar(beat)
                let tick = CGRect(x: x, y: isBar ? 0 : 20, width: 1, height: size.height)
                context.fill(Path(tick), with: .color(.white.opacity(isBar ? 0.35 : 0.2)))
                if isBar && beat < grid.beatCount && x - previousLabel >= 34 {
                    let bar = grid.bar(at: beat)
                    previousLabel = x
                    let label = Text("\(bar + 1)").font(.system(size: 10, design: .monospaced))
                    context.draw(label.foregroundColor(.white.opacity(0.85)),
                                 at: CGPoint(x: x + 7, y: 13), anchor: .leading)
                }
            }
            let active = CGRect(x: xPosition(for: regionTicks.lowerBound) - scrollX, y: size.height - 2,
                                width: xPosition(for: regionTicks.count), height: 2)
            context.fill(Path(active), with: .color(accent))
            if let range = cycle ?? selectedTime {
                let band = CGRect(x: xPosition(for: range.lowerBound) - scrollX, y: 0,
                                  width: xPosition(for: range.count), height: size.height)
                context.fill(Path(band), with: .color((cycle == nil ? accent : .yellow).opacity(0.35)))
            }
            drawPlayhead(in: &context, x: playheadFraction * gridWidth - scrollX,
                         height: size.height, ruler: size.height)
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard abs(value.translation.width) >= 3 else { return }
                selectRegionTime(from: value.startLocation.x + scrollX, to: value.location.x + scrollX)
            }
            .onEnded { value in
                let end = value.location.x + scrollX
                if abs(value.translation.width) < 3 {
                    let tick = Int(max(0, end) / xPosition(for: 1))
                    seek(to: composition.meter.cell(at: min(tick, composition.endTick - 1), step: snapTicks).lowerBound)
                } else {
                    selectRegionTime(from: value.startLocation.x + scrollX, to: end)
                }
            })
        .contextMenu { noteExportMenu }
        .accessibilityLabel("Piano Roll Ruler")
        .help("Click to seek · Drag to select time · Right-click to export")
    }

    private var pitchGrid: some View {
        ScrollView(.vertical) {
            HStack(alignment: .top, spacing: 0) {
                pitchLabels
                ScrollViewReader { timeline in
                ScrollView(.horizontal) {
                    Canvas { context, _ in drawGrid(in: &context) }
                        .frame(width: gridWidth, height: gridHeight)
                        .overlay(alignment: .leading) {
                            if let tick = rollDestination {
                                HStack(spacing: 0) {
                                    Color.clear.frame(width: xPosition(for: tick))
                                    Color.clear.frame(width: 1).id(tick)
                                }.allowsHitTesting(false)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { geometry in
                            -geometry.frame(in: .named("pianoRollTime")).minX
                        } action: { offset in scrollX = offset }
                        .contentShape(Rectangle())
                        .gesture(noteGesture)
                        .onDisappear { cutPreview = nil; finishBrush(); finishNoteStroke() }
                        .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                            guard layered, editorTool == .select else { return }
                            if let note = note(at: tap.location), previousScope == nil,
                               let block = composition.current.regions.first(where: { $0.ticks.contains(note.startTick) }) {
                                isolateRollRegion(block.id)
                            } else if let previousScope, note(at: tap.location) == nil {
                                changeScope(previousScope, track: composition.active)
                            }
                        })
                        .contextMenu { noteExportMenu }
                        .overlay {
                            if rollEvents.isEmpty {
                                Text("Click the grid to add your first note")
                                    .font(.callout)
                                    .foregroundStyle(.white.opacity(0.5))
                                    .allowsHitTesting(false)
                            }
                        }
                }
                .coordinateSpace(name: "pianoRollTime")
                .onChange(of: rollDestination, initial: true) { _, target in
                    guard let target else { return }
                    timeline.scrollTo(target, anchor: .center)
                    rollDestination = nil
                }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.105, green: 0.11, blue: 0.12))
    }

    @ViewBuilder
    private var noteExportMenu: some View {
        phraseMenu
        Divider()
        timeActions(composition.active, includeSharedCommands: false)
        Button("Export Selected Notes as MIDI…", action: exportSelectedNotes)
            .disabled(!canExportNotes || rendering)
    }

    private var brushHelp: String {
        if let brushPattern {
            return "Brush · \(brushPattern.count) steps · ⇧ locks pitch · Edit to reset pattern"
        }
        return "Brush · Drag to repeat · ⇧ locks pitch · Right-click to define a pattern"
    }

    private var toolHelp: String {
        switch editorTool {
        case .brush: brushHelp
        case .mute: "Click or drag to mute or unmute · ⌃M toggles the selection"
        case .eraser: "Drag to erase · Click a selected note to erase the selection"
        case .scissors: "Drag to split · ⌥ divide repeatedly · ⌃ bypass snap"
        case .glue: "Click to join the next note of the same pitch · Click a selection to join each voice"
        case .velocity: "Drag vertically to adjust velocity · ⌥⇧ drag for equal velocity"
        case .select: "Drag to select · ⇧ click to toggle · ⌥ drag to copy · Drag edges to resize"
        case .draw: "Click to add · Drag the ruler to select time"
        }
    }

    private var statusBar: some View {
        HStack {
            Text(toolHelp)
                .lineLimit(1)
            Spacer()
            if rendering { ProgressView().controlSize(.small); Text("Rendering WAV…") }
            if regionSolo.mode != .off {
                let count = regionSolo.targets(in: composition, selection: selectedRegions).count
                Text(count == 0 ? "Solo · Select regions" : regionSolo.mode == .locked ? "Solo locked · \(count)" : "Solo · \(count)")
                    .foregroundStyle(.yellow)
            }
            Text(selectionSummary)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(panel)
    }

    private var selectionSummary: String {
        if let edit = velocityDrag, let value = composition.notes.first(where: { $0.id == edit.anchor.id })?.velocity {
            return "Velocity  \(value)"
        }
        if let drag, drag.edge != nil, let note = composition.notes.first(where: { $0.id == drag.anchor }) {
            return "\(note.durationTicks) ticks · ⇧ Align · ⌥⇧ Equal length"
        }
        if let take { return "Recording · \(take.notes.count) notes · \(take.controls.count) controller events" }
        if let ticks = selectedTime {
            if selectionMuted { return "\(muteSummary.count) muted in range" }
            let grid = composition.meter
            let first = grid.bar(at: ticks.lowerBound) + 1
            let last = grid.bar(at: ticks.upperBound)
            if ticks.lowerBound == grid.tick(atBar: first - 1), ticks.upperBound == grid.tick(atBar: last) {
                return first == last ? "Bar \(first) selected" : "Bars \(first)–\(last) selected"
            }
            return "\(beatPosition(ticks.lowerBound)) · \(beatLength(ticks.count, from: ticks.lowerBound)) selected"
        }
        if selectionMuted {
            let count = muteSummary.count
            let name = regionSelected ? (count == 1 ? "region" : "regions") : (count == 1 ? "note" : "notes")
            return "\(count) \(name) muted"
        }
        if layered && !selectedNotes.isEmpty {
            let count = rollLayers.reduce(0) { total, layer in
                let ticks = layer.notes.filter { selectedNotes.contains($0.id) }.map(\.startTick).sorted()
                var cursor = 0
                return total + layer.blocks.filter { block in
                    while cursor < ticks.count && ticks[cursor] < block.startTick { cursor += 1 }
                    return cursor < ticks.count && block.ticks.contains(ticks[cursor])
                }.count
            }
            return "\(selectedNotes.count) \(selectedNotes.count == 1 ? "note" : "notes") · \(count) \(count == 1 ? "region" : "regions")"
        }
        if !selectedNotes.isEmpty { return "\(selectedNotes.count) selected" }
        if layered && !regionSelected {
            let layers = rollLayers
            let count = layers.reduce(0) { $0 + $1.notes.count }
            return "\(count) \(count == 1 ? "note" : "notes") · \(layers.count) \(layers.count == 1 ? "track" : "tracks") · \(composition.current.title)"
        }
        if selectedRegions.count > 1 { return "\(selectedRegions.count) regions selected" }
        if regionSelected, let region = focusedRegion {
            return "MIDI Region · \(beatPosition(region.startTick)) · \(beatLength(region.durationTicks, from: region.startTick))"
        }
        return composition.notes.count == 1 ? "1 note" : "\(composition.notes.count) notes"
    }

    private func beatPosition(_ tick: Int) -> String {
        composition.meter.position(tick)
    }

    private func beatLength(_ ticks: Int, from start: Int) -> String {
        let meter = composition.meter
        func position(_ tick: Int) -> Double {
            let beat = meter.beat(at: tick)
            let left = meter.tick(atBeat: beat)
            return Double(beat) + Double(tick - left) / Double(meter.tick(atBeat: beat + 1) - left)
        }
        return String(format: "%.2f beats", position(start + ticks) - position(start))
    }

    private func previewSelection() {
        guard audition else { return }
        let notes = composition.notes.filter { selectedNotes.contains($0.id) && !composition.current.isSilenced($0) }
        guard !notes.isEmpty else { preview.stop(); return }
        do { try preview.play(notes, on: composition.current, mix: monitorState.previewMix) }
        catch { errorMessage = error.localizedDescription }
    }

    private func previewKey(_ pitch: Int, held: Bool) {
        let note = MIDINote(pitch: pitch, startTick: 0)
        do { try preview.play([note], on: composition.current, mix: monitorState.previewMix, held: held) }
        catch { errorMessage = error.localizedDescription }
    }

    private struct PitchDrag {
        let start: Int
        let initial: Set<UUID>
        let rows: [Int: [MIDINote]]
        var last: Int?
    }

    private func selectPitch(_ pitch: Int, extending: Bool) {
        var gesture = pitchDrag ?? PitchDrag(start: pitch, initial: extending ? selectedNotes : [],
            rows: Dictionary(grouping: scopedNotes, by: \.pitch))
        guard gesture.last != pitch else { return }
        gesture.last = pitch
        pitchDrag = gesture
        let range = min(gesture.start, pitch)...max(gesture.start, pitch)
        let ids = range.flatMap { gesture.rows[$0] ?? [] }.map(\.id)
        setNoteSelection(gesture.initial.symmetricDifference(ids))
    }

    private var pitchLabels: some View {
        let selected = Set(rollEvents.lazy.filter { selectedNotes.contains($0.id) }.map(\.pitch))
        return VStack(spacing: 0) {
            ForEach((lowestPitch...highestPitch).reversed(), id: \.self) { pitch in
                ZStack(alignment: .trailing) {
                    Rectangle().fill(Color(red: 0.86, green: 0.87, blue: 0.88))
                    if [1, 3, 6, 8, 10].contains(pitch % 12) {
                        Rectangle().fill(Color(red: 0.12, green: 0.13, blue: 0.14))
                            .frame(width: 29)
                    }
                    if scaleGuide && pitch % 12 == quantization.pitches.root {
                        Circle().fill(accent).frame(width: 6, height: 6).padding(.trailing, 40)
                    }
                    if selected.contains(pitch) {
                        Rectangle().fill(Color.orange.opacity(0.72))
                    }
                    if preview.pitches.contains(pitch) || inputNotes.velocities[pitch] != nil {
                        Rectangle().fill(accent)
                    }
                    if pitch % 12 == 0 || preview.pitches.contains(pitch) {
                        Text(MIDINote.name(pitch))
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.black)
                            .padding(.trailing, 3)
                    }
                }
                .frame(width: 52, height: rowHeight)
                .accessibilityElement(children: .ignore)
                .id(pitch)
                .accessibilityLabel("Play \(MIDINote.name(pitch))")
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(selected.contains(pitch) ? "Selected" : "")
                .accessibilityAction {
                    selectPitch(pitch, extending: false)
                    pitchDrag = nil
                    previewKey(pitch, held: false)
                }
                .overlay(alignment: .bottom) {
                    Rectangle().fill(.black.opacity(0.15)).frame(height: 1)
                }
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                let row = Int(floor(value.location.y / rowHeight))
                guard (0...(highestPitch - lowestPitch)).contains(row) else { preview.stop(); return }
                let pitch = highestPitch - row
                selectPitch(pitch, extending: (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.shift))
                if !preview.pitches.contains(pitch) { previewKey(pitch, held: true) }
            }
            .onEnded { _ in pitchDrag = nil; preview.stop() })
        .help("Click to select a pitch · Drag for a range · Shift-click to toggle")
    }

    private func drawGrid(in context: inout GraphicsContext) {
        context.fill(Path(CGRect(x: 0, y: 0, width: gridWidth, height: gridHeight)),
                     with: .color(Color(red: 0.105, green: 0.11, blue: 0.12)))
        for pitch in lowestPitch...highestPitch {
            let y = Double(highestPitch - pitch) * rowHeight
            let rectangle = CGRect(x: 0, y: y, width: gridWidth, height: rowHeight)
            if [1, 3, 6, 8, 10].contains(pitch % 12) {
                context.fill(Path(rectangle), with: .color(.black.opacity(0.22)))
            } else if pitch % 12 == 0 {
                context.fill(Path(rectangle), with: .color(.white.opacity(0.035)))
            }
            if scaleGuide && quantization.pitches.contains(pitch) {
                let root = pitch % 12 == quantization.pitches.root
                context.fill(Path(rectangle), with: .color(accent.opacity(root ? 0.20 : 0.07)))
            }
            context.stroke(Path(CGRect(x: 0, y: y, width: gridWidth, height: 0.5)),
                           with: .color(.white.opacity(0.08)))
        }
        let meter = composition.meter
        for bar in 0..<composition.bars {
            let range = meter.range(ofBar: bar)
            let beat = meter.at(range.lowerBound).beatTicks
            for tick in stride(from: range.lowerBound, to: range.upperBound, by: beat) {
                let line = CGRect(x: xPosition(for: tick), y: 0, width: 0.5, height: gridHeight)
                context.stroke(Path(line), with: .color(.white.opacity(tick == range.lowerBound ? 0.4 : 0.18)))
            }
            for offset in stride(from: snapTicks, to: range.count, by: snapTicks)
                where !offset.isMultiple(of: beat) {
                let line = CGRect(x: xPosition(for: range.lowerBound + offset), y: 0, width: 0.5, height: gridHeight)
                context.stroke(Path(line), with: .color(.white.opacity(0.07)))
            }
        }
        let closing = CGRect(x: gridWidth, y: 0, width: 0.5, height: gridHeight)
        context.stroke(Path(closing), with: .color(.white.opacity(0.4)))
        for layer in rollLayers {
            let color = layered ? rollColor(layer.index) : (composition.current.trackColor?.color ?? accent)
            if layered {
                for block in layer.blocks {
                    let x = xPosition(for: block.startTick)
                    context.fill(Path(CGRect(x: x, y: 0, width: 1, height: gridHeight)), with: .color(color.opacity(0.65)))
                }
            }
            let part = composition.tracks[layer.index]
            for note in layer.repeats() {
                let rect = noteRect(note).insetBy(dx: 0, dy: 2)
                context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color((part.isSilenced(note) ? Color.gray : color).opacity(0.32)))
            }
            for note in layer.notes {
                var rectangle = noteRect(note).insetBy(dx: 0, dy: 2)
                rectangle.size.width = max(2, rectangle.width - 1)
                if part.isSilenced(note) {
                    let path = Path(roundedRect: rectangle, cornerRadius: 3)
                    let selected = selectedNotes.contains(note.id)
                    context.fill(path, with: .color(.gray.opacity(selected ? 0.52 : 0.25)))
                    context.stroke(path, with: .color(selected ? .white : .gray), lineWidth: selected ? 1.5 : 1)
                    if note.isMuted && rectangle.width >= 9 {
                        context.fill(Path(ellipseIn: CGRect(x: rectangle.minX + 3, y: rectangle.midY - 1.5,
                                                            width: 3, height: 3)), with: .color(.white.opacity(0.85)))
                    }
                    continue
                }
                let intensity = 0.45 + Double(note.velocity) / 127 * 0.5
                let colorByVelocity = (showsVelocity && laneParameter == .velocity) || editorTool == .velocity || velocityDrag != nil
                let base = colorByVelocity ? MIDIVelocityLane.color(note.velocity) : color.opacity(intensity)
                context.fill(Path(roundedRect: rectangle, cornerRadius: 3),
                             with: .color(selectedNotes.contains(note.id) && !colorByVelocity ? .orange : base))
                context.stroke(Path(roundedRect: rectangle, cornerRadius: 3),
                               with: .color(selectedNotes.contains(note.id) ? .white : (layered ? color : .white.opacity(0.35))),
                               lineWidth: selectedNotes.contains(note.id) ? 1.5 : 1)
                if rectangle.width > 12 {
                    context.stroke(Path(CGRect(x: rectangle.minX + 5, y: rectangle.midY,
                                               width: (rectangle.width - 8) * Double(note.velocity) / 127, height: 0.5)),
                                   with: .color(.white.opacity(0.7)))
                }
            }
        }
        if let take {
            for note in take.snapshot(at: transport.tick(bpm: composition.bpm)) {
                var rect = noteRect(note)
                rect.size.width = max(2, rect.width)
                context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(.red))
            }
        }
        let regionX = layered ? 0 : xPosition(for: regionTicks.lowerBound)
        let endX = layered ? gridWidth : xPosition(for: regionTicks.upperBound)
        context.fill(Path(CGRect(x: 0, y: 0, width: regionX, height: gridHeight)), with: .color(.black.opacity(0.22)))
        context.fill(Path(CGRect(x: endX, y: 0, width: max(0, gridWidth - endX), height: gridHeight)),
                     with: .color(.black.opacity(0.22)))
        if let range = selectedTime {
            let x = xPosition(for: range.lowerBound)
            let width = xPosition(for: range.count)
            let outline = Path(CGRect(x: x, y: 0, width: width, height: gridHeight))
            context.fill(outline, with: .color(accent.opacity(0.16)))
            context.stroke(outline, with: .color(accent.opacity(0.8)))
        }
        if let cut = cutPreview, cut.valid {
            let x = xPosition(for: cut.tick)
            let rect = noteRect(cut.anchor)
            let marker = CGRect(x: x - 0.75, y: 0, width: 1.5, height: gridHeight)
            context.fill(Path(marker), with: .color(.white.opacity(0.85)))
            let label = Text("\(cut.label)  ·  \(beatPosition(cut.tick))")
                .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundColor(.white)
            let box = CGRect(x: max(0, min(gridWidth - 190, x - 95)), y: max(0, rect.minY - 27),
                             width: 190, height: 23)
            context.fill(Path(roundedRect: box, cornerRadius: 5), with: .color(.black.opacity(0.9)))
            context.draw(label, at: CGPoint(x: box.midX, y: box.midY))
        }
        if let edit = velocityDrag, let note = composition.notes.first(where: { $0.id == edit.anchor.id }) {
            let rect = noteRect(note)
            let box = CGRect(x: max(0, min(gridWidth - 112, rect.midX - 56)), y: max(0, rect.minY - 26),
                             width: 112, height: 23)
            context.fill(Path(roundedRect: box, cornerRadius: 5), with: .color(.black.opacity(0.9)))
            let text = Text("\(MIDINote.name(note.pitch))  ·  Vel \(note.velocity)")
                .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundColor(.white)
            context.draw(text, at: CGPoint(x: box.midX, y: box.midY))
        }
        if let drag, let edge = drag.edge, let note = composition.notes.first(where: { $0.id == drag.anchor }) {
            let rect = noteRect(note)
            let text = Text("\(MIDINote.name(note.pitch))   \(beatPosition(note.startTick))   ·   \(note.durationTicks) ticks")
                .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundColor(.white)
            let label = context.resolve(text)
            let size = label.measure(in: CGSize(width: 300, height: 24))
            let x = edge == .start ? rect.minX : rect.maxX
            let box = CGRect(x: min(max(0, x - size.width / 2), gridWidth - size.width - 16),
                             y: max(0, rect.minY - 26), width: size.width + 16, height: 23)
            context.fill(Path(roundedRect: box, cornerRadius: 5), with: .color(.black.opacity(0.9)))
            context.draw(label, at: CGPoint(x: box.midX, y: box.midY))
        }
        if let selectionBox {
            let outline = Path(selectionBox)
            context.fill(outline, with: .color(accent.opacity(0.17)))
            context.stroke(outline, with: .color(accent),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        drawPlayhead(in: &context, x: playheadFraction * gridWidth,
                     height: gridHeight, ruler: 0)
    }

    private func revealRollSelection() {
        guard case .regions = rollScope, !selectedNotes.isEmpty,
              !selectedNotes.isSubset(of: Set(rollEvents.map(\.id))) else { return }
        rollScope = .project
        previousScope = nil
    }

    private func isolateRollRegion(_ id: UUID) {
        let key = RegionKey(track: composition.current.id, region: id)
        changeScope(.regions([key]), track: composition.active, remember: true)
    }

    private func targetLayer(at point: CGPoint) {
        guard layered else { return }
        let tick = Int(point.x / beatWidth * Double(MIDIComposition.ticksPerBeat))
        let layers = rollLayers.reversed()
        let hit = layers.first { layer in layer.notes.contains { noteRect($0).contains(point) } }
            ?? layers.first { layer in layer.repeats().contains { noteRect($0).contains(point) } }
        let target = hit ?? (rollScope == .project ? nil : layers.first { layer in layer.blocks.contains { $0.ticks.contains(tick) } })
        guard let target else { return }
        if composition.active != target.index {
            preview.stop()
            composition.active = target.index
        }
        focusedRegionID = target.blocks.first { $0.ticks.contains(tick) }?.id
    }

    private func adjustVelocity(_ edit: MIDIVelocityEdit, translation: Double, flags: NSEvent.ModifierFlags) {
        let value = max(1, min(127, edit.anchor.velocity - Int(translation.rounded())))
        let equal = flags.contains([.option, .shift])
        edit.adjust(&composition, to: value, equal: equal)
        if audition, !transport.isPlaying, Date().timeIntervalSince(lastVelocityPreview) > 0.09 {
            lastVelocityPreview = Date()
            var note = edit.anchor
            note.velocity = value
            do { try preview.play([note], on: composition.current, mix: monitorState.previewMix) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func paintNotes(at point: CGPoint, shift: Bool) {
        let tick = Int(point.x / beatWidth * Double(MIDIComposition.ticksPerBeat))
        let pitch = max(lowestPitch, min(highestPitch, highestPitch - Int(point.y / rowHeight)))
        if brush == nil {
            guard let stroke = MIDIBrush(composition, scope: rollScope, tick: tick, pitch: pitch,
                                         timing: quantization.timing(snap: snapTicks),
                                         scale: quantization.snapNew ? quantization.pitches : nil,
                                         pattern: brushPattern) else { togglingNote = true; return }
            workspace.editing(true)
            brush = stroke
        }
        guard let added = brush?.paint(&composition, tick: tick, pitch: pitch, shift: shift),
              let last = added.last, let brush else { return }
        setNoteSelection(brush.ids)
        if audition && !transport.isPlaying {
            let notes = added.filter { $0.startTick == last.startTick }
            do { try preview.play(notes, on: composition.current, mix: monitorState.previewMix) }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func finishBrush() {
        guard brush != nil else { return }
        brush = nil
        workspace.editing(false)
        checkpoint()
    }

    private struct TransformInput: Identifiable {
        enum Kind { case humanize, strum, arpeggiate, voicing, time }
        let id = UUID()
        let kind: Kind
        let original: MIDIComposition
        let song: MIDIComposition
        let ids: Set<UUID>
        let regions: Set<RegionKey>
    }

    private func transformMenu(_ selection: QuantizeSelection, title: String = "MIDI Transform") -> some View {
        let pitched = selection.regions.isEmpty ? pitchedSelection : composition.tracks.contains { part in
            !part.drums && selection.regions.contains { $0.track == part.id }
        }
        return Menu(title) {
            Button("Arpeggiate…") { beginTransform(.arpeggiate, selection: selection) }.disabled(!pitched)
            Button("Chord Voicing…") { beginTransform(.voicing, selection: selection) }
                .disabled(selection.notes.count == 1 || !pitched)
            Button("Strum Chords…") { beginTransform(.strum, selection: selection) }
                .disabled(selection.notes.count == 1 || !pitched)
            Divider()
            Button("Time Transform…") { beginTransform(.time, selection: selection) }
            Button("Humanize…") { beginTransform(.humanize, selection: selection) }
        }
        .disabled(take != nil || rendering || editingVelocity || noteStroke != nil || brush != nil ||
                  drag != nil || cutPreview != nil ||
                  (selection.notes.isEmpty && selection.regions.isEmpty && selection.time == nil))
    }

    private func beginTransform(_ kind: TransformInput.Kind, selection: QuantizeSelection) {
        guard take == nil, !rendering else { return }
        guard let target = MIDITransformSelection(composition, selection: selection) else {
            errorMessage = "No MIDI notes start inside this selection."
            return
        }
        stopPlayback()
        preview.stop()
        transform = TransformInput(kind: kind, original: composition, song: target.song,
                                   ids: target.ids, regions: selection.regions)
    }

    private func applyTransform(_ song: MIDIComposition, input: TransformInput, ids: Set<UUID>? = nil) {
        guard composition == input.original else {
            errorMessage = "The project changed during the preview. Select the notes and try again."
            return
        }
        var result = song
        if !input.regions.isEmpty {
            let tracks = Set(input.regions.map(\.track))
            if !tracks.contains(result.current.id),
               let index = result.tracks.firstIndex(where: { tracks.contains($0.id) }) {
                result.active = index
            }
            previousScope = nil
            rollScope = input.regions.count > 1 ? .regions(input.regions) : .track
        }
        composition = result
        setNoteSelection(ids ?? input.ids)
        revealRollSelection()
    }

    private var canSplice: Bool {
        canSelectVoice && cutPreview == nil && !selectedNotes.isEmpty
    }

    private func splice(_ action: NoteSplice) {
        guard canSplice else { return }
        var song = composition
        if let ids = action.apply(to: &song, scope: rollScope, ids: selectedNotes) {
            composition = song
            setNoteSelection(ids)
        } else if action.exceedsDivisionLimit(in: song, scope: rollScope, ids: selectedNotes) {
            errorMessage = "This would create too many notes. Choose a longer division or select fewer notes."
        }
    }

    private func updateCut(_ note: MIDINote, at point: CGPoint, flags: NSEvent.ModifierFlags) {
        let raw = point.x / beatWidth * Double(MIDIComposition.ticksPerBeat)
        let repeating = flags.contains(.option)
        let step = flags.contains(.control) && !repeating ? 1 : snapTicks
        let tick = NoteSplice.cutTick(raw, anchor: note, step: step, repeating: repeating, meter: composition.meter)
        cutPreview = NoteCut(anchor: note, tick: tick, repeating: repeating)
    }

    private func glue(_ note: MIDINote) {
        if selectedNotes.contains(note.id) && selectedNotes.count > 1 {
            splice(.join)
            return
        }
        let part = composition.current
        guard let block = part.regions.first(where: { $0.ticks.contains(note.startTick) }),
              let next = part.notes.filter({ $0.pitch == note.pitch && $0.startTick > note.startTick &&
                  block.ticks.contains($0.startTick) }).min(by: { $0.startTick < $1.startTick }) else {
            setNoteSelection([note.id])
            return
        }
        setNoteSelection([note.id, next.id])
        splice(.join)
    }

    private func applyNoteStroke(at point: CGPoint) {
        if noteStroke == nil {
            workspace.editing(true)
            preview.stop()
            noteStroke = MIDINoteStroke(composition, scope: rollScope, selection: selectedNotes,
                                        action: editorTool == .mute ? .mute : .erase)
        }
        let tick = Int(floor(point.x / beatWidth * Double(MIDIComposition.ticksPerBeat)))
        let pitch = Double(highestPitch) + 0.5 - point.y / rowHeight
        if let hits = noteStroke?.apply(&composition, tick: tick, pitch: pitch), !hits.isEmpty {
            if noteStroke?.action == .erase {
                setNoteSelection(selectedNotes.subtracting(hits))
            } else if extendingMuteStroke {
                selectedNotes.formUnion(hits)
            } else {
                setNoteSelection(hits)
                extendingMuteStroke = true
            }
        }
    }

    private func finishNoteStroke() {
        guard noteStroke != nil else { return }
        noteStroke = nil
        extendingMuteStroke = false
        workspace.editing(false)
        checkpoint()
    }

    private var noteGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if togglingNote { return }
                let modifiers = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
                if noteStroke != nil {
                    applyNoteStroke(at: value.location)
                    return
                }
                if let cut = cutPreview {
                    updateCut(cut.anchor, at: value.location, flags: modifiers)
                    return
                }
                if brush != nil {
                    paintNotes(at: value.location, shift: modifiers.contains(.shift))
                    return
                }
                if let edit = velocityDrag {
                    adjustVelocity(edit, translation: value.translation.height, flags: modifiers)
                    return
                }
                if drag == nil && selectionBox == nil {
                    targetLayer(at: value.startLocation)
                    if editorTool == .velocity || modifiers.contains([.control, .command]) {
                        guard let note = note(at: value.startLocation) else { togglingNote = true; return }
                        if !selectedNotes.contains(note.id) { setNoteSelection([note.id]) }
                        guard let edit = MIDIVelocityEdit(composition, scope: rollScope, selection: selectedNotes,
                                                         anchor: note.id) else { togglingNote = true; return }
                        editVelocity(true)
                        velocityDrag = edit
                        adjustVelocity(edit, translation: value.translation.height, flags: modifiers)
                        return
                    }
                    if editorTool == .eraser || editorTool == .mute {
                        applyNoteStroke(at: value.startLocation)
                        return
                    }
                    if editorTool == .scissors || editorTool == .glue {
                        guard let note = note(at: value.startLocation) else { togglingNote = true; return }
                        if modifiers.contains(.shift) {
                            selectedNotes.formSymmetricDifference([note.id])
                            setNoteSelection(selectedNotes)
                            togglingNote = true
                        } else if editorTool == .glue {
                            glue(note)
                            togglingNote = true
                        } else {
                            if !selectedNotes.contains(note.id) { setNoteSelection([note.id]) }
                            updateCut(note, at: value.location, flags: modifiers)
                        }
                        return
                    }
                    if editorTool == .brush {
                        paintNotes(at: value.startLocation, shift: modifiers.contains(.shift))
                        return
                    }
                    if modifiers.contains(.shift), let note = note(at: value.startLocation),
                       !(selectedNotes.contains(note.id) && noteEdge(at: value.startLocation, in: note) != nil) {
                        togglingNote = true
                        selectedTime = nil
                        selectedRegions.removeAll()
                        pastedSpan = nil
                        selectedNotes.formSymmetricDifference([note.id])
                        if !selectedNotes.isEmpty { previewSelection() }
                        return
                    }
                    if editorTool == .select, note(at: value.startLocation) == nil {
                        updateNoteSelection(from: value.startLocation, to: value.location)
                        return
                    }
                    pastedSpan = nil
                    workspace.editing(true)
                    beginDrag(at: value.startLocation)
                }
                if selectionBox != nil {
                    updateNoteSelection(from: value.startLocation, to: value.location)
                    return
                }
                guard var drag else { return }
                let distance = value.translation.width / xPosition(for: 1)
                let origin = drag.snapOrigin
                let dx = composition.meter.dragDelta(distance, from: origin, step: snapTicks)
                let dy = Int((value.translation.height / rowHeight).rounded())
                if drag.copying {
                    guard dx != 0 || dy != 0 else { return }
                    let source = composition
                    guard let group = RollNotes(source, ids: selectedNotes),
                          let ids = group.paste(into: &composition, at: group.ticks.lowerBound) else { return }
                    let copies = composition.tracks.flatMap(\.notes).filter { ids.contains($0.id) }
                    drag = NoteDrag(originals: Dictionary(uniqueKeysWithValues: copies.map { ($0.id, $0) }),
                                    copySource: source, sourceIDs: selectedNotes, copiedOrigin: origin)
                    self.drag = drag
                    selectedNotes = Set(drag.originals.keys)
                }
                if let edge = drag.edge, let anchor = drag.anchor {
                    guard drag.moved || abs(value.translation.width) >= 2 else { return }
                    drag.moved = true
                    self.drag = drag
                    let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
                    let mode: LengthMode = flags.contains(.shift) ? (flags.contains(.option) ? .equal : .align) : .relative
                    composition.resizeNotes(drag.originals, anchor: anchor, edge: edge, mode: mode, ticks: dx,
                                            across: layered, constrainToRegion: rollScope.isRegionSelection)
                } else {
                    composition.dragNotes(drag.originals, ticks: dx, semitones: -dy,
                                          pitchRange: lowestPitch...highestPitch, resizing: false, across: layered)
                }
                if audition {
                    let pitches = Set(composition.notes.filter { selectedNotes.contains($0.id) }.map(\.pitch))
                    if pitches != lastDragPitches {
                        lastDragPitches = pitches
                        previewSelection()
                    }
                }
            }
            .onEnded { value in
                if noteStroke != nil {
                    applyNoteStroke(at: value.location)
                    finishNoteStroke()
                    return
                }
                if let cut = cutPreview {
                    cutPreview = nil
                    if cut.valid {
                        splice(cut.repeating ? .divide(every: cut.length) : .split(at: cut.tick))
                    }
                    return
                }
                if brush != nil {
                    paintNotes(at: value.location, shift: NSEvent.modifierFlags.contains(.shift))
                    finishBrush()
                    return
                }
                if velocityDrag != nil {
                    velocityDrag = nil
                    editVelocity(false)
                    return
                }
                if togglingNote {
                    togglingNote = false
                    return
                }
                if editorTool == .select && drag == nil {
                    updateNoteSelection(from: value.startLocation, to: value.location)
                }
                selectionBox = nil
                lastDragPitches.removeAll()
                if let drag, let source = drag.copySource,
                   composition.tracks.flatMap(\.notes).filter({ selectedNotes.contains($0.id) }).allSatisfy({ drag.originals[$0.id] == $0 }) {
                    composition = source
                    selectedNotes = drag.sourceIDs
                }
                if let drag, !drag.moved, drag.toggleOnClick, let anchor = drag.anchor {
                    selectedNotes.remove(anchor)
                }
                if drag != nil {
                    revealRollSelection()
                    checkpoint()
                }
                drag = nil
                workspace.editing(false)
            }
    }

    private func xPosition(for tick: Int) -> Double {
        Double(tick) / Double(MIDIComposition.ticksPerBeat) * beatWidth
    }

    private func selectRegionTime(from start: Double, to end: Double) {
        selectedNotes.removeAll()
        let width = xPosition(for: snapTicks)
        let selection = composition.current.snappedSelection(from: start / width, to: end / width,
                                                              step: snapTicks)
        selectedRegions.removeAll()
        selectedTime = selection?.ticks
        focusedRegionID = selection?.id
    }

    private func updateNoteSelection(from start: CGPoint, to end: CGPoint) {
        guard start.y >= 0 else { return }
        selectedTime = nil
        selectedRegions.removeAll()
        let width = abs(end.x - start.x)
        let endY = max(0, end.y)
        let height = abs(endY - start.y)
        if max(width, height) < 3 {
            selectedNotes = note(at: start).map { [$0.id] } ?? []
            return
        }
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, endY),
                          width: max(1, width), height: max(1, height))
        selectionBox = rect
        setNoteSelection(Set(rollEvents.filter { noteRect($0).intersects(rect) }.map(\.id)))
    }

    private func note(at point: CGPoint) -> MIDINote? {
        rollEvents.reversed().first { noteRect($0).contains(point) }
    }

    private func noteEdge(at point: CGPoint, in note: MIDINote) -> NoteEdge? {
        let rect = noteRect(note)
        let grip = min(8, rect.width / 3)
        if point.x >= rect.maxX - grip { return .end }
        if point.x <= rect.minX + grip { return .start }
        return nil
    }

    private func beginDrag(at point: CGPoint) {
        guard point.y >= 0 else { return }
        selectedTime = nil
        selectedRegions.removeAll()
        let tick = Int(point.x / beatWidth * Double(MIDIComposition.ticksPerBeat))
        focusedRegionID = composition.current.regions.first { $0.ticks.contains(tick) }?.id
        if case .regions(let keys) = rollScope,
           !keys.contains(where: { $0.track == composition.current.id && $0.region == focusedRegionID }) {
            selectedNotes.removeAll()
            workspace.editing(false)
            return
        }
        if let block = composition.current.loopedRegions.first(where: { ($0.sourceEnd..<$0.endTick).contains(tick) }) {
            composition.current.makeLoopEditable(block.id)
        }
        if let note = note(at: point) {
            if !selectedNotes.contains(note.id) { selectedNotes = [note.id] }
            let originals = rollEvents.filter { selectedNotes.contains($0.id) }
            let modifiers = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
            let copying = modifiers.contains(.option) && !modifiers.contains(.shift)
            drag = NoteDrag(originals: Dictionary(originals.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last }),
                            anchor: note.id, edge: copying ? nil : noteEdge(at: point, in: note),
                            toggleOnClick: modifiers.contains(.shift), copying: copying)
        } else {
            let row = max(lowestPitch, min(highestPitch, highestPitch - Int(point.y / rowHeight)))
            let pitch = quantization.snapNew && !composition.current.drums ? quantization.pitches.nearest(row) : row
            let cell = composition.meter.cell(at: min(composition.endTick - 1, max(0, tick)), step: snapTicks)
            let region = focusedRegionID == nil ? nil : focusedRegion
            let span = rollScope.pencilSpan(in: region, cell: cell, end: composition.endTick)
            let note = MIDINote(pitch: pitch, startTick: span.lowerBound, durationTicks: span.count)
            composition.notes.append(note)
            focusedRegionID = composition.current.regions.first { $0.ticks.contains(note.startTick) }?.id
            selectedNotes = [note.id]
            drag = NoteDrag(originals: [note.id: note], anchor: note.id, edge: .end)
        }
    }

    private func noteRect(_ note: MIDINote) -> CGRect {
        CGRect(x: Double(note.startTick) / Double(MIDIComposition.ticksPerBeat) * beatWidth,
               y: Double(highestPitch - note.pitch) * rowHeight,
               width: Double(note.durationTicks) / Double(MIDIComposition.ticksPerBeat) * beatWidth,
               height: rowHeight)
    }

    private enum PhraseAction: UInt16 {
        case selectAll = 0, cut = 7, copy = 8, paste = 9, repeatNotes = 15
    }

    private var selectedPhrase: MIDIPhrase? {
        let time = selectedTime
        let span = pastedSpan?.ids == selectedNotes ? pastedSpan?.time : nil
        return MIDIPhrase(composition.current, ids: selectedNotes, time: time, span: span)
    }

    private func showEvents() {
        stopPlayback()
        preview.stop()
        showsEvents = true
    }

    @ViewBuilder
    private var phraseMenu: some View {
        Button("MIDI Event List…", action: showEvents).disabled(take != nil || rendering)
        Divider()
        let empty = selectedNotes.isEmpty && selectedPhrase == nil && !regionSelected
        Group {
            Button(regionSelected ? "Cut Regions    ⌘X" : "Cut Notes    ⌘X") { editPhrase(.cut) }.disabled(empty)
            Button(regionSelected ? "Copy Regions    ⌘C" : "Copy Notes    ⌘C") { editPhrase(.copy) }.disabled(empty)
            Button("Paste at Playhead    ⌘V") { editPhrase(.paste) }.disabled(clipboard == nil && regionClipboard == nil && rollClipboard == nil)
            if focusedSection != nil {
                Button("Duplicate Section    ⌘R") { editPhrase(.repeatNotes) }
            } else {
                Button(regionSelected ? "Repeat Regions    ⌘R" : "Repeat Notes    ⌘R") { editPhrase(.repeatNotes) }.disabled(empty)
            }
            Divider()
            muteCommand
            if selectedRegions.count > 1 { joinCommand }
            transformMenu(QuantizeSelection(notes: selectedNotes, time: selectedTime, regions: selectedRegions))
            Menu("Split & Join") {
                Button("Split Notes at Playhead    ⌘T") { splice(.split(at: transport.tick(bpm: composition.bpm))) }
                Button("Divide by Snap Value") { splice(.divide(every: snapTicks)) }
                Button("Join Notes by Pitch    ⌘J") { splice(.join) }.disabled(selectedNotes.count < 2)
            }.disabled(!canSplice)
            Button("Define Brush Pattern") {
                let notes = rollEvents.filter { selectedNotes.contains($0.id) }
                brushPattern = MIDIBrushPattern(notes, step: quantization.timing(snap: snapTicks).step,
                                                meter: composition.meter)
                editorTool = .brush
            }
            .disabled(selectedNotes.isEmpty)
            if brushPattern != nil {
                Button("Reset Brush Pattern") { brushPattern = nil }
            }
            Menu("Select") {
                Button("Notes by Condition…") {
                    preview.stop()
                    selectingNotes = true
                }.disabled(composition.notes.isEmpty)
                noteSelectionMenu.disabled(!canSelectVoice)
                Button("Muted Regions") {
                    let keys = composition.tracks.flatMap { part in
                        part.regions.filter(\.isMuted).map { RegionKey(track: part.id, region: $0.id) }
                    }
                    selectRegions(Set(keys), track: composition.active)
                }.disabled(!composition.tracks.contains { $0.regionLayout?.contains(where: \.isMuted) == true })
            }.disabled(!canChangeSelection)
            separationMenu(selectedRegions)
            Menu("Trim") { trimMenu }.disabled(!canQuantize)
            grooveMenu
            Menu("Quantize") {
                Button("Apply Timing", action: quantizeSelected)
                Button("Restore Original Timing") { applyCorrection(.time(nil)) }
                Divider()
                let scale = quantization.pitches
                Button("Apply \(ScaleQuantizer.roots[scale.root]) \(scale.scale.rawValue)") { applyCorrection(.pitch(scale)) }
                    .disabled(!pitchedSelection)
                Button("Restore Original Pitch") { applyCorrection(.pitch(nil)) }.disabled(!pitchedSelection)
            }.disabled(!canQuantize)
            Menu("Transpose") {
                Button("Up a Semitone    ⌥↑") { transpose(1) }
                Button("Down a Semitone    ⌥↓") { transpose(-1) }
                Button("Up an Octave    ⇧⌥↑") { transpose(12) }
                Button("Down an Octave    ⇧⌥↓") { transpose(-12) }
            }.disabled(selectedNotes.isEmpty)
            Button(regionSelected ? "Select All Regions    ⌘A" : "Select All Notes    ⌘A") { editPhrase(.selectAll) }.disabled(!regionSelected && composition.notes.isEmpty)
        }
        .disabled(take != nil || rendering)
    }

    private var scopedNotes: [MIDINote] {
        if layered && selectedTime == nil && (!regionSelected || selectedRegions.count > 1) { return rollEvents }
        return composition.current.noteScope(time: selectedTime, regions: selectedRegions)
    }

    private var canChangeSelection: Bool {
        take == nil && !rendering && noteStroke == nil && brush == nil && drag == nil && !editingVelocity && audioSelection == nil &&
            chordSelection == nil
    }

    private var canSelectVoice: Bool { canChangeSelection && !rollEvents.isEmpty }

    private func setNoteSelection(_ ids: Set<UUID>) {
        selectedTime = nil
        selectedRegions.removeAll()
        pastedSpan = nil
        selectedNotes = ids
        if layered, !ids.isEmpty, !composition.notes.contains(where: { ids.contains($0.id) }),
           let owner = rollLayers.first(where: { $0.notes.contains { ids.contains($0.id) } }) {
            composition.active = owner.index
        }
        if let note = composition.notes.first(where: { ids.contains($0.id) }) {
            focusedRegionID = composition.current.regions.first { $0.ticks.contains(note.startTick) }?.id
        }
    }

    private func selectVoice(highest: Bool) {
        let candidates = selectedNotes.isEmpty ? scopedNotes : rollEvents.filter { selectedNotes.contains($0.id) }
        guard !candidates.isEmpty else { NSSound.beep(); return }
        let ids = Set(candidates.map(\.id))
        let groups = rollLayers.flatMap { layer in
            composition.tracks[layer.index].voices(layer.notes.filter { ids.contains($0.id) }, tolerance: voiceTolerance)
        }
        setNoteSelection(Set(groups.flatMap { $0.outside(highest: highest) }))
    }

    @ViewBuilder
    private var noteSelectionMenu: some View {
        Button("Highest Notes    ⇧↑") { selectVoice(highest: true) }
        Button("Lowest Notes    ⇧↓") { selectVoice(highest: false) }
        Picker("Chord Timing", selection: $voiceTolerance) {
            Text("Exact").tag(0)
            ForEach([15, 30, 60], id: \.self) { Text("\($0) Ticks").tag($0) }
        }
        Divider()
        Button("Same Pitches") {
            let pitches = Set(rollEvents.filter { selectedNotes.contains($0.id) }.map(\.pitch))
            setNoteSelection(Set(rollEvents.filter { pitches.contains($0.pitch) }.map(\.id)))
        }.disabled(selectedNotes.isEmpty)
        Button("Muted Notes") {
            setNoteSelection(Set(scopedNotes.filter(\.isMuted).map(\.id)))
        }.disabled(!scopedNotes.contains(where: \.isMuted))
        Button("Invert Selection") {
            setNoteSelection(Set(scopedNotes.map(\.id)).subtracting(selectedNotes))
        }
        Button("All Notes in Range") { setNoteSelection(Set(scopedNotes.map(\.id))) }
            .disabled(selectedTime == nil && !regionSelected)
    }

    private func separationMenu(_ regions: Set<RegionKey>) -> some View {
        Menu("Separate MIDI Events") {
            if regions.isEmpty && !selectedNotes.isEmpty {
                Button("Move Selection to New Track") { separate(.move, regions: regions) }
                Button("Copy Selection to New Track") { separate(.copy, regions: regions) }
                Divider()
            }
            Button("By Note Pitch") { separate(.pitch, regions: regions) }
            Button("By Chord Voice") { separate(.voice, regions: regions) }
        }
        .disabled(take != nil || rendering || (regions.isEmpty && !canSelectVoice))
    }

    private func separate(_ mode: VoiceSplit, regions: Set<RegionKey>) {
        var song = composition
        var selection = [UUID: Set<UUID>]()
        if !regions.isEmpty {
            for track in song.tracks where regions.contains(where: { $0.track == track.id }) {
                selection[track.id] = Set(track.noteScope(time: nil, regions: regions).map(\.id))
            }
        } else if layered && selectedTime == nil {
            let ids = selectedNotes.isEmpty ? Set(rollEvents.map(\.id)) : selectedNotes
            for layer in rollLayers {
                selection[layer.track] = Set(layer.notes.filter { ids.contains($0.id) }.map(\.id))
            }
        } else {
            if let time = selectedTime {
                for block in song.current.loopedRegions where time.overlaps(block.ticks) && time.clamped(to: block.ticks) != block.ticks {
                    song.current.makeLoopEditable(block.id)
                }
            }
            let notes = song.current.noteScope(time: selectedTime, regions: [])
            selection[song.current.id] = selectedNotes.isEmpty ? Set(notes.map(\.id)) : selectedNotes
        }
        let keys = song.separate(selection, by: mode, tolerance: voiceTolerance)
        guard !keys.isEmpty else {
            errorMessage = mode == .pitch ? "Select at least two pitches to separate." : "Select a chord with at least two voices."
            return
        }
        errorMessage = nil
        composition = song
        if (mode == .copy || mode == .move) && Set(keys.map(\.track)).count == 1 {
            activate(song.active)
            setNoteSelection(Set(song.notes.map(\.id)))
        } else { selectRegions(keys, track: song.active) }
    }

    @ViewBuilder
    private var trimMenu: some View {
        Button("Note Start to Playhead") { applyCorrection(.trim(.startAt(transport.tick(bpm: composition.bpm)))) }
        Button("Note End to Playhead") { applyCorrection(.trim(.endAt(transport.tick(bpm: composition.bpm)))) }
        Divider()
        Section("Remove Overlaps · 8 Ticks Gap") {
            Button("To Selected Notes") { applyCorrection(.trim(.removeOverlap(.selected))) }
            Button("To Following Notes    \\") { applyCorrection(.trim(.removeOverlap(.following))) }
            Button("To Repeated Notes") { applyCorrection(.trim(.removeOverlap(.repeated))) }
        }
        Section("Legato") {
            Button("Force Legato    ⇧\\") { applyCorrection(.trim(.legato(.following, offset: 0))) }
            Button("To Selected Notes (8 Ticks Gap)") { applyCorrection(.trim(.legato(.selected, offset: -8))) }
            Button("To Selected Notes (4 Ticks Overlap)") { applyCorrection(.trim(.legato(.selected, offset: 4))) }
            Button("To Following Notes (8 Ticks Gap)") { applyCorrection(.trim(.legato(.following, offset: -8))) }
            Button("To Following Notes (4 Ticks Overlap)") { applyCorrection(.trim(.legato(.following, offset: 4))) }
        }
        Divider()
        Button("Shorten by Snap Value") { applyCorrection(.trim(.nudge(-snapTicks))) }
        Button("Lengthen by Snap Value") { applyCorrection(.trim(.nudge(snapTicks))) }
        Menu("Set Length") {
            ForEach([1920, 960, 480, 320, 240, 160, 120, 80, 60, 30], id: \.self) { ticks in
                Button(divisionLabel(ticks)) { applyCorrection(.trim(.length(ticks))) }
            }
        }
    }

    private func divisionLabel(_ ticks: Int) -> String {
        let triplet = [320, 160, 80].contains(ticks)
        let unit = triplet ? ticks * 3 / 2 : ticks
        return "1/\(MIDIComposition.ticksPerBar / unit)" + (triplet ? "T" : "")
    }

    private func invertSelection(up: Bool) {
        guard take == nil, !rendering, noteStroke == nil, brush == nil, drag == nil else { return }
        if composition.current.invert(selectedNotes, up: up) { previewSelection() }
        else { NSSound.beep() }
    }

    private func transpose(_ semitones: Int) {
        guard take == nil, !rendering, noteStroke == nil, brush == nil, drag == nil, !editingVelocity else { return }
        if composition.transposeRoll(selectedNotes, by: semitones) {
            previewSelection()
        } else {
            NSSound.beep()
        }
    }

    private func editPhrase(_ action: PhraseAction) {
        guard take == nil, !rendering, noteStroke == nil, brush == nil, drag == nil, !editingVelocity else { return }
        if let section = focusedSection {
            switch action {
            case .repeatNotes: editSection(.move(section.id, section.end, copy: true)); return
            case .cut, .copy: return
            case .paste, .selectAll: sectionFocus = nil
            }
        }
        if editorPane == .score && !showsMixer && (isFocused || !regionSelected) {
            if action == .selectAll { selectScoreNotes(Set(composition.current.notes.map(\.id))); return }
            if action == .paste && (regionClipboard != nil || (rollClipboard?.lanes.count ?? 0) > 1) {
                errorMessage = "Paste regions or multiple tracks in the track area or Piano Roll."
                return
            }
        }
        if action == .paste, let group = regionClipboard {
            let rows = composition.current.id == copiedFromTrack ? 0 : composition.active - group.firstTrack
            placeRegions(group, delta: transport.tick(bpm: composition.bpm) - group.ticks.lowerBound,
                         rows: rows, copy: true)
            return
        }
        if let group = regionGroup {
            switch action {
            case .cut, .copy:
                rollClipboard = nil
                copiedFromTrack = composition.current.id
                regionClipboard = group
                clipboard = nil
                if action == .cut { deleteSelected() }
                return
            case .repeatNotes:
                placeRegions(group, delta: group.ticks.count, rows: 0, copy: true)
                return
            case .selectAll:
                let keys = composition.tracks.flatMap { track in
                    track.regions.map { RegionKey(track: track.id, region: $0.id) }
                }
                selectRegions(Set(keys), track: composition.active)
                return
            case .paste: break
            }
        }
        let group = layered ? RollNotes(composition, ids: selectedNotes) : nil
        if action == .paste || action == .repeatNotes,
           let phrase = action == .paste ? rollClipboard : group, phrase.lanes.count > 1 {
            let tick = action == .paste ? transport.tick(bpm: composition.bpm) : phrase.ticks.upperBound
            guard let ids = phrase.paste(into: &composition, at: tick) else {
                errorMessage = "Check the destination length and original instrument tracks."
                return
            }
            if !layered { rollScope = .project }
            setNoteSelection(ids)
            revealRollSelection()
            return
        }
        switch action {
        case .selectAll:
            setNoteSelection(Set(rollEvents.map(\.id)))
        case .cut, .copy:
            if let group, group.lanes.count > 1 {
                rollClipboard = group
                clipboard = nil
                regionClipboard = nil
                if action == .cut { deleteSelected() }
                return
            }
            rollClipboard = nil
            guard let phrase = selectedPhrase else { return }
            regionClipboard = nil
            clipboard = phrase
            if action == .cut {
                composition.cut(phrase)
                setNoteSelection([])
            }
        case .paste, .repeatNotes:
            guard let phrase = action == .paste ? clipboard : selectedPhrase else { return }
            let tick = action == .paste ? transport.tick(bpm: composition.bpm) : phrase.range.upperBound
            guard let ids = composition.paste(phrase, at: tick) else {
                errorMessage = "The notes would extend beyond the 1024-bar project limit."
                return
            }
            selectedTime = nil
            selectedRegions.removeAll()
            selectedNotes = ids
            revealRollSelection()
            pastedSpan = (ids, tick..<(tick + phrase.range.count))
            focusedRegionID = composition.current.regions.first { $0.ticks.contains(tick) }?.id
            previewSelection()
        }
    }

    private var canDeleteSelection: Bool {
        guard take == nil, !rendering, !readingAudio, placement == nil, resizingRegionFrom == nil,
              drag == nil, brush == nil, noteStroke == nil, !editingVelocity, !editingStem else { return false }
        return chordSelection != nil || audioSelection != nil || !selectedNotes.isEmpty ||
            (regionSelected && selectedTime == nil) || (showsMarkers && selectedMarker != nil && selectedTime == nil)
    }

    private func deleteSelected() {
        if editorPane == .score && !showsMixer && (isFocused || !selectedNotes.isEmpty) {
            deleteScoreNotes()
            return
        }
        if let chordSelection {
            composition.chords.removeAll { $0.id == chordSelection }
            self.chordSelection = nil
            return
        }
        if let audioSelection {
            performAudio(audioSelection, .delete)
            return
        }
        if regionSelected, selectedTime == nil, selectedNotes.isEmpty {
            composition.removeRegions(selectedRegions)
            activate(composition.active)
            return
        }
        if showsMarkers, let selectedMarker, selectedTime == nil, selectedNotes.isEmpty {
            setMarker(nil, at: selectedMarker)
            return
        }
        guard !selectedNotes.isEmpty else { return }
        composition.editRollNotes(across: layered) { selectedNotes.contains($0.id) ? nil : $0 }
        selectedNotes.removeAll()
    }

    private func closeKeyboard() {
        if take != nil { stopPlayback() }
        showsLivePiano = false
    }

    private func insertStep(_ velocities: [Int: Int], length: Int, duration: Int) -> Bool {
        advanceStep(length) { song, tick in
            song.insertStep(velocities, at: tick, length: length, duration: duration)
        }
    }

    private func tieStep(_ length: Int) -> Bool {
        advanceStep(length) { song, tick in
            song.tieStep(at: tick, length: length, previousIDs: selectedNotes)
        }
    }

    private func advanceStep(_ length: Int, edit: (inout MIDIComposition, Int) -> Set<UUID>?) -> Bool {
        guard !transport.isPlaying, take == nil, !rendering else { return false }
        let start = transport.tick(bpm: composition.bpm)
        var next = composition
        guard let ids = edit(&next, start) else { return false }
        if next != composition { composition = next }
        audioSelection = nil
        pastedSpan = nil
        setNoteSelection(ids)
        revealRollSelection()
        seek(to: start + length)
        return true
    }

    private func capture(_ event: MIDITake.Event, track: UUID) {
        if take != nil {
            if let tick = transport.captureTick(bpm: composition.bpm) {
                if case .press = event { take?.seedExpression(piano.expression, at: tick) }
                take?.receive(event, at: tick)
            }
            return
        }
        let tick = transport.performanceTick(bpm: composition.bpm)
        guard !transport.isPlaying || tick != nil else { return }
        guard flashbacks[track] != nil || track == composition.current.id else { return }
        flashbacks[track, default: MIDIFlashback()].receive(
            event, now: ProcessInfo.processInfo.systemUptime, bpm: composition.bpm,
            tick: tick, cycle: transport.isPlaying ? cycle : nil)
    }

    private var canRecall: Bool {
        take == nil && !rendering && !readingAudio && flashbacks[composition.current.id]?.available == true
    }

    private func finishFlashbacks(at tick: Int) {
        for id in flashbacks.keys { flashbacks[id]?.finishPlayback(at: tick) }
    }

    private func recallPerformance() {
        let source = composition.current.id
        guard canRecall, let buffer = flashbacks[source] else { return }
        let (passes, controls) = buffer.recall(now: ProcessInfo.processInfo.systemUptime,
                                               tick: transport.performanceTick(bpm: composition.bpm),
                                               playhead: transport.tick(bpm: composition.bpm), timed: timedFlashback,
                                               tempoMap: composition.tempoMap)
        var song = composition
        guard let region = song.insertFlashback(passes, controls: controls) else {
            errorMessage = "The performance does not fit. Move the playhead earlier and try again."
            return
        }
        errorMessage = nil
        flashbacks[source] = nil
        composition = song
        focusRegion(region, track: song.active)
    }

    private func goToPosition(_ tick: Int) {
        seek(to: tick)
        let view = ArrangementViewport(bars: composition.bars, width: 1, zoom: arrangementZoom,
                                       start: arrangementStart, meter: composition.meter)
        navigate(view.scrolled(to: view.unit(atTick: tick) - view.span * 0.25))
        rollDestination = tick
    }

    private func seek(to tick: Int) {
        guard take == nil else { return }
        sectionFocus = nil
        selectedMarker = nil
        let resume = transport.isPlaying
        chordSelection = nil
        cycle = nil
        selectedTime = nil
        if regionSolo.mode != .follow { selectedRegions.removeAll() }
        if let time = transport.performanceTick(bpm: composition.bpm) { finishFlashbacks(at: time) }
        transport.seek(to: tick, in: composition)
        if resume { play() }
    }

    private let loopLimitMessage = "This loop creates too many events. Shorten the loop or use a longer source region."

    private func toggleSelectedLoops() {
        if !composition.toggleLoops(selectedRegions) { errorMessage = loopLimitMessage }
    }

    private func toggleCycle() {
        if cycle == nil {
            cycle = sectionRange ?? selectedTime ?? regionGroup?.ticks ?? regionTicks
        } else {
            cycle = nil
        }
        if transport.isPlaying { play() }
    }

    private func toggleRecord() {
        if take != nil { stopPlayback(); return }
        if regionSolo.mode == .follow { regionSolo.reset() }
        if let cycle {
            if let time = transport.performanceTick(bpm: composition.bpm) { finishFlashbacks(at: time) }
            transport.seek(to: cycle.lowerBound, in: composition)
            self.cycle = nil
        }
        activate(composition.active)
        showsLivePiano = true
        if !transport.isPlaying { play(leadIn: countIn ? countInBeats : 0) }
        if transport.isPlaying {
            recordingTrack = composition.current
            take = MIDITake(endTick: composition.endTick, recordPedal: true)
        }
    }

    private func stopPlayback() {
        if let time = transport.performanceTick(bpm: composition.bpm) { finishFlashbacks(at: time) }
        finishRecording(at: transport.tick(bpm: composition.bpm))
        transport.pause()
    }

    private func finishRecording(at tick: Int) {
        guard let recording = take else { return }
        take = nil
        let notes = recording.snapshot(at: tick)
        defer { recordingTrack = nil }
        guard !notes.isEmpty || !recording.controls.isEmpty, let part = recordingTrack else { return }
        var song = composition
        if let index = song.tracks.firstIndex(where: { $0.id == part.id }) {
            song.active = index
        } else {
            var restored = part
            restored.notes = []
            restored.controls = []
            song.tracks.append(restored)
            song.active = song.tracks.count - 1
        }
        song.current.overdub(recording, until: tick)
        song.bars = max(song.bars, song.current.minimumBars)
        composition = song
        selectedNotes = Set(notes.map(\.id))
    }

    private func play(leadIn: Int = 0) {
        do {
            errorMessage = nil
            if let time = transport.performanceTick(bpm: composition.bpm) { finishFlashbacks(at: time) }
            try transport.play(monitorState.mix, cycle: cycle, metronome: metronome, countIn: leadIn)
        } catch { errorMessage = error.localizedDescription }
    }

    private func exportMIDI(_ excerpt: MIDIComposition, filename: String, endTick: Int? = nil) {
        errorMessage = nil
        midiExport = MIDIExport(data: excerpt.midiData(endTick: endTick), filename: filename)
        exportingMIDI = true
    }

    private var bounceRegions: Range<Int>? {
        guard let audioSelection else { return regionGroup?.ticks }
        for stem in composition.stems {
            if let region = stem.regions.first(where: { $0.id == audioSelection }) {
                let grid = AudioFrameGrid(rate: stem.rate, tempoMap: composition.tempoMap)
                return region.startTick..<(region.startTick + region.duration(grid))
            }
        }
        return nil
    }

    private func chooseBounce(mastering: Bool) {
        guard take == nil, !rendering else { return }
        errorMessage = nil
        if mastering && !handoff.checkAvailability() { return }
        stopPlayback()
        let marker = selectedMarker.flatMap { composition.markerRange(at: $0) }
        bounceRequest = BounceRequest(song: monitorState.mix, title: project.title, cycle: cycle,
                                      selection: sectionRange ?? selectedTime, regions: bounceRegions,
                                      marker: marker?.lowerBound == selectedMarker ? marker : nil,
                                      mastering: mastering)
    }

    private func bounce(_ request: BounceRequest, range: Range<Int>?, tail: Bool) {
        let song = request.song
        let title = request.title + (range == nil ? "" : " - Selection")
        if request.mastering {
            let mix = MasterHandoff.Mix(projectID: projectID, song: song, title: title, range: range, tail: tail)
            handoff.send(mix)
            return
        }

        rendering = true
        Task {
            defer { rendering = false }
            do {
                let data = try await NativeAudioJobs.shared.run {
                    try await Task.detached(priority: .userInitiated) {
                        let directory = try MasteringDirectory()
                        defer { directory.discard() }
                        let url = directory.url.appendingPathComponent("Mix.wav")
                        try MIDITransport.renderWAV(song, to: url, range: range, tail: tail)
                        return try Data(contentsOf: url, options: .alwaysMapped)
                    }.value
                }
                wavName = title + ".wav"
                wavExport = MasteredWav(data: data)
                exportingWAV = true
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

private extension MIDIEditorView {
    struct PaletteItem {
        let command: EditorCommand
        let perform: () -> Void
    }

    func requestCommands() {
        guard take == nil, !readingAudio, !rendering, !editingVelocity, !editingMixer, !editingStem,
              noteStroke == nil, placement == nil, drag == nil, brush == nil else { return }
        pendingCommand = nil
        showsCommands = true
    }

    func runCommand() {
        guard let id = pendingCommand else { return }
        pendingCommand = nil
        guard take == nil, !readingAudio, !rendering,
              let item = paletteItems.first(where: { $0.command.id == id }),
              item.command.disabledReason == nil else { return }
        item.perform()
    }

    var paletteItems: [PaletteItem] {
        var items: [PaletteItem] = []
        func add(_ id: String, _ title: String, _ group: String, _ keywords: String,
                 _ keys: String = "", reason: String? = nil, action: @escaping () -> Void) {
            let command = EditorCommand(id: id, title: title, category: group, keywords: keywords,
                                        shortcut: keys, disabledReason: reason)
            items.append(PaletteItem(command: command, perform: action))
        }
        let actions = projectActions
        add("new", "New MIDI Project", "Project", "새 프로젝트", "⌥⌘N", action: actions.new)
        add("open", "Open Project", "Project", "프로젝트 열기", "⌘O", action: actions.open)
        add("save", "Save Project", "Project", "프로젝트 저장", "⌘S", action: actions.save)
        add("saveAs", "Save Project As", "Project", "다른 이름으로 저장", "⇧⌘S", action: actions.saveAs)
        add("previous", "Previous Saves", "Project", "백업 이전 저장본 복원", reason: project.url == nil ? "Save the project first" : nil) { previousSaves = true }
        add("templates", "Project Templates", "Project", "템플릿 서식", action: actions.templates)
        add("health", "Project Health", "Project", "진단 복구 누락 음원 플러그인 relink", action: actions.health)
        add("collect", "Collect Project and Media", "Project", "프로젝트 음원 모으기 백업 폴더", action: actions.collect)
        add("folder", "Open Collected Project", "Project", "폴더 열기 모은 프로젝트", action: actions.openCollected)
        add("import", "Import MIDI", "Import", "미디 불러오기 가져오기", "⌘I", action: actions.importMIDI)
        add("insert", "Import MIDI at Playhead", "Import", "현재 위치 미디 삽입", "⌥⌘I", action: actions.insertMIDI)
        add("audio", "Import Audio Files", "Import", "오디오 파일 불러오기 wav", "⇧⌘I", action: actions.importAudio)
        let midi = composition.tracks.contains(where: \.hasExportableMIDI) ? nil : "Add MIDI events first"
        let sound = monitorState.mix.hasAudibleContent ? nil : "No audible tracks"
        add("mid", "Export MIDI File", "Export", "미디 내보내기 추출 저장", reason: midi) {
            exportMIDI(composition, filename: "Resona MIDI")
        }
        add("exportNotes", "Selected Notes as MIDI", "Export", "선택 음표 미디 추출", reason: canExportNotes ? nil : "Select notes first", action: exportSelectedNotes)
        add("midTracks", "Tracks as Separate MIDI Files", "Export", "트랙별 미디 추출 일괄", reason: midi) {
            stopPlayback()
            exportFormat = .midi
        }
        add("wavTracks", "Tracks as Separate WAV Files", "Export", "트랙별 오디오 추출 스템 stems",
            reason: composition.stems.isEmpty && !composition.tracks.contains(where: \.hasPlayingNotes) ? "Add notes or audio first" : nil) {
            stopPlayback()
            exportFormat = .wav
        }
        add("markerWav", "Markers as Separate WAV Files", "Export", "마커별 구간 오디오 추출 bounce",
            reason: composition.markers.isEmpty ? "Add a marker first" : sound) {
            stopPlayback()
            exportingMarkers = true
        }
        add("wav", "Export Audio WAV", "Export", "오디오 내보내기 추출 바운스 bounce", reason: sound) { chooseBounce(mastering: false) }
        add("bounce", "Bounce Track in Place", "Export", "트랙 바운스 오디오 변환", reason: composition.current.hasPlayingNotes ? nil : "Choose a track with notes") {
            bounceTrack(composition.active, range: selectedTime ?? cycle)
        }
        add("master", "Send to Auto Master", "Export", "오토 자동 마스터링 mastering", reason: sound) { chooseBounce(mastering: true) }
        add("barSettings", "Customize Control Bar", "View", "컨트롤 바 설정 LCD") { customizingControlBar = true }
        add("bar", showControlBar ? "Hide Control Bar" : "Show Control Bar", "View", "컨트롤 바") { showControlBar.toggle() }
        add("largeBeats", "Toggle Large Beats Display", "View", "박자") { showBeats.toggle() }
        add("largeTime", "Toggle Large Time Display", "View", "시간") { showTime.toggle() }
        add("goto", "Go to Position", "Navigate", "이동 위치 마디 시간 박자 틱", "⌥⌘G") { showsPosition = true }
        add("start", "Go to Beginning", "Navigate", "처음 시작 맨앞", "Return") { goToPosition(0) }
        add("marker", "Add Marker at Playhead", "Navigate", "마커 추가 표시") { addMarker(at: signatureCursor) }
        add("cycle", "Toggle Cycle", "Transport", "반복 재생 구간 loop", "⌘L", action: toggleCycle)
        add("click", "Toggle Metronome", "Transport", "메트로놈 클릭", action: toggleMetronome)
        add("capture", "Flashback Capture", "Transport", "최근 연주 복원 녹음", "⇧R", reason: canRecall ? nil : "No recent performance", action: recallPerformance)
        add("keyboard", "Musical Typing", "View", "가상 악기 피아노 건반 키보드 piano keyboard", "⌘K") {
            if showsLivePiano { closeKeyboard() } else { showsLivePiano = true }
        }
        add("duplicateSettings", "New Track with Duplicate Settings", "Tracks", "설정 복제 빈 트랙") {
            duplicateSettings(composition.active)
        }
        add("mixer", "Toggle Mixer", "View", "믹서 효과 믹싱", "X") { showsMixer.toggle() }
        add("quickHelp", "Quick Help", "View", "도움말 안내") { togglePane(.help) }
        add("notesPad", "Project and Track Note Pads", "View", "메모 노트") { togglePane(.notes) }
        add("mediaBrowser", "File Browser", "View", "미디어 파일 탐색기") { togglePane(.files) }
        add("library", "Instrument Library", "View", "악기 라이브러리 음원 soundfont sf2", "Y") { showsLibrary.toggle() }
        add("roll", "Show Piano Roll", "View", "피아노 롤 음표 편집") { showsMixer = false; editorPane = .roll }
        add("score", "Show Score", "View", "악보 오선보 음표 notation") { showsMixer = false; editorPane = .score }
        for type in ScoreOutput.allCases {
            add("score-" + type.rawValue, type.rawValue, "Export", "악보 인쇄 PDF musicxml") {
                outputScore(type, bars: 0..<composition.bars)
            }
        }
        add("sessionPlayer", "Show Session Player", "View", "세션 반주 드럼 베이스 건반 drummer bass keys") { showsMixer = false; editorPane = .session }
        add("stepEditor", "Show Step Sequencer", "View", "스텝 시퀀서 드럼 패턴") { showsMixer = false; editorPane = .steps }
        add("focus", "Focus Editor", "View", "전체 화면 확대 집중") { isFocused.toggle() }
        add("tempo", "Tempo Operations", "Arrangement", "템포 편집 속도 bpm", action: openTempoOperations)
        add("chords", "Toggle Chord Track", "Arrangement", "코드 진행 화음", "G") {
            isFocused = false
            showsChords.toggle()
            if !showsChords { chordSelection = nil }
        }
        add("sections", "Toggle Arrangement Track", "Arrangement", "편곡 구간 섹션") { isFocused = false; showsSections.toggle() }
        add("addSection", "Add Arrangement Section", "Arrangement", "편곡 구간 추가 intro verse chorus") { editSection(.add) }
        add("markers", "Toggle Marker Track", "Arrangement", "마커 트랙") { isFocused = false; showsMarkers.toggle() }
        add("events", "MIDI Event List", "Edit", "미디 이벤트 목록 리스트 수치 편집", action: showEvents)
        add("select", "Select Notes by Condition", "Edit", "조건별 음표 선택 필터",
            reason: canChangeSelection && !composition.notes.isEmpty ? nil : "Choose a MIDI track with notes") {
            showsMixer = false
            selectingNotes = true
        }
        add("lane", "Automation and MIDI Lane", "Edit", "자동화 레인 컨트롤러 벨로시티 CC", "⌥⌘V") {
            showsMixer = false
            showsVelocity.toggle()
        }
        let scope = QuantizeSelection(notes: selectedNotes, time: selectedTime, regions: selectedRegions)
        let selection = canQuantize ? nil : "Select notes, regions or time"
        add("quantize", "Quantize Timing", "Edit", "퀀타이즈 타이밍 박자 보정", reason: selection, action: quantizeSelected)
        add("restoreTiming", "Restore Original Timing", "Edit", "타이밍 복원", reason: selection) { applyCorrection(.time(nil)) }
        add("humanize", "Humanize", "Edit", "휴머나이즈 자연스럽게", reason: selection) { beginTransform(.humanize, selection: scope) }
        add("time", "Time Transform", "Edit", "시간 변형 늘리기 줄이기", reason: selection) { beginTransform(.time, selection: scope) }
        add("arp", "Arpeggiate", "Edit", "아르페지오", reason: pitchedSelection ? selection : "Select pitched notes") { beginTransform(.arpeggiate, selection: scope) }
        let tools: [(EditorTool, String, String)] = [
            (.draw, "Draw", "그리기 연필 찍기"), (.select, "Select", "선택"), (.brush, "Brush", "브러시 패턴"),
            (.velocity, "Velocity", "벨로시티 세기"), (.mute, "Mute", "음소거"), (.eraser, "Eraser", "지우개 삭제"),
            (.scissors, "Scissors", "가위 자르기 분할"), (.glue, "Glue", "접착 합치기 연결")]
        for (tool, title, keywords) in tools {
            add("tool." + title, title + " Tool", "Piano Roll", keywords + " 도구") {
                showsMixer = false
                editorTool = tool
            }
        }
        for (index, track) in composition.tracks.enumerated() {
            add("track." + track.id.uuidString, "\(index + 1)  " + track.title, "Track", "트랙 선택 악기") {
                activate(index)
                isFocused = false
            }
        }
        for (index, marker) in composition.markers.enumerated() {
            add("marker.\(marker.tick)", marker.title(index: index), "Marker", "마커 이동 " + composition.meter.position(marker.tick)) {
                goToPosition(marker.tick)
                selectMarker(marker.tick)
            }
        }
        return items
    }
}

private enum EditorTool: Hashable {
    case draw
    case brush
    case select
    case velocity
    case eraser
    case mute
    case scissors
    case glue
}

private struct NoteCut {
    let anchor: MIDINote
    var tick: Int
    var repeating: Bool
    var length: Int { tick - anchor.startTick }
    var valid: Bool { length > 0 && length < anchor.durationTicks }
    var label: String { repeating ? "Divide · \(length) ticks" : "Split" }
}

private struct NoteDrag {
    let originals: [UUID: MIDINote]
    var anchor: UUID?
    var edge: NoteEdge?
    var toggleOnClick = false
    var moved = false
    var copying = false
    var copySource: MIDIComposition?
    var sourceIDs: Set<UUID> = []
    var copiedOrigin: Int?

    var snapOrigin: Int {
        if let copiedOrigin { return copiedOrigin }
        guard let anchor, let note = originals[anchor] else { return 0 }
        return note.startTick + (edge == .end ? note.durationTicks : 0)
    }
}

struct MIDIExport: Transferable {
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .midi) { $0.data }
    }
}


private struct RegionPlacement {
    let group: MIDIRegionGroup
    let delta: Int
    let rows: Int
    let copy: Bool
    let valid: Bool
}

struct TempoTaps {
    private var taps: [TimeInterval] = []

    mutating func tap(at time: TimeInterval) -> Int? {
        if let last = taps.last {
            if time <= last || time - last > 2.5 { taps.removeAll() }
            else if time - last < 0.12 { return nil }
        }
        taps.append(time)
        if taps.count > 7 { taps.removeFirst() }
        guard taps.count >= 3 else { return nil }
        let intervals = zip(taps.dropFirst(), taps).map { $0 - $1 }.sorted()
        let middle = (intervals[(intervals.count - 1) / 2] + intervals[intervals.count / 2]) / 2
        return Int((60 / middle).rounded())
    }
}

private struct TempoControl: View {
    @Binding var bpm: Int
    let editing: (Bool) -> Void
    @State private var origin: Int?
    @State private var showEntry = false
    @State private var taps = TempoTaps()

    var body: some View {
        HStack(spacing: 4) {
            VStack(spacing: 0) {
                Button("TEMPO") {
                    if let tempo = taps.tap(at: ProcessInfo.processInfo.systemUptime) { bpm = tempo }
                }
                .accessibilityLabel("Tap Tempo")
                .font(.system(size: 9, weight: .semibold)).buttonStyle(.plain)
                .keyboardShortcut("t", modifiers: .option)
                .help("Tap three or more beats to set tempo (⌥T)")
                Text("\(bpm)")
                    .font(.system(size: 17, weight: .medium, design: .monospaced))
                    .frame(width: 40).contentShape(Rectangle())
                    .accessibilityLabel("Tempo").accessibilityValue("\(bpm) BPM")
                    .help("Drag vertically to change tempo · Double-click to enter BPM")
                    .onTapGesture(count: 2) { showEntry = true }
                    .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                        .onChanged { value in
                            if origin == nil { origin = bpm; editing(true) }
                            let next = (origin ?? bpm) - Int((value.translation.height / 2).rounded())
                            bpm = min(999, max(4, next))
                        }
                        .onEnded { _ in finishDrag() })
            }
            Stepper("Tempo", value: $bpm, in: 4...999).labelsHidden().controlSize(.small)
        }
        .fixedSize()
        .onDisappear { finishDrag() }
        .sheet(isPresented: $showEntry) { TempoEntry(bpm: $bpm, initial: bpm) }
    }

    private func finishDrag() {
        guard origin != nil else { return }
        origin = nil
        editing(false)
    }
}

private struct TempoEntry: View {
    @Binding var bpm: Int
    @State private var text: String
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(bpm: Binding<Int>, initial: Int) {
        _bpm = bpm
        _text = State(initialValue: String(initial))
    }

    private var tempo: Int? {
        guard let value = Int(text), (4...999).contains(value) else { return nil }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Tempo").font(.headline)
            HStack {
                TextField("4–999", text: $text).focused($focused).accessibilityLabel("Beats per minute")
                Text("BPM").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    if let tempo { bpm = tempo; dismiss() }
                }.disabled(tempo == nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 264)
        .onAppear { focused = true }
    }
}

struct MeterEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var numerator: Int
    @State private var denominator: Int
    let apply: (MIDIMeter) -> Void

    init(meter: MIDIMeter, apply: @escaping (MIDIMeter) -> Void) {
        _numerator = State(initialValue: meter.numerator)
        _denominator = State(initialValue: meter.denominator)
        self.apply = apply
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Time Signature").font(.headline)
            HStack {
                Picker("Beats per bar", selection: $numerator) {
                    ForEach(1...16, id: \.self) { Text(String($0)).tag($0) }
                }
                Text("/").foregroundStyle(.secondary)
                Picker("Beat value", selection: $denominator) {
                    ForEach([2, 4, 8, 16], id: \.self) { Text(String($0)).tag($0) }
                }
            }
            Text("Changes the grid and metronome for all tracks. Notes and audio stay in place.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply(MIDIMeter(numerator, denominator)); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 380)
    }
}


private struct TrackHeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.frame(width: 22, height: 22)
            .background(.white.opacity(configuration.isPressed ? 0.16 : 0),
                        in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
    }
}

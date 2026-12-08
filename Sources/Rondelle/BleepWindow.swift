import AppKit
import AVFoundation
import SwiftUI

/// «Bleep»: parts chosen on the waveform (by hand, or from the words found in the file) covered by a beep or by silence,
/// heard before the copy is written.
@MainActor
enum BleepWindow {
    #if DEBUG
    /// Parts already drawn when the window opens, for `--show-window bleep`.
    static var testSpans: [Bleep.Span] = []
    /// Words already found, and the list open, for `--show-window bleep-words`.
    static var testWords: [Bleep.Word] = []
    static var testShowAll = true
    #endif

    static func open(_ urls: [URL]) {
        for url in urls.filter({ [.audio, .video].contains(FileKind($0)) }).prefix(4) {
            let model = BleepModel(url: url)
            ToolWindows.show(L("Bleep — %@", url.lastPathComponent),
                             tool: L("Bleep"), symbol: "speaker.badge.exclamationmark",
                             detail: url.lastPathComponent, size: NSSize(width: 700, height: 640),
                             BleepView(model: model))
        }
    }
}

@MainActor
final class BleepModel: ObservableObject {
    enum WordsState: Equatable { case idle, finding, found, failed(String) }

    let url: URL
    let isVideo: Bool
    /// The sound the window shows and plays: the file itself, or the sound taken out of the video.
    @Published private(set) var player: AudioWavePlayer?
    @Published private(set) var peaks: AudioWave.Peaks?
    @Published private(set) var error: String?
    @Published private(set) var working = false
    @Published var spans: [Bleep.Span] = [] { didSet { updateFilter() } }
    @Published var selected: Bleep.Span.ID?
    @Published var volume = 0.5 { didSet { updateFilter() } }
    /// The mode of the next part drawn by hand: the last one chosen.
    @Published var newMode = Bleep.Mode.beep
    @Published var language = SpeechLanguage.preferred
    @Published var terms = ""
    @Published private(set) var words: [Bleep.Word] = []
    @Published private(set) var wordsState = WordsState.idle
    /// «Vedi tutte le parole trovate»: the list of the words found, open or closed.
    @Published var showAllWords = false
    private var audio: URL?
    /// The video's sound, removed with the window.
    private var work: URL?
    private var tasks: [Task<Void, Never>] = []

    var duration: Double { peaks?.duration ?? 0 }
    var plan: Bleep.Plan { Bleep.Plan(spans: spans, volume: Float(volume), sampleRate: peaks?.sampleRate ?? 0) }

    init(url: URL) {
        self.url = url
        isVideo = FileKind(url) == .video
        #if DEBUG
        spans = BleepWindow.testSpans
        selected = spans.first?.id
        if !BleepWindow.testWords.isEmpty {
            words = BleepWindow.testWords
            wordsState = .found
            showAllWords = BleepWindow.testShowAll
        }
        #endif
    }

    func load() async {
        guard peaks == nil, error == nil, tasks.isEmpty else { return }
        let url = url, isVideo = isVideo
        let work = isVideo ? ArchiveOps.protectedZipWork.appendingPathComponent(UUID().uuidString, isDirectory: true) : nil
        self.work = work
        let task = Task.detached(priority: .userInitiated) { () throws -> (URL, AudioWave.Peaks) in
            var audio = url
            if let work {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                audio = work.appendingPathComponent("audio.caf")
                try await Bleep.extractAudio(url, to: audio)
            }
            return (audio, try AudioWave.peaks(of: audio))
        }
        tasks.append(Task { [weak self] in
            do {
                let (audio, peaks) = try await task.value
                guard let self else { return }
                self.audio = audio
                self.player = AudioWavePlayer(url: audio)
                self.peaks = peaks
                self.updateFilter()
            } catch is CancellationError {
            } catch {
                self?.error = error.localizedDescription
            }
        })
        _ = await tasks.last?.value
    }

    private func updateFilter() {
        player?.filter = spans.isEmpty ? nil : plan.filter
    }

    // MARK: Parts

    func remove(_ id: Bleep.Span.ID) {
        spans.removeAll { $0.id == id }
        if selected == id { selected = nil }
    }

    func setMode(_ mode: Bleep.Mode, of id: Bleep.Span.ID) {
        guard let i = spans.firstIndex(where: { $0.id == id }) else { return }
        spans[i].mode = mode
        newMode = mode
    }

    /// Adds parts found from words, joined with those that overlap them.
    func add(_ found: [Bleep.Span]) {
        guard !found.isEmpty else { return }
        spans = Bleep.merged(spans + found)
    }

    // MARK: Words

    func findWords() {
        guard let audio, wordsState != .finding else { return }
        player?.stop()
        wordsState = .finding
        let language = language
        tasks.append(Task { [weak self] in
            do {
                let found = try await WordFinder.words(in: audio, language: language)
                guard let self else { return }
                self.words = found
                self.wordsState = found.isEmpty ? .failed(L("Nessuna parola riconosciuta.")) : .found
            } catch is CancellationError {
                self?.wordsState = .idle
            } catch {
                self?.wordsState = .failed(error.localizedDescription)
            }
        })
    }

    func coverTerms() {
        add(Bleep.spans(for: words, matching: terms, duration: duration, mode: newMode))
    }

    func cover(_ word: Bleep.Word) {
        add(Bleep.spans(for: [word], matching: word.text, duration: duration, mode: newMode))
    }

    // MARK: Apply

    func apply(done: @escaping () -> Void) {
        guard !working, !spans.isEmpty, let audio else { return }
        working = true
        player?.stop()
        let url = url, spans = spans, volume = Float(volume), work = work
        let task = Task.detached(priority: .userInitiated) { () throws -> [URL] in
            try await FileNaming.cleaningUpOnFailure {
                if let work { return try await Bleep.renderVideo(url, audio: audio, spans: spans, volume: volume, work: work) }
                return try Bleep.render(url, spans: spans, volume: volume)
            }
        }
        tasks.append(Task { [weak self] in
            do {
                let outputs = try await task.value
                JobHistory.record("Bleep", outputs: outputs)
                Settings.reveal(outputs)
                if Settings.playSound { NSSound(named: "Glass")?.play() }
                CompletionAnimation.play()
                done()
            } catch is CancellationError {
            } catch {
                Notice.show(title: L("Bleep non applicato"), text: error.localizedDescription)
            }
            self?.working = false
        })
    }

    /// The window is closing: nothing keeps playing, reading or listening, and the video's sound is removed.
    func close() {
        player?.stop()
        tasks.forEach { $0.cancel() }
        if let work { try? FileManager.default.removeItem(at: work) }
    }
}

// MARK: View

struct BleepView: View {
    @ObservedObject var model: BleepModel
    @State private var hostView: NSView?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Trascina sulla forma d'onda per scegliere le parti da coprire")).font(.headline)
            if let player = model.player, let peaks = model.peaks {
                BleepEditor(model: model, player: player, peaks: peaks)
            } else if let error = model.error {
                Text(error).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L("Lettura della forma d'onda…")).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Button(L("Annulla")) { ToolWindows.close(containing: hostView) }
                    .rondelleButton()
                Spacer()
                if model.working { ProgressView().controlSize(.small) }
                Button(L("Applica")) { model.apply { ToolWindows.close(containing: hostView) } }
                    .rondelleProminentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.peaks == nil || model.spans.isEmpty || model.working)
            }
        }
        .padding(20)
        .background(WindowFinder(view: $hostView))
        .onChange(of: model.wordsState) { _ in fitWindow() }
        .onChange(of: model.showAllWords) { _ in fitWindow() }
        // Not while the waveform is read: the window would shrink to the progress line.
        .onChange(of: model.peaks != nil) { _ in fitWindow() }
        .task { await model.load() }
        .onDisappear { model.close() }
    }

    /// The window as tall as what it shows (the list of words open or closed), measured once SwiftUI has laid it out:
    /// the top edge stays where it is, the window stays on the screen.
    private func fitWindow() {
        DispatchQueue.main.async {
            guard let window = hostView?.window, let content = window.contentView else { return }
            let visible = window.screen?.visibleFrame ?? window.frame
            // The content runs under the title bar (full-size content view): its fitting size already holds that band.
            let chrome = window.frame.height - content.frame.height
            let target = min(content.fittingSize.height + chrome, visible.height)
            var frame = window.frame
            guard abs(target - frame.height) > 1 else { return }
            frame.origin.y = max(frame.maxY - target, visible.minY)
            frame.size.height = target
            window.setFrame(frame, display: true, animate: true)
        }
    }
}

private struct BleepEditor: View {
    @ObservedObject var model: BleepModel
    @ObservedObject var player: AudioWavePlayer
    let peaks: AudioWave.Peaks

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BleepWaveform(peaks: waveform, duration: model.duration, spans: $model.spans, selected: $model.selected,
                          newMode: model.newMode, position: player.position, onSeek: { player.seek(to: $0) })
                .frame(height: 96)
            spanList.frame(height: 104)
            HStack(spacing: 12) {
                Button { player.toggle(.output) } label: {
                    Label(player.playing == .output ? L("Ferma") : L("Ascolta il risultato"),
                          systemImage: player.playing == .output ? "stop.fill" : "play.fill")
                }
                .rondelleButton()
                Text(L("Volume del beep")).foregroundStyle(.secondary)
                Slider(value: $model.volume, in: 0...1).labelsHidden().frame(width: 160)
                Text("\(Int((model.volume * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                Spacer(minLength: 0)
            }
            Divider()
            words
        }
    }

    /// One row: the louder of the two sides, against the loudest peak.
    private var waveform: [Float] {
        let (l, r) = AudioWave.sidePeaks(peaks)
        let top = max(l.max() ?? 0, r.max() ?? 0, 0.0001)
        return zip(l, r).map { max($0, $1) / top }
    }

    private var spanList: some View {
        Group {
            if model.spans.isEmpty {
                Text(L("Nessuna parte da coprire. Trascina sulla forma d'onda, o trova le parole qui sotto."))
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.spans) { span in row(span) }
                    }
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
    }

    private func row(_ span: Bleep.Span) -> some View {
        HStack(spacing: 10) {
            Text("\(BleepWaveform.time(span.start)) – \(BleepWaveform.time(span.end))")
                .monospacedDigit().frame(width: 150, alignment: .leading)
            Picker("", selection: Binding(get: { span.mode }, set: { model.setMode($0, of: span.id) })) {
                Text(L("Beep")).tag(Bleep.Mode.beep)
                Text(L("Silenzio")).tag(Bleep.Mode.silence)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 170)
            Spacer(minLength: 0)
            Button { model.remove(span.id) } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help(L("Togli questa parte"))
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(model.selected == span.id ? Color.accentColor.opacity(0.15) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.selected = span.id }
    }

    @ViewBuilder private var words: some View {
        HStack(spacing: 10) {
            Button(L("Trova parole…")) { model.findWords() }
                .rondelleButton()
                .disabled(model.wordsState == .finding)
            Picker("", selection: $model.language) {
                ForEach(SpeechLanguage.allCases, id: \.self) { Text($0.name.capitalized).tag($0) }
            }
            .labelsHidden().frame(width: 120)
            if model.wordsState == .finding { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
        }
        switch model.wordsState {
        case .idle:
            Text(L("Le parole sono riconosciute da macOS su questo Mac; la prima volta chiede il permesso «Riconoscimento vocale»."))
                .font(.caption).foregroundStyle(.secondary)
        case .finding:
            Text(L("Ascolto del file…")).font(.caption).foregroundStyle(.secondary)
        case .failed(let message):
            Text(message).font(.caption).foregroundStyle(.secondary)
        case .found:
            Text(L("%@ parole trovate: clicca una parola per coprirla, o scrivi qui sotto quelle da coprire.", model.words.count))
                .font(.callout.weight(.medium))
            HStack(spacing: 8) {
                TextField(L("Parole da coprire, separate da virgole"), text: $model.terms)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.coverTerms() }
                Button(L("Copri")) { model.coverTerms() }
                    .rondelleButton()
                    .disabled(model.terms.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            DisclosureGroup(isExpanded: $model.showAllWords) {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 6)], alignment: .leading, spacing: 6) {
                        ForEach(model.words) { word in
                            Button { model.cover(word) } label: {
                                HStack(spacing: 4) {
                                    Text(word.text).lineLimit(1)
                                    Text(BleepWaveform.time(word.start)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .help(L("Copri questa parola"))
                        }
                    }
                }
                // A fixed height: the window takes its height from what it shows, and hundreds of words would make it
                // taller than the screen. The list scrolls inside instead.
                .frame(height: 260)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
            } label: {
                Text(L("Vedi tutte le parole trovate (%@)", model.words.count))
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { model.showAllWords.toggle() } }
            }
        }
    }
}

/// The waveform with the covered parts on it. Dragging on an empty place draws a part, dragging a part moves it, the
/// handles of the selected part widen or narrow it, a click selects a part or moves the playback position.
private struct BleepWaveform: View {
    let peaks: [Float]
    let duration: Double
    @Binding var spans: [Bleep.Span]
    @Binding var selected: Bleep.Span.ID?
    let newMode: Bleep.Mode
    let position: Double
    let onSeek: (Double) -> Void

    private enum Drag { case create(Bleep.Span.ID, anchor: Double), resize(Bleep.Span.ID, left: Bool), move(Bleep.Span.ID, offset: Double) }
    @State private var drag: Drag?
    private static let handle: CGFloat = 7

    static func time(_ seconds: Double) -> String {
        let tenths = Int((max(seconds, 0) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let x = { (t: Double) -> CGFloat in duration > 0 ? CGFloat(t / duration) * width : 0 }
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08))
                Canvas { context, size in
                    guard !peaks.isEmpty else { return }
                    let mid = size.height / 2, step = size.width / CGFloat(peaks.count)
                    var path = Path()
                    for (i, p) in peaks.enumerated() {
                        let h = max(CGFloat(p) * (mid - 2), 0.5)
                        path.addRect(CGRect(x: CGFloat(i) * step, y: mid - h, width: max(step, 1), height: h * 2))
                    }
                    context.fill(path, with: .color(.accentColor.opacity(0.85)))
                }
                ForEach(spans) { span in
                    let isSelected = span.id == selected
                    Rectangle()
                        .fill((span.mode == .beep ? Color.orange : Color.gray).opacity(isSelected ? 0.45 : 0.3))
                        .overlay(Rectangle().stroke(span.mode == .beep ? Color.orange : Color.gray, lineWidth: isSelected ? 2 : 1))
                        .frame(width: max(x(span.end) - x(span.start), 2), height: geo.size.height)
                        .offset(x: x(span.start))
                    if isSelected {
                        ForEach([span.start, span.end], id: \.self) { edge in
                            Capsule().fill(Color.orange).frame(width: 5, height: 26)
                                .offset(x: x(edge) - 2.5, y: geo.size.height / 2 - 13)
                        }
                    }
                }
                Rectangle().fill(Color.primary.opacity(0.75)).frame(width: 1.5, height: geo.size.height)
                    .offset(x: width * position)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in changed(value, width: width) }
                .onEnded { value in ended(value, width: width) })
        }
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        max(0, min(Double(x / width) * duration, duration))
    }

    private func span(at t: Double) -> Bleep.Span? { spans.last { t >= $0.start && t <= $0.end } }

    private func changed(_ value: DragGesture.Value, width: CGFloat) {
        guard duration > 0 else { return }
        let t = time(at: value.location.x, width: width)
        if drag == nil {
            let startX = value.startLocation.x
            if let id = selected, let s = spans.first(where: { $0.id == id }) {
                let left = CGFloat(s.start / duration) * width, right = CGFloat(s.end / duration) * width
                if abs(startX - left) <= Self.handle { drag = .resize(id, left: true) }
                else if abs(startX - right) <= Self.handle { drag = .resize(id, left: false) }
            }
            if drag == nil {
                guard abs(value.translation.width) >= 3 else { return }
                let t0 = time(at: startX, width: width)
                if let s = span(at: t0) {
                    drag = .move(s.id, offset: t0 - s.start)
                    selected = s.id
                } else {
                    let new = Bleep.Span(start: t0, end: t0, mode: newMode)
                    spans.append(new)
                    selected = new.id
                    drag = .create(new.id, anchor: t0)
                }
            }
        }
        switch drag {
        case let .create(id, anchor):
            update(id) { $0.start = min(anchor, t); $0.end = max(anchor, t) }
        case let .resize(id, left):
            update(id) { s in
                if left { s.start = min(t, s.end - 0.02) } else { s.end = max(t, s.start + 0.02) }
                s.start = max(0, s.start)
                s.end = min(duration, s.end)
            }
        case let .move(id, offset):
            update(id) { s in
                let length = s.end - s.start
                s.start = max(0, min(t - offset, duration - length))
                s.end = s.start + length
            }
        case nil:
            break
        }
    }

    private func ended(_ value: DragGesture.Value, width: CGFloat) {
        defer { drag = nil }
        guard duration > 0 else { return }
        switch drag {
        case let .create(id, _):
            // A part too short to hear is a slip of the hand.
            if let s = spans.first(where: { $0.id == id }), s.end - s.start < 0.03 { spans.removeAll { $0.id == id }; selected = nil }
            else { spans.sort { $0.start < $1.start } }
        case .resize, .move:
            spans.sort { $0.start < $1.start }
        case nil:
            let t = time(at: value.location.x, width: width)
            if let s = span(at: t) { selected = s.id } else {
                selected = nil
                onSeek(t / duration)
            }
        }
    }

    private func update(_ id: Bleep.Span.ID, _ change: (inout Bleep.Span) -> Void) {
        guard let i = spans.firstIndex(where: { $0.id == id }) else { return }
        change(&spans[i])
    }
}

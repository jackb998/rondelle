import AppKit
import SwiftUI

/// «Visualizzatore audio» window: the frame as it will be in the video (heard and seen with ▶), Style, Shape, Colour,
/// Background, the cover, the length, and «Crea visualizzazione», which hands the video to a progress card like any other job.
@MainActor
enum AudioVisualizerWindow {
    static func open(_ urls: [URL]) {
        for url in urls.filter({ FileKind($0) == .audio }).prefix(4) {
            let model = AudioVisualizerModel(url: url)
            ToolWindows.show(L("Visualizzatore audio — %@", url.lastPathComponent),
                             tool: L("Visualizzatore audio"), symbol: "waveform.path",
                             detail: url.lastPathComponent, size: NSSize(width: 560, height: 660),
                             AudioVisualizerView(model: model, player: model.player))
        }
    }

    /// The video of one file, in a progress card. Not private: the window and the test both start it.
    static func create(_ url: URL, look: AudioVisualizer.Look, shape: AudioVisualizer.Shape,
                       analysis: AudioVisualizer.Analysis?, start: Double = 0, length: Double? = nil) {
        let action = WheelAction.each("Visualizzatore", "waveform.path") { url in
            try await AudioVisualizer.render(url, look: look, shape: shape, analysis: analysis, start: start, length: length)
        }
        JobRunner.run(action, urls: [url])
    }
}

@MainActor
final class AudioVisualizerModel: ObservableObject {
    let url: URL
    let player: AudioWavePlayer
    @Published private(set) var analysis: AudioVisualizer.Analysis?
    @Published private(set) var error: String?
    @Published var style = AudioVisualizer.Style(rawValue: UserDefaults.standard.string(forKey: "visualizerStyle") ?? "") ?? .waveform {
        didSet { UserDefaults.standard.set(style.rawValue, forKey: "visualizerStyle") }
    }
    @Published var shape = AudioVisualizer.Shape(rawValue: UserDefaults.standard.string(forKey: "visualizerShape") ?? "") ?? .landscape {
        didSet { UserDefaults.standard.set(shape.rawValue, forKey: "visualizerShape") }
    }
    @Published var palette = AudioVisualizer.Palette(rawValue: UserDefaults.standard.string(forKey: "visualizerPalette") ?? "") ?? .orange {
        didSet { UserDefaults.standard.set(palette.rawValue, forKey: "visualizerPalette") }
    }
    @Published var background = AudioVisualizer.Background(rawValue: UserDefaults.standard.string(forKey: "visualizerBackground") ?? "") ?? .black {
        didSet { UserDefaults.standard.set(background.rawValue, forKey: "visualizerBackground") }
    }
    @Published var showCover = UserDefaults.standard.bool(forKey: "visualizerCover") {
        didSet { UserDefaults.standard.set(showCover, forKey: "visualizerCover") }
    }
    /// Seconds of the video from the preview's point, 0 for the whole file.
    @Published var length = UserDefaults.standard.integer(forKey: "visualizerLength") {
        didSet { UserDefaults.standard.set(length, forKey: "visualizerLength") }
    }
    static let lengths = [0, 15, 30, 60]
    /// The file's cover art, and the same blurred (made once).
    @Published private(set) var cover: CGImage?
    private var backdrop: CGImage?
    private var task: Task<AudioVisualizer.Analysis, Error>?

    var look: AudioVisualizer.Look {
        AudioVisualizer.Look(style: style, palette: palette, background: background, cover: cover, showCover: showCover, backdrop: backdrop)
    }

    /// The stretch the video will hold: from the preview's point (moved back so that it fits), or all of it.
    var stretch: (start: Double, length: Double?) {
        guard length > 0, let analysis, Double(length) < analysis.duration else { return (0, nil) }
        let start = min(player.position * analysis.duration, analysis.duration - Double(length))
        return (max(0, start), Double(length))
    }

    init(url: URL) {
        self.url = url
        player = AudioWavePlayer(url: url)
    }

    func load() async {
        guard analysis == nil, task == nil else { return }
        let url = url
        let task = Task.detached(priority: .userInitiated) { try AudioVisualizer.analyze(url) }
        self.task = task
        if let image = await AudioVisualizer.cover(of: url) {
            backdrop = await Task.detached(priority: .userInitiated) { AudioVisualizer.backdrop(of: image) }.value
            cover = image
        }
        do {
            let result = try await task.value
            analysis = result
            // The still preview opens where the sound is fullest.
            player.seek(to: Double(result.liveliestFrame) / Double(max(result.frames, 1)))
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The preview at the player's position, `width` points wide.
    func preview(width: CGFloat, scale: CGFloat) -> CGImage? {
        guard let analysis else { return nil }
        let full = shape.size
        let pixels = CGSize(width: (width * scale).rounded(), height: (width * scale * full.height / full.width).rounded())
        guard pixels.width >= 1, pixels.height >= 1,
              let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // Drawn at the video's size, scaled down: the preview is the video, smaller.
        context.scaleBy(x: pixels.width / full.width, y: pixels.height / full.height)
        AudioVisualizer.draw(context, size: full, look: look, analysis: analysis, time: player.position * analysis.duration)
        return context.makeImage()
    }

    func create(done: () -> Void) {
        player.stop()
        let stretch = stretch
        AudioVisualizerWindow.create(url, look: look, shape: shape, analysis: analysis, start: stretch.start, length: stretch.length)
        done()
    }

    func close() {
        player.stop()
        task?.cancel()
    }
}

struct AudioVisualizerView: View {
    @ObservedObject var model: AudioVisualizerModel
    @ObservedObject var player: AudioWavePlayer
    @State private var hostView: NSView?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            preview.frame(maxWidth: .infinity, maxHeight: .infinity)
            setting(L("Stile")) {
                Picker("", selection: $model.style) {
                    ForEach(AudioVisualizer.Style.allCases, id: \.self) { Text(L($0.title)).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            setting(L("Forma")) {
                Picker("", selection: $model.shape) {
                    ForEach(AudioVisualizer.Shape.allCases, id: \.self) { Text("\(L($0.title)) · \($0.ratio)").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            setting(L("Colore")) {
                Picker("", selection: $model.palette) {
                    ForEach(AudioVisualizer.Palette.allCases, id: \.self) { Text(L($0.title)).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            setting(L("Sfondo")) {
                Picker("", selection: $model.background) {
                    ForEach(AudioVisualizer.Background.allCases.filter { $0 != .cover || model.cover != nil }, id: \.self) {
                        Text(L($0.title)).tag($0)
                    }
                }
                .labelsHidden().fixedSize()
            }
            setting(L("Copertina")) {
                Toggle(L("Nel video"), isOn: $model.showCover)
                    .disabled(model.cover == nil)
                    .help(model.cover == nil ? L("Il file non ha una copertina") : L("La copertina del brano al centro o in alto a sinistra"))
            }
            setting(L("Durata")) {
                HStack(spacing: 8) {
                    if let length = model.stretch.length, model.length > 0 {
                        Text(L("da %@ a %@", time(model.stretch.start), time(model.stretch.start + length)))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    Picker("", selection: $model.length) {
                        ForEach(AudioVisualizerModel.lengths, id: \.self) { Text($0 == 0 ? L("Tutto il brano") : L("%d s", $0)).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            Divider()
            HStack {
                Button { player.toggle(.output) } label: {
                    Label(player.playing == .output ? L("Ferma") : L("Ascolta"),
                          systemImage: player.playing == .output ? "stop.fill" : "play.fill")
                }
                .rondelleButton()
                .disabled(model.analysis == nil)
                Spacer()
                Button(L("Crea visualizzazione")) { model.create { ToolWindows.close(containing: hostView) } }
                    .rondelleProminentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.analysis == nil)
            }
        }
        .padding(20)
        .background(WindowFinder(view: $hostView))
        .task { await model.load() }
        .onDisappear { model.close() }
    }

    @ViewBuilder private var preview: some View {
        if let error = model.error {
            Text(error).foregroundStyle(.secondary)
        } else if model.analysis != nil {
            GeometryReader { geo in
                let full = model.shape.size
                let fit = min(geo.size.width, geo.size.height * full.width / full.height)
                let height = fit * full.height / full.width
                Group {
                    if let image = model.preview(width: fit, scale: displayScale) {
                        Image(decorative: image, scale: displayScale)
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                                player.seek(to: fit > 0 ? Double(value.location.x / fit) : 0)
                            })
                            .help(L("Clic: sposta l'anteprima in quel punto del brano"))
                    }
                }
                .frame(width: fit, height: height)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("Lettura dell'audio…")).foregroundStyle(.secondary)
            }
        }
    }

    private func time(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func setting<Content: View>(_ name: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(name).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            content()
        }
    }
}

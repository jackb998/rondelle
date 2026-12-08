import AppKit
import AVFoundation
import SwiftUI

/// «Converti canali audio»: mono or stereo, the volume of each side, heard before it is written.
@MainActor
enum AudioChannelsWindow {
    static func open(_ urls: [URL]) {
        for url in urls.filter({ FileKind($0) == .audio }).prefix(4) {
            let model = AudioChannelsModel(url: url)
            ToolWindows.show(L("Converti canali audio — %@", url.lastPathComponent),
                             tool: L("Converti canali audio"), symbol: "speaker.wave.2",
                             detail: url.lastPathComponent, size: NSSize(width: 620, height: 470),
                             AudioChannelsView(model: model, player: model.player))
        }
    }
}

@MainActor
final class AudioChannelsModel: ObservableObject {
    let url: URL
    let player: AudioWavePlayer
    /// Channels of the file, read from its header (0 if it can't be read).
    let sourceChannels: Int
    @Published private(set) var peaks: AudioWave.Peaks?
    @Published private(set) var error: String?
    @Published private(set) var working = false
    @Published var stereo: Bool { didSet { player.mix = mix } }
    @Published var left = 1.0 { didSet { player.mix = mix } }
    @Published var right = 1.0 { didSet { player.mix = mix } }
    private var peaksTask: Task<AudioWave.Peaks, Error>?
    private var renderTask: Task<[URL], Error>?

    var mix: AudioWave.Mix { AudioWave.Mix(stereo: stereo, left: Float(left), right: Float(right)) }

    init(url: URL) {
        self.url = url
        player = AudioWavePlayer(url: url)
        sourceChannels = (try? AVAudioFile(forReading: url)).map { Int($0.processingFormat.channelCount) } ?? 0
        // The other way round from the file: a stereo file is opened on Mono, the others on Stereo.
        stereo = sourceChannels != 2
        player.mix = mix
    }

    func load() async {
        guard peaks == nil, peaksTask == nil else { return }
        let url = url
        let task = Task.detached(priority: .userInitiated) { try AudioWave.peaks(of: url) }
        peaksTask = task
        do {
            peaks = try await task.value
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Writes the copy; `done` runs once it is there.
    func apply(done: @escaping () -> Void) {
        guard !working else { return }
        working = true
        player.stop()
        let url = url, mix = mix
        let task = Task.detached(priority: .userInitiated) {
            try await FileNaming.cleaningUpOnFailure { try AudioWave.render(url, mix: mix) }
        }
        renderTask = task
        Task {
            do {
                let outputs = try await task.value
                JobHistory.record("Canali", outputs: outputs)
                Settings.reveal(outputs)
                if Settings.playSound { NSSound(named: "Glass")?.play() }
                CompletionAnimation.play()
                done()
            } catch is CancellationError {
            } catch {
                Notice.show(title: L("Canali non convertiti"), text: error.localizedDescription)
            }
            working = false
        }
    }

    /// The window is closing: nothing keeps playing or reading.
    func close() {
        player.stop()
        peaksTask?.cancel()
        renderTask?.cancel()
    }
}

struct AudioChannelsView: View {
    @ObservedObject var model: AudioChannelsModel
    @ObservedObject var player: AudioWavePlayer
    @State private var hostView: NSView?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Anteprima dei canali in uscita")).font(.headline)
            preview.frame(height: 128, alignment: .top)
            if let note {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            setting(L("Uscita")) {
                Picker("", selection: $model.stereo) {
                    Text(L("Mono")).tag(false)
                    Text(L("Stereo")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 200)
            }
            setting(L("Volume sinistro")) { volume($model.left) }
            setting(L("Volume destro")) { volume($model.right) }
            setting(L("Anteprima")) {
                Button { player.toggle(.output) } label: {
                    Label(player.playing == .output ? L("Ferma") : L("Ascolta il risultato"),
                          systemImage: player.playing == .output ? "stop.fill" : "play.fill")
                }
                .rondelleButton()
                .disabled(model.peaks == nil)
            }
            Spacer(minLength: 0)
            Divider()
            HStack {
                Button(L("Annulla")) { ToolWindows.close(containing: hostView) }
                    .rondelleButton()
                Spacer()
                if model.working { ProgressView().controlSize(.small) }
                Button(L("Applica")) { model.apply { ToolWindows.close(containing: hostView) } }
                    .rondelleProminentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.peaks == nil || model.working)
            }
        }
        .padding(20)
        .background(WindowFinder(view: $hostView))
        .task { await model.load() }
        .onDisappear { model.close() }
    }

    @ViewBuilder private var preview: some View {
        if let error = model.error {
            Text(error).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let peaks = model.peaks {
            VStack(spacing: 12) {
                ForEach(Array(model.mix.previewRows(peaks).enumerated()), id: \.offset) { index, row in
                    AudioWaveRow(label: row.label, peaks: row.peaks, position: player.position,
                                 playing: player.playing == .channel(index),
                                 onPlay: { player.toggle(.channel(index)) },
                                 onSeek: { player.seek(to: $0) })
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L("Lettura della forma d'onda…")).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var note: String? {
        switch model.sourceChannels {
        case 1: return L("File mono: lo stesso suono a sinistra e a destra.")
        case let n where n > 2: return L("File a %@ canali: il 1°, il 3°… vanno a sinistra, il 2°, il 4°… a destra.", n)
        default: return nil
        }
    }

    private func volume(_ value: Binding<Double>) -> some View {
        HStack(spacing: 8) {
            Slider(value: value, in: 0...1).labelsHidden().frame(width: 300)
            Text("\(Int((value.wrappedValue * 100).rounded()))%").monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }

    /// A setting's name beside its control.
    private func setting<Content: View>(_ name: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(name).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }
}

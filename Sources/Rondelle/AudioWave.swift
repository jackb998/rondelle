import Accelerate
import AppKit
import AVFoundation
import SwiftUI

/// Shared pieces of the audio tool windows (Channels, and the ones that follow): the peaks of each channel for a waveform,
/// the left/right reading of any file, the channel mix and its rendering, a player for one channel or the mix, and the
/// waveform row. Everything is read in blocks, so an hour of audio costs no more memory than a minute.
enum AudioWave {
    /// The loudest sample of each slice of the file, per channel, from 0 to 1.
    struct Peaks: Sendable, Equatable {
        var channels: [[Float]]
        var frames: AVAudioFramePosition
        var sampleRate: Double
        var duration: Double { sampleRate > 0 ? Double(frames) / sampleRate : 0 }
        var channelCount: Int { channels.count }
    }

    /// Changes the two output channels of a block before it is played: `firstFrame` is where the block starts in the file.
    /// «Bleep» uses it to play its covered parts.
    typealias Filter = @Sendable (_ data: UnsafePointer<UnsafeMutablePointer<Float>>, _ channels: Int, _ frames: Int,
                                  _ firstFrame: AVAudioFramePosition) -> Void

    /// Frames read at a time, by the peaks, the renderer and the player.
    static let block: AVAudioFrameCount = 1 << 16

    /// Reads the whole file once, `buckets` peaks per channel. Stops at «Annulla» (task cancellation).
    static func peaks(of url: URL, buckets: Int = 600) throws -> Peaks {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let channels = Int(format.channelCount), total = file.length
        guard channels > 0, total > 0 else { throw OpError.unreadable(url) }
        let count = max(1, min(buckets, Int(total)))
        var out = Array(repeating: Array(repeating: Float(0), count: count), count: channels)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block) else { throw OpError.failed(L("buffer audio")) }
        var position: Int64 = 0
        while file.framePosition < total {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: block)
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            var i = 0
            while i < n {
                // The frames of this block that fall in the same bucket.
                let bucket = min(Int((position + Int64(i)) * Int64(count) / total), count - 1)
                let nextStart = (Int64(bucket + 1) * total + Int64(count) - 1) / Int64(count) - position
                let end = min(n, max(Int(nextStart), i + 1))
                for ch in 0..<channels {
                    var peak: Float = 0
                    vDSP_maxmgv(data[ch] + i, 1, &peak, vDSP_Length(end - i))
                    out[ch][bucket] = max(out[ch][bucket], min(peak, 1))
                }
                i = end
            }
            position += Int64(n)
        }
        return Peaks(channels: out, frames: total, sampleRate: format.sampleRate)
    }

    /// Left and right of one frame: a mono file is the same on both sides; past two channels, the even channels
    /// (1st, 3rd, 5th…) average into the left and the odd ones into the right.
    @inline(__always)
    static func sides(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frame i: Int) -> (Float, Float) {
        switch channels {
        case 1: return (data[0][i], data[0][i])
        case 2: return (data[0][i], data[1][i])
        default:
            var l: Float = 0, r: Float = 0
            for ch in 0..<channels { if ch % 2 == 0 { l += data[ch][i] } else { r += data[ch][i] } }
            return (l / Float((channels + 1) / 2), r / Float(channels / 2))
        }
    }

    /// The same for the peaks shown in the window (one waveform per side).
    static func sidePeaks(_ peaks: Peaks) -> (left: [Float], right: [Float]) {
        let c = peaks.channels
        switch c.count {
        case 0: return ([], [])
        case 1: return (c[0], c[0])
        case 2: return (c[0], c[1])
        default:
            func average(_ rows: [[Float]]) -> [Float] {
                guard let first = rows.first else { return [] }
                return first.indices.map { i in rows.map { $0[i] }.reduce(0, +) / Float(rows.count) }
            }
            return (average(c.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)),
                    average(c.enumerated().filter { $0.offset % 2 == 1 }.map(\.element)))
        }
    }

    /// What comes out: mono or stereo, and the volume of each side (0…1).
    struct Mix: Sendable, Equatable {
        var stereo = true
        var left: Float = 1
        var right: Float = 1

        /// One frame. In mono the two sides are averaged by their volumes: left alone at 100% is the left as it is.
        @inline(__always)
        func apply(_ l: Float, _ r: Float) -> (Float, Float) {
            if stereo { return (l * left, r * right) }
            let m = (l * left + r * right) / max(left + right, 1)
            return (m, m)
        }

        /// The rows of the window: L and R, or a single mono row (an upper bound of its peaks). Drawn against the loudest
        /// peak of the file, so a quiet recording still fills the row at 100%.
        func previewRows(_ peaks: Peaks) -> [(label: String, peaks: [Float])] {
            let (l, r) = AudioWave.sidePeaks(peaks)
            let scale = 1 / max(l.max() ?? 0, r.max() ?? 0, 0.0001)
            if stereo { return [(L("S"), l.map { $0 * left * scale }), (L("D"), r.map { $0 * right * scale })] }
            let d = max(left + right, 1)
            return [(L("M"), zip(l, r).map { min(($0 * left + $1 * right) / d * scale, 1) })]
        }
    }

    /// Writes the mixed copy next to the original: same format for WAV, AIFF, CAF and FLAC, M4A otherwise (MP3 included).
    static func render(_ url: URL, mix: Mix) throws -> [URL] {
        let input = try AVAudioFile(forReading: url)
        let format = input.processingFormat
        let channels = Int(format.channelCount)
        let outChannels: AVAudioChannelCount = mix.stereo ? 2 : 1
        guard channels > 0,
              let outFormat = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: outChannels),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block),
              let result = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: block) else { throw OpError.failed(L("buffer audio")) }
        return try MediaOps.rewrite(url, suffix: mix.stereo ? "stereo" : "mono", channels: outChannels, sampleRate: format.sampleRate) { output in
            while input.framePosition < input.length {
                try Task.checkCancellation()
                try input.read(into: buffer, frameCount: block)
                let n = Int(buffer.frameLength)
                guard n > 0, let src = buffer.floatChannelData, let dst = result.floatChannelData else { break }
                for i in 0..<n {
                    let (l, r) = sides(src, channels: channels, frame: i)
                    let (a, b) = mix.apply(l, r)
                    dst[0][i] = max(-1, min(a, 1))
                    if mix.stereo { dst[1][i] = max(-1, min(b, 1)) }
                }
                result.frameLength = buffer.frameLength
                try output.write(from: result)
            }
        }
    }
}

// MARK: Player

/// Plays one output channel (in both ears) or the whole mix, from any point, reading the file in blocks as it goes.
@MainActor
final class AudioWavePlayer: ObservableObject {
    enum Source: Equatable { case channel(Int), output }

    @Published private(set) var playing: Source?
    /// Where playback is or starts, 0…1.
    @Published private(set) var position: Double = 0
    /// Changes reach what is playing within a fraction of a second (the blocks already queued).
    var mix = AudioWave.Mix() { didSet { stream?.setMix(mix) } }
    /// Applied after the mix, also within a fraction of a second.
    var filter: AudioWave.Filter? { didSet { stream?.setFilter(filter) } }

    private let url: URL
    /// Not private: the test turns its volume down.
    let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var stream: AudioWaveStream?
    private var timer: Timer?
    private var startFrame: AVAudioFramePosition = 0

    init(url: URL) { self.url = url }

    func toggle(_ source: Source) {
        if playing == source { stop() } else { play(source, from: position) }
    }

    /// A click on a waveform: playback moves there, or starts from there next time.
    func seek(to fraction: Double) {
        position = max(0, min(fraction, 1))
        if let playing { play(playing, from: position) }
    }

    func play(_ source: Source, from fraction: Double) {
        halt()
        do {
            let stream = try AudioWaveStream(url: url, source: source, mix: mix, filter: filter,
                                         from: fraction >= 0.999 ? 0 : fraction, node: node)
            if engine.attachedNodes.contains(node) == false { engine.attach(node) }
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: engine.mainMixerNode, format: stream.format)
            if !engine.isRunning { try engine.start() }
            self.stream = stream
            startFrame = stream.start
            stream.begin()
            node.play()
            playing = source
            timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } catch {
            stop()
            Notice.show(title: L("Impossibile ascoltare"), text: error.localizedDescription)
        }
    }

    func stop() {
        halt()
        playing = nil
    }

    private func halt() {
        timer?.invalidate()
        timer = nil
        stream?.cancel()
        node.stop()
        stream = nil
    }

    private func tick() {
        guard let stream else { return }
        if let renderTime = node.lastRenderTime, let time = node.playerTime(forNodeTime: renderTime), stream.total > 0 {
            position = min(Double(startFrame + time.sampleTime) / Double(stream.total), 1)
        }
        if stream.finished {
            stop()
            position = 0
        }
    }
}

/// Feeds the player node block by block on its own queue; a few blocks are always queued ahead.
final class AudioWaveStream: @unchecked Sendable {
    let format: AVAudioFormat
    let start: AVAudioFramePosition
    let total: AVAudioFramePosition
    private let file: AVAudioFile
    private let source: AudioWavePlayer.Source
    private let node: AVAudioPlayerNode
    private let queue = DispatchQueue(label: "rondelle.audio.stream")
    private let lock = NSLock()
    private var mix: AudioWave.Mix
    private var filter: AudioWave.Filter?
    private var cancelled = false
    private var endOfFile = false
    private var pending = 0
    private var done = false
    /// A quarter of a second per block: a change of volume is heard quickly.
    private let frames: AVAudioFrameCount

    var finished: Bool { locked { done } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    init(url: URL, source: AudioWavePlayer.Source, mix: AudioWave.Mix, filter: AudioWave.Filter? = nil,
         from fraction: Double, node: AVAudioPlayerNode) throws {
        file = try AVAudioFile(forReading: url)
        guard file.processingFormat.channelCount > 0, file.length > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: file.processingFormat.sampleRate, channels: 2) else {
            throw OpError.unreadable(url)
        }
        self.format = format
        self.source = source
        self.mix = mix
        self.filter = filter
        self.node = node
        total = file.length
        start = AVAudioFramePosition(Double(total) * max(0, min(fraction, 1)))
        frames = AVAudioFrameCount(max(1024, format.sampleRate / 4))
        file.framePosition = start
    }

    func setMix(_ mix: AudioWave.Mix) { locked { self.mix = mix } }

    func setFilter(_ filter: AudioWave.Filter?) { locked { self.filter = filter } }

    func cancel() { locked { cancelled = true } }

    func begin() { queue.async { for _ in 0..<4 { self.scheduleNext() } } }

    private func scheduleNext() {
        let (stop, mix, filter) = locked { (cancelled || endOfFile, self.mix, self.filter) }
        guard !stop else { return }
        let input = file.processingFormat
        let first = file.framePosition
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              (try? file.read(into: buffer, frameCount: frames)) != nil,
              buffer.frameLength > 0, let src = buffer.floatChannelData, let dst = out.floatChannelData else {
            locked {
                endOfFile = true
                if pending == 0 { done = true }
            }
            return
        }
        let channels = Int(input.channelCount)
        for i in 0..<Int(buffer.frameLength) {
            let (l, r) = AudioWave.sides(src, channels: channels, frame: i)
            var (a, b) = mix.apply(l, r)
            switch source {
            case .channel(0): b = a
            case .channel: a = b
            case .output: break
            }
            dst[0][i] = a
            dst[1][i] = b
        }
        filter?(dst, 2, Int(buffer.frameLength), first)
        out.frameLength = buffer.frameLength
        locked { pending += 1 }
        node.scheduleBuffer(out, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                let last = self.locked { () -> Bool in
                    self.pending -= 1
                    if self.endOfFile && self.pending == 0 { self.done = true }
                    return self.done || self.cancelled
                }
                if !last { self.scheduleNext() }
            }
        }
    }
}

// MARK: Waveform row

/// One channel: its label, the waveform with the playback position (a click moves it), and ▶ to hear it.
struct AudioWaveRow: View {
    let label: String
    let peaks: [Float]
    let position: Double
    let playing: Bool
    let onPlay: () -> Void
    let onSeek: (Double) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(.headline.monospaced()).foregroundStyle(.secondary).frame(width: 18)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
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
                    Rectangle().fill(Color.primary.opacity(0.75)).frame(width: 1.5)
                        .offset(x: geo.size.width * position)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                    onSeek(geo.size.width > 0 ? Double(value.location.x / geo.size.width) : 0)
                })
            }
            .frame(height: 56)
            Button(action: onPlay) {
                Image(systemName: playing ? "stop.fill" : "play.fill").frame(width: 16)
            }
            .rondelleButton()
            .help(playing ? L("Ferma") : L("Ascolta questo canale"))
        }
    }
}

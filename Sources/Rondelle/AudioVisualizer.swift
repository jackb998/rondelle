import Accelerate
import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import ImageIO

/// «Visualizzatore audio»: an MP4 (H.264 + AAC) where bars move with the sound of an audio file.
/// The file is read twice in blocks: once for the levels of every video frame (`analyze`), once for its sound (`render`),
/// so an hour of audio costs a few megabytes of levels and nothing more.
enum AudioVisualizer {
    enum Style: String, CaseIterable, Sendable {
        /// Bars above and below the middle, the sound of the last and next seconds scrolling past.
        case waveform
        /// The spectrum, low notes on the left, rising from the bottom.
        case bars
        /// The spectrum as bars growing both ways from the middle line.
        case mirror
        /// The spectrum as one smooth line, the area under it filled.
        case line
        /// The spectrum on a ring.
        case circle
        /// Three rings that swell with the low, middle and high notes.
        case rings
        /// The wave itself, the last twentieth of a second.
        case oscilloscope
        /// The last five seconds of spectrum: low notes at the bottom, time scrolling to the left.
        case spectrogram
        /// Dots thrown out of a pulsing core, more when the sound is loud and a burst on every beat.
        case particles

        /// Italian key of its name.
        var title: String {
            switch self {
            case .waveform: return "Forma d'onda"
            case .bars: return "Barre"
            case .mirror: return "Specchio"
            case .line: return "Linea"
            case .circle: return "Cerchio"
            case .rings: return "Anelli"
            case .oscilloscope: return "Oscilloscopio"
            case .spectrogram: return "Spettrogramma"
            case .particles: return "Particelle"
            }
        }

        /// The styles drawn around the middle hold the cover inside, this many short sides wide (radius); the others
        /// show it in the top left corner.
        var coverRadius: CGFloat? {
            switch self {
            case .circle: return 0.17
            case .rings: return 0.12
            case .particles: return 0.1
            default: return nil
            }
        }
    }

    enum Shape: String, CaseIterable, Sendable {
        case landscape, square, portrait

        var size: CGSize {
            switch self {
            case .landscape: return CGSize(width: 1920, height: 1080)
            case .square: return CGSize(width: 1080, height: 1080)
            case .portrait: return CGSize(width: 1080, height: 1920)
            }
        }

        /// Italian key of its name, and the ratio shown after it.
        var title: String {
            switch self {
            case .landscape: return "Orizzontale"
            case .square: return "Quadrato"
            case .portrait: return "Verticale"
            }
        }

        var ratio: String {
            switch self {
            case .landscape: return "16:9"
            case .square: return "1:1"
            case .portrait: return "9:16"
            }
        }
    }

    enum Palette: String, CaseIterable, Sendable {
        case orange, contrast, blue, green, pink, gradient

        /// Italian key of its name.
        var title: String {
            switch self {
            case .orange: return "Arancione"
            case .contrast: return "Bianco o nero"
            case .blue: return "Azzurro"
            case .green: return "Verde"
            case .pink: return "Rosa"
            case .gradient: return "Sfumatura"
            }
        }

        private static let stops: [(CGFloat, CGFloat, CGFloat)] = [(1, 0.36, 0), (1, 0.25, 0.55), (0.55, 0.35, 1)]

        /// The colour at `t` (0…1, left to right or low to high notes). «Bianco o nero» is white, black on white.
        func color(at t: CGFloat, on background: Background) -> CGColor {
            switch self {
            case .orange: return AudioVisualizer.color
            case .contrast: return CGColor(gray: background == .white ? 0 : 1, alpha: 1)
            case .blue: return CGColor(red: 0.2, green: 0.67, blue: 1, alpha: 1)
            case .green: return CGColor(red: 0.2, green: 0.85, blue: 0.45, alpha: 1)
            case .pink: return CGColor(red: 1, green: 0.3, blue: 0.6, alpha: 1)
            case .gradient:
                let x = max(0, min(t, 1)) * CGFloat(Self.stops.count - 1)
                let i = min(Int(x), Self.stops.count - 2), f = x - CGFloat(i)
                let (a, b) = (Self.stops[i], Self.stops[i + 1])
                return CGColor(red: a.0 + (b.0 - a.0) * f, green: a.1 + (b.1 - a.1) * f, blue: a.2 + (b.2 - a.2) * f, alpha: 1)
            }
        }

        /// Left to right, for the lines and areas of «Sfumatura».
        var gradient: CGGradient? {
            guard self == .gradient else { return nil }
            return CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: Self.stops.map { CGColor(red: $0.0, green: $0.1, blue: $0.2, alpha: 1) } as CFArray,
                              locations: [0, 0.5, 1])
        }
    }

    enum Background: String, CaseIterable, Sendable {
        case black, white, cover

        /// Italian key of its name.
        var title: String {
            switch self {
            case .black: return "Nero"
            case .white: return "Bianco"
            case .cover: return "Copertina"
            }
        }
    }

    /// How a frame looks: the style, its colour, what is behind it, and the file's cover art in it.
    struct Look: @unchecked Sendable {
        var style: Style
        var palette: Palette = .orange
        var background: Background = .black
        /// The file's cover art, when it has one.
        var cover: CGImage?
        var showCover = false
        /// The cover blurred, for «Sfondo: Copertina» (made once: `backdrop(of:)`).
        var backdrop: CGImage?

        init(style: Style, palette: Palette = .orange, background: Background = .black, cover: CGImage? = nil,
             showCover: Bool = false, backdrop: CGImage? = nil) {
            self.style = style
            self.palette = palette
            self.cover = cover
            self.showCover = showCover && cover != nil
            self.backdrop = background == .cover ? (backdrop ?? cover.flatMap(AudioVisualizer.backdrop)) : nil
            // Without a cover there is nothing to blur: black.
            self.background = background == .cover && self.backdrop == nil ? .black : background
        }

        func color(_ t: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
            let c = palette.color(at: t, on: background)
            return alpha >= 1 ? c : (c.copy(alpha: alpha) ?? c)
        }
    }

    static let fps: Int32 = 30
    /// Spectrum bands, log-spaced from 40 Hz to 16 kHz.
    static let bands = 48
    /// Seconds of sound in one bar of «Forma d'onda», and bars on each side of «now».
    static let barSeconds = 1.0 / 12
    static let barsAround = 24
    /// Samples per second of the wave kept for «Oscilloscopio» (an hour is about 43 MB).
    static let waveRate = 6000.0
    /// The colour of the bars, on black.
    static let color = CGColor(red: 1, green: 0.36, blue: 0, alpha: 1)

    /// The levels of a file, 0…1: `spectrum` has `bands` values per video frame (already smoothed: quick to rise,
    /// slow to fall), `envelope` one value per `barSeconds`, `wave` the mono sound at `waveRate` (its loudest
    /// sample is `wavePeak` of the full scale).
    struct Analysis: Sendable {
        var spectrum: [Float]
        var frames: Int
        var envelope: [Float]
        var duration: Double
        var wave: [Int16] = []
        var wavePeak: Float = 1

        func levels(frame: Int) -> ArraySlice<Float> {
            guard frames > 0 else { return [] }
            let f = max(0, min(frame, frames - 1))
            return spectrum[(f * AudioVisualizer.bands)..<((f + 1) * AudioVisualizer.bands)]
        }

        /// The mean level of the bands `range` at `frame` (0 outside the file).
        func mean(_ range: Range<Int>, frame: Int) -> CGFloat {
            guard frame >= 0, frame < frames, !range.isEmpty else { return 0 }
            let all = levels(frame: frame)
            return CGFloat(range.reduce(Float(0)) { $0 + all[all.startIndex + $1] } / Float(range.count))
        }

        /// The wave at sample `i`, -1…1 of the loudest sample (0 outside the file).
        func sample(_ i: Int) -> CGFloat {
            guard i >= 0, i < wave.count else { return 0 }
            return CGFloat(Float(wave[i]) / 32767 / max(wavePeak, 0.0001))
        }

        /// The frame where the spectrum is fullest, past the first two seconds when the file is long enough (so that
        /// «Forma d'onda» has sound on both sides): the still preview opens there.
        var liveliestFrame: Int {
            guard frames > 0 else { return 0 }
            let from = min(2 * Int(AudioVisualizer.fps), frames / 2)
            var best = from, top: Float = -1
            for f in from..<frames {
                let sum = levels(frame: f).reduce(0, +)
                if sum > top { top = sum; best = f }
            }
            return best
        }
    }

    // MARK: Cover

    /// The cover art in the file's tags (ID3, iTunes, Vorbis), if any.
    static func cover(of url: URL) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        var items = (try? await asset.load(.commonMetadata)) ?? []
        if items.isEmpty { items = (try? await asset.load(.metadata)) ?? [] }
        for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork)
            + items.filter({ $0.commonKey == .commonKeyArtwork }) {
            if let data = try? await item.load(.dataValue),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return image }
        }
        return nil
    }

    /// The cover, small and blurred, to fill the frame behind the bars.
    static func backdrop(of cover: CGImage) -> CGImage? {
        let scale = min(1, 256 / CGFloat(max(cover.width, cover.height, 1)))
        let image = CIImage(cgImage: cover).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let extent = image.extent
        let blurred = image.clampedToExtent().applyingGaussianBlur(sigma: Double(max(extent.width, extent.height)) * 0.05).cropped(to: extent)
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(blurred, from: extent)
    }

    // MARK: Analysis

    static func analyze(_ url: URL) throws -> Analysis {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let channels = Int(format.channelCount), total = file.length, rate = format.sampleRate
        guard channels > 0, total > 0, rate > 0 else { throw OpError.unreadable(url) }
        let duration = Double(total) / rate
        let frames = max(1, Int((duration * Double(fps)).rounded(.up)))
        let fftSize = 2048, half = fftSize / 2
        let log2n = vDSP_Length(11)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AudioWave.block) else {
            throw OpError.failed(L("buffer audio"))
        }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        // The FFT bins of each band (at least one bin each).
        let edges: [Int] = (0...bands).map { i in
            let hz = 40 * pow(16000.0 / 40, Double(i) / Double(bands))
            return max(1, min(half - 1, Int(hz / rate * Double(fftSize))))
        }

        var raw = [Float](repeating: -200, count: frames * bands)
        let bucketFrames = max(1, Int(rate * barSeconds))
        var envelope = [Float](repeating: 0, count: Int(total) / bucketFrames + 1)
        // Mono samples from absolute index `base`, kept as long as a window still needs them.
        var mono: [Float] = []
        var base = 0
        var nextFrame = 0
        // The wave for «Oscilloscopio»: each `waveRate` sample is the mean of the samples it covers.
        var wave: [Int16] = []
        wave.reserveCapacity(Int(duration * waveRate) + 1)
        var waveSum: Float = 0, waveCount = 0, waveIndex = 0, wavePeak: Float = 0
        var real = [Float](repeating: 0, count: half), imag = [Float](repeating: 0, count: half)
        var slice = [Float](repeating: 0, count: fftSize), mags = [Float](repeating: 0, count: half)

        func spectrum(frame f: Int) {
            let center = Int(Double(f) / Double(fps) * rate)
            for i in 0..<fftSize {
                let k = center - half + i - base
                slice[i] = k >= 0 && k < mono.count ? mono[k] : 0
            }
            vDSP_vmul(slice, 1, window, 1, &slice, 1, vDSP_Length(fftSize))
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: im.baseAddress!)
                    slice.withUnsafeBufferPointer { s in
                        s.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(half))
                }
            }
            for b in 0..<bands {
                let lo = edges[b], hi = max(edges[b + 1], lo + 1)
                var peak: Float = 0
                mags.withUnsafeBufferPointer { vDSP_maxv($0.baseAddress! + lo, 1, &peak, vDSP_Length(hi - lo)) }
                raw[f * bands + b] = 20 * log10(max(peak, 1e-9))
            }
        }

        var position = 0
        while file.framePosition < total {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AudioWave.block)
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            mono.reserveCapacity(mono.count + n)
            for i in 0..<n {
                var s: Float = 0
                for ch in 0..<channels { s += data[ch][i] }
                s /= Float(channels)
                mono.append(s)
                let bucket = (position + i) / bucketFrames
                envelope[bucket] = max(envelope[bucket], abs(s))
                let w = Int(Double(position + i) * waveRate / rate)
                if w != waveIndex, waveCount > 0 {
                    let v = waveSum / Float(waveCount)
                    wave.append(Int16(max(-1, min(v, 1)) * 32767))
                    wavePeak = max(wavePeak, abs(v))
                    waveSum = 0; waveCount = 0; waveIndex = w
                }
                waveSum += s; waveCount += 1
            }
            position += n
            // Every frame whose window is now read in full.
            while nextFrame < frames, Int(Double(nextFrame) / Double(fps) * rate) + half <= base + mono.count {
                spectrum(frame: nextFrame)
                nextFrame += 1
            }
            // Samples no window will need again.
            let keep = min(max(0, Int(Double(nextFrame) / Double(fps) * rate) - half - base), mono.count)
            if keep > 0 { mono.removeFirst(keep); base += keep }
        }
        while nextFrame < frames { spectrum(frame: nextFrame); nextFrame += 1 }
        if waveCount > 0 {
            let v = waveSum / Float(waveCount)
            wave.append(Int16(max(-1, min(v, 1)) * 32767))
            wavePeak = max(wavePeak, abs(v))
        }

        // The loudest band of the file reaches the top; 50 dB below it is nothing.
        let top = raw.max() ?? 0
        var levels = raw.map { max(0, min(($0 - (top - 50)) / 50, 1)) }
        // Quick to rise, slower to fall: a bar sinks by at most 6% of the full height per frame (about half a second).
        for f in 1..<max(frames, 1) {
            for b in 0..<bands {
                let i = f * bands + b
                levels[i] = max(levels[i], levels[i - bands] - 0.06)
            }
        }
        let loudest = max(envelope.max() ?? 0, 0.0001)
        return Analysis(spectrum: levels, frames: frames, envelope: envelope.map { min($0 / loudest, 1) }, duration: duration,
                        wave: wave, wavePeak: max(wavePeak, 0.0001))
    }

    // MARK: Drawing

    /// One frame of the video: the background, the bars of `look` at `time` seconds, the cover. Used by the window's
    /// preview too.
    static func draw(_ context: CGContext, size: CGSize, look: Look, analysis: Analysis, time: Double) {
        let all = CGRect(origin: .zero, size: size)
        switch look.background {
        case .black, .cover:
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(all)
        case .white:
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(all)
        }
        if look.background == .cover, let backdrop = look.backdrop {
            context.saveGState()
            context.interpolationQuality = .medium
            context.draw(backdrop, in: aspectFill(backdrop, in: all))
            context.restoreGState()
            // Dimmed, so that the bars stand out.
            context.setFillColor(CGColor(gray: 0, alpha: 0.55))
            context.fill(all)
        }
        let frame = Int(time * Double(fps))
        let side = min(size.width, size.height)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        switch look.style {
        case .waveform:
            let spacing = size.width * 0.86 / CGFloat(barsAround * 2 + 1)
            let width = spacing * 0.42, maxHalf = min(size.height * 0.36, size.width * 0.3)
            let now = time / barSeconds
            let current = Int(now.rounded(.down))
            for k in (current - barsAround - 1)...(current + barsAround + 1) {
                let x = size.width / 2 + CGFloat(Double(k) - now) * spacing
                guard x > size.width * 0.05, x < size.width * 0.95 else { continue }
                let level = k >= 0 && k < analysis.envelope.count ? CGFloat(analysis.envelope[k]) : 0
                let h = max(width, level * maxHalf * 2)
                // What is still to come is dimmer.
                context.setFillColor(look.color(x / size.width, k <= current ? 1 : 0.45))
                bar(context, CGRect(x: x - width / 2, y: size.height / 2 - h / 2, width: width, height: h))
            }
        case .bars, .mirror:
            let levels = analysis.levels(frame: frame)
            let mirror = look.style == .mirror
            let area = CGRect(x: size.width * 0.07, y: size.height * 0.2, width: size.width * 0.86, height: size.height * 0.6)
            let spacing = area.width / CGFloat(bands), width = spacing * 0.62
            for (i, level) in levels.enumerated() {
                let h = max(width, CGFloat(level) * area.height)
                let x = area.minX + CGFloat(i) * spacing + (spacing - width) / 2
                context.setFillColor(look.color(CGFloat(i) / CGFloat(bands - 1)))
                bar(context, CGRect(x: x, y: mirror ? area.midY - h / 2 : area.minY, width: width, height: h))
            }
        case .line:
            let levels = Array(analysis.levels(frame: frame))
            let area = CGRect(x: size.width * 0.07, y: size.height * 0.2, width: size.width * 0.86, height: size.height * 0.6)
            let points = (0..<bands).map { i in
                CGPoint(x: area.minX + area.width * CGFloat(i) / CGFloat(bands - 1),
                        y: area.minY + CGFloat(levels.isEmpty ? 0 : levels[i]) * area.height)
            }
            let curve = smooth(points, floor: area.minY)
            let fill = CGMutablePath()
            fill.addPath(curve)
            fill.addLine(to: CGPoint(x: area.maxX, y: area.minY))
            fill.addLine(to: CGPoint(x: area.minX, y: area.minY))
            fill.closeSubpath()
            paint(context, fill, look: look, size: size, alpha: 0.3)
            paint(context, curve, look: look, size: size, alpha: 1, stroke: side * 0.008)
        case .circle:
            let levels = Array(analysis.levels(frame: frame))
            let radius = side * 0.2, reach = side * 0.2
            // Both halves of the ring hold the whole spectrum, mirrored: low notes at the top.
            let count = bands * 2, width = 2 * .pi * radius / CGFloat(count) * 0.55
            for i in 0..<count {
                let band = i < bands ? i : count - 1 - i
                let level = CGFloat(levels.isEmpty ? 0 : levels[band])
                let angle = CGFloat.pi / 2 - 2 * .pi * (CGFloat(i) + 0.5) / CGFloat(count)
                context.saveGState()
                context.translateBy(x: center.x, y: center.y)
                context.rotate(by: angle - .pi / 2)
                context.setFillColor(look.color(CGFloat(band) / CGFloat(bands - 1)))
                bar(context, CGRect(x: -width / 2, y: radius, width: width, height: max(width, level * reach)))
                context.restoreGState()
            }
        case .rings:
            // Low notes on the outer ring, high ones on the inner.
            let groups: [(Range<Int>, CGFloat)] = [(0..<10, 0.34), (10..<28, 0.25), (28..<bands, 0.16)]
            for (k, (range, base)) in groups.enumerated() {
                let level = analysis.mean(range, frame: frame)
                let r = side * base * (1 + 0.2 * level)
                context.setStrokeColor(look.color(CGFloat(k) / 2, 0.35 + 0.65 * level))
                context.setLineWidth(side * (0.006 + 0.025 * level))
                context.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
            }
        case .oscilloscope:
            let count = Int(waveRate / 20)
            let first = Int(time * waveRate) - count / 2
            let left = size.width * 0.06, span = size.width * 0.88, amplitude = size.height * 0.3
            let path = CGMutablePath()
            for i in 0...count {
                let p = CGPoint(x: left + span * CGFloat(i) / CGFloat(count),
                                y: center.y + max(-1, min(analysis.sample(first + i), 1)) * amplitude)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            context.saveGState()
            context.setShadow(offset: .zero, blur: side * 0.02, color: look.color(0.5, 0.7))
            paint(context, path, look: look, size: size, alpha: 1, stroke: side * 0.006)
            context.restoreGState()
        case .spectrogram:
            let columns = 5 * Int(fps)
            let area = CGRect(x: size.width * 0.05, y: size.height * 0.15, width: size.width * 0.9, height: size.height * 0.7)
            let width = area.width / CGFloat(columns), height = area.height / CGFloat(bands)
            for c in 0..<columns {
                let f = frame - (columns - 1 - c)
                guard f >= 0, f < analysis.frames else { continue }
                let levels = analysis.levels(frame: f)
                for (b, level) in levels.enumerated() where level > 0.02 {
                    context.setFillColor(look.color(CGFloat(b) / CGFloat(bands - 1), CGFloat(level)))
                    // A hair wider than the column, so that neighbours touch.
                    context.fill(CGRect(x: area.minX + CGFloat(c) * width, y: area.minY + CGFloat(b) * height,
                                        width: width + 0.5, height: height + 0.5))
                }
            }
        case .particles:
            let bass = { (f: Int) in analysis.mean(0..<8, frame: f) }
            let life = 1.6, lifeFrames = Int(life * Double(fps))
            let core = side * 0.1
            for f in max(0, frame - lifeFrames)...max(0, frame) {
                let age = time - Double(f) / Double(fps)
                guard age >= 0, age < life, f < analysis.frames else { continue }
                // A few dots in every frame, as many as the sound is full; a burst when the low notes jump.
                let beat = bass(f) - bass(f - 3) > 0.2
                let count = Int((analysis.mean(0..<bands, frame: f) * 10).rounded()) + (beat ? 20 : 0)
                for i in 0..<count {
                    let angle = noise(f, i, 1) * 2 * .pi
                    let speed = side * (0.12 + 0.3 * noise(f, i, 2)) * (0.6 + bass(f))
                    let distance = core + speed * CGFloat(age)
                    let r = side * (0.003 + 0.006 * noise(f, i, 3))
                    let p = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
                    context.setFillColor(look.color(noise(f, i, 4), CGFloat(1 - age / life)))
                    context.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
                }
            }
            let r = core * (1 + 0.3 * bass(frame))
            context.setFillColor(look.color(0.5, 0.9))
            context.fillEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r))
        }
        if look.showCover, let cover = look.cover {
            context.saveGState()
            let rect: CGRect
            if let radius = look.style.coverRadius {
                let r = side * radius
                rect = CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
                context.addEllipse(in: rect)
            } else {
                let s = side * 0.14, margin = side * 0.04
                rect = CGRect(x: margin, y: size.height - margin - s, width: s, height: s)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: s * 0.12, cornerHeight: s * 0.12, transform: nil))
            }
            context.clip()
            context.interpolationQuality = .high
            context.draw(cover, in: aspectFill(cover, in: rect))
            context.restoreGState()
        }
    }

    /// The same frame with the style alone (orange on black, no cover).
    static func draw(_ context: CGContext, size: CGSize, style: Style, analysis: Analysis, time: Double) {
        draw(context, size: size, look: Look(style: style), analysis: analysis, time: time)
    }

    private static func bar(_ context: CGContext, _ rect: CGRect) {
        let r = min(rect.width, rect.height) / 2
        context.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
        context.fillPath()
    }

    /// Fills `path` (or its outline, `stroke` wide) in the look's colour; «Sfumatura» runs left to right.
    private static func paint(_ context: CGContext, _ path: CGPath, look: Look, size: CGSize, alpha: CGFloat, stroke: CGFloat? = nil) {
        guard !path.isEmpty else { return }
        context.saveGState()
        context.addPath(path)
        if let stroke {
            context.setLineWidth(stroke)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.replacePathWithStrokedPath()
        }
        if let gradient = look.palette.gradient {
            context.clip()
            context.setAlpha(alpha)
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: 0),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        } else {
            context.setFillColor(look.color(0, alpha))
            context.fillPath()
        }
        context.restoreGState()
    }

    /// A curve through `points` (Catmull-Rom, as Bézier segments) that never dips below `floor`.
    private static func smooth(_ points: [CGPoint], floor: CGFloat) -> CGMutablePath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        for i in 0..<(points.count - 1) {
            let (p0, p1) = (points[max(i - 1, 0)], points[i])
            let (p2, p3) = (points[i + 1], points[min(i + 2, points.count - 1)])
            path.addCurve(to: p2, control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: max(floor, p1.y + (p2.y - p0.y) / 6)),
                          control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: max(floor, p2.y - (p3.y - p1.y) / 6)))
        }
        return path
    }

    /// The rect that covers `rect` with `image`, keeping its proportions (the overflow is clipped by the caller).
    private static func aspectFill(_ image: CGImage, in rect: CGRect) -> CGRect {
        let (w, h) = (CGFloat(max(image.width, 1)), CGFloat(max(image.height, 1)))
        let scale = max(rect.width / w, rect.height / h)
        return CGRect(x: rect.midX - w * scale / 2, y: rect.midY - h * scale / 2, width: w * scale, height: h * scale)
    }

    /// A number 0…1 that depends only on its arguments: the dots of «Particelle» are the same at every render.
    private static func noise(_ a: Int, _ b: Int, _ c: Int) -> CGFloat {
        var x = UInt64(bitPattern: Int64(a &* 73_856_093 ^ b &* 19_349_663 ^ c &* 83_492_791))
        x ^= x >> 33; x &*= 0xff51_afd7_ed55_8ccd
        x ^= x >> 33; x &*= 0xc4ce_b9fe_1a85_ec53
        x ^= x >> 33
        return CGFloat(x % 1_000_000) / 1_000_000
    }

    // MARK: Video

    /// Writes «name (visualizzatore).mp4» next to the file: the whole of it, or `length` seconds from `start`.
    /// `analysis` saves reading the levels again (the window has them); `progress` gets 0…1 as the frames are written.
    static func render(_ url: URL, look: Look, shape: Shape, analysis given: Analysis? = nil, start: Double = 0, length: Double? = nil,
                       progress: (@Sendable (Double) -> Void)? = nil) async throws -> [URL] {
        let analysis = try given ?? analyze(url)
        let first = max(0, min(Int(start * Double(fps)), analysis.frames - 1))
        let count = max(1, min(length.map { Int(($0 * Double(fps)).rounded(.up)) } ?? analysis.frames, analysis.frames - first))
        let out = FileNaming.output(for: url, ext: "mp4", suffix: "visualizzatore")
        // AVAssetWriter won't write over the claimed (empty) file: write beside it, then move it into place.
        let temp = FileNaming.scratchName(next: out)
        FileNaming.reservations?.add(temp)
        do {
            try await write(url, to: temp, look: look, shape: shape, analysis: analysis, first: first, count: count, progress: progress)
            try FileNaming.replace(out, with: temp)
            return [out]
        } catch {
            try? FileManager.default.removeItem(at: temp)
            try? FileManager.default.removeItem(at: out)
            throw error
        }
    }

    /// The video of frames `first`…`first + count - 1` and the sound under them. The session starts at the first
    /// frame's time, so a stretch from the middle of the file still plays from 0.
    private static func write(_ url: URL, to temp: URL, look: Look, shape: Shape, analysis: Analysis, first: Int, count: Int,
                              progress: (@Sendable (Double) -> Void)?) async throws {
        let size = shape.size
        let width = Int(size.width), height = Int(size.height)
        let writer = try AVAssetWriter(outputURL: temp, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: width * height * 3,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(fps),
            ] as [String: Any],
        ])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(video) else { throw OpError.failed(L("video H.264")) }
        writer.add(video)

        // The sound: read as PCM (at most two channels, 44.1 or 48 kHz) and written as AAC.
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw OpError.unreadable(url) }
        let descriptions = try await track.load(.formatDescriptions)
        let basic = descriptions.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let channels = min(2, max(1, Int(basic?.mChannelsPerFrame ?? 2)))
        let rate: Double = (basic?.mSampleRate ?? 44100) >= 48000 ? 48000 : 44100
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
        let reader = try AVAssetReader(asset: asset)
        let pcm = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVChannelLayoutKey: layoutData, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.timeRange = CMTimeRange(start: CMTime(value: CMTimeValue(first), timescale: fps),
                                       duration: CMTime(value: CMTimeValue(count), timescale: fps))
        guard reader.canAdd(pcm) else { throw OpError.unreadable(url) }
        reader.add(pcm)
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVChannelLayoutKey: layoutData, AVEncoderBitRateKey: channels == 1 ? 128_000 : 192_000,
        ])
        sound.expectsMediaDataInRealTime = false
        guard writer.canAdd(sound) else { throw OpError.failed(L("audio AAC")) }
        writer.add(sound)

        guard reader.startReading(), writer.startWriting() else {
            throw writer.error ?? reader.error ?? OpError.failed(L("video H.264"))
        }
        writer.startSession(atSourceTime: CMTime(value: CMTimeValue(first), timescale: fps))
        let context = CGColorSpace(name: CGColorSpace.sRGB)
        let last = first + count
        var frame = first, soundDone = false
        var soundTime = 0.0
        while frame < last || !soundDone {
            if Task.isCancelled {
                writer.cancelWriting()
                reader.cancelReading()
                throw CancellationError()
            }
            var moved = false
            // Pictures stay within a second of the sound, so that neither input waits on the other for ever.
            if frame < last, video.isReadyForMoreMediaData,
               soundDone || Double(frame) / Double(fps) <= soundTime + 1 {
                guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? OpError.failed(L("video H.264")) }
                var pixels: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixels)
                guard let pixels else { throw OpError.failed(L("video H.264")) }
                CVPixelBufferLockBaseAddress(pixels, [])
                if let cg = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: context ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                    draw(cg, size: size, look: look, analysis: analysis, time: Double(frame) / Double(fps))
                }
                CVPixelBufferUnlockBaseAddress(pixels, [])
                guard adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: fps)) else {
                    throw writer.error ?? OpError.failed(L("video H.264"))
                }
                frame += 1
                moved = true
                if (frame - first) % 15 == 0 { progress?(Double(frame - first) / Double(count)) }
                if frame == last { video.markAsFinished() }
            }
            if !soundDone, sound.isReadyForMoreMediaData {
                if let sample = pcm.copyNextSampleBuffer() {
                    let end = CMTimeAdd(CMSampleBufferGetPresentationTimeStamp(sample), CMSampleBufferGetDuration(sample))
                    soundTime = end.seconds.isFinite ? end.seconds : soundTime
                    guard sound.append(sample) else { throw writer.error ?? OpError.failed(L("audio AAC")) }
                } else {
                    if reader.status == .failed { throw reader.error ?? OpError.unreadable(url) }
                    sound.markAsFinished()
                    soundDone = true
                }
                moved = true
            }
            if !moved { try await Task.sleep(nanoseconds: 1_000_000) }
        }
        writer.endSession(atSourceTime: CMTime(seconds: min(Double(last) / Double(fps), analysis.duration), preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? OpError.failed(L("video H.264")) }
        progress?(1)
    }
}

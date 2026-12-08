import AVFoundation
import Foundation
import Speech

/// «Bleep»: parts of an audio file, or of a video's sound, covered by a 1 kHz tone or by silence. Everything else is left
/// sample for sample as it was, and the copy lasts exactly as long as the original.
enum Bleep {
    /// The tone, in hertz.
    static let tone = 1000.0
    /// Each covered part fades in and out over this long, so its edges don't click.
    static let ramp = 0.005

    enum Mode: String, Sendable, CaseIterable { case beep, silence }

    /// One covered part, in seconds from the start of the file.
    struct Span: Identifiable, Sendable, Equatable {
        var id = UUID()
        var start: Double
        var end: Double
        var mode: Mode = .beep
    }

    /// What a covered copy is made of: its parts, the tone's volume (0…1) and the file's sample rate.
    struct Plan: Sendable, Equatable {
        var spans: [Span]
        var volume: Float
        var sampleRate: Double

        /// Covers the frames of a block that fall in a part: a cross-fade from the sound to the tone (or to nothing)
        /// over `ramp`, the tone alone inside. The tone follows the frame's place in the file, so blocks join seamlessly.
        func apply(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, channels: Int, frames n: Int, first: AVAudioFramePosition) {
            guard sampleRate > 0, n > 0 else { return }
            let r = Double(max(1, Int64(Bleep.ramp * sampleRate)))
            let w = 2 * Double.pi * Bleep.tone / sampleRate
            for span in spans {
                let s = Int64((span.start * sampleRate).rounded()), e = Int64((span.end * sampleRate).rounded())
                let lo = max(s, first), hi = min(e, first + Int64(n))
                guard lo < hi else { continue }
                for f in lo..<hi {
                    let env = Float(min(1, Double(f - s) / r, Double(e - f) / r))
                    let tone: Float = span.mode == .beep ? volume * Float(sin(w * Double(f))) : 0
                    let i = Int(f - first)
                    for ch in 0..<channels { data[ch][i] = data[ch][i] * (1 - env) + tone * env }
                }
            }
        }

        var filter: AudioWave.Filter { { data, channels, frames, first in self.apply(data, channels: channels, frames: frames, first: first) } }
    }

    // MARK: Writing

    /// Copies `input` into `output` block by block, covering the parts. Both have the same channels and rate.
    static func process(_ input: AVAudioFile, into output: AVAudioFile, plan: Plan) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AudioWave.block) else {
            throw OpError.failed(L("buffer audio"))
        }
        let channels = Int(input.processingFormat.channelCount)
        while input.framePosition < input.length {
            try Task.checkCancellation()
            let first = input.framePosition
            try input.read(into: buffer, frameCount: AudioWave.block)
            let n = Int(buffer.frameLength)
            guard n > 0, let data = buffer.floatChannelData else { break }
            plan.apply(data, channels: channels, frames: n, first: first)
            try output.write(from: buffer)
        }
    }

    /// The covered copy of an audio file, next to it: same format for WAV, AIFF, CAF and FLAC, M4A otherwise.
    static func render(_ url: URL, spans: [Span], volume: Float) throws -> [URL] {
        let input = try AVAudioFile(forReading: url)
        let format = input.processingFormat
        guard format.channelCount > 0, input.length > 0 else { throw OpError.unreadable(url) }
        let plan = Plan(spans: spans, volume: volume, sampleRate: format.sampleRate)
        return try MediaOps.rewrite(url, suffix: "bleep", channels: format.channelCount, sampleRate: format.sampleRate) { output in
            try process(input, into: output, plan: plan)
        }
    }

    /// The sound of a video as a float CAF in `out`, which the window shows, plays and listens to.
    static func extractAudio(_ url: URL, to out: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw OpError.unsupported(L("il video non ha una traccia audio"))
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? OpError.unreadable(url) }
        var file: AVAudioFile?
        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            let frames = CMSampleBufferGetNumSamples(sample)
            guard frames > 0, let description = CMSampleBufferGetFormatDescription(sample),
                  var asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                  let format = AVAudioFormat(streamDescription: &asbd),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { continue }
            buffer.frameLength = AVAudioFrameCount(frames)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                                into: buffer.mutableAudioBufferList) == noErr else { continue }
            if file == nil {
                file = try AVAudioFile(forWriting: out, settings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                    AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                ], commonFormat: .pcmFormatFloat32, interleaved: format.isInterleaved)
            }
            try file?.write(from: buffer)
        }
        guard reader.status == .completed, file != nil else { throw reader.error ?? OpError.unreadable(url) }
    }

    /// The covered copy of a video, next to it: the same pictures (not re-encoded) and its sound, covered, in AAC.
    /// `audio` is the sound taken out by `extractAudio`; `work` a folder for the covered sound, removed by the caller.
    static func renderVideo(_ url: URL, audio: URL, spans: [Span], volume: Float, work: URL) async throws -> [URL] {
        let covered = work.appendingPathComponent("bleep.m4a")
        try? FileManager.default.removeItem(at: covered)
        do {
            let input = try AVAudioFile(forReading: audio)
            let format = input.processingFormat
            let output = try AVAudioFile(forWriting: covered, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount, AVEncoderBitRateKey: format.channelCount == 1 ? 128_000 : 256_000,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            try process(input, into: output, plan: Plan(spans: spans, volume: volume, sampleRate: format.sampleRate))
        }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let composition = AVMutableComposition()
        let whole = CMTimeRange(start: .zero, duration: duration)
        for video in try await asset.loadTracks(withMediaType: .video) {
            guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw OpError.failed(L("composizione video"))
            }
            try track.insertTimeRange(whole, of: video, at: .zero)
            track.preferredTransform = try await video.load(.preferredTransform)
        }
        let sound = AVURLAsset(url: covered)
        guard let source = try await sound.loadTracks(withMediaType: .audio).first,
              let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw OpError.failed(L("composizione video"))
        }
        let length = CMTimeMinimum(try await sound.load(.duration), duration)
        try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: .zero)
        let ext = url.pathExtension.lowercased()
        let (type, outExt): (AVFileType, String) = ext == "mp4" ? (.mp4, "mp4") : ext == "m4v" ? (.m4v, "m4v") : (.mov, "mov")
        return try await MediaOps.export(composition, from: url, preset: AVAssetExportPresetPassthrough,
                                         fileType: type, ext: outExt, suffix: "bleep")
    }

    // MARK: Words

    /// A word heard in the file, with when it is said.
    struct Word: Identifiable, Sendable, Equatable {
        var id: Double { start }
        let text: String
        let start: Double
        let end: Double
    }

    /// A word as it is compared: no case, no accents, no punctuation around it.
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols).union(.whitespacesAndNewlines))
    }

    /// The parts that cover the typed words wherever they are said. `terms` is a list separated by commas or new lines;
    /// a term of several words matches them said in a row, and a term ending in «*» matches every word that starts with it.
    /// Each part reaches `padding` seconds before and after the word, within the file.
    static func spans(for words: [Word], matching terms: String, padding: Double = 0.05, duration: Double,
                      mode: Mode = .beep) -> [Span] {
        let wanted = terms.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == ";" }).map { term in
            term.split(whereSeparator: \.isWhitespace).map { raw -> String in
                // The «*» survives the clean-up, only after something.
                let word = normalized(String(raw))
                return raw.hasSuffix("*") && !word.isEmpty ? word + "*" : word
            }.filter { !$0.isEmpty }
        }.filter { !$0.isEmpty }
        let heard = words.map { normalized($0.text) }
        func matches(_ word: String, _ term: String) -> Bool {
            if term.hasSuffix("*") {
                let stem = term.dropLast()
                return !stem.isEmpty && word.hasPrefix(stem)
            }
            return word == term
        }
        var found: [Span] = []
        for tokens in wanted {
            guard tokens.count <= heard.count else { continue }
            for i in 0...(heard.count - tokens.count) where tokens.indices.allSatisfy({ matches(heard[i + $0], tokens[$0]) }) {
                let start = max(0, words[i].start - padding), end = min(duration, words[i + tokens.count - 1].end + padding)
                if end > start { found.append(Span(start: start, end: end, mode: mode)) }
            }
        }
        return merged(found)
    }

    /// Parts sorted by where they start, those that overlap joined into one (with the mode of the first).
    static func merged(_ spans: [Span]) -> [Span] {
        var out: [Span] = []
        for span in spans.sorted(by: { $0.start < $1.start }) {
            if let last = out.last, span.start <= last.end {
                out[out.count - 1].end = max(last.end, span.end)
            } else {
                out.append(span)
            }
        }
        return out
    }
}

// MARK: Speech recognition

/// The languages «Trova parole…» listens for. macOS names its recognizers by region («it-IT», «es-MX»): the one used
/// is the user's own region where macOS has it, else the first one macOS lists for the language.
enum SpeechLanguage: String, CaseIterable, Sendable {
    case italian = "it", english = "en", french = "fr", spanish = "es"

    var name: String {
        switch self {
        case .italian: return L("italiano")
        case .english: return L("inglese")
        case .french: return L("francese")
        case .spanish: return L("spagnolo")
        }
    }

    /// The first of the user's languages that the menu offers.
    static var preferred: SpeechLanguage {
        Locale.preferredLanguages.lazy.compactMap { SpeechLanguage(rawValue: String($0.prefix(2))) }.first ?? .italian
    }

    /// The recognizer locales for the language, in the order to try them: the user's region, the language's main one,
    /// then the rest. macOS lists variants it can't recognize on this Mac (it-CH beside it-IT), so the caller keeps the
    /// first one that works here.
    func candidates(among supported: Set<Locale>, region: String? = Locale.current.region?.identifier) -> [Locale] {
        let ids = supported.map { $0.identifier.replacingOccurrences(of: "_", with: "-") }
            .filter { $0.lowercased().hasPrefix(rawValue + "-") }.sorted()
        let main = ["it": "it-IT", "en": "en-US", "fr": "fr-FR", "es": "es-ES"][rawValue]!
        let first = region.flatMap { r in ids.first { $0.hasSuffix("-" + r) } }
        let order = [first, ids.contains(main) ? main : nil].compactMap { $0 } + ids
        var seen = Set<String>()
        return order.filter { seen.insert($0).inserted }.map { Locale(identifier: $0) }
    }

    /// The first candidate that `works`.
    func locale(among supported: Set<Locale>, region: String? = Locale.current.region?.identifier,
                works: (Locale) -> Bool = { _ in true }) -> Locale? {
        candidates(among: supported, region: region).first(where: works)
    }
}

/// «Trova parole…»: the words said in a file and when, recognized by macOS on this Mac only (SFSpeechRecognizer with
/// `requiresOnDeviceRecognition`). The «Speech Recognition» permission is asked the first time the button is pressed,
/// never before; where recognition on the Mac isn't available for the language, nothing is sent to Apple's servers.
enum WordFinder {
    static func authorize() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { done in
                SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }

    static func words(in url: URL, language: SpeechLanguage) async throws -> [Bleep.Word] {
        guard await authorize() else {
            throw OpError.failed(L("manca il permesso «Riconoscimento vocale» (Impostazioni di Sistema → Privacy e sicurezza)"))
        }
        let supported = SFSpeechRecognizer.supportedLocales()
        guard !language.candidates(among: supported).isEmpty else {
            throw OpError.failed(L("il riconoscimento in %@ non è ancora su questo Mac: aggiungi la lingua in Impostazioni di Sistema → Tastiera → Dettatura, poi riprova", language.name))
        }
        guard let locale = language.locale(among: supported, works: { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }),
              let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw OpError.failed(L("macOS non ha ancora scaricato il riconoscimento in %@ su questo Mac: se la lingua è già in Impostazioni di Sistema → Tastiera → Dettatura, riprova più tardi", language.name))
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .unspecified
        let collector = WordCollector()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                collector.start(recognizer: recognizer, request: request, done: done)
            }
        } onCancel: {
            collector.cancel()
        }
    }
}

/// Gathers every final result of one recognition and answers once, when it ends.
private final class WordCollector: NSObject, SFSpeechRecognitionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var words: [Double: Bleep.Word] = [:]
    private var done: CheckedContinuation<[Bleep.Word], Error>?
    private var task: SFSpeechRecognitionTask?

    func start(recognizer: SFSpeechRecognizer, request: SFSpeechRecognitionRequest, done: CheckedContinuation<[Bleep.Word], Error>) {
        lock.lock()
        self.done = done
        lock.unlock()
        let task = recognizer.recognitionTask(with: request, delegate: self)
        lock.lock()
        self.task = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let task = task
        lock.unlock()
        task?.cancel()
        finish(.failure(CancellationError()))
    }

    func speechRecognitionTask(_ task: SFSpeechRecognitionTask, didFinishRecognition result: SFSpeechRecognitionResult) {
        lock.lock()
        for segment in result.bestTranscription.segments where !segment.substring.allSatisfy(\.isWhitespace) {
            let key = (segment.timestamp * 100).rounded() / 100
            words[key] = Bleep.Word(text: segment.substring, start: segment.timestamp, end: segment.timestamp + segment.duration)
        }
        lock.unlock()
    }

    func speechRecognitionTask(_ task: SFSpeechRecognitionTask, didFinishSuccessfully successfully: Bool) {
        lock.lock()
        let found = words.values.sorted { $0.start < $1.start }
        lock.unlock()
        if successfully || !found.isEmpty {
            finish(.success(found))
        } else {
            finish(.failure(task.error ?? OpError.failed(L("nessuna parola riconosciuta"))))
        }
    }

    private func finish(_ result: Result<[Bleep.Word], Error>) {
        lock.lock()
        let done = done
        self.done = nil
        lock.unlock()
        done?.resume(with: result)
    }
}

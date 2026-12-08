import AVFoundation
import CoreVideo
import Foundation
import ImageIO

/// Animated GIF → MP4 (H.264): the frames with their own delays, the longest side at most 1920 px, even sizes.
/// An MP4 of an animation is often a tenth of the GIF and plays everywhere a GIF is refused.
enum GifVideo {
    /// More frames than this are refused: at the shortest delay (0.02 s) it is a minute of animation.
    static let maxFrames = 3_000
    /// Longest side of the video; larger GIFs are scaled down.
    static let maxSide = 1_920
    /// Canvases above this are refused: each frame is decoded whole (16 MB at the cap), and the video is at most
    /// 1920 px anyway. ImageIO itself already gives up on larger GIFs whose pixels are far more than their data.
    static let maxPixels = 2_048 * 2_048

    static func toMP4(_ url: URL) async throws -> [URL] {
        let handle = try SafeFile.openForReading(url)
        let data = handle.readDataToEndOfFile()
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw OpError.unreadable(url)
        }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { throw OpError.unsupported(L("la GIF ha un solo fotogramma: non è un'animazione")) }
        guard count <= maxFrames else { throw OpError.unsupported(L("GIF con più di %@ fotogrammi", String(maxFrames))) }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0, height = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
        guard width > 0, height > 0 else { throw OpError.unreadable(url) }
        guard width * height <= maxPixels else { throw OpError.unsupported(L("GIF troppo grande per un video (più di %@ × %@ pixel)", "2048", "2048")) }
        let scale = min(1, Double(maxSide) / Double(max(width, height)))
        let w = max(2, Int(Double(width) * scale) / 2 * 2), h = max(2, Int(Double(height) * scale) / 2 * 2)

        let out = FileNaming.output(for: url, ext: "mp4")
        let temp = FileNaming.scratchName(next: out)
        FileNaming.reservations?.add(temp)
        do {
            try await write(source, count: count, width: w, height: h, to: temp)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            try? FileManager.default.removeItem(at: out)
            throw error
        }
        try FileNaming.replace(out, with: temp)
        return [out]
    }

    /// The delay of frame `i`, as browsers read it: under 0.02 s counts as 0.1 s.
    private static func delay(_ source: CGImageSource, _ i: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
        let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let value = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return value < 0.02 ? 0.1 : value
    }

    private static func write(_ source: CGImageSource, count: Int, width: Int, height: Int, to out: URL) async throws {
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                           AVVideoWidthKey: width, AVVideoHeightKey: height])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? OpError.failed("scrittura del video") }
        writer.startSession(atSourceTime: .zero)
        var time = 0.0
        var last: CGImage?
        for i in 0..<count {
            if Task.isCancelled { writer.cancelWriting(); throw CancellationError() }
            guard let image = CGImageSourceCreateImageAtIndex(source, i, nil) ?? last else { continue }
            last = image
            while !input.isReadyForMoreMediaData {
                if Task.isCancelled { writer.cancelWriting(); throw CancellationError() }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard let pool = adaptor.pixelBufferPool, let buffer = draw(image, pool: pool, width: width, height: height),
                  adaptor.append(buffer, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600)) else {
                writer.cancelWriting()
                throw writer.error ?? OpError.failed("scrittura del video")
            }
            time += delay(source, i)
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(seconds: time, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? OpError.failed("scrittura del video") }
    }

    /// The frame on white (a video has no transparency), scaled to the video's size.
    private static func draw(_ image: CGImage, pool: CVPixelBufferPool, width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}

import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Small fake videos in the containers Rondelle reads besides MOV/MP4/M4V, written without ffmpeg:
//   genvideos DIR  ->  vtel.3gp (H.264 + AAC), vts.ts (H.264 in MPEG-TS), vcam.mts and vcam2.m2ts (the same, AVCHD packets),
//                      vavi.avi (Motion JPEG), anim.gif (20 frames, 2 s)
// Usage of the TS and AVI writers by the security tests: genvideos ts-frames N OUT / avi-frames N OUT / avi-lie OUT.
//   genvideos probe FILE CODEC [audio]  ->  exit 0 when FILE plays: a video track in CODEC (avc1, apcn, jpeg…), a frame
//   decoded in the middle, an audio track too when asked; prints the duration.
let W = 320, H = 240, fps: Int32 = 10

func frame(_ i: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    ctx.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.6, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    ctx.setFillColor(CGColor(red: 1, green: 0.6, blue: 0.1, alpha: 1))
    ctx.fill(CGRect(x: 10 + (i * 12) % (W - 60), y: 90, width: 50, height: 50))
    return ctx.makeImage()!
}

func pixelBuffer(_ image: CGImage, pool: CVPixelBufferPool) -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
    CVPixelBufferLockBaseAddress(pb!, [])
    let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: W, height: H, bitsPerComponent: 8,
                        bytesPerRow: CVPixelBufferGetBytesPerRow(pb!), space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
    CVPixelBufferUnlockBaseAddress(pb!, [])
    return pb!
}

/// H.264 (no frame reordering, so PTS = DTS) with an optional AAC tone, through AVAssetWriter.
func writeH264(_ out: URL, type: AVFileType, frames: Int, audio: Bool) {
    try? FileManager.default.removeItem(at: out)
    let w = try! AVAssetWriter(outputURL: out, fileType: type)
    let vi = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: W, AVVideoHeightKey: H,
        AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false, AVVideoMaxKeyFrameIntervalKey: 10]])
    let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vi, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H])
    vi.expectsMediaDataInRealTime = false
    w.add(vi)
    var ai: AVAssetWriterInput?
    if audio {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                                                                           AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
        input.expectsMediaDataInRealTime = false
        w.add(input); ai = input
    }
    w.startWriting(); w.startSession(atSourceTime: .zero)
    let rate = 44100.0, total = audio ? Int(rate * Double(frames) / Double(fps)) : 0
    var fmt = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                                          mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var desc: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &fmt, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc)
    var f = 0, pos = 0
    while f < frames || pos < total {
        var did = false
        if f < frames && vi.isReadyForMoreMediaData {
            ad.append(pixelBuffer(frame(f), pool: ad.pixelBufferPool!), withPresentationTime: CMTime(value: CMTimeValue(f), timescale: fps))
            f += 1; did = true
            if f == frames { vi.markAsFinished() }
        }
        if let ai, pos < total, ai.isReadyForMoreMediaData {
            let count = min(4096, total - pos)
            var samples = [Int16](repeating: 0, count: count)
            for i in 0..<count { samples[i] = Int16(6000 * sin(2 * .pi * 440 * Double(pos + i) / rate)) }
            var block: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil,
                                               offsetToData: 0, dataLength: count * 2, flags: 0, blockBufferOut: &block)
            samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: count * 2) }
            var sb: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: desc!, sampleCount: count,
                presentationTimeStamp: CMTime(value: CMTimeValue(pos), timescale: CMTimeScale(rate)), packetDescriptions: nil, sampleBufferOut: &sb)
            ai.append(sb!)
            pos += count; did = true
            if pos >= total { ai.markAsFinished() }
        }
        if !did { usleep(1000) }
    }
    let sem = DispatchSemaphore(value: 0)
    w.finishWriting { sem.signal() }
    sem.wait()
    if w.status != .completed { print("ERR \(out.lastPathComponent): \(String(describing: w.error))"); exit(1) }
}

// MARK: MPEG-TS

let crcTable: [UInt32] = (0..<256).map { i in
    var c = UInt32(i) << 24
    for _ in 0..<8 { c = c & 0x8000_0000 != 0 ? (c << 1) ^ 0x04C1_1DB7 : c << 1 }
    return c
}
func crc32(_ d: [UInt8]) -> UInt32 { d.reduce(0xFFFF_FFFF) { ($0 << 8) ^ crcTable[Int(($0 >> 24) ^ UInt32($1))] } }

struct TSWriter {
    var data = Data()
    var cc: [UInt16: UInt8] = [:]

    mutating func packet(pid: UInt16, start: Bool, payload: [UInt8], pcr: UInt64? = nil) -> Int {
        var p: [UInt8] = [0x47, UInt8(pid >> 8) | (start ? 0x40 : 0), UInt8(pid & 0xFF), 0]
        let counter = cc[pid, default: 0]; cc[pid] = (counter + 1) & 0x0F
        var adaptation: [UInt8] = []
        if let pcr {
            adaptation = [0x10, UInt8(pcr >> 25 & 0xFF), UInt8(pcr >> 17 & 0xFF), UInt8(pcr >> 9 & 0xFF), UInt8(pcr >> 1 & 0xFF), UInt8((pcr & 1) << 7) | 0x7E, 0]
        }
        let room = 184 - (adaptation.isEmpty ? 0 : adaptation.count + 1)
        let take = min(room, payload.count)
        if take < room {   // stuffing in the adaptation field
            if adaptation.isEmpty {
                let pad = room - take
                adaptation = pad == 1 ? [] : [0x00] + [UInt8](repeating: 0xFF, count: pad - 2)
                p[3] = 0x30 | counter
                p.append(UInt8(pad - 1)); p += adaptation
            } else {
                adaptation += [UInt8](repeating: 0xFF, count: room - take)
                p[3] = 0x30 | counter
                p.append(UInt8(adaptation.count)); p += adaptation
            }
        } else if !adaptation.isEmpty {
            p[3] = 0x30 | counter
            p.append(UInt8(adaptation.count)); p += adaptation
        } else {
            p[3] = 0x10 | counter
        }
        p += payload[0..<take]
        data.append(contentsOf: p)
        return take
    }

    mutating func section(pid: UInt16, _ body: [UInt8]) {
        var s = body
        let crc = crc32(s)
        s += [UInt8(crc >> 24), UInt8(crc >> 16 & 0xFF), UInt8(crc >> 8 & 0xFF), UInt8(crc & 0xFF)]
        _ = packet(pid: pid, start: true, payload: [0] + s)
    }

    mutating func tables() {
        section(pid: 0, [0x00, 0xB0, 13, 0x00, 0x01, 0xC1, 0, 0, 0x00, 0x01, 0xF0, 0x00])                       // PAT: program 1 → PMT 0x1000
        section(pid: 0x1000, [0x02, 0xB0, 18, 0x00, 0x01, 0xC1, 0, 0, 0xE1, 0x00, 0xF0, 0x00, 0x1B, 0xE1, 0x00, 0xF0, 0x00])   // PMT: H.264 on 0x100
    }

    mutating func pes(_ au: [UInt8], pts: UInt64) {
        let p = pts
        var payload: [UInt8] = [0, 0, 1, 0xE0, 0, 0, 0x80, 0x80, 5,
                                UInt8(0x21 | (p >> 29 & 0x0E)), UInt8(p >> 22 & 0xFF), UInt8(p >> 14 & 0xFE | 1), UInt8(p >> 7 & 0xFF), UInt8(p << 1 & 0xFE | 1)]
        payload += au
        var off = packet(pid: 0x100, start: true, payload: payload, pcr: p * 300)
        while off < payload.count { off += packet(pid: 0x100, start: false, payload: Array(payload[off...])) }
    }
}

/// H.264 access units in Annex B (start codes, SPS/PPS before each key frame), read back from an MP4.
func annexB(_ mp4: URL) -> [(au: [UInt8], pts: UInt64)] {
    let asset = AVURLAsset(url: mp4)
    let track = asset.tracks(withMediaType: .video)[0]
    let reader = try! AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output); reader.startReading()
    var list: [(au: [UInt8], pts: UInt64)] = []
    let sc: [UInt8] = [0, 0, 0, 1]
    while let sb = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(sb), let fd = CMSampleBufferGetFormatDescription(sb) else { continue }
        var length = 0; var ptr: UnsafeMutablePointer<CChar>?
        CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &ptr)
        let bytes = [UInt8](UnsafeBufferPointer(start: UnsafeRawPointer(ptr!).assumingMemoryBound(to: UInt8.self), count: length))
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var au: [UInt8] = sc + [0x09, 0xF0]
        if key {
            for i in 0..<2 {
                var p: UnsafePointer<UInt8>?; var n = 0
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fd, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &n,
                                                                   parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                au += sc + [UInt8](UnsafeBufferPointer(start: p!, count: n))
            }
        }
        var i = 0
        while i + 4 <= bytes.count {
            let n = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            au += sc + bytes[(i + 4)..<min(i + 4 + n, bytes.count)]
            i += 4 + n
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        list.append((au, UInt64(CMTimeConvertScale(pts, timescale: 90000, method: .roundHalfAwayFromZero).value + 63000)))
    }
    return list
}

func writeTS(_ out: URL, frames: Int) {
    let tmp = out.deletingPathExtension().appendingPathExtension("tmp.mp4")
    writeH264(tmp, type: .mp4, frames: frames, audio: false)
    var ts = TSWriter()
    for (i, unit) in annexB(tmp).enumerated() {
        if i % 10 == 0 { ts.tables() }
        ts.pes(unit.au, pts: unit.pts)
    }
    try? FileManager.default.removeItem(at: tmp)
    try! ts.data.write(to: out)
}

// MARK: AVI (Motion JPEG)

extension Data {
    mutating func u32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func u16(_ v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func cc(_ s: String) { append(contentsOf: Array(s.utf8)) }
}

func jpeg(_ image: CGImage) -> Data {
    let d = NSMutableData()
    let dest = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return d as Data
}

/// `declared` is the frame count written in the headers: more than the real one makes a file that lies about its size.
func writeAVI(_ out: URL, frames: Int, declared: UInt32? = nil, width: UInt32 = UInt32(W), height: UInt32 = UInt32(H)) {
    var movi = Data(); var idx = Data()
    let one = jpeg(frame(0))
    for i in 0..<frames {
        let j = frames > 200 ? one : jpeg(frame(i))
        idx.cc("00dc"); idx.u32(0x10); idx.u32(UInt32(4 + movi.count)); idx.u32(UInt32(j.count))
        movi.cc("00dc"); movi.u32(UInt32(j.count)); movi.append(j)
        if j.count % 2 == 1 { movi.append(0) }
    }
    let count = declared ?? UInt32(frames)
    var avih = Data()
    for v: UInt32 in [UInt32(1_000_000 / Int(fps)), 0, 0, 0x10, count, 0, 1, 0, width, height, 0, 0, 0, 0] { avih.u32(v) }
    var strh = Data(); strh.cc("vids"); strh.cc("MJPG")
    for v: UInt32 in [0, 0, 0, 1, UInt32(fps), 0, count, 0, 0xFFFF_FFFF, 0] { strh.u32(v) }
    strh.u16(0); strh.u16(0); strh.u16(UInt16(truncatingIfNeeded: width)); strh.u16(UInt16(truncatingIfNeeded: height))
    var strf = Data(); strf.u32(40); strf.u32(width); strf.u32(height); strf.u16(1); strf.u16(24); strf.cc("MJPG")
    strf.u32(width &* height &* 3); strf.u32(0); strf.u32(0); strf.u32(0); strf.u32(0)
    func chunk(_ id: String, _ body: Data) -> Data { var d = Data(); d.cc(id); d.u32(UInt32(body.count)); d.append(body); return d }
    func list(_ type: String, _ body: Data) -> Data { var b = Data(); b.cc(type); b.append(body); return chunk("LIST", b) }
    let strl = list("strl", chunk("strh", strh) + chunk("strf", strf))
    let hdrl = list("hdrl", chunk("avih", avih) + strl)
    var riff = Data(); riff.cc("AVI "); riff.append(hdrl); riff.append(list("movi", movi)); riff.append(chunk("idx1", idx))
    try! chunk("RIFF", riff).write(to: out)
}

// MARK: GIF

/// A copy of a TS with 4-byte timestamps before each packet, as AVCHD cameras write .mts/.m2ts.
func writeM2TS(_ ts: URL, _ out: URL) {
    let d = try! Data(contentsOf: ts)
    var o = Data()
    for i in stride(from: 0, to: d.count, by: 188) { o.append(contentsOf: [0, 0, 0, 0]); o.append(d[i..<min(i + 188, d.count)]) }
    try! o.write(to: out)
}

func probe(_ path: String, codec: String, audio: Bool) -> Int32 {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let sem = DispatchSemaphore(value: 0); var code: Int32 = 1
    Task {
        defer { sem.signal() }
        guard let duration = try? await asset.load(.duration).seconds, duration > 0,
              let video = try? await asset.loadTracks(withMediaType: .video).first,
              let format = try? await video.load(.formatDescriptions).first else { print("illeggibile"); return }
        let sub = CMFormatDescriptionGetMediaSubType(format)
        let name = String(bytes: [24, 16, 8, 0].map { UInt8(sub >> $0 & 0xFF) }, encoding: .ascii) ?? "?"
        guard name == codec else { print("codec \(name), atteso \(codec)"); return }
        if audio, (try? await asset.loadTracks(withMediaType: .audio).first) == nil { print("senza audio"); return }
        let generator = AVAssetImageGenerator(asset: asset)
        guard (try? await generator.image(at: CMTime(seconds: duration / 2, preferredTimescale: 600))) != nil else { print("nessun fotogramma"); return }
        print(String(format: "%.1f s %@", duration, name)); code = 0
    }
    sem.wait()
    return code
}

func writeGIF(_ out: URL, frames: Int, delay: Double = 0.1, side: Int? = nil, height: Int? = nil) {
    let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, frames, nil)!
    CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    let props = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
    let small = side.map { s -> CGImage in
        let ctx = CGContext(data: nil, width: s, height: height ?? s, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.2, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: s, height: height ?? s))
        return ctx.makeImage()!
    }
    for i in 0..<frames { CGImageDestinationAddImage(dest, small ?? frame(i), props) }
    CGImageDestinationFinalize(dest)
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "probe": exit(probe(args[2], codec: args[3], audio: args.count > 4))
case "ts-frames": writeTS(URL(fileURLWithPath: args[3]), frames: Int(args[2])!)
case "avi-frames": writeAVI(URL(fileURLWithPath: args[3]), frames: Int(args[2])!)
case "avi-lie": writeAVI(URL(fileURLWithPath: args[2]), frames: 5, declared: 0xFFFF_FFFF, width: 0x7FFF_FFFF, height: 0x7FFF_FFFF)
case "gif-frames": writeGIF(URL(fileURLWithPath: args[3]), frames: Int(args[2])!, delay: 0.02, side: 16)
case "gif-big": writeGIF(URL(fileURLWithPath: args[4]), frames: 2, side: Int(args[2])!, height: Int(args[3])!)
default:
    let dir = URL(fileURLWithPath: args.count > 1 ? args[1] : ".")
    writeH264(dir.appendingPathComponent("vtel.3gp"), type: .mobile3GPP, frames: 30, audio: true)
    writeTS(dir.appendingPathComponent("vts.ts"), frames: 30)
    writeM2TS(dir.appendingPathComponent("vts.ts"), dir.appendingPathComponent("vcam.mts"))
    writeM2TS(dir.appendingPathComponent("vts.ts"), dir.appendingPathComponent("vcam2.m2ts"))
    writeAVI(dir.appendingPathComponent("vavi.avi"), frames: 30)
    writeGIF(dir.appendingPathComponent("anim.gif"), frames: 20)
    print("ok")
}

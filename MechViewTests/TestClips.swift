import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Testing

/// A solid colour used to tell the four quadrants of a synthetic clip apart.
struct RGB: Equatable, Sendable {
    var r: UInt8, g: UInt8, b: UInt8

    static let red = RGB(r: 230, g: 30, b: 30)
    static let green = RGB(r: 30, g: 200, b: 30)
    static let blue = RGB(r: 30, g: 30, b: 230)
    static let yellow = RGB(r: 230, g: 230, b: 30)
    static let white = RGB(r: 255, g: 255, b: 255)

    static let palette: [RGB] = [.red, .green, .blue, .yellow, .white]

    func distance(to other: RGB) -> Int {
        let dr = Int(r) - Int(other.r), dg = Int(g) - Int(other.g), db = Int(b) - Int(other.b)
        return dr * dr + dg * dg + db * db
    }

    /// The palette colour closest to `self` (H.264 shifts colours slightly, so tests compare by nearest).
    var nearestPaletteColour: RGB {
        RGB.palette.min { distance(to: $0) < distance(to: $1) } ?? self
    }
}

/// Describes one synthetic clip: raw pixel-buffer size, the `preferredTransform` rotation written
/// into the track, and whether the bottom-right quadrant turns white in the second half.
struct ClipSpec: Sendable, CustomTestStringConvertible {
    var width: Int
    var height: Int
    /// Clockwise rotation (0, 90, 180, 270) stored as the track's `preferredTransform`.
    var rotation: Int
    var lateBottomRightWhite = false
    var seconds = 2.0
    /// How far the container (`endSession`) runs past the last frame's presentation time.
    var containerExtraSeconds = 0.0
    var framesPerSecond = 10
    /// When set, the clip gets a silent AAC audio track this long (it may outlast the video).
    var audioSeconds: Double?

    var testDescription: String { "\(width)x\(height) rot \(rotation)" }

    /// Size the clip displays at once the transform is applied.
    var displaySize: CGSize {
        rotation % 180 == 0 ? CGSize(width: width, height: height) : CGSize(width: height, height: width)
    }

    var displaysPortrait: Bool { displaySize.height > displaySize.width }

    /// What `AVAssetExportPreset1280x720` must produce: 720x1280 for portrait, 1280x720 for landscape.
    var expectedExportSize: CGSize {
        displaysPortrait ? CGSize(width: 720, height: 1280) : CGSize(width: 1280, height: 720)
    }

    /// Colours at the upright top-left, top-right, bottom-left, bottom-right of the displayed picture.
    /// The raw buffer is red / green / blue / yellow; each clockwise quarter turn moves the quadrants.
    var expectedDisplayColours: [RGB] {
        var colours: [RGB] = [.red, .green, .blue, .yellow]
        for _ in 0..<((rotation / 90) % 4) {
            colours = [colours[2], colours[0], colours[3], colours[1]]
        }
        return colours
    }

    /// The same transform an iPhone writes: a rotation plus the translation that keeps the picture at the origin.
    var transform: CGAffineTransform {
        let w = CGFloat(width), h = CGFloat(height)
        switch rotation {
        case 90: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        case 180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 270: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        default: return .identity
        }
    }
}

enum TestClipError: Error { case writerFailed(String), pixelBuffer }

enum TestClips {
    /// Writes a synthetic H.264 clip to a fresh temp file and returns its URL.
    static func make(_ spec: ClipSpec) async throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("clip-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: spec.width,
            AVVideoHeightKey: spec.height,
        ])
        input.transform = spec.transform
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: spec.width,
                kCVPixelBufferHeightKey as String: spec.height,
            ])
        writer.add(input)
        var audioInput: AVAssetWriterInput?
        if spec.audioSeconds != nil {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: audioSampleRate,
                AVEncoderBitRateKey: 64_000,
            ])
            audio.expectsMediaDataInRealTime = false
            writer.add(audio)
            audioInput = audio
        }
        guard writer.startWriting() else {
            throw TestClipError.writerFailed(writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)

        let early = try pixelBuffer(spec, bottomRight: .yellow)
        let late = spec.lateBottomRightWhite ? try pixelBuffer(spec, bottomRight: .white) : early
        let frameCount = Int(spec.seconds * Double(spec.framesPerSecond))
        // Audio goes in one frame period at a time, interleaved with the video, so the writer
        // never waits on one input while the other runs far ahead.
        let audioChunks = Int((spec.audioSeconds ?? 0) * Double(spec.framesPerSecond))
        let chunkSamples = audioSampleRate / spec.framesPerSecond
        var audioWritten = 0
        func appendAudioChunk(_ audio: AVAssetWriterInput) async throws {
            while !audio.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let buffer = try silentAudioBuffer(startSample: audioWritten * chunkSamples, count: chunkSamples)
            guard audio.append(buffer) else {
                throw TestClipError.writerFailed(writer.error?.localizedDescription ?? "append audio")
            }
            audioWritten += 1
        }
        for index in 0..<frameCount {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let buffer = index < frameCount / 2 ? early : late
            let time = CMTime(value: CMTimeValue(index), timescale: CMTimeScale(spec.framesPerSecond))
            guard adaptor.append(buffer, withPresentationTime: time) else {
                throw TestClipError.writerFailed(writer.error?.localizedDescription ?? "append")
            }
            if let audioInput, audioWritten < audioChunks { try await appendAudioChunk(audioInput) }
        }
        input.markAsFinished()
        if let audioInput {
            while audioWritten < audioChunks { try await appendAudioChunk(audioInput) }
            audioInput.markAsFinished()
        }
        let sessionEnd = max(spec.seconds + spec.containerExtraSeconds, spec.audioSeconds ?? 0)
        writer.endSession(atSourceTime: CMTime(seconds: sessionEnd, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw TestClipError.writerFailed(writer.error?.localizedDescription ?? "finishWriting")
        }
        return url
    }

    private static let audioSampleRate = 44_100

    /// `count` samples of 16-bit mono silence starting at `startSample`.
    private static func silentAudioBuffer(startSample: Int, count: Int) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Float64(audioSampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
            magicCookie: nil, extensions: nil, formatDescriptionOut: &format) == noErr, let format else {
            throw TestClipError.pixelBuffer
        }
        let byteCount = count * 2
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: byteCount, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == kCMBlockBufferNoErr, let block,
              CMBlockBufferFillDataBytes(
                with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount) == kCMBlockBufferNoErr
        else { throw TestClipError.pixelBuffer }
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(startSample), timescale: CMTimeScale(audioSampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample) == noErr, let sample else {
            throw TestClipError.pixelBuffer
        }
        return sample
    }

    /// A BGRA buffer: red top-left, green top-right, blue bottom-left, `bottomRight` bottom-right.
    private static func pixelBuffer(_ spec: ClipSpec, bottomRight: RGB) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, spec.width, spec.height, kCVPixelFormatType_32BGRA, nil, &created)
        guard let buffer = created else { throw TestClipError.pixelBuffer }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw TestClipError.pixelBuffer }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)

        func pixel(_ c: RGB) -> UInt32 {
            UInt32(c.b) | UInt32(c.g) << 8 | UInt32(c.r) << 16 | 0xFF00_0000
        }
        func row(left: RGB, right: RGB) -> [UInt32] {
            let half = spec.width / 2
            return [UInt32](repeating: pixel(left), count: half)
                + [UInt32](repeating: pixel(right), count: spec.width - half)
        }
        let top = row(left: .red, right: .green)
        let bottom = row(left: .blue, right: bottomRight)
        for y in 0..<spec.height {
            let source = y < spec.height / 2 ? top : bottom
            source.withUnsafeBytes { _ = memcpy(base + y * bytesPerRow, $0.baseAddress!, spec.width * 4) }
        }
        return buffer
    }
}

/// A decoded picture that tests can sample at normalised positions.
struct DecodedImage {
    let width: Int
    let height: Int
    private let pixels: [UInt8]

    init(jpeg data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw TestClipError.pixelBuffer
        }
        try self.init(cgImage: image)
    }

    init(cgImage image: CGImage) throws {
        width = image.width
        height = image.height
        var raw = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawn = raw.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw TestClipError.pixelBuffer }
        pixels = raw
    }

    /// Colour at a normalised position, (0,0) = top-left.
    func colour(x: Double, y: Double) -> RGB {
        let px = min(width - 1, Int(x * Double(width)))
        let py = min(height - 1, Int(y * Double(height)))
        let offset = (py * width + px) * 4
        return RGB(r: pixels[offset], g: pixels[offset + 1], b: pixels[offset + 2])
    }

    /// Nearest palette colour at the centres of the top-left, top-right, bottom-left, bottom-right quadrants.
    var quadrantColours: [RGB] {
        [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)]
            .map { colour(x: $0.0, y: $0.1).nearestPaletteColour }
    }
}

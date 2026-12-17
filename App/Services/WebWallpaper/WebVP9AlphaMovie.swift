import Accelerate
import AVFoundation
import VideoToolbox
import WallpaperMedia
import os

/// A one-time conversion of a VP9 overlay, preserving its optional sound track. WebKit plays the resulting
/// HEVC movie itself, including seeks, loops and playback-rate changes.
enum WebVP9AlphaMovie {
    enum Failure: Error { case unsupported, decode, encode, timeout }

    static func write(from source: URL, to destination: URL) async throws {
        try Task.checkCancellation()
        guard WebMFile.isVP9Alpha(at: source) else { throw Failure.unsupported }
        let file = try WebMFile.open(at: source)
        try validate(file)
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        let picture = try Picture(file, writer: writer)
        let sound = file.hasPlayableAudio ? try Sound(file, writer: writer) : nil
        guard writer.startWriting() else { throw writer.error ?? Failure.encode }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        try await encode(picture, sound, writer: writer)
        writer.endSession(atSourceTime: file.duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.encode }
    }

    private static func validate(_ file: WebMFile) throws {
        let size = file.codedSize
        guard file.warnings.isEmpty, file.audioUnavailableReason == nil, file.bitDepth == 8,
              file.preferredTransform.isIdentity, size == file.presentationSize,
              (16...4096).contains(size.width), (16...4096).contains(size.height),
              size.width * size.height <= 9_000_000, (1...18_000).contains(file.frameCount),
              file.duration.seconds > 0, file.duration.seconds <= 300 else { throw Failure.unsupported }
    }

    // The writer can hold either input until the other supplies more data.
    // Service both independently and never spin while the encoder is busy.
    private static func encode(_ picture: Picture, _ sound: Sound?, writer: AVAssetWriter) async throws {
        var deadline = ContinuousClock.now + .seconds(10)
        while !picture.finished || sound?.finished == false {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw writer.error ?? Failure.encode }
            let pictureAdvanced = try autoreleasepool { try picture.advance(writer: writer) }
            let soundAdvanced = try autoreleasepool { try sound?.advance(writer: writer) ?? false }
            if pictureAdvanced || soundAdvanced {
                deadline = ContinuousClock.now + .seconds(10)
                continue
            }
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private final class Picture {
        private let file: WebMFile
        private let color: Plane
        private let alpha: Plane
        private let input: AVAssetWriterInput
        private let adaptor: AVAssetWriterInputPixelBufferAdaptor
        private var frames = 0
        private var last = CMTime.negativeInfinity
        var finished: Bool { frames == file.frameCount }

        init(_ file: WebMFile, writer: AVAssetWriter) throws {
            let mask = try file.alphaVideo()
            guard mask.bitDepth == 8 else { throw Failure.unsupported }
            self.file = file
            color = try Plane(file, format: kCVPixelFormatType_32BGRA)
            alpha = try Plane(mask, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            let size = file.codedSize
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha,
                AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAllowFrameReorderingKey: false,
                    AVVideoQualityKey: 0.78,
                    kVTCompressionPropertyKey_TargetQualityForAlpha as String: 0.95
                ] as [String: Any]
            ]
            guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw Failure.unsupported }
            input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height)
            ])
            guard writer.canAdd(input) else { throw Failure.unsupported }
            writer.add(input)
        }

        func advance(writer: AVAssetWriter) throws -> Bool {
            guard !finished, input.isReadyForMoreMediaData else { return false }
            guard let pool = adaptor.pixelBufferPool else { throw Failure.encode }
            let (rgb, time) = try color.next()
            let (mask, alphaTime) = try alpha.next()
            let pts = time - file.firstPresentationTime
            guard time == alphaTime, pts.isNumeric, pts >= .zero, pts > last, pts < file.duration else {
                throw Failure.unsupported
            }
            let output = try combine(color: rgb, mask: mask, pool: pool)
            guard adaptor.append(output, withPresentationTime: pts) else { throw writer.error ?? Failure.encode }
            last = pts
            frames += 1
            if frames.isMultiple(of: 60) {
                let size = try writer.outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 512 << 20 else { throw CocoaError(.fileWriteOutOfSpace) }
            }
            if finished { input.markAsFinished() }
            return true
        }
    }

    /// Decodes to PCM for the writer without opening an audio device.
    private final class Sound {
        private let input: AVAssetWriterInput
        private let samples: WebMAudioReader
        private(set) var finished = false

        init(_ file: WebMFile, writer: AVAssetWriter) throws {
            samples = try file.makeAudioReader()
            samples.rewind(withTimeOffset: .zero - file.firstPresentationTime, limit: file.duration)
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: samples.sampleRate,
                AVNumberOfChannelsKey: samples.channelCount, AVEncoderBitRateKey: 128_000
            ], sourceFormatHint: samples.formatDescription)
            guard writer.canAdd(input) else { throw Failure.unsupported }
            writer.add(input)
        }

        func advance(writer: AVAssetWriter) throws -> Bool {
            guard !finished, input.isReadyForMoreMediaData else { return false }
            guard let buffer = samples.copyNextSampleBuffer() else {
                if let error = samples.error { throw error }
                input.markAsFinished()
                finished = true
                return true
            }
            guard input.append(buffer) else { throw writer.error ?? Failure.encode }
            return true
        }
    }

    /// Decode the two streams separately. Their presentation times agree but the
    /// codec reference frames and sync samples need not.
    private final class Plane {
        private let samples: WebMVideoReader
        private let decoder: VTDecompressionSession
        private let image = OSAllocatedUnfairLock<CVPixelBuffer?>(uncheckedState: nil)

        init(_ file: WebMFile, format: OSType) throws {
            samples = file.makeVideoReader()
            var session: VTDecompressionSession?
            let attributes = [kCVPixelBufferPixelFormatTypeKey as String: format] as CFDictionary
            let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: file.videoFormatDescription,
                decoderSpecification: nil, imageBufferAttributes: attributes, outputCallback: nil,
                decompressionSessionOut: &session)
            guard status == noErr, let session else { throw Failure.decode }
            decoder = session
        }

        deinit { VTDecompressionSessionInvalidate(decoder) }

        func next() throws -> (CVPixelBuffer, CMTime) {
            guard let sample = samples.copyNextSampleBuffer() else { throw Failure.decode }
            let flags = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            guard flags?.first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool != true else { throw Failure.unsupported }
            let result = image
            // With no asynchronous or temporal flags the callback runs before return.
            let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                status, _, pixel, _, _ in
                if status == noErr { result.withLockUnchecked { $0 = pixel } }
            }
            let buffer = result.withLockUnchecked { value in
                defer { value = nil }
                return value
            }
            guard status == noErr, let buffer else { throw Failure.decode }
            return (buffer, sample.presentationTimeStamp)
        }
    }

    /// BlockAdditional carries coverage as raw 0...255 luma. Colour conversion of
    /// the mask would expand video range and lose the soft edges. In BGRA the
    /// last byte is the alpha component. HEVC expects premultiplied colour.
    private static func combine(color: CVPixelBuffer, mask: CVPixelBuffer, pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        var target: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &target) == kCVReturnSuccess, let target,
              CVPixelBufferGetPixelFormatType(color) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              CVPixelBufferGetPlaneCount(mask) == 2 else { throw Failure.decode }
        let width = CVPixelBufferGetWidth(target), height = CVPixelBufferGetHeight(target)
        guard CVPixelBufferGetWidth(color) == width, CVPixelBufferGetHeight(color) == height,
              CVPixelBufferGetWidthOfPlane(mask, 0) == width, CVPixelBufferGetHeightOfPlane(mask, 0) == height else {
            throw Failure.unsupported
        }
        guard CVPixelBufferLockBaseAddress(color, .readOnly) == 0 else { throw Failure.decode }
        defer { CVPixelBufferUnlockBaseAddress(color, .readOnly) }
        guard CVPixelBufferLockBaseAddress(mask, .readOnly) == 0 else { throw Failure.decode }
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard CVPixelBufferLockBaseAddress(target, []) == 0 else { throw Failure.encode }
        defer { CVPixelBufferUnlockBaseAddress(target, []) }
        func view(_ base: UnsafeMutableRawPointer?, _ stride: Int) throws -> vImage_Buffer {
            guard let base else { throw Failure.decode }
            return vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: stride)
        }
        var rgb = try view(CVPixelBufferGetBaseAddress(color), CVPixelBufferGetBytesPerRow(color))
        var alpha = try view(CVPixelBufferGetBaseAddressOfPlane(mask, 0), CVPixelBufferGetBytesPerRowOfPlane(mask, 0))
        var out = try view(CVPixelBufferGetBaseAddress(target), CVPixelBufferGetBytesPerRow(target))
        var same = out
        guard vImageOverwriteChannels_ARGB8888(&alpha, &rgb, &out, 1, 0) == 0,
              vImagePremultiplyData_RGBA8888(&out, &same, 0) == 0 else { throw Failure.encode }
        return target
    }
}

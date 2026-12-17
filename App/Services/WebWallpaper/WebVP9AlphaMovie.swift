import AVFoundation
import VideoToolbox
import WallpaperMedia

/// A one-time conversion of a VP9 overlay, preserving its optional sound track. WebKit plays the resulting
/// HEVC movie itself, including seeks, loops and playback-rate changes.
enum WebVP9AlphaMovie {
    enum Failure: Error { case unsupported, decode, encode, timeout }

    static func write(from source: URL, to destination: URL, progress: @escaping @Sendable () -> Void = {}) async throws {
        try Task.checkCancellation()
        // Both indexes only read the source. A timeout here can give the
        // slot to another movie without ever running a second encoder.
        let (file, mask) = try await WebAlphaMovieDeadline.read {
            guard WebMFile.isVP9Alpha(at: source) else { throw Failure.unsupported }
            let file = try WebMFile.open(at: source)
            try validate(file)
            try Task.checkCancellation()
            return (file, try file.alphaVideo())
        }
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        let picture = try Picture(file, mask: mask, writer: writer, progress: progress)
        let sound = try Sound(file, writer: writer)
        try writer.checkOverlayWrite(writer.startWriting())
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        try await encode(picture, sound, writer: writer)
        writer.endSession(atSourceTime: file.duration)
        try await finish { done in writer.finishWriting(completionHandler: done) }
        try writer.checkOverlayWrite(writer.status == .completed)
    }

    // A missing system completion must not hold the converter queue. The
    // caller cancels unfinished writers on every exit from write().
    static func finish(timeout: Duration = .seconds(10),
                       start: (@escaping @Sendable () -> Void) -> Void) async throws {
        let (events, sink) = AsyncStream<Bool>.makeStream()
        let timer = Task {
            try await Task.sleep(for: timeout)
            sink.yield(false)
            sink.finish()
        }
        defer { timer.cancel(); sink.finish() }
        try Task.checkCancellation()
        start { sink.yield(true); sink.finish() }
        var next = events.makeAsyncIterator()
        guard let completed = await next.next() else { throw CancellationError() }
        guard completed else { throw Failure.timeout }
        try Task.checkCancellation()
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
            try writer.checkOverlayWrite(writer.status == .writing)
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
        private let decoder: WebAlphaFrameDecoder
        private let input: AVAssetWriterInput
        private let adaptor: AVAssetWriterInputPixelBufferAdaptor
        private let progress: @Sendable () -> Void
        private var frames = 0
        var finished: Bool { frames == file.frameCount }

        init(_ file: WebMFile, mask: WebMFile, writer: AVAssetWriter, progress: @escaping @Sendable () -> Void) throws {
            self.file = file
            self.progress = progress
            decoder = try WebAlphaFrameDecoder(file, mask: mask)
            let size = file.codedSize
            let settings = Self.settings(for: size)
            guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw Failure.unsupported }
            input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height)
            ])
            try writer.addOverlayInput(input)
        }

        private static func settings(for size: CGSize) -> [String: Any] {
            [
                AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha,
                AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoAllowFrameReorderingKey: false,
                    AVVideoQualityKey: 0.78,
                    kVTCompressionPropertyKey_TargetQualityForAlpha as String: 0.95
                ] as [String: Any]
            ]
        }

        func advance(writer: AVAssetWriter) throws -> Bool {
            guard !finished, input.isReadyForMoreMediaData else { return false }
            guard let pool = adaptor.pixelBufferPool else { throw Failure.encode }
            if let (output, pts) = try decoder.next(pool: pool) {
                try writer.checkOverlayWrite(adaptor.append(output, withPresentationTime: pts))
            }
            frames += 1
            if frames.isMultiple(of: 60) {
                let size = try writer.outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 512 << 20 else { throw CocoaError(.fileWriteOutOfSpace) }
                progress()
            }
            if finished { input.markAsFinished() }
            return true
        }
    }

    /// Decodes to PCM for the writer without opening an audio device.
    private final class Sound {
        private let input: AVAssetWriterInput
        private let samples: WebMAudioReader
        private var first: CMSampleBuffer?
        private(set) var finished = false

        init?(_ file: WebMFile, writer: AVAssetWriter) throws {
            guard file.hasPlayableAudio else { return nil }
            let samples = try file.makeAudioReader()
            // Limit from the audio start to the final picture, including
            // pre-roll. An audio track outside the picture has no samples
            // to play and needs no writer input.
            let span = file.firstPresentationTime + file.duration - samples.startTime
            guard span.isNumeric, span.seconds <= 600 else { throw Failure.unsupported }
            guard span > .zero else { return nil }
            samples.rewind(withTimeOffset: .zero - file.firstPresentationTime, limit: span)
            guard let first = try Self.firstSample(in: samples) else { return nil }
            self.first = first
            self.samples = samples
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: samples.sampleRate,
                AVNumberOfChannelsKey: samples.channelCount, AVEncoderBitRateKey: 128_000
            ], sourceFormatHint: samples.formatDescription)
            try writer.addOverlayInput(input)
        }

        private static func firstSample(in samples: WebMAudioReader) throws -> CMSampleBuffer? {
            while let buffer = try read(samples) {
                try Task.checkCancellation()
                let start = buffer.presentationTimeStamp
                guard start < .zero else { return buffer }
                // PCM buffers can straddle time zero. Drop only samples
                // before the first picture, retaining the remaining timing.
                let skip = CMTimeConvertScale(.zero - start, timescale: CMTimeScale(samples.sampleRate),
                                              method: .roundTowardPositiveInfinity).value
                if skip < buffer.numSamples {
                    return try CMSampleBuffer(copying: buffer, forRange: Int(skip)..<buffer.numSamples)
                }
            }
            return nil
        }

        private static func read(_ samples: WebMAudioReader) throws -> CMSampleBuffer? {
            if let buffer = samples.copyNextSampleBuffer() { return buffer }
            if let error = samples.error { throw error }
            guard samples.atEnd else { throw Failure.decode }
            return nil
        }

        func advance(writer: AVAssetWriter) throws -> Bool {
            guard !finished, input.isReadyForMoreMediaData else { return false }
            guard let buffer = try first ?? Self.read(samples) else {
                input.markAsFinished()
                finished = true
                return true
            }
            first = nil
            try writer.checkOverlayWrite(input.append(buffer))
            return true
        }
    }
}

private extension AVAssetWriter {
    func addOverlayInput(_ input: AVAssetWriterInput) throws {
        guard canAdd(input) else { throw WebVP9AlphaMovie.Failure.unsupported }
        add(input)
    }

    func checkOverlayWrite(_ succeeded: Bool) throws {
        guard succeeded else { throw error ?? WebVP9AlphaMovie.Failure.encode }
    }
}

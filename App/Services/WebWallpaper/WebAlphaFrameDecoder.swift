import Accelerate
import CoreMedia
import VideoToolbox
import WallpaperMedia
import os

/// Reads one picture and its matching mask at a time. There is no retained
/// frame queue. The writer supplies the pool for the combined BGRA pixels.
final class WebAlphaFrameDecoder {
    private typealias Failure = WebVP9AlphaMovie.Failure
    private let file: WebMFile
    private let color: Plane
    private let alpha: Plane
    private var last = CMTime.negativeInfinity

    init(_ file: WebMFile) throws {
        let mask = try file.alphaVideo()
        guard mask.bitDepth == 8 else { throw Failure.unsupported }
        self.file = file
        color = try Plane(file, format: kCVPixelFormatType_32BGRA)
        // Match the decoder's declared range so it returns the stored mask
        // bytes unchanged. A full-to-video conversion turns 0...255 into 16...235.
        let fullRange = CMFormatDescriptionGetExtension(mask.videoFormatDescription,
            extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool == true
        alpha = try Plane(mask, format: fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                                                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    }

    func next(pool: CVPixelBufferPool) throws -> (CVPixelBuffer, CMTime)? {
        let (rgb, time) = try color.next()
        let (mask, alphaTime) = try alpha.next()
        guard time == alphaTime else { throw Failure.unsupported }
        // Invisible packets have already updated both decoders' references.
        // They do not contribute a picture or advance presentation time.
        if rgb == nil && mask == nil { return nil }
        guard let rgb, let mask else { throw Failure.unsupported }
        let pts = time - file.firstPresentationTime
        guard pts.isNumeric, pts >= .zero, pts > last, pts < file.duration else {
            throw Failure.unsupported
        }
        let output = try Self.combine(color: rgb, mask: mask, pool: pool)
        last = pts
        return (output, pts)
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

        func next() throws -> (CVPixelBuffer?, CMTime) {
            guard let sample = samples.copyNextSampleBuffer() else { throw Failure.decode }
            let flags = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let hidden = flags?.first?[kCMSampleAttachmentKey_DoNotDisplay] as? Bool == true
            let result = image
            // With no asynchronous or temporal flags the callback runs before return.
            let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample,
                flags: hidden ? [._DoNotOutputFrame] : [], infoFlagsOut: nil) {
                status, _, pixel, _, _ in
                if status == noErr { result.withLockUnchecked { $0 = pixel } }
            }
            let buffer = result.withLockUnchecked { value in
                defer { value = nil }
                return value
            }
            guard status == noErr else { throw Failure.decode }
            if hidden { return (nil, sample.presentationTimeStamp) }
            guard let buffer else { throw Failure.decode }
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
              isMaskFormat(CVPixelBufferGetPixelFormatType(mask)),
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

    private static func isMaskFormat(_ type: OSType) -> Bool {
        type == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || type == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }
}

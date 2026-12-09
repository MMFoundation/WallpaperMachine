import CoreGraphics
import XCTest
@testable import WallpaperMachine

/// Smoothing of previews drawn far larger than they are: which pictures get it and what comes out.
final class PreviewSmootherTests: XCTestCase {
    /// A checkerboard of single pixels: the dither a 256-colour GIF is full of.
    private func dithered(_ side: Int) throws -> CGImage {
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side where (x + y).isMultiple(of: 2) {
                for channel in 0..<3 { pixels[(y * side + x) * 4 + channel] = 0 }
            }
        }
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    /// The red channel of the pixel at (`x`, `y`).
    private func red(_ image: CGImage, _ x: Int, _ y: Int) throws -> Int {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return Int(pixel[0])
    }

    func testOnlyASmallPictureDrawnMuchLargerIsSmoothed() {
        XCTAssertTrue(PreviewSmoother.wantsSmoothing(pixels: 256, drawn: 1400))
        XCTAssertTrue(PreviewSmoother.wantsSmoothing(pixels: 512, drawn: 1400))
        XCTAssertFalse(PreviewSmoother.wantsSmoothing(pixels: 700, drawn: 1400), "twice its size is left to the view")
        XCTAssertFalse(PreviewSmoother.wantsSmoothing(pixels: 1400, drawn: 1400))
        XCTAssertFalse(PreviewSmoother.wantsSmoothing(pixels: 1200, drawn: 6000), "not a small preview")
        XCTAssertFalse(PreviewSmoother.wantsSmoothing(pixels: 0, drawn: 1400))
    }

    func testASmallPictureComesOutAtTheDrawnSizeWithoutItsDither() throws {
        let smoother = PreviewSmoother()
        let small = try dithered(64)
        let smooth = try XCTUnwrap(smoother.smoothed(small, longSide: 400))
        XCTAssertEqual(smooth.width, 400)
        XCTAssertEqual(smooth.height, 400)
        // The checkerboard was black beside white; smoothed, the middle is an even grey (half the
        // light, which is lighter than half the sRGB value).
        let samples = try [(200, 200), (203, 200), (200, 203), (190, 210)].map { try red(smooth, $0.0, $0.1) }
        for sample in samples { XCTAssertTrue((100...215).contains(sample), "neither black nor white: \(samples)") }
        XCTAssertLessThan(samples.max()! - samples.min()!, 30, "neighbouring pixels no longer alternate: \(samples)")
    }

    func testAPictureIsNeverEnlargedPastTheMostAndOneThatNeedsNoneComesBackNil() throws {
        let smoother = PreviewSmoother()
        let tiny = try dithered(16)
        let enlarged = try XCTUnwrap(smoother.smoothed(tiny, longSide: 4000))
        XCTAssertEqual(enlarged.width, Int(16 * PreviewSmoother.mostEnlargement), "the view scales the rest of the way")
        XCTAssertNil(smoother.smoothed(try dithered(64), longSide: 100))
    }
}

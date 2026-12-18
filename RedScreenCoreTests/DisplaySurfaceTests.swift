import CoreGraphics
import CoreVideo
import Foundation
import IOSurface
import VideoToolbox
import XCTest

@testable import RedScreenCore

/// Screenshots are shown from surfaces RedScreen owns, so closing a document frees its pixels.
final class DisplaySurfaceTests: XCTestCase {
    func testSurfaceHoldsTheSamePixelsAndColourSpace() throws {
        // An odd width makes the surface pad its rows.
        let width = 37, height = 5
        for space in [RenderingColorSpace.sRGB, .displayP3] {
            let layout = PixelBufferLayout(
                dimensions: try PixelDimensions(width: width, height: height), colorSpace: space)
            let source = (0..<layout.byteCount).map { UInt8(truncatingIfNeeded: $0 &* 7) }
            let surface = try XCTUnwrap(DecodedPixels(bytes: Data(source), layout: layout).makeDisplaySurface())

            XCTAssertEqual(surface.width, width)
            XCTAssertEqual(surface.height, height)
            XCTAssertEqual(surface.pixelFormat, kCVPixelFormatType_32BGRA)
            let description = try XCTUnwrap(IOSurfaceCopyValue(surface, kIOSurfaceColorSpace))
            XCTAssertEqual(CGColorSpace(propertyListPlist: description)?.name, space.cgName)

            surface.lock(options: .readOnly, seed: nil)
            defer { surface.unlock(options: .readOnly, seed: nil) }
            let shown = surface.baseAddress.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    let from = y * layout.bytesPerRow + x * 4
                    let to = y * surface.bytesPerRow + x * 4
                    XCTAssertEqual([shown[to + 2], shown[to + 1], shown[to], shown[to + 3]],
                                   Array(source[from..<from + 4]), "Pixel \(x),\(y)")
                }
            }
        }
    }

    func testErasingClearsEveryPixel() throws {
        let layout = PixelBufferLayout(dimensions: try PixelDimensions(width: 37, height: 5), colorSpace: .sRGB)
        let pixels = DecodedPixels(bytes: Data(repeating: 0xAB, count: layout.byteCount), layout: layout)
        let surface = try XCTUnwrap(pixels.makeDisplaySurface())
        surface.erasePixels()
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let bytes = UnsafeRawBufferPointer(start: surface.baseAddress, count: surface.allocationSize)
        XCTAssertTrue(bytes.allSatisfy { $0 == 0 })
    }

    func testOpaqueBufferHasNoSurface() {
        XCTAssertNil(DecodedPixels(bytes: Data([1, 2, 3])).makeDisplaySurface())
    }

    /// Showing a `CGImage`, through SwiftUI or a layer, leaves full-size copies in a Core Graphics
    /// cache after the document closes. The app target must use `makeDisplaySurface()` instead.
    func testAppNeverShowsScreenshotsAsCGImages() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RedScreen/UI")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)
        for url in files {
            let text = try String(contentsOf: url, encoding: .utf8)
            for banned in ["CGImage", "NSImage", "Image(decorative:"] {
                XCTAssertFalse(text.contains(banned), "\(url.lastPathComponent) uses \(banned)")
            }
        }
    }

    // MARK: - Core Graphics image cache

    /// Drawing a captured frame into a `CGContext` leaves a full-size copy in a process-wide cache.
    /// Capture conversion, the half-size recognition pass, and display surfaces must not.
    func testProcessingLeavesNoScreenshotInTheCoreGraphicsCache() throws {
        let frameBytes = Self.width * Self.height * 4
        let before = Self.purgeableBytes()
        for index in 0..<4 {
            try autoreleasepool {
                let captured = try CapturedImageNormalizer.normalize(
                    Self.surfaceBackedFrame(gray: UInt8(40 + index)), treatsTransparentAsProtected: false)
                XCTAssertNotNil(captured.pixels.makeDisplaySurface())
                XCTAssertNotNil(VisionTextRecognizer.halfSizeImage(captured.pixels))
            }
        }
        XCTAssertLessThan(Self.purgeableBytes() - before, frameBytes / 2, "A screenshot copy was left in the cache")

        // Control: the same measurement must notice the copies that drawing leaves behind.
        let control = Self.purgeableBytes()
        for index in 0..<4 {
            try autoreleasepool {
                let context = try XCTUnwrap(CGContext(
                    data: nil, width: Self.width, height: Self.height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(try Self.surfaceBackedFrame(gray: UInt8(80 + index)),
                             in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
            }
        }
        XCTAssertGreaterThan(Self.purgeableBytes() - control, frameBytes, "The measurement must detect cached copies")
    }

    func testHalfSizeImageKeepsOrientationAndColour() throws {
        // Red top half, blue bottom half.
        let layout = PixelBufferLayout(dimensions: try PixelDimensions(width: 40, height: 40), colorSpace: .sRGB)
        let bytes = (0..<40).flatMap { y in (0..<40).flatMap { _ in y < 20 ? [255, 0, 0, 255] : [0, 0, 255, 255] as [UInt8] } }
        let image = try XCTUnwrap(VisionTextRecognizer.halfSizeImage(DecodedPixels(bytes: Data(bytes), layout: layout)))
        XCTAssertEqual([image.width, image.height], [20, 20])
        let half = try XCTUnwrap(image.dataProvider?.data as Data?)
        XCTAssertEqual(Array(half[0..<4]), [255, 0, 0, 255])
        XCTAssertEqual(Array(half[(half.count - 4)...]), [0, 0, 255, 255])
    }

    private static let width = 1920, height = 1200

    /// Bytes in use in the zone Core Graphics uses for cached image data.
    private static func purgeableBytes() -> Int {
        var statistics = malloc_statistics_t()
        malloc_zone_statistics(malloc_default_purgeable_zone(), &statistics)
        return Int(statistics.size_in_use)
    }

    /// A frame in graphics memory, as ScreenCaptureKit delivers them.
    private static func surfaceBackedFrame(gray: UInt8) throws -> CGImage {
        var created: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &created)
        let buffer = try XCTUnwrap(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        memset(try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)), Int32(gray), CVPixelBufferGetDataSize(buffer))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey,
                              try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)), .shouldPropagate)
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
        return try XCTUnwrap(image)
    }
}

import Accelerate
import CoreGraphics
import Foundation

/// Converts a freshly captured `CGImage` into the same canonical in-memory form as an import:
/// upright, tightly packed RGBA8 premultiplied-last pixels in sRGB or Display P3.
///
/// This is the capture side of the import normalization boundary. It enforces the import pixel
/// budget before allocating, keeps only pixels and their colour space, writes nothing, and treats
/// a fully transparent window capture as protected content.
public enum CapturedImageNormalizer {
    public static func normalize(
        _ image: CGImage,
        policy: ImageImportPolicy = .standard,
        treatsTransparentAsProtected: Bool
    ) throws -> ImportedImage {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { throw CaptureError.emptyRegion }
        let (pixelCount, overflow) = width.multipliedReportingOverflow(by: height)
        guard width <= policy.maximumDimension, height <= policy.maximumDimension,
              !overflow, pixelCount <= policy.maximumPixelCount else {
            throw CaptureError.tooLarge
        }
        let pixels: DecodedPixels
        do {
            pixels = try PixelNormalization.draw(image, width: width, height: height)
        } catch {
            throw CaptureError.failed
        }
        if treatsTransparentAsProtected, isFullyTransparent(pixels) {
            throw CaptureError.protectedContent
        }
        return ImportedImage(
            sourceIdentity: SourceImageIdentity(),
            pixelDimensions: try PixelDimensions(width: width, height: height),
            pixels: pixels
        )
    }

    static func isFullyTransparent(_ pixels: DecodedPixels) -> Bool {
        pixels.bytes.withUnsafeBytes { buffer in
            stride(from: 3, to: buffer.count, by: 4).allSatisfy { buffer[$0] == 0 }
        }
    }
}

/// Shared pixel conversion for imports and captures.
enum PixelNormalization {
    enum Failure: Error { case context }

    /// Copies `image` 1:1 into a new canonical buffer in the rendering colour space chosen for the
    /// image's own colour space.
    ///
    /// vImage does the conversion because drawing the image into a `CGContext` leaves a full-size
    /// copy of its pixels in a process-wide Core Graphics cache after the document closes. Drawing
    /// is only the fallback for a format vImage can't read.
    static func draw(_ image: CGImage, width: Int, height: Int) throws -> DecodedPixels {
        let colorSpace = ImageIOImageImporter.renderingColorSpace(for: image.colorSpace)
        let dimensions = try PixelDimensions(width: width, height: height)
        let layout = PixelBufferLayout(dimensions: dimensions, colorSpace: colorSpace)
        guard let cgColorSpace = CGColorSpace(name: colorSpace.cgName) else { throw Failure.context }
        if image.width == width, image.height == height,
           let bytes = convert(image, to: layout, colorSpace: cgColorSpace) {
            return DecodedPixels(bytes: bytes, layout: layout)
        }
        var bytes = Data(count: layout.byteCount)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: layout.bytesPerRow,
                space: cgColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw Failure.context }
        return DecodedPixels(bytes: bytes, layout: layout)
    }

    /// Converts straight into the canonical buffer, or returns nil if vImage can't read the format.
    private static func convert(_ image: CGImage, to layout: PixelBufferLayout, colorSpace: CGColorSpace) -> Data? {
        var format = vImage_CGImageFormat(
            bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: Unmanaged.passUnretained(colorSpace),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            version: 0, decode: nil, renderingIntent: .defaultIntent
        )
        var bytes = Data(count: layout.byteCount)
        let status = bytes.withUnsafeMutableBytes { buffer -> vImage_Error in
            var output = vImage_Buffer(
                data: buffer.baseAddress, height: vImagePixelCount(layout.dimensions.height),
                width: vImagePixelCount(layout.dimensions.width), rowBytes: layout.bytesPerRow
            )
            return vImageBuffer_InitWithCGImage(&output, &format, nil, image, vImage_Flags(kvImageNoAllocate))
        }
        return status == kvImageNoError ? bytes : nil
    }
}

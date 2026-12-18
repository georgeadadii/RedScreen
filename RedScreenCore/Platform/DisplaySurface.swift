import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import IOSurface

extension IOSurface {
    /// Overwrites the pixels with zeros. The window server can keep the last surface it showed
    /// after the window closes; it shares this memory, so erasing here clears its copy too.
    public func erasePixels() {
        guard lock(options: [], seed: nil) == KERN_SUCCESS else { return }
        memset(baseAddress, 0, allocationSize)
        unlock(options: [], seed: nil)
    }
}

extension DecodedPixels {
    /// Copies the pixels into a new `IOSurface` that Core Animation can show directly.
    ///
    /// Never show a screenshot as a `CGImage` or a SwiftUI `Image`. Core Animation first redraws
    /// it into the display's format, and Core Graphics keeps that full-size copy in a process-wide
    /// cache that can't be cleared, so unredacted pixels outlive the closed document. A surface in
    /// a native format needs no redraw, and its memory is freed with its last reference.
    ///
    /// Returns nil for opaque test buffers that have no layout, or if the surface can't be created.
    public func makeDisplaySurface() -> IOSurface? {
        guard let layout, bytes.count >= layout.byteCount,
              let colorSpace = CGColorSpace(name: layout.colorSpace.cgName) else { return nil }
        let width = layout.dimensions.width
        let height = layout.dimensions.height
        guard let surface = IOSurface(properties: [
            .width: width,
            .height: height,
            .bytesPerElement: 4,
            .pixelFormat: kCVPixelFormatType_32BGRA,
        ]) else { return nil }
        if let description = colorSpace.copyPropertyList() {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, description)
        }

        guard surface.lock(options: [], seed: nil) == KERN_SUCCESS else { return nil }
        defer { surface.unlock(options: [], seed: nil) }
        let status = bytes.withUnsafeBytes { source -> vImage_Error in
            guard let base = source.baseAddress else { return kvImageNullPointerArgument }
            var input = vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: base),
                height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: layout.bytesPerRow
            )
            var output = vImage_Buffer(
                data: surface.baseAddress,
                height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: surface.bytesPerRow
            )
            // RGBA to BGRA.
            return vImagePermuteChannels_ARGB8888(&input, &output, [2, 1, 0, 3], vImage_Flags(kvImageNoFlags))
        }
        return status == kvImageNoError ? surface : nil
    }
}

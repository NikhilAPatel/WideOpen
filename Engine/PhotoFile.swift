import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

/// An upright photo with what its metadata says about the camera.
struct PhotoFile: @unchecked Sendable {
    var image: CGImage
    var focal35: Double?
    /// Depth the camera recorded (Portrait photos), aligned to `image`.
    var embedded: DepthField?

    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? { "This file isn’t a photo Wide Open can read." }
    }

    static func load(_ url: URL) throws -> PhotoFile {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw Failure.unreadable }
        return try load(s)
    }
    static func load(_ data: Data) throws -> PhotoFile {
        guard let s = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.unreadable }
        return try load(s)
    }

    private static func load(_ s: CGImageSource) throws -> PhotoFile {
        let props = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] ?? [:]
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let orientation = CGImagePropertyOrientation(rawValue: (props[kCGImagePropertyOrientation] as? UInt32) ?? 1) ?? .up
        // Cap at 12 MP: the phone's native binned size, and what the engine's memory is budgeted for.
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(4032, max(w, h, 1)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(s, 0, opts as CFDictionary) else { throw Failure.unreadable }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let f35 = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue
        return PhotoFile(image: image, focal35: f35.flatMap { $0 > 5 ? $0 : nil }, embedded: embeddedDepth(s, orientation))
    }

    private static func embeddedDepth(_ s: CGImageSource, _ o: CGImagePropertyOrientation) -> DepthField? {
        for type in [kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypeDepth] {
            guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(s, 0, type) as? [AnyHashable: Any],
                  let raw = try? AVDepthData(fromDictionaryRepresentation: info) else { continue }
            let d = raw.applyingExifOrientation(o).converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
            let m = d.depthDataMap
            CVPixelBufferLockBaseAddress(m, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(m, .readOnly) }
            let w = CVPixelBufferGetWidth(m), h = CVPixelBufferGetHeight(m), bpr = CVPixelBufferGetBytesPerRow(m)
            guard let base = CVPixelBufferGetBaseAddress(m) else { continue }
            var v = [Float](repeating: 0, count: w * h)
            for y in 0..<h {
                let row = base.advanced(by: y * bpr).assumingMemoryBound(to: Float.self)
                for x in 0..<w { v[y * w + x] = row[x].isFinite ? max(row[x], 0) : 0 }
            }
            return DepthField(width: w, height: h, inverseMetres: v, source: .embedded)
        }
        return nil
    }
}

import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Small immutable display data. This is recomputed once when a new frame is
/// accepted, rather than sampling an image from a SwiftUI `body` getter.
struct RGBHistogram: Equatable, Sendable {
    static let binCount = 128
    var red = [Double](repeating: 0, count: binCount)
    var green = [Double](repeating: 0, count: binCount)
    var blue = [Double](repeating: 0, count: binCount)
    var luminance = [Double](repeating: 0, count: binCount)
    var sampleCount = 0

    var peak: Double {
        max(1, red.max() ?? 0, green.max() ?? 0, blue.max() ?? 0, luminance.max() ?? 0)
    }

    static func measure(_ image: CGImage) -> Self {
        let scale = 128.0 / Double(max(image.width, image.height))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        var result = Self()
        let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let drewImage = bytes.withUnsafeMutableBytes { pixels -> Bool in
            guard let context = CGContext(data: pixels.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: info) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drewImage else { return result }
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            let alpha = Int(bytes[offset + 3])
            guard alpha > 0 else { continue }
            // Engine frames are opaque. Unpremultiply other images before
            // counting so transparent pixels do not create false dark peaks.
            let r = min(255, Int(bytes[offset]) * 255 / alpha)
            let g = min(255, Int(bytes[offset + 1]) * 255 / alpha)
            let b = min(255, Int(bytes[offset + 2]) * 255 / alpha)
            let l = Int(0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b))
            result.red[min(binCount - 1, r * binCount / 256)] += 1
            result.green[min(binCount - 1, g * binCount / 256)] += 1
            result.blue[min(binCount - 1, b * binCount / 256)] += 1
            result.luminance[min(binCount - 1, l * binCount / 256)] += 1
            result.sampleCount += 1
        }
        return result
    }
}

/// Only values found in the source bytes are exposed. Missing EXIF stays nil;
/// a record's import/modification date is never presented as a capture date.
struct SourcePhotoMetadata: Equatable, Sendable {
    var pixelWidth: Int?
    var pixelHeight: Int?
    var orientation = 1
    var format: String?
    var camera: String?
    var exposure: String?
    var captureDate: String?
    var colorProfile: String?
    var byteCount = 0

    var orientedWidth: Int? { (5...8).contains(orientation) ? pixelHeight : pixelWidth }
    var orientedHeight: Int? { (5...8).contains(orientation) ? pixelWidth : pixelHeight }
    var dimensionsDescription: String {
        guard let width = orientedWidth, let height = orientedHeight else { return "未记录" }
        return "\(width) × \(height)"
    }

    static func read(_ data: Data) -> Self {
        read(CGImageSourceCreateWithData(data as CFData, nil), byteCount: data.count)
    }

    static func read(_ source: CGImageSource?, byteCount: Int) -> Self {
        var result = Self(byteCount: byteCount)
        guard let source,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return result }
        result.pixelWidth = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue
        result.pixelHeight = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue
        result.orientation = (properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
        if let identifier = CGImageSourceGetType(source) {
            let type = UTType(identifier as String)
            result.format = type?.preferredFilenameExtension?.uppercased() ?? (identifier as String)
        }
        result.colorProfile = properties[kCGImagePropertyProfileName as String] as? String
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let make = (tiff[kCGImagePropertyTIFFMake as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (tiff[kCGImagePropertyTIFFModel as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let model, !model.isEmpty {
            result.camera = if let make, !make.isEmpty, !model.localizedCaseInsensitiveContains(make) { "\(make) \(model)" } else { model }
        } else if let make, !make.isEmpty { result.camera = make }
        result.captureDate = (exif[kCGImagePropertyExifDateTimeOriginal as String] as? String)
            ?? (tiff[kCGImagePropertyTIFFDateTime as String] as? String)
        var exposureParts: [String] = []
        if let time = exif[kCGImagePropertyExifExposureTime as String] as? NSNumber, time.doubleValue > 0 {
            let seconds = time.doubleValue, reciprocal = 1 / seconds
            if seconds < 1, abs(reciprocal - reciprocal.rounded()) < reciprocal * 0.01 {
                exposureParts.append("1/\(Int(reciprocal.rounded())) s")
            } else { exposureParts.append(String(format: "%.3g s", seconds)) }
        }
        if let f = exif[kCGImagePropertyExifFNumber as String] as? NSNumber {
            exposureParts.append(String(format: "ƒ/%.1f", f.doubleValue))
        }
        if let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first {
            exposureParts.append("ISO \(iso.intValue)")
        }
        if !exposureParts.isEmpty { result.exposure = exposureParts.joined(separator: " · ") }
        return result
    }
}

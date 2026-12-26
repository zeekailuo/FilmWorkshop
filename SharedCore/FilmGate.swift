import Foundation

/// Product-side film-gate adaptation (audit finding C-04). The SpektraLab
/// overscan stage requires the incoming frame to match the gate's shape —
/// long/short within ±5 %, either way up (overscan.cpp). 4:3 camera photos
/// do not fit 135 or 120 gates, so the product layer shapes the engine input
/// non-destructively: the crop rect is applied to the decoded image for THIS
/// render (preview and full export alike) and the original file is never
/// altered. The engine's own check stays in place; this layer exists so
/// product images reach it already conformant.
enum FilmGate {
    /// The engine's gate-shape tolerance (overscan.cpp).
    static let tolerance = 0.05

    /// long/short ratio of each gate, from the engine's measured format
    /// table (overscan.cpp kFormats).
    static let aspectRatios: [String: Double] = [
        "135": 36.25 / 24.3,
        "135_half": 24.0 / 18.0,
        "120_645": 56.0 / 41.5,
        "120_6x6": 1.0,
        "120_6x7": 69.5 / 56.0,
        "120_6x8": 76.0 / 56.0,
        "120_6x9": 84.0 / 56.0,
        "135_xpan": 65.0 / 24.0,
        "120_6x12": 112.0 / 56.0,
        "120_6x17": 168.0 / 56.0,
    ]

    static func aspectRatio(for borderFormat: String) -> Double? {
        aspectRatios[borderFormat]
    }

    /// Does a frame of this long/short ratio already fit the gate?
    static func fits(frameRatio: Double, gateRatio: Double) -> Bool {
        guard frameRatio > 0, gateRatio > 0 else { return true }
        return abs(frameRatio / gateRatio - 1.0) <= tolerance
    }

    struct CropRect: Equatable {
        let x: Int, y: Int, width: Int, height: Int
    }

    /// Crop rect in frame pixels that trims the frame to the gate's ratio.
    /// `offset` (0...1) positions the window along the trimmed axis: 0 keeps
    /// the leading edge, 0.5 centres, 1 keeps the trailing edge. Returns nil
    /// when the frame already fits, so conforming scans pass through
    /// untouched.
    static func cropRect(width: Int, height: Int, gateRatio: Double, offset: Double) -> CropRect? {
        guard width > 0, height > 0, gateRatio > 0 else { return nil }
        let longSide = max(width, height), shortSide = min(width, height)
        let frameRatio = Double(longSide) / Double(shortSide)
        guard !fits(frameRatio: frameRatio, gateRatio: gateRatio) else { return nil }
        let position = min(max(offset, 0), 1)
        var cropWidth = width
        var cropHeight = height
        if frameRatio > gateRatio {
            // Frame is longer than the gate: trim the long side.
            if width >= height {
                cropWidth = Int((Double(height) * gateRatio).rounded(.down))
            } else {
                cropHeight = Int((Double(width) * gateRatio).rounded(.down))
            }
        } else {
            // Frame is squarer than the gate: trim the short side.
            if width >= height {
                cropHeight = Int((Double(width) / gateRatio).rounded(.down))
            } else {
                cropWidth = Int((Double(height) / gateRatio).rounded(.down))
            }
        }
        cropWidth = max(1, min(cropWidth, width))
        cropHeight = max(1, min(cropHeight, height))
        if cropWidth == width, cropHeight == height { return nil }
        let x = Int((Double(width - cropWidth) * position).rounded())
        let y = Int((Double(height - cropHeight) * position).rounded())
        return CropRect(x: x, y: y, width: cropWidth, height: cropHeight)
    }
}

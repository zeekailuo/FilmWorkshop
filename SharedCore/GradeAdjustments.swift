// Derived from SpektraLab 1.3.4 (fd891c6), Model/Adjustments.swift,
// Model/CurveMath.swift and Model/Mask.swift (Layer2Uniforms.tone).
// GPL-3.0-or-later. The iOS adaptation keeps these scan-side operations
// separate from the spectral engine and uses its current encoded sRGB output.

import Foundation
import simd

enum GradeCurveChannel: String, Codable, CaseIterable, Identifiable, Sendable {
    case master, luma, red, green, blue
    var id: String { rawValue }
    var title: String {
        switch self {
        case .master: "RGB"
        case .luma: "明度"
        case .red: "红"
        case .green: "绿"
        case .blue: "蓝"
        }
    }
}

struct GradeCurvePoint: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
}

struct GradeCurve: Codable, Equatable, Sendable {
    var points: [GradeCurvePoint] = [.init(x: 0, y: 0), .init(x: 1, y: 1)]
    static let identity = GradeCurve()
    static let tableSize = 256
    var isIdentity: Bool { points == Self.identity.points }

    func index(near point: GradeCurvePoint, tolerance: Double = 0.05) -> Int? {
        points.indices.min { lhs, rhs in
            hypot(points[lhs].x - point.x, points[lhs].y - point.y)
                < hypot(points[rhs].x - point.x, points[rhs].y - point.y)
        }.flatMap { index in
            hypot(points[index].x - point.x, points[index].y - point.y) <= tolerance ? index : nil
        }
    }

    @discardableResult
    mutating func insert(_ point: GradeCurvePoint) -> Int {
        let point = GradeCurvePoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        // A tap on an existing knot selects it rather than making a zero-width segment.
        if let index = points.firstIndex(where: { abs($0.x - point.x) < 0.01 }) { return index }
        let index = points.firstIndex { $0.x > point.x } ?? points.count
        points.insert(point, at: index)
        return index
    }

    mutating func move(_ index: Int, to point: GradeCurvePoint) {
        guard points.indices.contains(index) else { return }
        var point = GradeCurvePoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
        if index == 0 { point.x = 0 }
        else if index == points.count - 1 { point.x = 1 }
        else {
            let low = points[index - 1].x + 0.01, high = points[index + 1].x - 0.01
            point.x = min(max(point.x, min(low, high)), max(low, high))
        }
        points[index] = point
    }

    func isDeletable(_ index: Int) -> Bool { points.count > 2 && index > 0 && index < points.count - 1 }
    mutating func remove(_ index: Int) { if isDeletable(index) { points.remove(at: index) } }

    /// Upstream Fritsch-Carlson interpolation; sampled once when the edit changes.
    func evaluate(_ x: Double) -> Double {
        let n = points.count
        guard n >= 2 else { return x }
        if x <= points[0].x { return points[0].y }
        if x >= points[n - 1].x { return points[n - 1].y }
        var d = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = max(points[i + 1].x - points[i].x, 1e-6)
            d[i] = (points[i + 1].y - points[i].y) / dx
        }
        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]; m[n - 1] = d[n - 2]
        for i in 1..<(n - 1) {
            m[i] = d[i - 1] * d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2
        }
        for i in 0..<(n - 1) where d[i] != 0 {
            let a = m[i] / d[i], b = m[i + 1] / d[i], s = a * a + b * b
            if s > 9 { let t = 3 / sqrt(s); m[i] = t * a * d[i]; m[i + 1] = t * b * d[i] }
        }
        var i = 0
        while i < n - 2 && x > points[i + 1].x { i += 1 }
        let h = max(points[i + 1].x - points[i].x, 1e-6), t = (x - points[i].x) / h
        let t2 = t * t, t3 = t2 * t
        let h00 = 2 * t3 - 3 * t2 + 1, h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2, h11 = t3 - t2
        let y = h00 * points[i].y + h10 * h * m[i] + h01 * points[i + 1].y + h11 * h * m[i + 1]
        return min(max(y, 0), 1)
    }

    func table(size: Int = Self.tableSize) -> [Float] {
        guard size >= 2 else { return [Float(evaluate(0))] }
        return (0..<size).map { Float(evaluate(Double($0) / Double(size - 1))) }
    }
}

struct GradeCurveSet: Codable, Equatable, Sendable {
    var master = GradeCurve.identity
    var luma = GradeCurve.identity
    var red = GradeCurve.identity
    var green = GradeCurve.identity
    var blue = GradeCurve.identity
    var isIdentity: Bool { master.isIdentity && luma.isIdentity && red.isIdentity && green.isIdentity && blue.isIdentity }
    subscript(_ channel: GradeCurveChannel) -> GradeCurve {
        get {
            switch channel {
            case .master: master
            case .luma: luma
            case .red: red
            case .green: green
            case .blue: blue
            }
        }
        set {
            switch channel {
            case .master: master = newValue
            case .luma: luma = newValue
            case .red: red = newValue
            case .green: green = newValue
            case .blue: blue = newValue
            }
        }
    }
    /// Five rows: RGB master, luminance, red, green, blue.
    func tables() -> [Float] { GradeCurveChannel.allCases.flatMap { self[$0].table() } }
}

struct GradeColorZone: Codable, Equatable, Sendable {
    var hue: Double = 0             // degrees, 0...360
    var saturation: Double = 0      // radius, 0...1
    var luminance: Double = 0       // -1...1
    var isNeutral: Bool { saturation == 0 && luminance == 0 }
    var rgbOffset: SIMD3<Float> {
        let h = hue * .pi / 180
        return SIMD3<Float>(Float(cos(h)), Float(cos(h - 2 * .pi / 3)), Float(cos(h + 2 * .pi / 3)))
            * (Float(saturation) * 0.25)
    }
}

struct GradeColorBalance: Codable, Equatable, Sendable {
    var master = GradeColorZone()
    var shadows = GradeColorZone()
    var midtones = GradeColorZone()
    var highlights = GradeColorZone()
    var isNeutral: Bool { master.isNeutral && shadows.isNeutral && midtones.isNeutral && highlights.isNeutral }
}

struct GradeAdjustments: Codable, Equatable, Sendable {
    var enabled = true
    var brightness: Double = 0      // -50...50
    var exposure: Double = 0        // -3...3 stops, scan-side
    var contrast: Double = 0        // -50...50
    var highlights: Double = 0      // -100...100
    var shadows: Double = 0         // -100...100
    var blackPoint: Double = 0      // 0...50
    var whitePoint: Double = 0      // 0...50
    var temperature: Double = 0     // -100...100, scan-side offset, not Kelvin
    var tint: Double = 0            // -100...100
    var saturation: Double = 0      // -100...100
    var vignette: Double = 0        // -100...100, negative darkens corners
    var vignetteMidpoint: Double = 50 // 0...100
    var curves = GradeCurveSet()
    var colorBalance = GradeColorBalance()
    static let identity = GradeAdjustments()

    var isNeutral: Bool {
        brightness == 0 && exposure == 0 && contrast == 0 && highlights == 0 && shadows == 0
        && blackPoint == 0 && whitePoint == 0 && temperature == 0 && tint == 0 && saturation == 0
        && vignette == 0 && curves.isIdentity && colorBalance.isNeutral
    }

    var uniforms: GradeUniforms {
        var u = GradeUniforms()
        let t = Float(temperature) / 100, g = Float(tint) / 100
        u.wbGain = SIMD3(1 + 0.18 * t, 1 - 0.12 * g, 1 - 0.18 * t)
        u.exposureGain = Float(pow(2, exposure))
        u.contrast = Float(contrast) / 100
        u.brightness = Float(brightness) / 100
        u.saturation = 1 + Float(saturation) / 100
        u.highlights = Float(highlights) / 100
        u.shadows = Float(shadows) / 100
        u.blackPoint = Float(blackPoint) / 100
        u.whitePoint = Float(whitePoint) / 100
        u.cbMaster = colorBalance.master.rgbOffset
        u.cbShadows = colorBalance.shadows.rgbOffset
        u.cbMidtones = colorBalance.midtones.rgbOffset
        u.cbHighlights = colorBalance.highlights.rgbOffset
        u.cbLum = SIMD4(Float(colorBalance.master.luminance), Float(colorBalance.shadows.luminance),
                       Float(colorBalance.midtones.luminance), Float(colorBalance.highlights.luminance)) * 0.25
        u.vignetteAmount = Float(vignette) / 100
        u.vignetteMidpoint = Float(vignetteMidpoint) / 100
        u.curvesActive = curves.isIdentity ? 0 : 1
        u.enabled = enabled ? 1 : 0
        return u
    }
}

/// Must match Grade.metal. SIMD3 occupies 16 bytes on both sides.
struct GradeUniforms: Sendable {
    var wbGain = SIMD3<Float>(repeating: 1)
    var exposureGain: Float = 1
    var cbMaster = SIMD3<Float>(repeating: 0)
    var contrast: Float = 0
    var cbShadows = SIMD3<Float>(repeating: 0)
    var brightness: Float = 0
    var cbMidtones = SIMD3<Float>(repeating: 0)
    var saturation: Float = 1
    var cbHighlights = SIMD3<Float>(repeating: 0)
    var highlights: Float = 0
    var cbLum = SIMD4<Float>(repeating: 0)
    var shadows: Float = 0
    var blackPoint: Float = 0
    var whitePoint: Float = 0
    var vignetteAmount: Float = 0
    var vignetteMidpoint: Float = 0.5
    // Current iOS engine output is explicitly encoded sRGB. Do not use the
    // Mac ProPhoto pivot (0.3857) until the whole working-space chain moves.
    var midGrey: Float = 0.4614
    var curvesActive: UInt32 = 0
    var enabled: UInt32 = 1
}

extension GradeAdjustments {
    private enum CodingKeys: String, CodingKey {
        case enabled, brightness, exposure, contrast, highlights, shadows, blackPoint, whitePoint
        case temperature, tint, saturation, vignette, vignetteMidpoint, curves, colorBalance
    }
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? brightness
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? exposure
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? contrast
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? highlights
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? shadows
        blackPoint = try c.decodeIfPresent(Double.self, forKey: .blackPoint) ?? blackPoint
        whitePoint = try c.decodeIfPresent(Double.self, forKey: .whitePoint) ?? whitePoint
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? temperature
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? tint
        saturation = try c.decodeIfPresent(Double.self, forKey: .saturation) ?? saturation
        vignette = try c.decodeIfPresent(Double.self, forKey: .vignette) ?? vignette
        vignetteMidpoint = try c.decodeIfPresent(Double.self, forKey: .vignetteMidpoint) ?? vignetteMidpoint
        curves = try c.decodeIfPresent(GradeCurveSet.self, forKey: .curves) ?? curves
        colorBalance = try c.decodeIfPresent(GradeColorBalance.self, forKey: .colorBalance) ?? colorBalance
    }
}

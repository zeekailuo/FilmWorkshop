import Foundation
import AVFoundation
import CoreGraphics

// Professional camera controls (Phase B, CAM-02–05). State here is what the
// USER asked for; the controller clamps it to the device's reported limits
// before it reaches AVCaptureDevice, and the top-bar readout keeps showing
// the device's actual values — a UI value that the device did not apply is
// never displayed as if it had.

/// One professional control domain's auto/manual mode plus its manual
/// targets. Codable so a later phase can persist/restore pro state.
struct CameraControlState: Equatable, Codable, Sendable {
    /// Shutter + ISO follow the device's continuous auto exposure.
    var exposureAuto = true
    var shutterSeconds: Double = 0
    var iso: Double = 0
    var focusAuto = true
    /// Normalized lens position 0...1. This is NOT a distance; the UI must
    /// never present it as one.
    var lensPosition: Double = 0.5
    var biasEV: Double = 0
    var whiteBalanceAuto = true
    var temperatureK: Double = 5500
    var tint: Double = 0

    /// Clamps every manual target into the device's reported ranges so no
    /// out-of-range value can ever be sent to the hardware.
    func clamped(to limits: CameraControlLimits) -> CameraControlState {
        var next = self
        if limits.hasExposureRange {
            next.iso = min(max(iso, limits.minISO), limits.maxISO)
            next.shutterSeconds = min(max(shutterSeconds, limits.minShutterSeconds), limits.maxShutterSeconds)
        }
        if limits.hasBiasRange {
            next.biasEV = min(max(biasEV, limits.minBiasEV), limits.maxBiasEV)
        }
        next.lensPosition = min(max(lensPosition, 0), 1)
        next.temperatureK = min(max(temperatureK, 2000), 8500)
        next.tint = min(max(tint, -150), 150)
        return next
    }

    var isDefaultAuto: Bool {
        exposureAuto && focusAuto && whiteBalanceAuto && abs(biasEV) < 0.001
    }

    /// Seeds both shutter and ISO from the current live exposure readout before
    /// editing either axis manually, preventing an untouched axis from remaining
    /// `0` and snapping to the device minimum.
    mutating func beginManualExposure(seedReadout readout: ExposureReadout, limits: CameraControlLimits) {
        let wasAuto = exposureAuto
        exposureAuto = false
        guard limits.hasExposureRange else { return }
        if wasAuto || shutterSeconds <= 0 {
            let rawShutter = readout.exposureSeconds > 0
                ? readout.exposureSeconds
                : ExposureScale.shutterSeconds(normalized: 0.5, limits: limits)
            shutterSeconds = ExposureScale.snapShutter(rawShutter, within: limits)
        }
        if wasAuto || iso <= 0 {
            let rawISO = readout.iso > 0
                ? readout.iso
                : (limits.minISO + limits.maxISO) * 0.5
            iso = ExposureScale.snapISO(rawISO, within: limits)
        }
    }

    /// Seeds manual lens position from current autofocus position when leaving AF.
    mutating func beginManualFocus(seedPosition: Double) {
        if focusAuto {
            focusAuto = false
            lensPosition = min(max(seedPosition.isFinite ? seedPosition : 0.5, 0), 1)
        }
    }

    /// Reconciles manual targets against a newly attached lens's limits, resetting
    /// unsupported manual modes back to auto and clamping remaining values.
    func reconciled(to newLimits: CameraControlLimits) -> CameraControlState {
        var next = clamped(to: newLimits)
        if !newLimits.supportsCustomExposure || !newLimits.hasExposureRange {
            next.exposureAuto = true
            next.shutterSeconds = 0
            next.iso = 0
        }
        if !newLimits.supportsLockedFocus {
            next.focusAuto = true
        }
        if !newLimits.supportsLockedWhiteBalance {
            next.whiteBalanceAuto = true
        }
        if !newLimits.hasBiasRange {
            next.biasEV = 0
        }
        return next
    }
}

/// Pure normalized point helper for preview tap-to-focus coordinate mapping.
enum FocusPointMath {
    static func clampedDevicePoint(fromLayerPoint layerPoint: CGPoint,
                                   viewSize: CGSize,
                                   convertedDevicePoint: CGPoint?,
                                   hasActiveConnection: Bool) -> CGPoint {
        let candidate: CGPoint
        if hasActiveConnection, let converted = convertedDevicePoint,
           converted.x.isFinite, converted.y.isFinite {
            candidate = converted
        } else {
            let w = max(viewSize.width, 1)
            let h = max(viewSize.height, 1)
            candidate = CGPoint(x: layerPoint.x / w, y: layerPoint.y / h)
        }
        return CGPoint(
            x: min(max(candidate.x, 0), 1),
            y: min(max(candidate.y, 0), 1)
        )
    }
}

/// Real ranges read from the active device + format. Zero spans mean "not
/// ready"; the UI keeps its rulers disabled until real limits arrive.
struct CameraControlLimits: Equatable, Sendable {
    var minISO: Double = 0
    var maxISO: Double = 0
    var minShutterSeconds: Double = 0
    var maxShutterSeconds: Double = 0
    var minBiasEV: Double = 0
    var maxBiasEV: Double = 0
    var supportsCustomExposure = false
    var supportsLockedFocus = false
    var supportsLockedWhiteBalance = false

    var hasExposureRange: Bool { maxISO > minISO && maxShutterSeconds > minShutterSeconds }
    var hasBiasRange: Bool { maxBiasEV > minBiasEV }
}

/// Light-source presets for manual white balance (CAM-05). Values are
/// nominal CCTs; the actual gains come from the device's conversion.
enum WhiteBalancePreset: String, CaseIterable, Sendable {
    case tungsten, fluorescent, daylight, cloudy, shade

    var displayName: String {
        switch self {
        case .tungsten: "白炽灯"
        case .fluorescent: "荧光灯"
        case .daylight: "日光"
        case .cloudy: "阴天"
        case .shade: "阴影"
        }
    }

    var temperatureK: Double {
        switch self {
        case .tungsten: 3200
        case .fluorescent: 4200
        case .daylight: 5500
        case .cloudy: 6500
        case .shade: 7500
        }
    }

    var tint: Double { 0 }
}

/// Pure white-balance gain clamping shared by the capture queue and tests.
/// The temperature→gains conversion itself needs a device; clamping does
/// not: gains must stay within 1...maxWhiteBalanceGain or the hardware
/// rejects the mode change.
enum WhiteBalanceMath {
    static func clampGains(_ gains: AVCaptureDevice.WhiteBalanceGains,
                           maxGain: Float) -> AVCaptureDevice.WhiteBalanceGains {
        func clamp(_ value: Float) -> Float { min(max(value, 1.0), maxGain) }
        return AVCaptureDevice.WhiteBalanceGains(
            redGain: clamp(gains.redGain),
            greenGain: clamp(gains.greenGain),
            blueGain: clamp(gains.blueGain))
    }
}

/// Canonical camera stops for ruler snapping (CAM-02's 刻度吸附).
enum ExposureScale {
    static let shutterStops: [Double] = [
        1.0 / 8000, 1.0 / 6400, 1.0 / 5000, 1.0 / 4000, 1.0 / 3200, 1.0 / 2500,
        1.0 / 2000, 1.0 / 1600, 1.0 / 1250, 1.0 / 1000, 1.0 / 800, 1.0 / 640,
        1.0 / 500, 1.0 / 400, 1.0 / 320, 1.0 / 250, 1.0 / 200, 1.0 / 160,
        1.0 / 125, 1.0 / 100, 1.0 / 80, 1.0 / 60, 1.0 / 50, 1.0 / 40,
        1.0 / 30, 1.0 / 25, 1.0 / 20, 1.0 / 15, 1.0 / 13, 1.0 / 10,
        1.0 / 8, 1.0 / 6, 1.0 / 5, 1.0 / 4, 0.3, 0.4, 0.5, 0.6, 0.8,
        1, 1.3, 1.6, 2, 2.5, 3.2, 4, 5, 6, 8, 10, 13, 15, 20, 25, 30,
    ]

    static let isoStops: [Double] = [
        50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000,
        1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800,
        16000, 20000, 25600,
    ]

    static func snapShutter(_ seconds: Double, within limits: CameraControlLimits) -> Double {
        guard limits.hasExposureRange else { return seconds }
        let lo = max(minShutterStop, limits.minShutterSeconds)
        let hi = min(maxShutterStop, limits.maxShutterSeconds)
        guard let nearest = shutterStops.min(by: { abs($0 - seconds) < abs($1 - seconds) }) else { return seconds }
        return min(hi, max(lo, nearest))
    }

    static func snapISO(_ iso: Double, within limits: CameraControlLimits) -> Double {
        guard limits.hasExposureRange else { return iso }
        let lo = max(minISOStop, limits.minISO)
        let hi = min(maxISOStop, limits.maxISO)
        guard let nearest = isoStops.min(by: { abs($0 - iso) < abs($1 - iso) }) else { return iso }
        return min(hi, max(lo, nearest))
    }

    static let minShutterStop = shutterStops.first ?? 1.0 / 8000
    static let maxShutterStop = shutterStops.last ?? 30
    static let minISOStop = isoStops.first ?? 50
    static let maxISOStop = isoStops.last ?? 25600

    /// Log-scale mapping between seconds and a 0...1 ruler position.
    static func normalizedShutter(_ seconds: Double, limits: CameraControlLimits) -> Double {
        let lo = log(max(minShutterStop, limits.minShutterSeconds))
        let hi = log(min(maxShutterStop, limits.maxShutterSeconds))
        guard hi > lo else { return 0.5 }
        let value = log(max(seconds, 1e-9))
        return min(max((value - lo) / (hi - lo), 0), 1)
    }

    static func shutterSeconds(normalized: Double, limits: CameraControlLimits) -> Double {
        let lo = max(minShutterStop, limits.minShutterSeconds)
        let hi = min(maxShutterStop, limits.maxShutterSeconds)
        let value = lo * pow(hi / lo, min(max(normalized, 0), 1))
        return snapShutter(value, within: limits)
    }
}

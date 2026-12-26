import Foundation
import AVFoundation

// Pure camera-module model types. Anything here must be decodable and
// testable without camera hardware; AVCaptureSession interaction lives in
// CameraSessionController.

/// Capture formats the camera module knows about. HEIF and JPEG are
/// implemented end to end; the ProRAW / RAW / 48 MP entries participate in
/// capability mapping from day one and their capture pipeline lands in
/// Phase C. The UI only offers formats whose `support(...)` is enabled, so a
/// missing entry is never shown as a locked feature.
enum CaptureFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case jpeg
    case heif
    case proRAW12
    case proRAW48
    case raw12
    case heif48

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .jpeg: "JPEG"
        case .heif: "HEIF"
        case .proRAW12: "ProRAW 12 MP"
        case .proRAW48: "ProRAW 48 MP"
        case .raw12: "RAW 12 MP"
        case .heif48: "HEIF 48 MP"
        }
    }

    /// Encoder used for `AVCapturePhotoSettings`. ProRAW/RAW capture uses a
    /// RAW pixel format instead and therefore maps to nil.
    var photoCodec: AVVideoCodecType? {
        switch self {
        case .jpeg: .jpeg
        case .heif, .heif48: .hevc
        case .proRAW12, .proRAW48, .raw12: nil
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .heif, .heif48: "heic"
        case .proRAW12, .proRAW48, .raw12: "dng"
        }
    }

    /// Capture-family helpers for the pipeline (Phase C).
    var requiresNativeZoom: Bool { self == .raw12 }
    var isProRAW: Bool { self == .proRAW12 || self == .proRAW48 }
    /// RAW-family captures use a raw pixel format and write real DNG files;
    /// the flash pipeline is unavailable for them.
    var isRAWFamily: Bool { isProRAW || self == .raw12 }
    /// 48 MP variants request the output's maximum photo dimensions.
    var isHighResolution: Bool { self == .proRAW48 || self == .heif48 }
}

/// Hardware facts gathered from real AVCapturePhotoOutput / AVCaptureDevice
/// state for the currently configured lens. Pure input for
/// `CaptureFormatSupport.evaluate` so unit tests exercise the mapping
/// without a camera.
struct CameraCapabilityProbe: Equatable, Sendable {
    var supportsHEVCCapture = false
    var supportsAppleProRAW = false
    var supportsRAWCapture = false
    /// Pixels of the currently configured photo output (`maxPhotoDimensions`).
    var maxPhotoPixels = 0
    /// Pixels of the active format's full supported dimension set — the
    /// lens's true hardware ceiling, independent of the current output
    /// configuration (audit finding C-08).
    var lensMaxPhotoPixels = 0

    /// The honest ceiling for capability claims: the lens hardware where
    /// known, otherwise the configured output.
    var hardwareMaxPhotoPixels: Int { max(maxPhotoPixels, lensMaxPhotoPixels) }
}

struct CaptureFormatSupport: Equatable, Sendable {
    var enabled: Bool
    var unavailableReason: String?

    static func available() -> Self { Self(enabled: true, unavailableReason: nil) }
    static func unavailable(_ reason: String) -> Self { Self(enabled: false, unavailableReason: reason) }

    /// Single source of truth for whether a format is offered. A format is
    /// offered only when the hardware supports it; otherwise
    /// `unavailableReason` states the specific cause (never a membership
    /// lock). All formats with hardware support are implemented.
    static func evaluate(_ format: CaptureFormat, probe: CameraCapabilityProbe) -> Self {
        switch format {
        case .jpeg:
            return .available()
        case .heif:
            return probe.supportsHEVCCapture
                ? .available()
                : .unavailable("此设备或当前镜头不支持 HEIF 编码")
        case .proRAW12:
            guard probe.supportsAppleProRAW else { return .unavailable("此设备不支持 Apple ProRAW") }
            return .available()
        case .proRAW48:
            guard probe.supportsAppleProRAW else { return .unavailable("此设备不支持 Apple ProRAW") }
            guard probe.hardwareMaxPhotoPixels >= 40_000_000 else {
                return .unavailable("此镜头硬件最高约 \(probe.hardwareMaxPhotoPixels / 1_000_000) MP，无法原生 48 MP")
            }
            return .available()
        case .raw12:
            guard probe.supportsRAWCapture else { return .unavailable("此设备或当前镜头不支持 RAW (DNG) 输出") }
            return .available()
        case .heif48:
            guard probe.supportsHEVCCapture else { return .unavailable("此设备或当前镜头不支持 HEIF 编码") }
            guard probe.hardwareMaxPhotoPixels >= 40_000_000 else {
                return .unavailable("此镜头硬件最高约 \(probe.hardwareMaxPhotoPixels / 1_000_000) MP，无法原生 48 MP")
            }
            return .available()
        }
    }

    /// Formats shown in the capture format menu, in stable order.
    static func offeredFormats(probe: CameraCapabilityProbe) -> [CaptureFormat] {
        CaptureFormat.allCases.filter { evaluate($0, probe: probe).enabled }
    }

    /// Resolves a user-preferred format against the currently active lens's
    /// supported formats, preserving the closest capability family (e.g.
    /// `ProRAW 48 MP -> ProRAW 12 MP`, `HEIF 48 MP -> HEIF`) and explaining
    /// any automatic fallback instead of silently failing at shutter press.
    static func resolveFormat(preferred: CaptureFormat, available: [CaptureFormat]) -> (resolved: CaptureFormat, fallbackReason: String?) {
        guard !available.isEmpty else { return (preferred, nil) }
        if available.contains(preferred) { return (preferred, nil) }
        let candidates: [CaptureFormat] = switch preferred {
        case .proRAW48: [.proRAW12, .raw12, .heif, .jpeg]
        case .heif48: [.heif, .jpeg]
        case .proRAW12: [.raw12, .heif, .jpeg]
        case .raw12: [.heif, .jpeg]
        case .heif: [.jpeg]
        case .jpeg: [.heif]
        }
        let resolved = candidates.first(where: { available.contains($0) }) ?? available.first ?? .jpeg
        return (resolved, "当前镜头不支持 \(preferred.displayName)，已切换为 \(resolved.displayName)")
    }
}

/// Pure representation of `CMVideoDimensions` for hardware-free tests.
struct CapturePixelSize: Equatable, Hashable, Sendable {
    var width: Int32
    var height: Int32

    var pixels: Int { max(0, Int(width)) * max(0, Int(height)) }
    var megapixels: Double { Double(pixels) / 1_000_000 }
    var cmDimensions: CMVideoDimensions { CMVideoDimensions(width: width, height: height) }
}

/// Maps the active format's `supportedMaxPhotoDimensions` into standard (~12 MP)
/// and high-resolution (>= 40 MP) targets plus the session `maxPhotoDimensions`.
struct CaptureDimensionPlan: Equatable, Sendable {
    var standard: CapturePixelSize?
    var highResolution: CapturePixelSize?

    var outputMax: CapturePixelSize? { highResolution ?? standard }
    var supportsHighResolution: Bool { (highResolution?.pixels ?? 0) >= 40_000_000 }

    static func build(from supported: [CapturePixelSize]) -> CaptureDimensionPlan {
        let valid = supported
            .filter { $0.width > 0 && $0.height > 0 }
            .sorted { $0.pixels < $1.pixels }
        guard !valid.isEmpty else { return CaptureDimensionPlan() }
        // Standard captures target the ~12 MP (< 20 MP) bucket rather than
        // 24 MP (deferred-only) or the full 48 MP sensor readout.
        let standard = valid.last(where: { $0.pixels < 20_000_000 }) ?? valid.first
        let highResolution = valid.last(where: { $0.pixels >= 40_000_000 })
        return CaptureDimensionPlan(standard: standard, highResolution: highResolution)
    }

    func targetDimensions(for format: CaptureFormat) -> CapturePixelSize? {
        if format.isHighResolution {
            return supportsHighResolution ? highResolution : nil
        }
        return standard
    }

    func megapixels(for format: CaptureFormat) -> Double {
        if format.isHighResolution, let highResolution, supportsHighResolution {
            return highResolution.megapixels
        }
        return standard?.megapixels ?? 0
    }
}

/// Pure selector distinguishing Apple ProRAW linear DNG formats from plain
/// Bayer sensor RAW formats in `availableRawPhotoPixelFormatTypes`.
enum RawFormatSelection {
    static func pixelFormat(for format: CaptureFormat,
                            availableRawTypes: [OSType],
                            isProRAW: (OSType) -> Bool,
                            isBayerRAW: (OSType) -> Bool) -> OSType? {
        guard format.isRAWFamily else { return nil }
        if format.isProRAW {
            return availableRawTypes.first(where: isProRAW)
        }
        return availableRawTypes.first(where: isBayerRAW)
    }
}

/// One physical lens as surfaced to the UI. The 35 mm-equivalent focal
/// length comes from the device at runtime; nothing about iPhone lenses is
/// hardcoded.
struct CameraLens: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let focalLength35mm: Int
    let position: AVCaptureDevice.Position

    /// Lens chips show the device-reported 35 mm-equivalent focal length;
    /// devices that report none (0, e.g. simulators) fall back to the name.
    var label: String { focalLength35mm > 0 ? "\(focalLength35mm) mm" : name }
    var isFront: Bool { position == .front }
}

enum CameraFlashSelection: String, Codable, CaseIterable, Sendable {
    case auto, off, on

    var displayName: String {
        switch self {
        case .auto: "自动"
        case .off: "关闭"
        case .on: "打开"
        }
    }

    var photoMode: AVCaptureDevice.FlashMode {
        switch self {
        case .auto: .auto
        case .off: .off
        case .on: .on
        }
    }
}

/// Which film the next capture uses (CAM-11).
enum FilmPolicy: String, Codable, CaseIterable, Sendable {
    case lastUsed
    case fixed

    var displayName: String {
        switch self {
        case .lastUsed: "上次使用"
        case .fixed: "固定默认"
        }
    }
}

/// Persisted camera behaviour. Kept separate from EditRecipe: these are
/// camera-side choices that seed the recipe of the NEXT capture, not a
/// photo's development state.
struct CameraPreferences: Codable, Equatable, Sendable {
    static let storageKey = "CameraPreferences.v1"

    var format = CaptureFormat.heif
    var lastFilmID: String?
    var manualScan: Bool?
    var autoMatchPrint = true
    var gridEnabled = true
    var levelEnabled = false
    var filmPolicy = FilmPolicy.lastUsed
    var defaultFilmID: String?
    /// Manual paper when auto-match is off; nil keeps the catalog default.
    var paperID: String?
    var saveToPhotos = false
    var hapticsOn = true
    var openToCamera = false

    func captureRecipe(catalog: FilmCatalog) -> EditRecipe {
        var recipe = EditRecipe()
        recipe.autoMatch = autoMatchPrint
        if let stock = catalog.stock(effectiveFilmID()) { recipe.selectFilm(stock, catalog: catalog) }
        if !autoMatchPrint {
            if let paperID, catalog.stock(paperID)?.stage == "printing" { recipe.selectPaper(paperID, catalog: catalog) }
            recipe.print.scanFilm = manualScan == true
        }
        return recipe
    }

    /// The film the next capture uses under the current policy.
    func effectiveFilmID() -> String {
        switch filmPolicy {
        case .lastUsed: return lastFilmID ?? defaultFilmID ?? FilmSelection().stockID
        case .fixed: return defaultFilmID ?? lastFilmID ?? FilmSelection().stockID
        }
    }
}

@MainActor @Observable final class CameraPreferenceStore {
    private let defaults: UserDefaults
    private(set) var preferences: CameraPreferences

    init(defaults: UserDefaults = .workshop) {
        self.defaults = defaults
        if let data = defaults.data(forKey: CameraPreferences.storageKey),
           let loaded = try? JSONDecoder().decode(CameraPreferences.self, from: data) {
            preferences = loaded
        } else {
            preferences = CameraPreferences()
        }
    }

    func update(_ mutate: (inout CameraPreferences) -> Void) {
        var next = preferences
        mutate(&next)
        guard next != preferences else { return }
        preferences = next
        if let data = try? JSONEncoder().encode(next) {
            defaults.set(data, forKey: CameraPreferences.storageKey)
        }
    }
}

/// Luminance histogram computed from real preview frames. The luma bytes are
/// copied out on the frame queue and binned by this pure function, so the
/// value crossing to the main actor is plain Sendable data.
struct LumaHistogram: Equatable, Sendable {
    static let binCount = 64
    var bins = [Double](repeating: 0, count: binCount)
    var sampleCount = 0

    var peak: Double { max(1, bins.max() ?? 0) }

    /// `samples` is a dense 8-bit luma subset already extracted from the
    /// capture buffer (the sink samples rows and columns before copying).
    static func compute(_ samples: [UInt8]) -> LumaHistogram {
        var result = LumaHistogram()
        guard !samples.isEmpty else { return result }
        var counts = [Int](repeating: 0, count: binCount)
        for value in samples { counts[Int(value) >> 2] += 1 }
        result.bins = counts.map { Double($0) }
        result.sampleCount = samples.count
        return result
    }
}

/// Real exposure values read from the active device, formatted for the
/// top-bar readout. No invented numbers: whatever the device reports is what
/// the labels show.
struct ExposureReadout: Equatable, Sendable {
    var iso: Double = 0
    var exposureSeconds: Double = 0
    var lensPosition: Double = 0.5

    var shutterLabel: String { Self.shutterText(exposureSeconds) }
    var isoLabel: String {
        guard iso > 0, let value = Int(exactly: iso.rounded()) else { return "ISO —" }
        return "ISO \(value)"
    }

    static func shutterText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        if seconds < 1 {
            let reciprocal = 1 / seconds
            if abs(reciprocal - reciprocal.rounded()) < reciprocal * 0.02,
               let denominator = Int(exactly: reciprocal.rounded()) {
                return "1/\(denominator) s"
            }
        }
        return String(format: "%.3g s", seconds)
    }

    static func evText(_ ev: Double) -> String {
        if abs(ev) < 0.05 { return "±0.0 EV" }
        return ev > 0 ? String(format: "+%.1f EV", ev) : String(format: "%.1f EV", ev)
    }
}

/// Horizon-level geometry for the camera level (CAM-01/CAM-06). Pure so
/// tests pin the mapping; Core Motion supplies the gravity vector at
/// runtime.
enum CameraLevel {
    /// Roll angle in degrees from the device gravity vector (portrait
    /// orientation). 0° means level.
    static func rollDegrees(gravityX: Double, gravityY: Double) -> Double {
        // Reference axis is -gravityY (a portrait device at rest has
        // gravity ≈ (0, -1), which must read 0°).
        atan2(gravityX, -gravityY) * 180 / .pi
    }

    /// Within ±1° the device reads as level.
    static func isLevel(_ degrees: Double) -> Bool { abs(degrees) <= 1 }
}

/// The film/paper/format state fixed at the moment the shutter is pressed.
/// Everything between capture and persistence — delegate callbacks, saving,
/// retries — must use this snapshot; re-reading mutable UI state in an async
/// callback would let a film switch mid-flight attach the wrong recipe to a
/// finished shot.
struct CaptureSnapshot: Equatable, Sendable {
    let id = UUID()
    let format: CaptureFormat
    let recipe: EditRecipe
}

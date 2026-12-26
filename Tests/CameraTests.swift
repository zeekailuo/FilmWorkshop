import XCTest
import AVFoundation
import UIKit
@testable import FilmWorkshop

/// Camera module unit tests. No camera hardware is involved: capability
/// mapping runs on probe values, ingestion and persistence run against an
/// isolated library root, and the frame histogram runs on synthetic luma.
final class CameraTests: XCTestCase {
    private var fullProbe: CameraCapabilityProbe {
        CameraCapabilityProbe(supportsHEVCCapture: true, supportsAppleProRAW: true,
                              supportsRAWCapture: true, maxPhotoPixels: 48_700_000)
    }

    // MARK: Capture format capability mapping

    func testJPEGAlwaysOfferedAndHEIFFollowsHardware() {
        let on = CaptureFormatSupport.evaluate(.heif, probe: .init(supportsHEVCCapture: true, maxPhotoPixels: 12_600_000))
        XCTAssertTrue(on.enabled)
        let off = CaptureFormatSupport.evaluate(.heif, probe: .init(supportsHEVCCapture: false, maxPhotoPixels: 12_600_000))
        XCTAssertFalse(off.enabled)
        XCTAssertEqual(off.unavailableReason, "此设备或当前镜头不支持 HEIF 编码")
        XCTAssertTrue(CaptureFormatSupport.evaluate(.jpeg, probe: .init()).enabled)
    }

    func testProRAWFollowsHardwareSupport() {
        let noHardware = CaptureFormatSupport.evaluate(.proRAW12, probe: .init(supportsHEVCCapture: true, supportsAppleProRAW: false, maxPhotoPixels: 48_700_000))
        XCTAssertFalse(noHardware.enabled)
        XCTAssertEqual(noHardware.unavailableReason, "此设备不支持 Apple ProRAW")
        XCTAssertTrue(CaptureFormatSupport.evaluate(.proRAW12, probe: fullProbe).enabled)
        XCTAssertTrue(CaptureFormatSupport.evaluate(.raw12, probe: fullProbe).enabled)
    }

    func test48MPFormatsRequireRealSensorPixels() {
        let small = CaptureFormatSupport.evaluate(.heif48, probe: .init(supportsHEVCCapture: true, maxPhotoPixels: 12_600_000))
        XCTAssertFalse(small.enabled)
        XCTAssertTrue(small.unavailableReason!.contains("12 MP"), "reason must state the actual lens limit")
        XCTAssertTrue(CaptureFormatSupport.evaluate(.heif48, probe: .init(supportsHEVCCapture: true, maxPhotoPixels: 48_700_000)).enabled)
        XCTAssertTrue(CaptureFormatSupport.evaluate(.proRAW48, probe: fullProbe).enabled)
    }

    func testLensHardwarePixelsTakePrecedenceOverConfiguredOutput() {
        // C-08: a 12 MP configured output must not be reported as the lens's
        // hardware ceiling when the active format supports more.
        var probe = CameraCapabilityProbe(supportsHEVCCapture: true, supportsAppleProRAW: true,
                                          maxPhotoPixels: 12_600_000)
        probe.lensMaxPhotoPixels = 48_700_000
        let support = CaptureFormatSupport.evaluate(.proRAW48, probe: probe)
        XCTAssertTrue(support.enabled, "48 MP is offered when the lens hardware truly supports it")
        XCTAssertNil(support.unavailableReason)
        XCTAssertEqual(probe.hardwareMaxPhotoPixels, 48_700_000)
    }

    func testOfferedFormatsFollowHardwareSupport() {
        XCTAssertEqual(CaptureFormatSupport.offeredFormats(probe: fullProbe),
                       [.jpeg, .heif, .proRAW12, .proRAW48, .raw12, .heif48])
        // No RAW and no HEVC: only JPEG survives, with the real reasons.
        let minimal = CaptureFormatSupport.offeredFormats(probe: .init(supportsHEVCCapture: false, maxPhotoPixels: 12_600_000))
        XCTAssertEqual(minimal, [.jpeg])
        // RAW hardware without HEVC: the RAW family is still offered.
        let rawOnly = CaptureFormatSupport.offeredFormats(probe: .init(
            supportsAppleProRAW: true, supportsRAWCapture: true, maxPhotoPixels: 12_600_000))
        XCTAssertEqual(rawOnly, [.jpeg, .proRAW12, .raw12])
    }

    func testCaptureFormatFamilyHelpers() {
        XCTAssertTrue(CaptureFormat.proRAW12.isRAWFamily)
        XCTAssertTrue(CaptureFormat.proRAW48.isProRAW)
        XCTAssertTrue(CaptureFormat.raw12.isRAWFamily)
        XCTAssertFalse(CaptureFormat.raw12.isProRAW)
        XCTAssertFalse(CaptureFormat.heif.isRAWFamily)
        XCTAssertEqual([CaptureFormat.proRAW48, CaptureFormat.heif48].filter(\.isHighResolution).count, 2)
        for format in CaptureFormat.allCases {
            XCTAssertEqual(format.fileExtension, format.isRAWFamily ? "dng" : (format == .jpeg ? "jpg" : "heic"), format.rawValue)
        }
    }

    @MainActor func testMakePhotoSettingsThrowsHonestErrorWithoutRawHardware() {
        // A standalone output has no raw pixel formats: the RAW request must
        // fail with the hardware reason, never fabricate settings.
        let core = CaptureCore()
        XCTAssertThrowsError(try core.makePhotoSettings(for: .proRAW12, flash: .off)) { error in
            let failure = error as? CaptureCore.CapturePreparationError
            XCTAssertEqual(failure?.errorDescription, "此设备或当前镜头不支持 RAW (DNG) 输出")
        }
    }

    // MARK: Preferences persistence

    @MainActor func testPreferenceStoreRoundTripAndSafeDefaults() throws {
        let suite = "camera-prefs-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = CameraPreferenceStore(defaults: defaults)
        XCTAssertEqual(store.preferences.format, .heif)
        XCTAssertTrue(store.preferences.gridEnabled)
        XCTAssertTrue(store.preferences.autoMatchPrint)

        store.update {
            $0.format = .jpeg
            $0.lastFilmID = "kodak_gold_200"
            $0.gridEnabled = false
        }
        XCTAssertEqual(store.preferences.format, .jpeg)
        XCTAssertEqual(store.preferences.lastFilmID, "kodak_gold_200")

        let reloaded = CameraPreferenceStore(defaults: defaults)
        XCTAssertEqual(reloaded.preferences, store.preferences)
    }

    // MARK: Real-frame histogram and readout

    func testLumaHistogramBinsArePureAndSumToSamples() {
        let samples = [UInt8](repeating: 0, count: 500)
            + [UInt8](repeating: 255, count: 500)
            + [UInt8](repeating: 128, count: 1000)
        let histogram = LumaHistogram.compute(samples)
        XCTAssertEqual(histogram.sampleCount, 2000)
        XCTAssertEqual(histogram.bins[0], 500)
        XCTAssertEqual(histogram.bins[32], 1000)
        XCTAssertEqual(histogram.bins[63], 500)
        XCTAssertEqual(histogram.bins.reduce(0, +), 2000)
        XCTAssertEqual(LumaHistogram.compute([]).sampleCount, 0)
    }

    func testShutterTextUsesRealDeviceRanges() {
        for unavailable in [Double.nan, .infinity, -.infinity] {
            let readout = ExposureReadout(iso: unavailable, exposureSeconds: unavailable)
            XCTAssertEqual(readout.shutterLabel, "—")
            XCTAssertEqual(readout.isoLabel, "ISO —")
        }
        XCTAssertEqual(ExposureReadout.shutterText(0), "—")
        XCTAssertEqual(ExposureReadout.shutterText(1.0 / 160.0), "1/160 s")
        XCTAssertEqual(ExposureReadout.shutterText(0.5), "1/2 s")
        XCTAssertEqual(ExposureReadout.shutterText(30), "30 s")
    }

    func testFlashSelectionMapsToRealFlashModes() {
        XCTAssertEqual(CameraFlashSelection.auto.photoMode, .auto)
        XCTAssertEqual(CameraFlashSelection.off.photoMode, .off)
        XCTAssertEqual(CameraFlashSelection.on.photoMode, .on)
    }

    // MARK: Capture ingestion into the library

    @MainActor func testCaptureIngestWritesOriginalAndRecordResolvesIt() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("CameraTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)

        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.red.setFill()
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }.pngData())

        let relative = try CaptureIngest.writeOriginal(png, root: root, ext: "heic")
        XCTAssertTrue(relative.hasPrefix("Originals/"), relative)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(relative).path))

        XCTAssertTrue(CaptureIngest.captureName().hasPrefix("Shot_"))
        var record = PhotoRecord(name: CaptureIngest.captureName(), format: "HEIC", originalFile: relative)
        record.recipe.film.stockID = "kodak_gold_200"
        try await store.commitCapture(record, thumbnailData: png)
        XCTAssertEqual(store.photos.count, 1)
        XCTAssertNotNil(store.thumbnails[store.photos[0].id], "capture thumbnail should be generated")

        let resolved = try await store.data(for: store.photos[0])
        XCTAssertEqual(resolved, png, "editor must re-decode the captured original file")

        // Removing the record retires the app-managed file to Originals/Removed/
        // with its bytes intact; it must never be destroyed (P0 contract).
        let retiredURL = root.appendingPathComponent("Originals/Removed")
            .appendingPathComponent((relative as NSString).lastPathComponent)
        await store.forget([store.photos[0].id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(relative).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: retiredURL.path))
        XCTAssertEqual(try Data(contentsOf: retiredURL), png)
        XCTAssertTrue(store.photos.isEmpty)
    }

    @MainActor func testMissingCaptureOriginalFailsWithRecoverableMessage() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("CameraTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)

        var record = PhotoRecord(name: "Shot_missing", format: "HEIC", originalFile: "Originals/gone.heic")
        record.recipe.film.stockID = "kodak_gold_200"
        store.photos.append(record)

        do {
            _ = try await store.data(for: store.photos[0])
            XCTFail("missing original must throw")
        } catch let error as EngineFailure {
            XCTAssertTrue(error.localizedDescription.contains("丢失"))
        }
    }

    func testPhotoRecordDecodesLegacyJSONWithoutOriginalFile() throws {
        let legacy = """
        {"id":"A1B2C3D4-E5F6-4A5B-8C9D-0E1F2A3B4C5D","name":"IMG_0001.jpg","format":"JPEG","assetID":"ASSET","edited":true,"modified":740000000.0,"recipe":{}}
        """
        let record = try JSONDecoder().decode(PhotoRecord.self, from: Data(legacy.utf8))
        XCTAssertNil(record.originalFile)
        XCTAssertEqual(record.format, "JPEG")

        var modern = PhotoRecord(name: "Shot_x", format: "HEIC", originalFile: "Originals/x.heic")
        modern.recipe.film.stockID = "kodak_gold_200"
        let roundTrip = try JSONDecoder().decode(PhotoRecord.self, from: JSONEncoder().encode(modern))
        XCTAssertEqual(roundTrip.originalFile, "Originals/x.heic")
        XCTAssertEqual(roundTrip.recipe, modern.recipe)
    }

    // MARK: Camera recipe seeding

    @MainActor func testCameraRecipeAppliesFilmWithAutoMatchPreference() throws {
        let catalog = try FilmCatalog.load()

        var autoRecipe = EditRecipe()
        autoRecipe.autoMatch = true
        let gold = try XCTUnwrap(catalog.stock("kodak_gold_200"))
        autoRecipe.selectFilm(gold, catalog: catalog)
        XCTAssertEqual(autoRecipe.film.stockID, "kodak_gold_200")
        XCTAssertEqual(autoRecipe.print.paperID, catalog.recommendation(for: gold).paperID)

        var manualRecipe = EditRecipe()
        manualRecipe.autoMatch = false
        manualRecipe.selectFilm(try XCTUnwrap(catalog.stock("fujifilm_provia_100f")), catalog: catalog)
        XCTAssertEqual(manualRecipe.print, PrintConfiguration(),
                       "with auto-match off the manual print configuration is preserved")
    }

    // MARK: Capture lifecycle

    func testPhotoCaptureFlightResolvesOnceAcrossCallbacksAndCancellation() {
        let expected = Data([1, 2, 3, 4])

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var items: [Result<Data, EngineFailure>] = []
            func append(_ result: Result<Data, EngineFailure>) {
                lock.lock(); items.append(result); lock.unlock()
            }
        }

        let successCollector = Collector()
        let successFlight = PhotoCaptureFlight { successCollector.append($0) }
        successFlight.recordProcessedPhoto(data: expected, errorMessage: nil)
        successFlight.completeCapture(errorMessage: nil)
        successFlight.cancel(reason: "late cancel")
        successFlight.completeCapture(errorMessage: "duplicate finish")
        XCTAssertEqual(successCollector.items.count, 1)
        if case let .success(data) = successCollector.items.first {
            XCTAssertEqual(data, expected)
        } else {
            XCTFail("Expected success payload")
        }

        // didFinishCaptureFor error overrides stored photo data if capture failed at finish stage.
        let finishErrorCollector = Collector()
        let finishErrorFlight = PhotoCaptureFlight { finishErrorCollector.append($0) }
        finishErrorFlight.recordProcessedPhoto(data: expected, errorMessage: nil)
        finishErrorFlight.completeCapture(errorMessage: "capture aborted")
        XCTAssertEqual(finishErrorCollector.items.count, 1)
        if case let .failure(err) = finishErrorCollector.items.first {
            XCTAssertEqual(err.message, "capture aborted")
        } else {
            XCTFail("Expected failure")
        }

        // Missing photo payload in didFinishProcessingPhoto still resolves via didFinishCaptureFor.
        let missingCollector = Collector()
        let missingFlight = PhotoCaptureFlight { missingCollector.append($0) }
        missingFlight.completeCapture(errorMessage: nil)
        XCTAssertEqual(missingCollector.items.count, 1)
        if case let .failure(err) = missingCollector.items.first {
            XCTAssertEqual(err.message, "拍摄失败，未收到图像数据")
        } else {
            XCTFail("Expected failure on missing payload")
        }

        // Cancellation before didFinishCaptureFor guarantees later delegate delivery cannot resolve twice.
        let cancelCollector = Collector()
        let cancelledFlight = PhotoCaptureFlight { cancelCollector.append($0) }
        cancelledFlight.cancel(reason: "stopped")
        cancelledFlight.recordProcessedPhoto(data: expected, errorMessage: nil)
        cancelledFlight.completeCapture(errorMessage: nil)
        XCTAssertEqual(cancelCollector.items.count, 1)
        if case let .failure(err) = cancelCollector.items.first {
            XCTAssertEqual(err.message, "stopped")
        } else {
            XCTFail("Expected cancellation failure")
        }
    }

    // MARK: Native RAW & 48 MP selection

    func testCaptureDimensionPlanSeparates12MPAnd48MP() {
        let size12 = CapturePixelSize(width: 4032, height: 3024)
        let size24 = CapturePixelSize(width: 5712, height: 4284)
        let size48 = CapturePixelSize(width: 8064, height: 6048)

        let fusionPlan = CaptureDimensionPlan.build(from: [size12, size24, size48])
        XCTAssertEqual(fusionPlan.outputMax, size48)
        XCTAssertTrue(fusionPlan.supportsHighResolution)
        XCTAssertEqual(fusionPlan.targetDimensions(for: .proRAW48), size48)
        XCTAssertEqual(fusionPlan.targetDimensions(for: .heif48), size48)
        XCTAssertEqual(fusionPlan.targetDimensions(for: .proRAW12), size12)
        XCTAssertEqual(fusionPlan.targetDimensions(for: .raw12), size12)
        XCTAssertEqual(fusionPlan.targetDimensions(for: .heif), size12)
        XCTAssertEqual(fusionPlan.targetDimensions(for: .jpeg), size12)
        XCTAssertEqual(Int(fusionPlan.megapixels(for: .proRAW48).rounded()), 49)
        XCTAssertEqual(Int(fusionPlan.megapixels(for: .heif).rounded()), 12)

        let telePlan = CaptureDimensionPlan.build(from: [size12])
        XCTAssertEqual(telePlan.outputMax, size12)
        XCTAssertFalse(telePlan.supportsHighResolution)
        XCTAssertNil(telePlan.targetDimensions(for: .proRAW48))
        XCTAssertNil(telePlan.targetDimensions(for: .heif48))
        XCTAssertEqual(telePlan.targetDimensions(for: .proRAW12), size12)
    }

    func testRawFormatSelectionDistinguishesProRAWAndBayerRAW() {
        let bayerType: OSType = 0x7247_4231 // representative Bayer FOURCC
        let proRAWType: OSType = 0x4C_67_62_72 // representative ProRAW Linear DNG FOURCC
        let isProRAW: (OSType) -> Bool = { $0 == proRAWType }
        let isBayerRAW: (OSType) -> Bool = { $0 == bayerType }

        // Even when Bayer is listed first, ProRAW selects ProRAW and raw12 selects Bayer.
        let mixed = [bayerType, proRAWType]
        XCTAssertEqual(
            RawFormatSelection.pixelFormat(for: .proRAW12, availableRawTypes: mixed, isProRAW: isProRAW, isBayerRAW: isBayerRAW),
            proRAWType)
        XCTAssertEqual(
            RawFormatSelection.pixelFormat(for: .proRAW48, availableRawTypes: mixed, isProRAW: isProRAW, isBayerRAW: isBayerRAW),
            proRAWType)
        XCTAssertEqual(
            RawFormatSelection.pixelFormat(for: .raw12, availableRawTypes: mixed, isProRAW: isProRAW, isBayerRAW: isBayerRAW),
            bayerType)

        // ProRAW-only lists never satisfy Bayer RAW, and vice-versa.
        XCTAssertNil(RawFormatSelection.pixelFormat(for: .raw12, availableRawTypes: [proRAWType], isProRAW: isProRAW, isBayerRAW: isBayerRAW))
        XCTAssertNil(RawFormatSelection.pixelFormat(for: .proRAW12, availableRawTypes: [bayerType], isProRAW: isProRAW, isBayerRAW: isBayerRAW))
    }

    func testLensSwitchFormatResolutionPreservesFamilyAndExplainsFallback() {
        let tele = CaptureFormatSupport.resolveFormat(
            preferred: .proRAW48,
            available: [.jpeg, .heif, .proRAW12, .raw12])
        XCTAssertEqual(tele.resolved, .proRAW12)
        XCTAssertNotNil(tele.fallbackReason)

        let heifFallback = CaptureFormatSupport.resolveFormat(
            preferred: .heif48,
            available: [.jpeg, .heif])
        XCTAssertEqual(heifFallback.resolved, .heif)
        XCTAssertNotNil(heifFallback.fallbackReason)

        let frontFallback = CaptureFormatSupport.resolveFormat(
            preferred: .proRAW12,
            available: [.jpeg, .heif])
        XCTAssertEqual(frontFallback.resolved, .heif)
        XCTAssertNotNil(frontFallback.fallbackReason)

        let restored = CaptureFormatSupport.resolveFormat(
            preferred: .proRAW48,
            available: [.jpeg, .heif, .proRAW12, .proRAW48, .raw12, .heif48])
        XCTAssertEqual(restored.resolved, .proRAW48)
        XCTAssertNil(restored.fallbackReason)
    }
}

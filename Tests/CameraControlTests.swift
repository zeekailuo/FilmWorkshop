import XCTest
import AVFoundation
@testable import FilmWorkshop

/// Professional-control pure logic (Phase B): clamping to real device
/// limits, canonical stop snapping, log-scale shutter mapping and
/// white-balance gain clamping. Ranges used here are representative test
/// fixtures — at runtime the limits come from the active device.
final class CameraControlTests: XCTestCase {
    private var phoneLimits: CameraControlLimits {
        CameraControlLimits(minISO: 50, maxISO: 25600,
                            minShutterSeconds: 1.0 / 8000, maxShutterSeconds: 30,
                            minBiasEV: -8, maxBiasEV: 8,
                            supportsCustomExposure: true, supportsLockedFocus: true,
                            supportsLockedWhiteBalance: true)
    }

    func testControlStateClampsToRealLimits() {
        let state = CameraControlState(exposureAuto: false, shutterSeconds: 1.0 / 100_000, iso: 999_999,
                                       focusAuto: false, lensPosition: 2.0, biasEV: 99,
                                       whiteBalanceAuto: false, temperatureK: 100_000, tint: 999)
        let clamped = state.clamped(to: phoneLimits)
        XCTAssertEqual(clamped.shutterSeconds, 1.0 / 8000, accuracy: 1e-9)
        XCTAssertEqual(clamped.iso, 25600)
        XCTAssertEqual(clamped.lensPosition, 1.0)
        XCTAssertEqual(clamped.biasEV, 8)
        XCTAssertEqual(clamped.temperatureK, 8500)
        XCTAssertEqual(clamped.tint, 150)
    }

    func testShutterSnappingAndLogScaleRoundTrip() {
        let snapped = ExposureScale.snapShutter(1.0 / 163.0, within: phoneLimits)
        XCTAssertEqual(snapped, 1.0 / 160, accuracy: 1e-9)

        let lo = ExposureScale.shutterSeconds(normalized: 0, limits: phoneLimits)
        let hi = ExposureScale.shutterSeconds(normalized: 1, limits: phoneLimits)
        XCTAssertEqual(lo, 1.0 / 8000, accuracy: 1e-9)
        XCTAssertEqual(hi, 30, accuracy: 1e-9)
        XCTAssertEqual(ExposureScale.normalizedShutter(lo, limits: phoneLimits), 0, accuracy: 1e-6)
        // The geometric midpoint of a log scale is sqrt(lo·hi).
        let mid = ExposureScale.shutterSeconds(normalized: 0.5, limits: phoneLimits)
        XCTAssertEqual(mid, sqrt((1.0 / 8000) * 30), accuracy: 0.02)
    }

    func testSnapsRespectNarrowerDeviceRanges() {
        var narrow = phoneLimits
        narrow.minShutterSeconds = 1.0 / 100
        narrow.maxShutterSeconds = 1.0 / 10
        XCTAssertEqual(ExposureScale.snapShutter(1.0 / 1000, within: narrow), 1.0 / 100, accuracy: 1e-9)
        XCTAssertEqual(ExposureScale.snapShutter(5, within: narrow), 1.0 / 10, accuracy: 1e-9)

        var isoLimited = phoneLimits
        isoLimited.minISO = 100
        isoLimited.maxISO = 800
        XCTAssertEqual(ExposureScale.snapISO(50, within: isoLimited), 100)
        XCTAssertEqual(ExposureScale.snapISO(6400, within: isoLimited), 800)
        XCTAssertEqual(ExposureScale.snapISO(390, within: isoLimited), 400)
    }

    func testWhiteBalanceGainClamping() {
        let clamped = WhiteBalanceMath.clampGains(
            AVCaptureDevice.WhiteBalanceGains(redGain: 0.2, greenGain: 9e9, blueGain: 2.5),
            maxGain: 8)
        XCTAssertEqual(clamped.redGain, 1)
        XCTAssertEqual(clamped.greenGain, 8)
        XCTAssertEqual(clamped.blueGain, 2.5)
    }

    func testWhiteBalancePresetsCarryNominalCCT() {
        XCTAssertEqual(WhiteBalancePreset.tungsten.temperatureK, 3200)
        XCTAssertEqual(WhiteBalancePreset.daylight.temperatureK, 5500)
        XCTAssertEqual(WhiteBalancePreset.shade.temperatureK, 7500)
        XCTAssertTrue(WhiteBalancePreset.allCases.allSatisfy { $0.tint == 0 })
    }

    func testEmptyLimitsSignalNotReady() {
        let empty = CameraControlLimits()
        XCTAssertFalse(empty.hasExposureRange)
        XCTAssertFalse(empty.hasBiasRange)
        let state = CameraControlState()
        XCTAssertEqual(state.clamped(to: empty), state, "unknown limits must not invent ranges")
    }
}

// MARK: - Phase E: default film policy, export recipes, storage safety

extension CameraControlTests {
    @MainActor private func makePolicyStore(_ defaults: UserDefaults) -> CameraPreferenceStore {
        CameraPreferenceStore(defaults: defaults)
    }

    @MainActor func testEffectiveFilmIDPolicySwitching() throws {
        let suite = "camera-policy-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = makePolicyStore(defaults)
        store.update { prefs in
            prefs.defaultFilmID = "kodak_gold_200"
            prefs.lastFilmID = "kodak_portra_400"
        }
        XCTAssertEqual(store.preferences.effectiveFilmID(), "kodak_portra_400", "last-used wins by default")
        store.update { prefs in prefs.filmPolicy = .fixed }
        XCTAssertEqual(store.preferences.effectiveFilmID(), "kodak_gold_200")
        store.update { prefs in prefs.defaultFilmID = nil }
        XCTAssertEqual(store.preferences.effectiveFilmID(), "kodak_portra_400", "falls back to last used")
    }

    @MainActor func testExportRecipeStoreBuiltinsDuplicateAndRemove() {
        let suite = "export-recipes-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ExportRecipeStore(defaults: defaults)
        XCTAssertEqual(store.recipes.count, 5, "five free built-in recipes seeded")
        XCTAssertTrue(store.recipes.allSatisfy(\.isBuiltin))
        XCTAssertTrue(store.defaultRecipe.isDefault)

        let original = store.recipes[0]
        store.duplicate(original.id)
        let copy = store.recipes.last
        XCTAssertEqual(copy?.name, original.name + " 副本")
        XCTAssertFalse(copy?.isBuiltin ?? true)
        store.rename(copy!.id, to: "我的配方")
        XCTAssertEqual(store.recipes.last?.name, "我的配方")
        store.setDefault(copy!.id)
        XCTAssertEqual(store.defaultRecipe.id, copy!.id)
        store.remove(copy!.id)
        XCTAssertFalse(store.recipes.contains { $0.id == copy!.id })
        XCTAssertEqual(store.defaultRecipe.id, original.id, "default falls back after removal")
        // Built-ins cannot be removed.
        store.remove(original.id)
        XCTAssertEqual(store.recipes.count, 5)
    }

    @MainActor func testStorageReportTracksRetiredOriginalsAndPurgeIsExplicit() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("StorageTest-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }.pngData())
        let file = try CaptureIngest.writeOriginal(png, root: root, ext: "jpg")
        try await store.commitCapture(PhotoRecord(name: "S", format: "JPEG", originalFile: file), thumbnailData: png)
        var report = store.storageReport()
        XCTAssertEqual(report.originals, Int64(png.count))

        await store.forget([store.photos[0].id])
        report = store.storageReport()
        XCTAssertEqual(report.originals, 0, "retired file left the live originals")
        XCTAssertEqual(report.removedOriginals, Int64(png.count), "retired bytes are tracked, not deleted")

        store.clearThumbnailCache()
        report = store.storageReport()
        XCTAssertEqual(report.thumbnails, 0, "thumbnail cache is rebuildable")
        XCTAssertEqual(store.photos.count, 0)
        XCTAssertEqual(report.sidecar > 0, true, "edit records survive cache cleanup")

        let purged = await store.purgeRemovedOriginals()
        XCTAssertEqual(purged, Int64(png.count))
        XCTAssertEqual(store.storageReport().removedOriginals, 0)
    }

    @MainActor func testExportColorConversionProducesTargetSpaces() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
        }.cgImage.map { $0 } as CGImage?)
        let p3 = try EditorModel.converted(png, colorSpace: .displayP3, bitsPerComponent: 8, keepsAlpha: false)
        XCTAssertEqual(p3.width, 8)
        XCTAssertEqual(p3.height, 6)
        XCTAssertEqual(p3.colorSpace?.name, CGColorSpace.displayP3 as CFString)
        let proPhoto = try EditorModel.converted(png, colorSpace: .proPhotoRGB, bitsPerComponent: 16, keepsAlpha: true)
        XCTAssertEqual(proPhoto.bitsPerComponent, 16)
        XCTAssertEqual(proPhoto.colorSpace?.name as String?, "kCGColorSpaceROMMRGB")
    }

    func testCameraLevelGeometry() {
        XCTAssertEqual(CameraLevel.rollDegrees(gravityX: 0, gravityY: -1), 0, accuracy: 1e-6, "level device")
        XCTAssertTrue(CameraLevel.isLevel(CameraLevel.rollDegrees(gravityX: 0, gravityY: -1)))
        XCTAssertEqual(CameraLevel.rollDegrees(gravityX: 1, gravityY: 0), 90, accuracy: 1e-6)
        let tilt = CameraLevel.rollDegrees(gravityX: 0.5, gravityY: -0.8660254)
        XCTAssertEqual(tilt, 30, accuracy: 0.01)
        XCTAssertFalse(CameraLevel.isLevel(tilt))
        XCTAssertTrue(CameraLevel.isLevel(0.9))
        XCTAssertFalse(CameraLevel.isLevel(1.1))
    }

    func testBeginManualExposureSeedsBothShutterAndISOOnSingleAxisDrag() {
        var state = CameraControlState()
        XCTAssertTrue(state.exposureAuto)
        XCTAssertEqual(state.shutterSeconds, 0)
        XCTAssertEqual(state.iso, 0)

        let readout = ExposureReadout(iso: 125, exposureSeconds: 1.0 / 160.0, lensPosition: 0.42)
        state.beginManualExposure(seedReadout: readout, limits: phoneLimits)
        XCTAssertFalse(state.exposureAuto)
        XCTAssertEqual(state.shutterSeconds, 1.0 / 160.0, accuracy: 1e-6)
        XCTAssertEqual(state.iso, 125)

        // Simulating single-axis shutter change preserves the seeded ISO rather than leaving ISO at 0.
        state.shutterSeconds = ExposureScale.shutterSeconds(normalized: 0.25, limits: phoneLimits)
        XCTAssertEqual(state.iso, 125)
    }

    func testControlReconciliationAfterLensSwitchResetsUnsupportedAndClampsSupported() {
        let manual = CameraControlState(
            exposureAuto: false, shutterSeconds: 20, iso: 12800,
            focusAuto: false, lensPosition: 0.8, biasEV: 4.5,
            whiteBalanceAuto: false, temperatureK: 3200, tint: -10
        )
        let narrowerFixedFocusLimits = CameraControlLimits(
            minISO: 50, maxISO: 3200,
            minShutterSeconds: 1.0 / 4000, maxShutterSeconds: 1.0,
            minBiasEV: -3, maxBiasEV: 3,
            supportsCustomExposure: true,
            supportsLockedFocus: false,
            supportsLockedWhiteBalance: true
        )
        let reconciled = manual.reconciled(to: narrowerFixedFocusLimits)
        XCTAssertFalse(reconciled.exposureAuto)
        XCTAssertEqual(reconciled.shutterSeconds, 1.0, accuracy: 1e-6)
        XCTAssertEqual(reconciled.iso, 3200)
        XCTAssertTrue(reconciled.focusAuto, "fixed-focus lens must reset manual focus to auto")
        XCTAssertEqual(reconciled.biasEV, 3.0)
        XCTAssertFalse(reconciled.whiteBalanceAuto)
        XCTAssertEqual(reconciled.temperatureK, 3200)

        let autoOnlyLimits = CameraControlLimits()
        let reset = manual.reconciled(to: autoOnlyLimits)
        XCTAssertTrue(reset.exposureAuto)
        XCTAssertEqual(reset.shutterSeconds, 0)
        XCTAssertEqual(reset.iso, 0)
        XCTAssertTrue(reset.focusAuto)
        XCTAssertTrue(reset.whiteBalanceAuto)
        XCTAssertEqual(reset.biasEV, 0)
    }

    func testEVTextFormatsPositiveZeroAndNegativeWithoutDoubleSign() {
        XCTAssertEqual(ExposureReadout.evText(0), "±0.0 EV")
        XCTAssertEqual(ExposureReadout.evText(1.5), "+1.5 EV")
        XCTAssertEqual(ExposureReadout.evText(-1.0), "-1.0 EV")
        XCTAssertFalse(ExposureReadout.evText(-1.0).contains("±-"))
    }

    func testFocusPointMathUsesConvertedLayerPointAndClampsBounds() {
        let converted = FocusPointMath.clampedDevicePoint(
            fromLayerPoint: CGPoint(x: 150, y: 200),
            viewSize: CGSize(width: 300, height: 400),
            convertedDevicePoint: CGPoint(x: 0.72, y: 0.31),
            hasActiveConnection: true)
        XCTAssertEqual(converted.x, 0.72, accuracy: 1e-6)
        XCTAssertEqual(converted.y, 0.31, accuracy: 1e-6)

        let clamped = FocusPointMath.clampedDevicePoint(
            fromLayerPoint: CGPoint(x: 10, y: 10),
            viewSize: CGSize(width: 300, height: 400),
            convertedDevicePoint: CGPoint(x: -0.2, y: 1.4),
            hasActiveConnection: true)
        XCTAssertEqual(clamped.x, 0)
        XCTAssertEqual(clamped.y, 1)

        let fallback = FocusPointMath.clampedDevicePoint(
            fromLayerPoint: CGPoint(x: 150, y: 300),
            viewSize: CGSize(width: 300, height: 400),
            convertedDevicePoint: CGPoint(x: 0, y: 0),
            hasActiveConnection: false)
        XCTAssertEqual(fallback.x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(fallback.y, 0.75, accuracy: 1e-6)
    }

    @MainActor func testExportRecipeStoreAddUpdateAndLegacyMetadataCompatibility() throws {
        let suite = "export-crud-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ExportRecipeStore(defaults: defaults)
        let created = store.add(
            name: "TIFF P3 档案",
            format: .tiff,
            colorSpace: .displayP3,
            quality: 0.9,
            bitsPerComponent: 16,
            includeMetadata: false,
            makeDefault: true)
        XCTAssertEqual(store.defaultRecipe.id, created.id)
        XCTAssertEqual(created.bitsPerComponent, 16)
        XCTAssertFalse(created.includeMetadata)

        store.update(
            created.id,
            name: "HEIF P3",
            format: .heic,
            colorSpace: .displayP3,
            quality: 0.88,
            bitsPerComponent: 16, // non-TIFF normalizes cleanly to 8-bit
            includeMetadata: true)
        let updated = try XCTUnwrap(store.recipes.first { $0.id == created.id })
        XCTAssertEqual(updated.name, "HEIF P3")
        XCTAssertEqual(updated.format, .heic)
        XCTAssertEqual(updated.bitsPerComponent, 8)
        XCTAssertEqual(updated.quality, 0.88, accuracy: 1e-6)
        XCTAssertTrue(updated.includeMetadata)

        // Ensure legacy encoded recipes without `includeMetadata` decode cleanly with true default.
        let legacyJSON = """
        {"name":"Legacy JPEG","format":"jpeg","colorSpace":"sRGB","quality":0.95,"bitsPerComponent":8,"isBuiltin":false,"isDefault":false}
        """
        let decodedLegacy = try JSONDecoder().decode(ExportRecipe.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(decodedLegacy.includeMetadata)
    }

    @MainActor func testThumbnailCacheTrimPreservesOriginalsAndSidecars() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("TrimTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)
        let png = try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }.pngData())
        let fileA = try CaptureIngest.writeOriginal(png, root: root, ext: "jpg")
        let recA = PhotoRecord(name: "Shot_A", format: "JPEG", originalFile: fileA)
        try await store.commitCapture(recA, thumbnailData: png)
        let fileB = try CaptureIngest.writeOriginal(png, root: root, ext: "jpg")
        let recB = PhotoRecord(name: "Shot_B", format: "JPEG", originalFile: fileB)
        try await store.commitCapture(recB, thumbnailData: png)

        let before = store.storageReport()
        XCTAssertGreaterThan(before.thumbnails, 100)
        let removed = store.trimThumbnailCacheIfNeeded(limitBytes: 1)
        XCTAssertEqual(removed, 2)
        let after = store.storageReport()
        XCTAssertEqual(after.thumbnails, 0)
        XCTAssertEqual(after.originals, before.originals, "trimming cache must never delete originals")
        XCTAssertEqual(after.sidecar, before.sidecar, "trimming cache must never delete Library.json")
    }
}

import XCTest
import UIKit
import ImageIO
@testable import FilmWorkshop

/// Capture recovery tests cover both index writes and orphaned originals.
final class CameraAcceptanceTests: XCTestCase {
    @MainActor private func source(_ width: Int = 120, _ height: Int = 160) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return try XCTUnwrap(UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.blue.setFill()
            context.fill(CGRect(x: width / 3, y: height / 3, width: width / 2, height: height / 2))
        }.jpegData(compressionQuality: 0.95))
    }

    @MainActor func testDeviceCanReturnFromTelephotoAndApplyIntermediateZoom() async throws {
#if targetEnvironment(simulator)
        throw XCTSkip("需要多后摄真机")
#else
        let camera = CameraSessionController()
        await camera.start()
        defer { camera.stop() }
        XCTAssertEqual(camera.runState, .running, "实际相机会话未就绪：\(camera.runState)，\(camera.lastError ?? "")")
        let rear = camera.lenses.filter { !$0.isFront && $0.focalLength35mm > 0 }
        guard rear.count >= 3 else { throw XCTSkip("需要三个可用的后置摄像头") }
        for lens in [rear[2], rear[0], rear[1], rear[2], rear[1]] {
            camera.selectLens(lens.id)
            while camera.isSwitchingLens { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertEqual(camera.currentLensID, lens.id)
            XCTAssertEqual(camera.lenses.filter { !$0.isFront }, rear)
        }
        let intermediate = Double(rear[1].focalLength35mm) * 1.2
        camera.zoom(to: intermediate)
        while camera.isSwitchingLens { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(camera.focalLength, intermediate, accuracy: 0.1)
        XCTAssertEqual(camera.currentLensID, rear[1].id)
#endif
    }

    // Removing an edit record must preserve the sole capture original.
    @MainActor func testRemovingEditRecordPreservesSoleCaptureOriginal() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("Audit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)
        let data = try source()
        let file = try CaptureIngest.writeOriginal(data, root: root, ext: "jpg")
        let record = PhotoRecord(name: "AuditOriginal", format: "JPEG", originalFile: file)
        try await store.commitCapture(record, thumbnailData: data)

        await store.forget([record.id])
        XCTAssertTrue(store.photos.isEmpty)
        let retired = root.appendingPathComponent("Originals/Removed")
            .appendingPathComponent((file as NSString).lastPathComponent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: retired.path),
                      "P0: removing edit records must not permanently delete the only camera original")
        XCTAssertEqual(try Data(contentsOf: retired), data, "retired original bytes must be intact")

        // The removal stays effective across relaunch: retired files are not
        // resurrected by orphan recovery.
        let relaunched = WorkshopStore(rootURL: root)
        XCTAssertTrue(relaunched.photos.isEmpty)
    }

    // C-01 companion: removing several records keeps every original intact.
    @MainActor func testRemovingMultipleRecordsDoesNotAffectOtherOriginals() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("Audit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)
        let data = try source()
        var files: [String] = []
        var ids: [UUID] = []
        for index in 0..<3 {
            let file = try CaptureIngest.writeOriginal(data, root: root, ext: "jpg")
            let record = PhotoRecord(name: "AuditMulti\(index)", format: "JPEG", originalFile: file)
            try await store.commitCapture(record, thumbnailData: data)
            files.append(file)
            ids.append(record.id)
        }
        // Remove only the middle record; the other two must be untouched.
        await store.forget([ids[1]])
        XCTAssertEqual(store.photos.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(files[0]).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(files[2]).path))
        let retired = root.appendingPathComponent("Originals/Removed")
            .appendingPathComponent((files[1] as NSString).lastPathComponent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: retired.path))
    }

    // C-02 (P1): a failed Library.json write must never be acknowledged as a
    // durable save, and the orphaned original must recover on relaunch.
    @MainActor func testRecordWriteFailureIsNotAcknowledgedAndRecoversOnRelaunch() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("Audit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)
        let data = try source()
        let file = try CaptureIngest.writeOriginal(data, root: root, ext: "jpg")
        // Deterministically force the atomic sidecar write to fail without
        // depending on disk exhaustion.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Library.json"), withIntermediateDirectories: false)

        do {
            try await store.commitCapture(PhotoRecord(name: "AuditPersistence", format: "JPEG", originalFile: file), thumbnailData: data)
            XCTFail("The blocked index cannot be acknowledged")
        } catch {}
        XCTAssertNotNil(store.message, "failure injection must reach the UI as an error")
        XCTAssertTrue(store.photos.isEmpty, "memory must roll back so it agrees with disk")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path),
                      "the written original must be kept for recovery")

        let relaunched = WorkshopStore(rootURL: root)
        XCTAssertEqual(relaunched.photos.count, 1, "orphan recovery must rebuild the record")
        let recovered = try XCTUnwrap(relaunched.photos.first)
        XCTAssertEqual(recovered.originalFile, file)
        let resolved = try await relaunched.data(for: recovered)
        XCTAssertEqual(resolved, data)
    }

    // C-02 companion: a durable save keeps the recipe and the real decodable
    // original across a full relaunch.
    @MainActor func testCaptureOriginalAndRecipeSurviveNewStoreAndRealDecode() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("Audit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = try source()
        let store = WorkshopStore(rootURL: root)
        let file = try CaptureIngest.writeOriginal(data, root: root, ext: "jpg")
        var record = PhotoRecord(name: "AuditRestart", format: "JPEG", originalFile: file)
        record.recipe.exposure = 0.75
        try await store.commitCapture(record, thumbnailData: data)

        let reopened = WorkshopStore(rootURL: root)
        let saved = try XCTUnwrap(reopened.photos.first)
        XCTAssertEqual(saved.recipe, record.recipe)
        let actual = try await reopened.data(for: saved)
        XCTAssertEqual(actual, data)
        let sourceImage = try XCTUnwrap(CGImageSourceCreateWithData(actual as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(sourceImage) as String?, "public.jpeg")
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(sourceImage, 0, nil))
        XCTAssertEqual(image.width, 120)
        XCTAssertEqual(image.height, 160)
    }

    // C-04 (P1): every camera aspect ratio must render through the real
    // overscan pipeline. The engine's gate-shape check stays in place; the
    // product layer crops non-conformant frames (4:3) to the gate first.
    @MainActor func testCameraAspectRatiosThroughRealOverscanPipeline() async throws {
        let shapes = [(120, 160, "portrait4x3"), (160, 120, "landscape4x3"),
                      (120, 80, "landscape3x2"), (80, 120, "portrait3x2")]
        for (width, height, name) in shapes {
            let data = try source(width, height)
            for format in ["135", "120_6x9"] {
                let engine = FilmEngine()
                defer { Task { await engine.close() } }
                var recipe = EditRecipe()
                recipe.grain = 0
                recipe.borderFormat = format
                let plain = try await engine.render(data: data, sourceID: UUID(), recipe: recipe, maxEdge: 0)
                XCTAssertEqual(plain.image.width, width, name)
                XCTAssertEqual(plain.image.height, height, name)

                recipe.border = true
                let edge = try await engine.render(data: data, sourceID: UUID(), recipe: recipe, maxEdge: 80)
                let full = try await engine.render(data: data, sourceID: UUID(), recipe: recipe, maxEdge: 0)
                XCTAssertEqual(Double(edge.image.width) / Double(edge.image.height),
                               Double(full.image.width) / Double(full.image.height),
                               accuracy: 0.06, "\(name) \(format) preview/full aspect")
            }
        }
    }
}

// Phase 7: auto-development persistence contract.
extension CameraAcceptanceTests {
    @MainActor func testAttachDevelopedThumbnailPersistsRecipeWithoutEditingFlag() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent("Audit-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)
        let data = try source()
        let file = try CaptureIngest.writeOriginal(data, root: root, ext: "jpg")
        var recipe = EditRecipe()
        recipe.film.stockID = "kodak_gold_200"
        var record = PhotoRecord(name: "AutoDev", format: "JPEG", originalFile: file)
        record.recipe = recipe
        try await store.commitCapture(record, thumbnailData: data)

        var developed = recipe
        developed.exposure = 0.5
        let image = try XCTUnwrap(UIImage(data: data))
        let attached = await store.attachDevelopedThumbnail(record.id, recipe: developed, image: image)
        XCTAssertTrue(attached)
        XCTAssertFalse(store.photos[0].edited, "auto-development is not a user edit")
        XCTAssertEqual(store.photos[0].recipe, developed)
        XCTAssertNotNil(store.thumbnails[record.id])

        let relaunched = WorkshopStore(rootURL: root)
        XCTAssertEqual(relaunched.photos.first?.recipe, developed, "auto-developed recipe survives relaunch")

        // If Library.json persistence fails during attach, attach returns false and rolls back recipe.
        try? FileManager.default.removeItem(at: root.appendingPathComponent("Library.json"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Library.json"), withIntermediateDirectories: false)
        var failedDeveloped = developed
        failedDeveloped.exposure = 1.25
        let failed = await store.attachDevelopedThumbnail(record.id, recipe: failedDeveloped, image: image)
        XCTAssertFalse(failed)
        XCTAssertEqual(store.photos[0].recipe, developed)
    }
}

extension CameraAcceptanceTests {
    @MainActor func testSaveFailureBlocksReplacementAndRetriesExactlyOnce() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)
        let queue = store.captureSaves
        let bytes = try source()
        var recipe = EditRecipe()
        recipe.exposure = 1.25
        let shot = CaptureSnapshot(format: .jpeg, recipe: recipe)
        let blocker = root.appendingPathComponent("Library.json")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: false)
        XCTAssertTrue(queue.begin())
        let failed = await queue.receive(bytes, snapshot: shot, takenAt: .now, store: store)
        XCTAssertNil(failed)
        XCTAssertFalse(queue.begin())
        let folder = root.appendingPathComponent("Originals")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(files.count, 1)
        try FileManager.default.removeItem(at: blocker)
        let saved = await store.captureSaves.retry(store: store)
        XCTAssertEqual(saved?.record.recipe, recipe)
        XCTAssertEqual(saved?.record.id, shot.id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), files)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(files[0])), bytes)
        XCTAssertTrue(queue.canCapture)
        let duplicate = await queue.retry(store: store)
        XCTAssertNil(duplicate)
        XCTAssertEqual(WorkshopStore(rootURL: root).photos.count, 1)
    }

    func testOnlyBayerRAWRequiresNativeZoom() {
        XCTAssertEqual(CaptureFormat.allCases.filter(\.requiresNativeZoom), [.raw12])
    }
}

import XCTest
import ImageIO
import UIKit
import UniformTypeIdentifiers
@testable import FilmWorkshop

extension LibraryWorkflowTests {
    func testJournalReplaysExactShutterSnapshotOnceWithoutThumbnail() async throws {
        let library = try store()
        var recipe = EditRecipe()
        recipe.exposure = 1.75
        recipe.print.paperID = "film-paper-test"
        recipe.autoMatch = false
        let shot = CaptureSnapshot(format: .jpeg, recipe: recipe)
        let date = Date(timeIntervalSince1970: 1_706_610_102)
        let bytes = pickerPNG()
        let index = library.root.appendingPathComponent("Library.json")
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        XCTAssertTrue(library.captureSaves.begin())
        let result = await library.captureSaves.receive(bytes, snapshot: shot, takenAt: date, store: library)
        XCTAssertNil(result)
        XCTAssertFalse(library.captureSaves.canCapture)
        let journal = CaptureIngest.journal(shot.id, root: library.root)
        let ticket = try Data(contentsOf: journal)
        try FileManager.default.removeItem(at: index)
        let reopened = WorkshopStore(rootURL: library.root, deferred: true)
        await reopened.openLibrary()
        XCTAssertEqual(reopened.photos.map(\.id), [shot.id])
        let record = try XCTUnwrap(reopened.photos.first)
        XCTAssertEqual(record.takenAt, date)
        XCTAssertEqual(record.captureFormat, .jpeg)
        XCTAssertEqual(record.recipe, recipe)
        let actual = try await reopened.data(for: record)
        XCTAssertEqual(actual, bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        try ticket.write(to: journal)
        XCTAssertEqual(WorkshopStore(rootURL: library.root).photos.map(\.id), [shot.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
        XCTAssertNil(reopened.thumbnails[shot.id])
        await reopened.refreshThumbnail(shot.id)
        XCTAssertNotNil(reopened.thumbnails[shot.id])
    }

    func testShutterAndOtherWritesAreSerializedWithoutPredeveloping() async throws {
        let library = try store()
        let bytes = pickerPNG()
        try await library.importPickedPhoto(bytes, identifier: nil)
        let id = try XCTUnwrap(library.photos.first?.id)
        var captured: [UUID] = []
        for index in 0..<5 {
            let shot = CaptureSnapshot(format: .jpeg, recipe: EditRecipe())
            captured.append(shot.id)
            let saves = library.captureSaves
            XCTAssertTrue(saves.begin())
            let favorite = Task { await library.toggleFavorite([id], enabled: true) }
            let result = await saves.receive(bytes, snapshot: shot, takenAt: .now, store: library)
            await favorite.value
            XCTAssertEqual(result?.record.id, shot.id)
            XCTAssertTrue(saves.canCapture)
            XCTAssertNil(library.thumbnails[shot.id])
            XCTAssertEqual(library.photos.count, index + 2)
        }
        let reopened = WorkshopStore(rootURL: library.root)
        XCTAssertEqual(reopened.photos.map(\.id), captured.reversed() + [id])
        XCTAssertEqual(reopened.photos.last?.favorite, true)
    }

    func testDraftSurvivesWriteFailureUndoRetryAndExplicitDiscard() async throws {
        let library = try store()
        let photo = PhotoRecord(name: "camera", format: "DNG")
        library.photos = [photo]
        let editor = EditorModel(record: photo, store: library)
        let index = library.root.appendingPathComponent("Library.json")
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        editor.beginTool()
        editor.change { $0.fog = 1.5 }
        editor.change { $0.leaks = 2.25 }
        let candidate = editor.recipe
        let failed = await editor.confirmTool()
        XCTAssertFalse(failed)
        XCTAssertNotNil(editor.saveError)
        XCTAssertTrue(editor.isEditing)
        XCTAssertEqual(library.photos[0].recipe, photo.recipe)
        XCTAssertEqual(editor.recipe, candidate)
        editor.keepDraft()
        editor.undo()
        XCTAssertEqual(editor.recipe.fog, 1.5)
        XCTAssertEqual(editor.recipe.leaks, photo.recipe.leaks)
        editor.redo()
        try FileManager.default.removeItem(at: index)
        let saved = await editor.confirmTool()
        XCTAssertTrue(saved)
        XCTAssertNil(editor.saveError)
        XCTAssertEqual(editor.history.undoStack.count, 2)
        XCTAssertEqual(WorkshopStore(rootURL: library.root).photos[0].recipe, candidate)
        editor.beginTool()
        editor.change { $0.exposure = 2 }
        try Data("changed externally".utf8).write(to: index)
        let conflict = await editor.confirmTool()
        XCTAssertFalse(conflict)
        editor.discardUnsaved()
        XCTAssertEqual(editor.recipe, candidate)
        XCTAssertEqual(editor.history.undoStack.count, 2)
        XCTAssertFalse(editor.isEditing)
        editor.stop()
        XCTAssertEqual(try Data(contentsOf: index), Data("changed externally".utf8))
    }

    func testTrashPersistsRestoreSharesAndPermanentRemovalRespectsReferences() async throws {
        let library = try store()
        let bytes = pickerPNG()
        let path = try CaptureIngest.writeOriginal(bytes, root: library.root, ext: "png")
        var a = PhotoRecord(name: "A", format: "PNG", originalFile: path, takenAt: .now, favorite: true)
        a.recipe.exposure = -1.25
        let b = PhotoRecord(name: "B", format: "PNG", originalFile: path)
        let c = PhotoRecord(name: "C", format: "HEIC", assetID: "system-reference")
        library.photos = [a,b,c]
        try library.persistLibrary()
        await library.forget([a.id, b.id, c.id])
        let reopened = WorkshopStore(rootURL: library.root)
        XCTAssertEqual(reopened.deleted.count, 3)
        XCTAssertTrue(reopened.photos.isEmpty)
        try await reopened.recoverDeleted([a.id, c.id])
        let restored = try XCTUnwrap(reopened.photos.first)
        XCTAssertEqual(restored.id, a.id)
        XCTAssertEqual(restored.recipe, a.recipe)
        XCTAssertEqual(restored.takenAt, a.takenAt)
        XCTAssertEqual(restored.favorite, true)
        XCTAssertEqual(reopened.photos.last?.assetID, c.assetID)
        try await reopened.recoverDeleted([b.id], permanently: true)
        let data = try await reopened.data(for: restored)
        XCTAssertEqual(data, bytes)
        await reopened.forget([a.id])
        try await reopened.recoverDeleted([a.id], permanently: true)
        XCTAssertEqual(reopened.storageReport().removedOriginals, 0)
        let final = WorkshopStore(rootURL: library.root)
        XCTAssertTrue(final.deleted.isEmpty)
        XCTAssertEqual(final.photos.map(\.id), [c.id])
    }

    func testTrashCollisionAndFailedRestoreDoNotReplaceOrResurrect() async throws {
        let library = try store()
        let data = pickerPNG()
        let path = try CaptureIngest.writeOriginal(data, root: library.root, ext: "png")
        let record = PhotoRecord(name: "A", format: "PNG", originalFile: path)
        library.photos = [record]
        try library.persistLibrary()
        let folder = library.root.appendingPathComponent("Originals/Removed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = library.root.appendingPathComponent(path)
        let prior = folder.appendingPathComponent(file.lastPathComponent)
        try Data("older".utf8).write(to: prior)
        await library.forget([record.id])
        let second = WorkshopStore(rootURL: library.root)
        try Data("different".utf8).write(to: file)
        do {
            try await second.recoverDeleted([record.id])
            XCTFail("Existing file was overwritten")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: file), Data("different".utf8))
        try FileManager.default.removeItem(at: file)
        try await library.recoverDeleted([record.id])
        do {
            try await second.recoverDeleted([record.id])
            XCTFail("Stale index should not commit")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: file), data)
        XCTAssertEqual(try Data(contentsOf: prior), Data("older".utf8))
        XCTAssertEqual(WorkshopStore(rootURL: library.root).photos.map(\.id), [record.id])
    }

    func testLargeLibraryQueriesAndBackgroundPersistence() async throws {
        for count in [100, 500, 1000, 3000, 5000, 10000] {
            let library = try store()
            library.photos = (0..<count).map { i in
                PhotoRecord(name: "Photo_\(count - i)", format: i.isMultiple(of: 2) ? "DNG" : "HEIC",
                            assetID: "fixture-\(i)", favorite: i.isMultiple(of: 5))
            }
            let id = library.photos[1].id
            let start = CFAbsoluteTimeGetCurrent()
            await library.toggleFavorite([id], enabled: true)
            let save = CFAbsoluteTimeGetCurrent()
            let reopened = WorkshopStore(rootURL: library.root, deferred: true)
            await reopened.openLibrary()
            let read = CFAbsoluteTimeGetCurrent()
            XCTAssertNil(reopened.recoveryNotice)
            XCTAssertEqual(reopened.photos.count, count)
            XCTAssertEqual(reopened.photos.first(where: { $0.id == id })?.favorite, true)
            let query = LibraryQuery(revision: 0, filter: .favorite, search: "photo_", sort: .name, descending: false)
            let page = try await query.run(reopened.photos)
            let end = CFAbsoluteTimeGetCurrent()
            XCTAssertEqual(page.counts[.favorite], count / 5 + 1)
            XCTAssertEqual(page.records.count, count / 5 + 1)
            XCTAssertEqual(page.records.first?.name, "Photo_5")
            XCTAssertEqual(page.records.last?.name, "Photo_\(count)")
            let edit = CFAbsoluteTimeGetCurrent()
            await reopened.toggleFavorite([id], enabled: false)
            let changed = CFAbsoluteTimeGetCurrent()
            XCTAssertNil(reopened.message)
            await reopened.toggleFavorite([id], enabled: true)
            let warm = CFAbsoluteTimeGetCurrent()
            let verified = WorkshopStore(rootURL: library.root, deferred: true)
            await verified.openLibrary()
            XCTAssertEqual(verified.photos, reopened.photos)
            print("LIBRARY_BENCH rows=\(count) first_ms=\(Int(1000*(save-start))) load_ms=\(Int(1000*(read-save))) query_ms=\(Int(1000*(end-read))) edit_ms=\(Int(1000*(changed-edit))) warm_ms=\(Int(1000*(warm-changed)))")
        }
    }
}

private actor RenderProbe {
    private var gate: CheckedContinuation<Void, Never>?
    private(set) var order: [RenderScheduler.Priority] = []
    var held: Bool { gate != nil }
    func hold() async { await withCheckedContinuation { gate = $0 } }
    func release() { gate?.resume(); gate = nil }
    func mark(_ priority: RenderScheduler.Priority) { order.append(priority) }
}

extension LibraryWorkflowTests {
    func testPriorityQueuePreservesOrderAndCancelsWaiters() async throws {
        let queue = RenderScheduler()
        let probe = RenderProbe()
        let active = Task { try await queue.run(.editor) { await probe.hold() } }
        for _ in 0..<200 where await !probe.held { try await Task.sleep(for: .milliseconds(5)) }
        let ready = await probe.held
        guard ready else { active.cancel(); return XCTFail("Render gate did not open") }
        let jobs = [RenderScheduler.Priority.thumbnail, .contact, .editor, .detail, .export, .editor].map { priority in
            Task { try await queue.run(priority) { await probe.mark(priority) } }
        }
        for _ in 0..<200 where await queue.waiting < jobs.count { try await Task.sleep(for: .milliseconds(5)) }
        let count = await queue.waiting
        XCTAssertEqual(count, 6)
        jobs.last?.cancel()
        for _ in 0..<200 where await queue.waiting == jobs.count { try await Task.sleep(for: .milliseconds(5)) }
        await probe.release()
        try await active.value
        for job in jobs.dropLast() { try await job.value }
        do { try await jobs.last?.value; XCTFail("Cancelled waiter ran") }
        catch is CancellationError {}
        let order = await probe.order
        XCTAssertEqual(order, [.export, .editor, .detail, .contact, .thumbnail])
        let remaining = await queue.waiting
        XCTAssertEqual(remaining, 0)
    }

    func testCancelQueuedExportReleasesCachesAndRetries() async throws {
        let library = try store()
        try await library.importPickedPhoto(pickerPNG(), identifier: nil)
        let record = try XCTUnwrap(library.photos.first)
        let editor = EditorModel(record: record, store: library)
        defer { editor.stop() }
        await editor.load()
        for _ in 0..<600 where editor.busy { try await Task.sleep(for: .milliseconds(25)) }
        let probe = RenderProbe()
        let active = Task { try await RenderScheduler.shared.run(.editor) { await probe.hold() } }
        for _ in 0..<200 where await !probe.held { try await Task.sleep(for: .milliseconds(5)) }
        let exporting = Task { await editor.export() }
        for _ in 0..<200 where await RenderScheduler.shared.waiting == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(editor.exportStep, .queued)
        XCTAssertNil(library.thumbnails[record.id])
        editor.cancelExport()
        await probe.release()
        try await active.value
        await exporting.value
        XCTAssertNil(editor.output)
        XCTAssertFalse(editor.busy)
        XCTAssertTrue(editor.status.contains("已取消"))
        XCTAssertNil(editor.error)
        await editor.export()
        XCTAssertNotNil(editor.output)
        XCTAssertTrue(editor.status.contains("160 × 110"))
        XCTAssertEqual(editor.recipe, record.recipe)
    }

    func testExportSpaceAndCancellationAtProcessingBoundaries() async throws {
        let recipe = ExportRecipe(name: "test", format: .tiff, bitsPerComponent: 16)
        XCTAssertThrowsError(try ExportSpace.check(width: 6048, height: 8064, recipe: recipe, input: true, available: 1))
        XCTAssertThrowsError(try ExportSpace.check(width: 7786, height: 8430, recipe: recipe, input: false, available: 600_000_000))
        XCTAssertNoThrow(try ExportSpace.check(width: 7786, height: 8430, recipe: recipe, input: false, available: 2_000_000_000))
        let data = pickerPNG()
        let engine = FilmEngine()
        func temporary() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: URL.temporaryDirectory.path)
                .filter { $0.hasPrefix("FilmWorkshop-") && $0.hasSuffix(".tiff") })
        }
        let baseline = try temporary()
        for target in [ExportStep.decode, .develop, .convert, .encode] {
            let job = Task {
                try await engine.exportFile(data: data, sourceID: UUID(), recipe: EditRecipe(), preset: recipe,
                                            signature: nil) { stage in
                    if target == stage { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            do { _ = try await job.value; XCTFail("Cancelled job published a file") }
            catch is CancellationError {}
            XCTAssertEqual(try temporary(), baseline)
        }
        let result = try await engine.exportFile(data: data, sourceID: UUID(), recipe: EditRecipe(), preset: recipe,
                                                  signature: nil, progress: { _ in })
        XCTAssertTrue(result.bytes > 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.file.url.path))
        await engine.close()
    }

    func testDiagnosticWindowIsBoundedAndEphemeral() {
        #if DEBUG
        WorkshopDiagnostics.clear()
        for _ in 0..<125 { WorkshopDiagnostics.record(.memory) }
        WorkshopDiagnostics.record(.thermal)
        XCTAssertEqual(WorkshopDiagnostics.recent.count, 120)
        XCTAssertTrue(WorkshopDiagnostics.recent.first?.contains("温度状态变化") == true)
        WorkshopDiagnostics.clear()
        XCTAssertTrue(WorkshopDiagnostics.recent.isEmpty)
        #endif
    }
}

extension LibraryWorkflowTests {
    func testMetadataPrivacyDefaultsLegacyAndActualFileTags() throws {
        let original = try XCTUnwrap(UIImage(data: pickerPNG())?.cgImage)
        let source = NSMutableData()
        let dst = try XCTUnwrap(CGImageDestinationCreateWithData(source, UTType.jpeg.identifier as CFString, 1, nil))
        let date = "2026:12:01 12:34:56"
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 31.0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.0, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Camera", kCGImagePropertyTIFFCopyright: "Author"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: date,
                                            kCGImagePropertyExifLensModel: "Lens", kCGImagePropertyExifFNumber: 2.8],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "PrivateCity"]
        ]
        CGImageDestinationAddImage(dst, original, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        func exported(_ recipe: ExportRecipe) throws -> [CFString: Any] {
            let file = try EditorModel.writeExport(original, source: source as Data, recipe: recipe, signature: nil)
            defer { try? FileManager.default.removeItem(at: file) }
            let image = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
            return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
        }
        let legacy = try JSONDecoder().decode(ExportRecipe.self, from: Data(#"{"name":"old","includeMetadata":true}"#.utf8))
        XCTAssertEqual(legacy.effectivePrivacy, .withoutLocation)
        XCTAssertTrue(ExportRecipeStore.builtinRecipes().allSatisfy { !$0.effectivePrivacy.location })
        let safe = try exported(legacy)
        XCTAssertNil(safe[kCGImagePropertyGPSDictionary])
        XCTAssertNil((safe[kCGImagePropertyIPTCDictionary] as? [CFString: Any])?[kCGImagePropertyIPTCCity])
        let exif = try XCTUnwrap(safe[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, date)
        XCTAssertEqual(exif[kCGImagePropertyExifLensModel] as? String, "Lens")
        let gps = try exported(ExportRecipe(name: "opt-in", privacy: .all))
        XCTAssertNotNil(gps[kCGImagePropertyGPSDictionary])
        var partial = ExportPrivacy.none
        partial.camera = true
        let custom = try exported(ExportRecipe(name: "camera", privacy: partial))
        let camera = try XCTUnwrap(custom[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        XCTAssertEqual(camera[kCGImagePropertyTIFFModel] as? String, "Camera")
        XCTAssertNil(camera[kCGImagePropertyTIFFCopyright])
        XCTAssertNil((custom[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal])
        let stripped = try exported(ExportRecipe(name: "stripped", includeMetadata: false, privacy: .all))
        XCTAssertNil(stripped[kCGImagePropertyGPSDictionary])
        XCTAssertNil((stripped[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel])
        let key = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let store = ExportRecipeStore(defaults: defaults)
        store.add(name: "new", format: .jpeg, colorSpace: .sRGB, quality: 1, bitsPerComponent: 8,
                  includeMetadata: true, privacy: partial, makeDefault: true)
        XCTAssertEqual(ExportRecipeStore(defaults: defaults).defaultRecipe.effectivePrivacy, partial)
    }
}

extension LibraryWorkflowTests {
    func testV1UpgradeAndInterruptedRestoreKeepOneArchiveAndRejectStalePurge() async throws {
        let library = try store()
        let bytes = pickerPNG()
        let path = try CaptureIngest.writeOriginal(bytes, root: library.root, ext: "png")
        let item = PhotoRecord(name: "first", format: "PNG", originalFile: path, favorite: true)
        struct Legacy: Encodable {
            let version = 1
            let photos: [PhotoRecord]
            let retiring: [String] = []
        }
        let url = library.root.appendingPathComponent("Library.json")
        let original = try JSONEncoder().encode(Legacy(photos: [item]))
        try original.write(to: url)
        let migrated = WorkshopStore(rootURL: library.root)
        let stale = WorkshopStore(rootURL: library.root)
        XCTAssertEqual(migrated.photos.first, item)
        XCTAssertEqual(try Data(contentsOf: url), original)
        await migrated.forget([item.id])
        let archived = library.root.appendingPathComponent("Originals/Removed")
        let files = try FileManager.default.contentsOfDirectory(at: archived, includingPropertiesForKeys: nil)
        let archive = try XCTUnwrap(files.first)
        let freed = await stale.purgeRemovedOriginals()
        XCTAssertEqual(freed, 0)
        XCTAssertNotNil(stale.message)
        XCTAssertEqual(try Data(contentsOf: archive), bytes)
        try FileManager.default.linkItem(at: archive, to: library.root.appendingPathComponent(path))
        let reopened = WorkshopStore(rootURL: library.root)
        XCTAssertTrue(reopened.photos.isEmpty)
        XCTAssertEqual(reopened.deleted.first?.record, item)
        let preview = await reopened.deletedPreview(try XCTUnwrap(reopened.deleted.first))
        XCTAssertNotNil(preview)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: archived.path).count, 1)
        try await reopened.recoverDeleted([item.id])
        XCTAssertEqual(reopened.photos.first, item)
        XCTAssertEqual(try Data(contentsOf: library.root.appendingPathComponent(path)), bytes)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: archived.path).isEmpty)
    }

    func testFastRowsRemainCorrectAcrossReorderEscapingDeletionAndRestore() async throws {
        let library = try store()
        library.photos = (0..<503).map { PhotoRecord(name: "雪、🌊 \" /\n" + String($0), format: "PNG", assetID: String($0)) }
        let wanted = library.photos
        try library.persistLibrary()
        let select = Set(wanted.prefix(3).map(\.id))
        await library.forget(select)
        XCTAssertEqual(WorkshopStore(rootURL: library.root).photos, Array(wanted.dropFirst(3)))
        try await library.recoverDeleted(select)
        var recipe = EditRecipe()
        recipe.exposure = 1.5
        try await library.update(wanted[301].id, recipe: recipe, image: nil)
        let reopened = WorkshopStore(rootURL: library.root)
        XCTAssertEqual(reopened.photos, library.photos)
        XCTAssertEqual(reopened.photos[301].recipe, recipe)
        XCTAssertEqual(reopened.photos[302], wanted[302])
    }
}

extension LibraryWorkflowTests {
    func testNestedEditorRefreshAndStaleSaveProtection() async throws {
        let library = try store()
        let photo = PhotoRecord(name: "nested", format: "png")
        library.photos = [photo]
        try library.persistLibrary()
        let inner = EditorModel(record: photo, store: library)
        let outer = EditorModel(record: photo, store: library)
        let stale = EditorModel(record: photo, store: library)
        defer { inner.stop(); outer.stop(); stale.stop() }
        stale.beginTool()
        stale.change { $0.border = true }
        inner.beginTool()
        inner.change { $0.grade.brightness = 40 }
        let first = await inner.confirmTool()
        XCTAssertTrue(first)
        stale.refreshSavedRecipe()
        let conflict = await stale.confirmTool()
        XCTAssertFalse(conflict)
        XCTAssertNotNil(stale.saveError)
        stale.discardUnsaved()
        XCTAssertEqual(stale.recipe.grade.brightness, 40)
        outer.refreshSavedRecipe()
        outer.beginTool()
        outer.change { $0.border = true }
        let second = await outer.confirmTool()
        XCTAssertTrue(second)
        let saved = try XCTUnwrap(WorkshopStore(rootURL: library.root).photos.first)
        XCTAssertEqual(saved.recipe.grade.brightness, 40)
        XCTAssertTrue(saved.recipe.border)
    }

    func testMissingOriginalRetryReadsFileAgain() async throws {
        let library = try store()
        let path = "ImportedOriginals/retry.png"
        let photo = PhotoRecord(name: "retry", format: "png", pickerFile: path)
        library.photos = [photo]
        let model = EditorModel(record: photo, store: library)
        defer { model.stop() }
        await model.load()
        XCTAssertNotNil(model.error)
        let url = library.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pickerPNG().write(to: url)
        await model.retryPreview()
        XCTAssertNotNil(model.original)
        XCTAssertNil(model.error)
    }
}

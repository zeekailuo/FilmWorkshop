import XCTest
import UIKit
@testable import FilmWorkshop

@MainActor final class LibraryWorkflowTests: XCTestCase {
    func store() throws -> WorkshopStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return WorkshopStore(rootURL: url)
    }

    func pickerPNG() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 160, height: 110)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            context.fill(CGRect(x: 60, y: 36, width: 40, height: 35))
        }
    }

    func testPickerWithoutIdentifierPersistsOriginalAndRendersExport() async throws {
        let store = try store()
        let input = pickerPNG()
        try await store.importPickedPhoto(input, identifier: nil)
        let photo = try XCTUnwrap(store.photos.first)
        XCTAssertEqual(photo.format, "PNG")
        XCTAssertNil(photo.assetID)
        XCTAssertTrue(PhotoFilter.imported.includes(photo))
        XCTAssertFalse(PhotoFilter.captured.includes(photo))
        XCTAssertNotNil(store.thumbnails[photo.id])
        try await store.importPickedPhoto(input, identifier: nil)
        XCTAssertEqual(store.photos.map(\.id), [photo.id])
        XCTAssertEqual(store.storageReport().importedOriginals, Int64(input.count))
        store.clearThumbnailCache()
        let reopened = WorkshopStore(rootURL: store.root)
        let saved = try XCTUnwrap(reopened.photos.first)
        let original = try await reopened.data(for: saved, localPreviewOnly: true)
        XCTAssertEqual(original, input)
        let engine = FilmEngine()
        let frame = try await engine.renderForExport(data: original, sourceID: saved.id, recipe: saved.recipe)
        await engine.close()
        XCTAssertEqual(frame.image.width, 160)
        XCTAssertEqual(frame.image.height, 110)
        await reopened.forget([photo.id])
        let archive = reopened.root.appendingPathComponent("Originals/Removed")
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try Data(contentsOf: file), input)
    }

    func testPickerReimportRepairsUnavailableAssetPreservingEdits() async throws {
        let store = try store()
        var legacy = PhotoRecord(name: "Original.png", format: "PNG", assetID: "unavailable")
        legacy.edited = true
        legacy.recipe.exposure = 1.25
        store.photos = [legacy]
        try store.persistLibrary()
        let data = pickerPNG()
        try await store.importPickedPhoto(data, identifier: "unavailable")
        let reopened = WorkshopStore(rootURL: store.root)
        XCTAssertEqual(reopened.photos.map(\.id), [legacy.id])
        let repaired = try XCTUnwrap(reopened.photos.first)
        XCTAssertEqual(repaired.recipe, legacy.recipe)
        XCTAssertEqual(repaired.name, legacy.name)
        let original = try await reopened.data(for: repaired, localPreviewOnly: true)
        XCTAssertEqual(original, data)
    }

    func testFailedPickerImportLeavesNoRecordOrCopiedOriginal() async throws {
        let store = try store()
        try FileManager.default.createDirectory(at: store.root.appendingPathComponent("Library.json"), withIntermediateDirectories: false)
        for data in [Data([1, 2, 3]), pickerPNG()] {
            do {
                try await store.importPickedPhoto(data, identifier: nil)
                XCTFail("An unreadable image or unwritable library must report an error")
            } catch {
                XCTAssertTrue(store.photos.isEmpty)
                XCTAssertEqual(store.storageReport().importedOriginals, 0)
            }
        }
    }

    func testLegacyDatesFiltersAndSort() throws {
        var camera = PhotoRecord(name: "a", format: "DNG", originalFile: "Originals/a.dng")
        camera.takenAt = Date(timeIntervalSince1970: 40)
        var imported = PhotoRecord(name: "b", format: "png")
        imported.takenAt = Date(timeIntervalSince1970: 10)
        imported.recipe.film.stockID = "kodak_gold_200"
        imported.favorite = true
        XCTAssertTrue(PhotoFilter.raw.includes(camera))
        XCTAssertTrue(PhotoFilter.captured.includes(camera))
        XCTAssertTrue(PhotoFilter.imported.includes(imported))
        XCTAssertTrue(PhotoFilter.favorite.includes(imported))
        XCTAssertTrue(PhotoFilter.film("kodak_gold_200").includes(imported))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(imported)) as? [String: Any])
        for key in ["addedAt", "takenAt", "favorite", "thumbnailAspect", "thumbnailRevision"] { json.removeValue(forKey: key) }
        let legacy = try JSONDecoder().decode(PhotoRecord.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.takenAt)
        XCTAssertNil(legacy.addedAt)
        XCTAssertFalse(PhotoFilter.favorite.includes(legacy))
        XCTAssertEqual(PhotoSort.taken.ordered([legacy, camera, imported], descending: true).map(\.takenAt), [camera.takenAt, imported.takenAt, nil])
        XCTAssertEqual(PhotoSort.taken.ordered([camera, legacy, imported], descending: false).map(\.takenAt), [imported.takenAt, camera.takenAt, nil])
    }

    func testStoredArrangementAndLibraryRemoval() async throws {
        let store = try store()
        let a = PhotoRecord(name: "wide", format: "PNG", thumbnailAspect: 1.5)
        let b = PhotoRecord(name: "tall", format: "PNG", thumbnailAspect: 0.5)
        store.photos = [a, b]
        try store.persistLibrary()
        var table = try store.loadTable()
        XCTAssertTrue(table.portrait)
        for id in [a.id, b.id] { XCTAssertTrue(table.place(id, size: try XCTUnwrap(store.tableSize(for: id)))) }
        table.turnQuarter(a.id)
        table.moveTo(a.id, CGPoint(x: 48, y: 57))
        table.toFront(a.id)
        try store.saveTable(table)
        let reopened = WorkshopStore(rootURL: store.root)
        var saved = try reopened.loadTable()
        XCTAssertEqual(saved.pile, table.pile)
        saved.tidy(saved.order)
        XCTAssertNotEqual(saved.pile, table.pile)
        saved.takeOff(a.id)
        try reopened.saveTable(saved)
        XCTAssertEqual(try reopened.loadTable().order, [b.id])
        XCTAssertEqual(reopened.photos.count, 2)
        await reopened.forget([b.id])
        XCTAssertTrue(try reopened.loadTable().order.isEmpty)
    }

    private func sampledPixels(at file: URL) throws -> Data {
        let image = try XCTUnwrap(UIImage(contentsOfFile: file.path)?.cgImage)
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        return Data(bytes: try XCTUnwrap(context.data), count: 256)
    }

    func testBatchPasteAtomicUndoAndRegeneratedPixels() async throws {
        let store = try store()
        let original = UIGraphicsImageRenderer(size: .init(width: 160, height: 110)).image { _ in
            UIColor.systemOrange.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 160, height: 110))
        }
        let data = try XCTUnwrap(original.pngData())
        let file = store.root.appendingPathComponent("original.png")
        try data.write(to: file)
        var a = PhotoRecord(name: "A", format: "PNG", originalFile: file.lastPathComponent)
        a.edited = true
        a.recipe.exposure = 0.25
        a.recipe.borderCropOffset = 0.83
        a.recipe.quarterTurns = 1
        let b = PhotoRecord(name: "B", format: "PNG", originalFile: file.lastPathComponent)
        store.photos = [a, b]
        await store.refreshThumbnail(a.id)
        let originalThumb = try sampledPixels(at: store.thumbnailURL(a.id))
        var look = EditRecipe()
        look.grade.brightness = 35
        look.exposure = 1.5
        store.settingsClip = RecipeClip(name: "source", settings: look, groups: [.grade])
        await store.pasteSettings(to: [a.id, b.id])
        XCTAssertEqual(store.batchUndo.count, 2)
        XCTAssertNil(store.thumbnails[a.id])
        let reopened = WorkshopStore(rootURL: store.root)
        XCTAssertNil(reopened.thumbnails[a.id], "A stale on-disk thumbnail must not survive a relaunch")
        XCTAssertEqual(reopened.photos[0].recipe.exposure, a.recipe.exposure)
        XCTAssertEqual(reopened.photos[0].recipe.borderCropOffset, a.recipe.borderCropOffset)
        XCTAssertEqual(reopened.photos[0].recipe.quarterTurns, 1)
        XCTAssertEqual(reopened.photos[1].recipe.grade, look.grade)
        await store.refreshThumbnail(a.id)
        XCTAssertNotEqual(try sampledPixels(at: store.thumbnailURL(a.id)), originalThumb)
        await store.toggleFavorite([b.id], enabled: true)
        await store.undoPaste()
        XCTAssertTrue(store.batchUndo.isEmpty)
        XCTAssertEqual(store.photos.map(\.recipe), [a.recipe, b.recipe])
        XCTAssertEqual(store.photos[1].favorite, true)
        XCTAssertFalse(store.photos[1].edited)
        await store.refreshThumbnail(a.id)
        XCTAssertEqual(try sampledPixels(at: store.thumbnailURL(a.id)), originalThumb)
        XCTAssertEqual(WorkshopStore(rootURL: store.root).photos.map(\.recipe), [a.recipe, b.recipe])
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testFailedBatchSaveLeavesRecipesAndUndoConsistent() async throws {
        let store = try store()
        let a = PhotoRecord(name: "A", format: "JPG")
        store.photos = [a]
        var recipe = EditRecipe()
        recipe.exposure = 1.5
        store.settingsClip = RecipeClip(name: "source", settings: recipe, groups: [.exposure])
        try FileManager.default.createDirectory(at: store.root.appendingPathComponent("Library.json"), withIntermediateDirectories: false)
        await store.pasteSettings(to: [a.id])
        XCTAssertEqual(store.photos[0].recipe, a.recipe)
        XCTAssertTrue(store.batchUndo.isEmpty)
        XCTAssertNotNil(store.message)
    }
}

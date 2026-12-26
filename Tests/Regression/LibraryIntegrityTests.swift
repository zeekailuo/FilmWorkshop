import UIKit
import XCTest

@testable import FilmWorkshop

extension LibraryWorkflowTests {
    func testPartialIndexKeepsIntactRowsAndPreservesDamagedBytes() async throws {
        let library = try store()
        let url = library.root.appendingPathComponent("Library.json")
        let path = try CaptureIngest.writeOriginal(pickerPNG(), root: library.root, ext: "png")
        var item = PhotoRecord(name: "test.png", format: "PNG", originalFile: path)
        item.recipe.exposure = 1.25
        item.favorite = true
        let other = PhotoRecord(name: "second.png", format: "PNG", assetID: "fixture")
        var all = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode([item, other])) as? [[String: Any]])
        all[1].removeValue(forKey: "name")
        let raw = try JSONSerialization.data(withJSONObject: all)
        try raw.write(to: url)
        let reopened = WorkshopStore(rootURL: library.root)
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(reopened.photos.map(\.id), [item.id])
        XCTAssertEqual(reopened.photos.first?.recipe.exposure, 1.25)
        XCTAssertEqual(reopened.photos.first?.favorite, true)
        XCTAssertThrowsError(try reopened.persistLibrary())
        XCTAssertEqual(try Data(contentsOf: url), raw)
        await reopened.confirmRecovery()
        XCTAssertNil(reopened.recoveryNotice)
        let files = try FileManager.default.contentsOfDirectory(at: library.root, includingPropertiesForKeys: nil)
        let archived = try XCTUnwrap(files.first { $0.lastPathComponent.hasPrefix("Library.damaged-") })
        XCTAssertEqual(try Data(contentsOf: archived), raw)
        XCTAssertEqual(WorkshopStore(rootURL: library.root).photos.first?.recipe, item.recipe)
        XCTAssertTrue(raw == bytes, "An unreadable manifest must remain recoverable")
    }

    func testOpeningPhotoDoesNotMarkEdited() async throws {
        let library = try store()
        try await library.importPickedPhoto(pickerPNG(), identifier: nil)
        let item = try XCTUnwrap(library.photos.first)
        let editor = EditorModel(record: item, store: library)
        await editor.load()
        for _ in 0..<600 where editor.busy { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(editor.image)
        let after = try XCTUnwrap(library.photos.first).edited
        editor.stop()
        let reopened = WorkshopStore(rootURL: library.root)
        let final = try XCTUnwrap(reopened.photos.first)
        XCTAssertFalse(after)
        XCTAssertEqual(item.modified, final.modified)
        XCTAssertEqual(item.recipe, final.recipe)
        XCTAssertFalse(final.edited, "Viewing only")
    }

    func testFailedRemovalKeepsOriginalAndSelection() async throws {
        let library = try store()
        try await library.importPickedPhoto(pickerPNG(), identifier: nil)
        let item = try XCTUnwrap(library.photos.first)
        let original = library.root.appendingPathComponent(try XCTUnwrap(item.pickerFile))
        let fileManager = FileManager.default
        let file = library.root.appendingPathComponent("Library.json")
        let backup = library.root.appendingPathComponent("old.json")
        try fileManager.moveItem(at: file, to: backup)
        try fileManager.createDirectory(at: file, withIntermediateDirectories: false)
        let didRemove = await library.forget([item.id])
        XCTAssertFalse(didRemove)
        let removed = library.root.appendingPathComponent("Originals/Removed")
        let moved = (try? fileManager.contentsOfDirectory(atPath: removed.path))?.count ?? 0
        XCTAssertEqual(moved, 0)
        XCTAssertEqual(library.photos.map(\.id), [item.id])
        XCTAssertNotNil(library.message)
        XCTAssertTrue(
            fileManager.fileExists(atPath: original.path), "Failed persistence must preserve referenced files")
    }

    func testTruncatedAndFutureIndexesAreReadOnly() async throws {
        let library = try store()
        let photo = PhotoRecord(name: "healthy", format: "JPG")
        library.photos = [photo]
        try library.persistLibrary()
        let index = library.root.appendingPathComponent("Library.json")
        let healthy = try Data(contentsOf: index)
        XCTAssertEqual(try Data(contentsOf: library.root.appendingPathComponent("Library.backup.json")), healthy)
        try Data("[{},{}]".utf8).write(to: index)
        let unreadable = WorkshopStore(rootURL: library.root)
        XCTAssertTrue(unreadable.canRepair)
        XCTAssertEqual(unreadable.photos.first?.id, photo.id)
        try healthy.write(to: index)
        await library.toggleFavorite([photo.id], enabled: true)
        XCTAssertEqual(try Data(contentsOf: library.root.appendingPathComponent("Library.backup.json")), healthy)
        let broken = Data(healthy.prefix(20))
        try broken.write(to: index)
        let reopened = WorkshopStore(rootURL: library.root)
        XCTAssertTrue(reopened.canRepair)
        XCTAssertEqual(reopened.photos.first?.id, photo.id)
        let didRemove = await reopened.forget([photo.id])
        XCTAssertFalse(didRemove)
        XCTAssertEqual(try Data(contentsOf: index), broken)
        let future = Data(#"{"version":999,"photos":[],"retiring":[]}"#.utf8)
        try future.write(to: index)
        let f = WorkshopStore(rootURL: library.root)
        XCTAssertFalse(f.canRepair)
        XCTAssertThrowsError(try f.persistLibrary())
        await f.confirmRecovery()
        XCTAssertEqual(try Data(contentsOf: index), future)
    }

    func testSharedOriginalAndPendingMoveSurviveRestart() async throws {
        let library = try store()
        let bytes = pickerPNG()
        let path = try CaptureIngest.writeOriginal(bytes, root: library.root, ext: "png")
        let a = PhotoRecord(name: "one", format: "PNG", originalFile: path)
        let b = PhotoRecord(name: "two", format: "PNG", originalFile: path)
        library.photos = [a, b]
        try library.persistLibrary()
        let url = library.root.appendingPathComponent(path)
        let removedFirst = await library.forget([a.id])
        XCTAssertTrue(removedFirst)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        let folder = library.root.appendingPathComponent("Originals/Removed")
        try Data("temporarily unavailable".utf8).write(to: folder)
        let removedSecond = await library.forget([b.id])
        XCTAssertTrue(removedSecond)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertTrue(WorkshopStore(rootURL: library.root).photos.isEmpty)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let previous = folder.appendingPathComponent(url.lastPathComponent)
        let prior = Data("prior".utf8)
        try prior.write(to: previous)
        XCTAssertTrue(WorkshopStore(rootURL: library.root).photos.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: previous), prior)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertTrue(try files.map { try Data(contentsOf: $0) }.contains(bytes))
    }

    func testVisibleThumbnailLoadsWithoutOriginalOrManifestWrite() async throws {
        let library = try store()
        try await library.importPickedPhoto(pickerPNG(), identifier: nil)
        let item = try XCTUnwrap(library.photos.first)
        let file = library.root.appendingPathComponent(try XCTUnwrap(item.pickerFile))
        let index = library.root.appendingPathComponent("Library.json")
        let bytes = try Data(contentsOf: index)
        let reopened = WorkshopStore(rootURL: library.root)
        XCTAssertNil(reopened.thumbnails[item.id])
        try FileManager.default.moveItem(at: file, to: library.root.appendingPathComponent("offline"))
        await reopened.refreshThumbnail(item.id)
        XCTAssertNotNil(reopened.thumbnails[item.id])
        XCTAssertEqual(try Data(contentsOf: index), bytes)
        let request = reopened.thumbnails.request(item)
        let unrelated = library.root.appendingPathComponent("not-a-thumbnail.jpg")
        try pickerPNG().write(to: unrelated)
        reopened.clearThumbnailCache()
        XCTAssertNotEqual(request, reopened.thumbnails.request(item))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reopened.thumbnailURL(item.id).path))
        let cache = ThumbnailCache(limit: 1)
        cache[item.id] = library.thumbnails[item.id]
        let next = UUID()
        cache[next] = library.thumbnails[item.id]
        XCTAssertNil(cache[item.id])
        XCTAssertNotNil(cache[next])
    }

    func testStaleLibraryCannotReplaceNewerIndexOrMoveItsOriginal() async throws {
        let library = try store()
        let path = try CaptureIngest.writeOriginal(pickerPNG(), root: library.root, ext: "png")
        let photo = PhotoRecord(name: "keep", format: "PNG", originalFile: path)
        library.photos = [photo]
        try library.persistLibrary()
        let stale = WorkshopStore(rootURL: library.root)
        await library.toggleFavorite([photo.id], enabled: true)
        let didRemove = await stale.forget([photo.id])
        XCTAssertFalse(didRemove)
        XCTAssertEqual(stale.photos.first?.id, photo.id)
        XCTAssertEqual(WorkshopStore(rootURL: library.root).photos.first?.favorite, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.root.appendingPathComponent(path).path))
    }
}

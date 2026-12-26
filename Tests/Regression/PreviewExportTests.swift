import UIKit
import XCTest

@testable import FilmWorkshop

extension LibraryWorkflowTests {
    #if DEBUG
        func testInterruptedNativeParameterDeltaRestoresPreviewPixels() async throws {
            let data = try WorkshopTests().fixtureData()
            let id = UUID()
            let engine = FilmEngine()
            var a = EditRecipe()
            a.grain = 0
            a.glare = 0
            var b = a
            b.exposure = 1.875
            func pixels(_ frame: RenderedFrame) throws -> Data {
                let image = frame.image
                let source = try XCTUnwrap(image.dataProvider?.data) as Data
                let line = image.bytesPerRow
                let size = image.width * image.bitsPerPixel / 8
                var d = Data()
                for y in 0..<image.height { d.append(source[(y * line)..<(y * line + size)]) }
                return d
            }
            let initialA = try pixels(await engine.render(data: data, sourceID: id, recipe: a))
            await engine.observeNextParameterUpdate { withUnsafeCurrentTask { $0?.cancel() } }
            let interrupted = Task { try await engine.render(data: data, sourceID: id, recipe: b) }
            do {
                _ = try await interrupted.value
                XCTFail("Cancellation has not run")
            } catch is CancellationError {}
            let after = try pixels(await engine.render(data: data, sourceID: id, recipe: a))
            await engine.close()
            let cleanB = try pixels(await engine.render(data: data, sourceID: id, recipe: b))
            await engine.close()
            let cleanA = try pixels(await engine.render(data: data, sourceID: id, recipe: a))
            await engine.close()
            let exportA = try pixels(await engine.renderForExport(data: data, sourceID: id, recipe: a))
            await engine.close()
            XCTAssertEqual(cleanA, exportA)
            XCTAssertTrue(initialA == cleanA && cleanA != cleanB)
            XCTAssertTrue(after == cleanA, "Preview must match restored recipe")
        }
    #endif

    func testDiscardAndStopReleaseGeneratedExports() async throws {
        let library = try store()
        try await library.importPickedPhoto(pickerPNG(), identifier: nil)
        let editor = EditorModel(record: try XCTUnwrap(library.photos.first), store: library)
        await editor.load()
        for _ in 0..<600 where editor.busy { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(editor.image)
        await editor.export()
        let firstOutput = try XCTUnwrap(editor.exportURL)
        defer { try? FileManager.default.removeItem(at: firstOutput) }
        editor.discardExport()
        await editor.export()
        let secondOutput = try XCTUnwrap(editor.exportURL)
        defer { try? FileManager.default.removeItem(at: secondOutput) }
        editor.stop()
        let left = [firstOutput, secondOutput].filter { FileManager.default.fileExists(atPath: $0.path) }
        XCTAssertNotEqual(firstOutput, secondOutput)
        XCTAssertTrue(left.isEmpty, "Discarded outputs remain on disk")
    }

    func testDragThenZoomRestoresResolutionAndOneUndo() async throws {
        let library = try store()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 2700, height: 720), format: format).pngData { c in
            UIColor.systemGreen.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 2700, height: 720))
        }
        try await library.importPickedPhoto(data, identifier: nil)
        let editor = EditorModel(record: try XCTUnwrap(library.photos.first), store: library)
        defer { editor.stop() }
        func ready() async throws -> Int {
            for _ in 0..<600 where editor.busy { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertFalse(editor.busy)
            XCTAssertNil(editor.error)
            return try XCTUnwrap(editor.image?.cgImage).width
        }
        await editor.load()
        let initial = try await ready()
        XCTAssertEqual(initial, EditorModel.configuredPreviewLongEdge(), accuracy: 1)
        editor.beginTool()
        editor.editingGesture(true)
        editor.change { $0.exposure = 0.5 }
        editor.change { $0.exposure = 1.5 }
        let small = try await ready()
        XCTAssertEqual(small, 960, accuracy: 1)
        XCTAssertFalse(try XCTUnwrap(library.photos.first).edited)
        editor.editingGesture(false)
        let settled = try await ready()
        XCTAssertEqual(settled, initial)
        await editor.confirmTool()
        XCTAssertEqual(editor.history.undoStack.count, 1)
        editor.requestDetail(2)
        let detail = try await ready()
        XCTAssertEqual(detail, 2700, accuracy: 1)
        editor.requestDetail(1)
        let restored = try await ready()
        XCTAssertEqual(restored, initial)
    }

    func testOutputLeaseAndAgeCleanupKeepUnrelatedFiles() throws {
        let library = try store()
        let url = library.root.appendingPathComponent("FilmWorkshop-\(UUID()).jpg")
        let unrelated = library.root.appendingPathComponent("FilmWorkshop-original.jpg")
        try pickerPNG().write(to: url)
        try pickerPNG().write(to: unrelated)
        TemporaryExport.clearExpired(in: library.root)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        TemporaryExport.clearExpired(in: library.root, now: Date().addingTimeInterval(90_000))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path))
        try pickerPNG().write(to: url)
        var file: TemporaryExport? = TemporaryExport(url)
        var reader = file
        file = nil
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(reader).url.path))
        reader = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}

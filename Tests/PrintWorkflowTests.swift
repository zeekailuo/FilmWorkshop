import XCTest
import UIKit
import ImageIO
@testable import FilmWorkshop

final class PrintWorkflowTests: XCTestCase {
    private func solid(width: Int, height: Int, red: CGFloat, green: CGFloat) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: red, green: green, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func rgb(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Array(UnsafeBufferPointer(start: try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self), count: 3))
    }

    func testShelvesAndCameraRecipeSurviveRelaunch() throws {
        let catalog = try FilmCatalog.load()
        let groups = catalog.filmGroups()
        XCTAssertEqual(groups.map(\.title), ["正片 · Fujifilm", "正片 · Kodak", "负片 · CineStill", "负片 · Fujifilm", "负片 · Ilford", "负片 · Kodak"])
        XCTAssertEqual(groups.flatMap(\.films).count, catalog.films.count)
        for group in groups {
            XCTAssertEqual(group.films, catalog.films.filter { $0.isPositive == group.isPositive && $0.brand == group.brand })
        }
        XCTAssertEqual(catalog.filmGroups { $0.kind == "cine" }.map(\.title), ["负片 · Kodak"])
        var prefs = CameraPreferences()
        prefs.lastFilmID = "fujifilm_provia_100f"
        XCTAssertEqual(catalog.printName(for: prefs.captureRecipe(catalog: catalog)), "直接扫描胶片")
        prefs.autoMatchPrint = false
        prefs.paperID = "kodak_2383"
        prefs.lastFilmID = "kodak_portra_400"
        let restored = try JSONDecoder().decode(CameraPreferences.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(restored.captureRecipe(catalog: catalog).print.paperID, "kodak_2383")
        prefs.manualScan = true
        XCTAssertTrue(prefs.captureRecipe(catalog: catalog).print.scanFilm)
        prefs.autoMatchPrint = true
        XCTAssertEqual(prefs.captureRecipe(catalog: catalog).print.paperID, "kodak_portra_endura")
        XCTAssertFalse(prefs.captureRecipe(catalog: catalog).print.scanFilm)
    }

    @MainActor func testImportedSignatureAndEncodedExportPixels() async throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)
        let signatureURL = root.appendingPathComponent("mark.png")
        let stored = root.appendingPathComponent("ExportSignature.png")
        let mark = try solid(width: 30, height: 12, red: 1, green: 0)
        try XCTUnwrap(UIImage(cgImage: mark).pngData()).write(to: signatureURL)
        _ = try SignatureStamp.importPNG(from: signatureURL, to: stored)
        try Data("invalid".utf8).write(to: signatureURL)
        XCTAssertThrowsError(try SignatureStamp.importPNG(from: signatureURL, to: stored))
        let image = try SignatureStamp.readPNG(Data(contentsOf: stored))
        let record = PhotoRecord(name: "test.png", format: "PNG")
        store.photos = [record]
        store.originals[record.id] = try WorkshopTests().fixtureData()
        let model = EditorModel(record: record, store: store)
        defer { model.stop() }
        await model.load()
        for _ in 0..<400 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
        let stamp = SignatureStamp(image: image, corner: .topLeft, widthFraction: 0.55, opacity: 1)
        await model.export(signature: stamp)
        let url = try XCTUnwrap(model.exportURL, model.status)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let output = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(output.width, 96)
        XCTAssertEqual(output.height, 64)
        let box = stamp.rect(in: CGSize(width: output.width, height: output.height))
        let stamped = try rgb(output, Int(box.midX), Int(box.midY))
        XCTAssertGreaterThan(Int(stamped[0]) - Int(stamped[1]), 190)
        let mirrored = try rgb(output, Int(box.midX), output.height - Int(box.midY))
        XCTAssertNotEqual(mirrored, stamped)
        let green = try solid(width: 96, height: 64, red: 0, green: 1)
        for corner in SignatureCorner.allCases {
            let half = SignatureStamp(image: image, corner: corner, widthFraction: 0.3, opacity: 0.5)
            let dest = try EditorModel.converted(green, colorSpace: .sRGB, bitsPerComponent: 16, keepsAlpha: true, signature: half)
            let area = half.rect(in: CGSize(width: 96, height: 64))
            let color = try rgb(dest, Int(area.midX), Int(area.midY))
            XCTAssertEqual(dest.bitsPerComponent, 16)
            XCTAssertEqual(Double(color[0]), 128, accuracy: 4)
            XCTAssertEqual(Double(color[1]), 128, accuracy: 4)
        }
    }

    func testContactSheetOrderFitCaptionsAndShareFile() throws {
        let layout = ContactSheetLayout(count: 2)
        let ctx = try layout.makeCanvas()
        let red = try solid(width: 60, height: 120, red: 1, green: 0)
        let green = try solid(width: 120, height: 60, red: 0, green: 1)
        layout.place(red, at: 0, in: ctx)
        layout.place(green, at: 1, in: ctx)
        let base = try XCTUnwrap(ctx.makeImage())
        let with = try layout.labeled(base, films: ["Test A", "Test B"], includeFilm: true)
        let without = try layout.labeled(base, films: ["Test A", "Test B"], includeFilm: false)
        XCTAssertNotEqual(try XCTUnwrap(with.dataProvider?.data) as Data, try XCTUnwrap(without.dataProvider?.data) as Data)
        let url = try ContactSheetLayout.writeJPEG(with)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let file = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(file.width, 2400)
        XCTAssertGreaterThan(try rgb(file, 600, 450)[0], 245)
        XCTAssertGreaterThan(try rgb(file, 1800, 450)[1], 245)
        XCTAssertLessThan(try rgb(file, 120, 450)[0], 60, "Portrait should retain its side margins")
        XCTAssertLessThan(try rgb(file, 1800, 60)[1], 60, "Landscape should retain its top margin")
    }
}

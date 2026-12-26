import XCTest
import UIKit
import ImageIO
import CoreImage
import UniformTypeIdentifiers
@testable import FilmWorkshop

final class EditorStateTests: XCTestCase {
    @MainActor func testImmediateCancelRestoresReadyStateWithoutSavingDraft() async throws {
        let root=URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store=WorkshopStore(rootURL:root),record=PhotoRecord(name:"cancel.png",format:"PNG")
        store.photos=[record];store.originals[record.id]=try WorkshopTests().fixtureData()
        let model=EditorModel(record:record,store:store)
        await model.load()
        for _ in 0..<200 { if !model.busy { break };try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertTrue(model.status.hasPrefix("预览 "))
        let baseline=model.recipe
        model.beginTool();model.change { $0.grade.brightness=32 };model.cancelTool()
        for _ in 0..<200 { if !model.busy { break };try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertFalse(model.busy)
        XCTAssertTrue(model.status.hasPrefix("预览 "),"Cancelled progress text must not remain stuck")
        XCTAssertEqual(model.recipe,baseline);XCTAssertEqual(store.photos[0].recipe,baseline)
        model.stop()
    }
    @MainActor func testToolCancelConfirmSingleUndoPersistenceAndModeIndependence() async throws {
        let root=URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store=WorkshopStore(rootURL: root),record=PhotoRecord(name:"test.png",format:"PNG")
        store.photos=[record]
        let model=EditorModel(record:record,store:store)
        let before=model.recipe
        model.beginTool()
        for i in 1...50 { model.change { $0.grade.brightness=Double(i) } }
        XCTAssertEqual(model.history.undoStack.count,0)
        XCTAssertEqual(store.photos[0].recipe,before)
        model.cancelTool()
        XCTAssertEqual(model.recipe,before)
        model.beginTool(); model.change { $0.grade.temperature=32; $0.grade.curves.red.insert(.init(x:0.5,y:0.65)) }
        let applied=model.recipe
        await model.confirmTool()
        XCTAssertEqual(model.history.undoStack.count,1)
        XCTAssertEqual(store.photos[0].recipe,applied)
        model.undo(); XCTAssertEqual(model.recipe,before)
        model.redo(); XCTAssertEqual(model.recipe,applied)
        model.beginTool(); model.change { $0.exposure=1.5 }; await model.confirmTool()
        XCTAssertEqual(model.recipe.grade,applied.grade)
        model.beginTool(); model.change { $0.grade.exposure=0.8 }; model.stop()
        XCTAssertEqual(store.photos[0].recipe.grade.exposure,applied.grade.exposure,"Unconfirmed edits must not survive stop")
        let restored=WorkshopStore(rootURL:root)
        XCTAssertEqual(restored.photos[0].recipe,store.photos[0].recipe)
    }
    func testBandedLinearRGBMatchesWholeFrameAcrossEveryRow() throws {
        let width = 19, height = 513
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let context = CIContext(options: [.cacheIntermediates: false])
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let gradient = try XCTUnwrap(CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 17, y: 513),
            "inputColor0": CIColor.red, "inputColor1": CIColor.blue
        ])?.outputImage).cropped(to: bounds)
        var reference = [Float](repeating: 0, count: width * height * 4)
        context.render(gradient, toBitmap: &reference, rowBytes: width * 16, bounds: bounds, format: .RGBAf, colorSpace: space)
        var result = [Float](repeating: 0, count: width * height * 3)
        try FilmEngine.renderLinearRGBBands(gradient, context: context, width: width, height: height, space: space, into: &result)
        let maxError = result.indices.reduce(Float.zero) { largest, i in
            max(largest, abs(result[i] - reference[(i / 3) * 4 + i % 3]))
        }
        XCTAssertLessThan(maxError, 0.0001)
    }

    @MainActor func testOneUndoPerDragBeforeAndAfterConfirmation() async {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)
        let record = PhotoRecord(name: "history", format: "PNG")
        store.photos = [record]
        let model = EditorModel(record: record, store: store)
        model.beginTool()
        model.change { $0.fog = 1.5 }
        model.editingGesture(true)
        for i in 1...30 { model.change { $0.leaks = Double(i) / 10 } }
        model.editingGesture(false)
        model.undo()
        XCTAssertEqual(model.recipe.fog, 1.5)
        XCTAssertEqual(model.recipe.leaks, record.recipe.leaks)
        model.redo()
        await model.confirmTool()
        XCTAssertEqual(model.history.undoStack.count, 2)
        model.undo()
        XCTAssertEqual(model.recipe.fog, 1.5)
        XCTAssertEqual(model.recipe.leaks, record.recipe.leaks)
        model.undo()
        XCTAssertEqual(model.recipe, record.recipe)
    }

    // Optional real-device regression inputs copied to the test host's temp
    // directory. Filenames are test aliases; source photographs stay local.
    @MainActor private func verifyCameraFileExport(_ name: String, border: Bool = false, graded: Bool = false,
                                                   formats: [ExportFileFormat] = [.jpeg]) async throws {
        let file = URL.temporaryDirectory.appendingPathComponent("ExportAcceptanceInputs").appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path) else { throw XCTSkip("缺少外部真机验收原件") }
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WorkshopStore(rootURL: root)
        var record = PhotoRecord(name: name, format: file.pathExtension)
        record.recipe.border = border
        if graded { record.recipe.grade.exposure = 0.6; record.recipe.grade.vignette = 25 }
        record.originalFile = try CaptureIngest.writeOriginal(Data(contentsOf: file, options: .mappedIfSafe),
                                                              root: root, ext: file.pathExtension)
        store.photos = [record]
        let model = EditorModel(record: record, store: store)
        defer { model.stop() }
        await model.load()
        XCTAssertNotNil(model.original, "进入编辑页应生成原片对照预览")
        for _ in 0..<600 where model.busy { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(model.error)
        let recipes = ExportRecipeStore()
        let previousDefault = recipes.defaultRecipe.id
        defer { recipes.setDefault(previousDefault) }
        for format in formats {
            let preset = try XCTUnwrap(recipes.recipes.first { $0.isBuiltin && $0.format == format })
            recipes.setDefault(preset.id)
            await model.export()
            try checkCameraExport(model, name: name, border: border, preset: preset)
        }
    }

    @MainActor private func checkCameraExport(_ model: EditorModel, name: String, border: Bool,
                                              preset: ExportRecipe) throws {
        let output = try XCTUnwrap(model.exportURL, model.error ?? model.status)
        defer { try? FileManager.default.removeItem(at: output) }
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        let expectedType = try XCTUnwrap(UTType(filenameExtension: preset.format.rawValue))
        XCTAssertEqual(CGImageSourceGetType(src) as String?, expectedType.identifier)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        XCTAssertEqual(image.bitsPerComponent, preset.bitsPerComponent)
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any])
        let profile = try XCTUnwrap(properties[kCGImagePropertyProfileName as String] as? String)
        XCTAssertNotNil(image.colorSpace?.copyICCData())
        let profileName = profile.lowercased()
        switch preset.colorSpace {
        case .sRGB: XCTAssertTrue(profileName.contains("srgb"), profile)
        case .displayP3: XCTAssertTrue(profileName.contains("p3"), profile)
        case .proPhotoRGB: XCTAssertTrue(profileName.contains("romm") || profileName.contains("prophoto"), profile)
        }
        XCTAssertEqual(CGImageSourceGetStatusAtIndex(src, 0), .statusComplete)
        let decoded = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 192
        ] as CFDictionary))
        let histogram = RGBHistogram.measure(decoded)
        XCTAssertGreaterThan(histogram.luminance.filter { $0 > 0 }.count, 2, "输出应包含可解码的影像明暗细节")
        if border {
            XCTAssertGreaterThan(image.width, try XCTUnwrap(model.metadata.orientedWidth))
            XCTAssertGreaterThan(image.height, try XCTUnwrap(model.metadata.orientedHeight))
        } else {
            XCTAssertEqual(image.width, model.metadata.orientedWidth)
            XCTAssertEqual(image.height, model.metadata.orientedHeight)
        }
        print("FULL_EXPORT", name, image.width, image.height, image.bitsPerComponent, profile, model.status)
    }
    @MainActor func testFullCamera12JPEG() async throws { try await verifyCameraFileExport("12.jpg") }
    @MainActor func testFullCamera12Border() async throws { try await verifyCameraFileExport("12.jpg", border: true) }
    @MainActor func testFullCamera48HEIF() async throws { try await verifyCameraFileExport("48.heic") }
    @MainActor func testFullCamera48ProRAW() async throws { try await verifyCameraFileExport("48.dng") }

    @MainActor func testFullCamera48BorderAndGrade() async throws {
        try await verifyCameraFileExport("48.heic", border: true, graded: true)
    }

    @MainActor func testConsecutive48ProRAWExportsWithBorderAndGrade() async throws {
        try await verifyCameraFileExport("48.dng", border: true, graded: true, formats: [.jpeg, .tiff])
    }

    func testV01RecipeLoadsAndGradeDoesNotEnterPhysicalWire() throws {
        var original=EditRecipe();original.print.scanFilm=true;original.dateEnabled=true
        var json=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(original)) as? [String:Any])
        for key in ["grade","filmFormatMM","preflash","glare"] { json[key]=nil }
        let loaded=try JSONDecoder().decode(EditRecipe.self,from:JSONSerialization.data(withJSONObject:json))
        original.filmFormatMM=35
        XCTAssertEqual(loaded,original)
        var edited=loaded; edited.grade.temperature=50
        XCTAssertEqual(try JSONSerialization.data(withJSONObject:edited.wire(),options:.sortedKeys),try JSONSerialization.data(withJSONObject:loaded.wire(),options:.sortedKeys))
    }
    func testMetadataUsesSourceAndRGBHistogramCountsActualChannels() throws {
        let data=try WorkshopTests().fixtureData()
        let metadata=SourcePhotoMetadata.read(data)
        XCTAssertEqual(metadata.dimensionsDescription,"96 × 64")
        XCTAssertNil(metadata.camera);XCTAssertNil(metadata.captureDate);XCTAssertNil(metadata.exposure)
        let src=try XCTUnwrap(CGImageSourceCreateWithData(data as CFData,nil))
        let cg=try XCTUnwrap(CGImageSourceCreateImageAtIndex(src,0,nil))
        let histogram=RGBHistogram.measure(cg)
        XCTAssertGreaterThan(histogram.sampleCount,0)
        XCTAssertEqual(histogram.red.reduce(0,+),Double(histogram.sampleCount))
        XCTAssertEqual(histogram.green.reduce(0,+),Double(histogram.sampleCount))
        XCTAssertNotEqual(histogram.red,histogram.blue)
    }
    func testGradePhysicalCacheAndFullResolutionBothUseSameAdjustments() async throws {
        let data=try WorkshopTests().fixtureData(),id=UUID(),engine=FilmEngine()
        var recipe=EditRecipe(); recipe.grain=0; recipe.glare=0
        let neutral=try await engine.render(data:data,sourceID:id,recipe:recipe)
        recipe.grade.exposure=0.65;recipe.grade.temperature=25
        let grade=try await engine.render(data:data,sourceID:id,recipe:recipe)
        XCTAssertTrue(grade.negativeReused)
        XCTAssertNotEqual(neutral.image.dataProvider?.data,grade.image.dataProvider?.data)
        // Same source size in live and full; no grain randomness. A strong pixel
        // equality here detects a preview-only post-processing implementation.
        let full=try await engine.render(data:data,sourceID:id,recipe:recipe,maxEdge:0)
        XCTAssertEqual(grade.image.width,full.image.width)
        XCTAssertEqual(grade.image.dataProvider?.data,full.image.dataProvider?.data)
        recipe.preflash=0.1;recipe.glare=0.5;recipe.filmFormatMM=56
        let physical=try await engine.render(data:data,sourceID:id,recipe:recipe,maxEdge:0)
        XCTAssertFalse(physical.negativeReused)
        XCTAssertNotEqual(physical.image.dataProvider?.data,full.image.dataProvider?.data)
        await engine.close()
    }

    func testPreviewSize2560InFilmEngineAndPersistence() async throws {
        XCTAssertEqual(EditRecipe().wire(previewLongEdge: 2560)["preview_long_edge"] as? Int, 2560)
        XCTAssertEqual(EditRecipe().wire(previewLongEdge: 200)["preview_long_edge"] as? Int, 800)

        let suiteName = "FilmWorkshop.PreviewTest.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        XCTAssertEqual(EditorModel.configuredPreviewLongEdge(defaults: defaults), 1600)
        defaults.set(2560, forKey: "PreviewLongEdge")
        XCTAssertEqual(EditorModel.configuredPreviewLongEdge(defaults: defaults), 2560)
        defaults.set(999, forKey: "PreviewLongEdge")
        XCTAssertEqual(EditorModel.configuredPreviewLongEdge(defaults: defaults), 1600)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 3000, height: 2000, bitsPerComponent: 8, bytesPerRow: 3000 * 4,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw XCTSkip("CGContext unavailable")
        }
        ctx.setFillColor(CGColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 3000, height: 2000))
        let cg = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dst = try XCTUnwrap(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dst, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dst))

        let engine = FilmEngine()
        var recipe = EditRecipe(); recipe.grain = 0; recipe.glare = 0; recipe.border = false
        let id = UUID()
        let r1600 = try await engine.render(data: out as Data, sourceID: id, recipe: recipe, maxEdge: 1600)
        XCTAssertEqual(max(r1600.image.width, r1600.image.height), 1600)
        let r2560 = try await engine.render(data: out as Data, sourceID: id, recipe: recipe, maxEdge: 2560)
        XCTAssertEqual(max(r2560.image.width, r2560.image.height), 2560)
        await engine.close()
    }

    func testExportPropertiesInheritEXIFAndNormalizeOrientation() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: 120, height: 80, bitsPerComponent: 8, bytesPerRow: 120 * 4,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw XCTSkip("CGContext unavailable")
        }
        ctx.setFillColor(CGColor(red: 0.7, green: 0.4, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        let cg = try XCTUnwrap(ctx.makeImage())
        let srcData = NSMutableData()
        let srcDest = try XCTUnwrap(CGImageDestinationCreateWithData(srcData, "public.jpeg" as CFString, 1, nil))
        let srcProps: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone 16 Pro",
                kCGImagePropertyTIFFOrientation: 6,
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifISOSpeedRatings: [400],
                kCGImagePropertyExifExposureTime: 0.01,
                kCGImagePropertyExifFocalLenIn35mmFilm: 24,
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 31.2304,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.4737,
                kCGImagePropertyGPSLongitudeRef: "E",
            ],
        ]
        CGImageDestinationAddImage(srcDest, cg, srcProps as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(srcDest))

        let withMeta = EditorModel.exportProperties(
            from: srcData as Data,
            exportRecipe: ExportRecipe(name: "WithMeta", format: .jpeg, colorSpace: .displayP3, includeMetadata: true, privacy: .all),
            pixelWidth: 3000,
            pixelHeight: 2000)
        XCTAssertEqual(withMeta[kCGImagePropertyOrientation] as? Int, 1)
        let exif = try XCTUnwrap(withMeta[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], [400])
        XCTAssertEqual(exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Int, 24)
        XCTAssertEqual(exif[kCGImagePropertyExifPixelXDimension] as? Int, 3000)
        let tiff = try XCTUnwrap(withMeta[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        XCTAssertEqual(tiff[kCGImagePropertyTIFFModel] as? String, "iPhone 16 Pro")
        XCTAssertEqual(tiff[kCGImagePropertyTIFFOrientation] as? Int, 1)
        let gps = try XCTUnwrap(withMeta[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        XCTAssertEqual(try XCTUnwrap(gps[kCGImagePropertyGPSLatitude] as? Double), 31.2304, accuracy: 1e-4)

        let stripped = EditorModel.exportProperties(
            from: srcData as Data,
            exportRecipe: ExportRecipe(name: "NoMeta", format: .jpeg, colorSpace: .sRGB, includeMetadata: false),
            pixelWidth: 3000,
            pixelHeight: 2000)
        XCTAssertEqual(stripped[kCGImagePropertyOrientation] as? Int, 1)
        XCTAssertNil(stripped[kCGImagePropertyExifDictionary])
        XCTAssertNil(stripped[kCGImagePropertyGPSDictionary])
    }
}

import XCTest
import ImageIO
import UIKit
import UniformTypeIdentifiers
@testable import FilmWorkshop

/// Pure geometry for the film-gate adaptation (audit finding C-04). The
/// engine requires the frame's long/short ratio to be within ±5 % of the
/// gate's; these tests pin the product-side crop behaviour for the shapes
/// the audit found failing (4:3 into 135 / 120_6x9, both orientations) and
/// the shapes already conformant (3:2).
final class FilmGateTests: XCTestCase {
    func testGateTableMatchesEngineFormatList() {
        // The engine's kFormatNames list (overscan.cpp) is the authority.
        XCTAssertEqual(Set(FilmGate.aspectRatios.keys),
                       ["135", "135_half", "120_645", "120_6x6", "120_6x7", "120_6x8",
                        "120_6x9", "135_xpan", "120_6x12", "120_6x17"])
        XCTAssertEqual(FilmGate.aspectRatio(for: "135")!, 36.25 / 24.3, accuracy: 1e-9)
        XCTAssertEqual(FilmGate.aspectRatio(for: "120_6x9")!, 1.5, accuracy: 1e-9)
        XCTAssertNil(FilmGate.aspectRatio(for: "unknown_format"))
    }

    func testThreeTwoFramesFitBothGatesWithoutCropping() throws {
        for gate in [FilmGate.aspectRatio(for: "135")!, FilmGate.aspectRatio(for: "120_6x9")!] {
            XCTAssertNil(FilmGate.cropRect(width: 160, height: 107, gateRatio: gate, offset: 0.5),
                         "3:2 landscape already conforms")
            XCTAssertNil(FilmGate.cropRect(width: 107, height: 160, gateRatio: gate, offset: 0.5),
                         "3:2 portrait already conforms")
            XCTAssertTrue(FilmGate.fits(frameRatio: 1.5, gateRatio: gate))
        }
    }

    func testFourThreePortraitCropsWidthFor135And6x9() throws {
        // floor(160/gate): 135 → 107, 6x9 → 106; centred x = round((120-w)/2) = 7.
        let expectations: [(name: String, width: Int)] = [("135", 107), ("120_6x9", 106)]
        for (name, expectedWidth) in expectations {
            let gate = try XCTUnwrap(FilmGate.aspectRatio(for: name))
            let rect = try XCTUnwrap(FilmGate.cropRect(width: 120, height: 160, gateRatio: gate, offset: 0.5))
            XCTAssertEqual(rect.width, expectedWidth, name)
            XCTAssertEqual(rect.height, 160, name)
            XCTAssertEqual(rect.x, 7, name)
            XCTAssertEqual(rect.y, 0, name)
            XCTAssertTrue(FilmGate.fits(frameRatio: Double(rect.height) / Double(rect.width), gateRatio: gate), name)
        }
    }

    func testFourThreeLandscapeCropsHeightFor135And6x9() throws {
        let expectations: [(name: String, height: Int)] = [("135", 107), ("120_6x9", 106)]
        for (name, expectedHeight) in expectations {
            let gate = try XCTUnwrap(FilmGate.aspectRatio(for: name))
            let rect = try XCTUnwrap(FilmGate.cropRect(width: 160, height: 120, gateRatio: gate, offset: 0.5))
            XCTAssertEqual(rect.width, 160, name)
            XCTAssertEqual(rect.height, expectedHeight, name)
            XCTAssertEqual(rect.x, 0, name)
            XCTAssertEqual(rect.y, 7, name)
            XCTAssertTrue(FilmGate.fits(frameRatio: Double(rect.width) / Double(rect.height), gateRatio: gate), name)
        }
    }

    func testCropOffsetPositionsWindowAlongTrimmedAxis() throws {
        let gate = try XCTUnwrap(FilmGate.aspectRatio(for: "120_6x9")!)
        let top = try XCTUnwrap(FilmGate.cropRect(width: 160, height: 120, gateRatio: gate, offset: 0))
        XCTAssertEqual(top.y, 0, "offset 0 keeps the leading edge")
        let bottom = try XCTUnwrap(FilmGate.cropRect(width: 160, height: 120, gateRatio: gate, offset: 1))
        XCTAssertEqual(bottom.y, 120 - 106, "offset 1 keeps the trailing edge")
        let portraitLeading = try XCTUnwrap(FilmGate.cropRect(width: 120, height: 160, gateRatio: gate, offset: 0))
        XCTAssertEqual(portraitLeading.x, 0)
        let portraitTrailing = try XCTUnwrap(FilmGate.cropRect(width: 120, height: 160, gateRatio: gate, offset: 1))
        XCTAssertEqual(portraitTrailing.x, 120 - 106)
        // Out-of-range offsets clamp.
        XCTAssertEqual(try XCTUnwrap(FilmGate.cropRect(width: 160, height: 120, gateRatio: gate, offset: 9)).y, 14)
    }

    func testSquareAndPortraitGatesTrimCorrectly() throws {
        // 120_6x6 gate is 1:1: a 4:3 landscape frame trims its long side.
        let square = try XCTUnwrap(FilmGate.cropRect(width: 160, height: 120, gateRatio: 1.0, offset: 0.5))
        XCTAssertEqual(square.width, 120)
        XCTAssertEqual(square.height, 120)
        // 135_half is portrait 3:4 (18×24): long/short = 4/3, so a 4:3
        // frame fits as-is and a square frame is trimmed.
        let half = FilmGate.aspectRatio(for: "135_half")!
        XCTAssertEqual(half, 4.0 / 3.0, accuracy: 1e-9)
        XCTAssertNil(FilmGate.cropRect(width: 160, height: 120, gateRatio: half, offset: 0.5),
                     "4:3 frame fits the 3:4 portrait gate (long/short 4:3)")
        let halfCrop = try XCTUnwrap(FilmGate.cropRect(width: 160, height: 160, gateRatio: half, offset: 0.5))
        XCTAssertEqual(halfCrop.width, 160)
        XCTAssertEqual(halfCrop.height, 120)
    }

    func testDegenerateInputsNeverCrop() {
        XCTAssertNil(FilmGate.cropRect(width: 0, height: 100, gateRatio: 1.5, offset: 0.5))
        XCTAssertNil(FilmGate.cropRect(width: 100, height: 0, gateRatio: 1.5, offset: 0.5))
        XCTAssertNil(FilmGate.cropRect(width: 1, height: 1, gateRatio: 3.0, offset: 0.5),
                     "a 1×1 frame cannot trim further without vanishing")
    }

    func testRecipeRoundTripsCropOffsetAndLegacyDefaults() throws {
        var recipe = EditRecipe()
        XCTAssertEqual(recipe.borderCropOffset, 0.5)
        recipe.borderCropOffset = 0.25
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe))
        XCTAssertEqual(decoded.borderCropOffset, 0.25)
        // A v0.1 sidecar without the field keeps the centred default.
        let legacy = try JSONDecoder().decode(EditRecipe.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.borderCropOffset, 0.5)
    }

    private func solidPNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw XCTSkip("CGContext unavailable")
        }
        ctx.setFillColor(CGColor(red: 0.45, green: 0.38, blue: 0.32, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.85, green: 0.25, blue: 0.15, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width / 3, height: height / 3))
        let cg = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dst = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dst, cg, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        return out as Data
    }

    func testToggleBorderOnSameSession4x3Photo() async throws {
        let engine = FilmEngine()
        let id = UUID()
        let landscape = try solidPNG(width: 400, height: 300)
        var recipe = EditRecipe()
        recipe.grain = 0; recipe.glare = 0; recipe.border = false

        let initial = try await engine.render(data: landscape, sourceID: id, recipe: recipe, maxEdge: 1600)
        XCTAssertEqual(initial.image.width, 400)
        XCTAssertEqual(initial.image.height, 300)

        recipe.border = true; recipe.borderFormat = "135"
        let with135 = try await engine.render(data: landscape, sourceID: id, recipe: recipe, maxEdge: 1600)
        XCTAssertGreaterThan(with135.image.width, 0)
        XCTAssertGreaterThan(with135.image.height, 0)

        recipe.border = false
        let restored = try await engine.render(data: landscape, sourceID: id, recipe: recipe, maxEdge: 1600)
        XCTAssertEqual(restored.image.width, 400)
        XCTAssertEqual(restored.image.height, 300)

        let portrait = try solidPNG(width: 300, height: 400)
        let pid = UUID()
        let pInitial = try await engine.render(data: portrait, sourceID: pid, recipe: recipe, maxEdge: 1600)
        XCTAssertEqual(pInitial.image.width, 300)
        XCTAssertEqual(pInitial.image.height, 400)
        recipe.border = true; recipe.borderFormat = "135"
        let p135 = try await engine.render(data: portrait, sourceID: pid, recipe: recipe, maxEdge: 1600)
        XCTAssertGreaterThan(p135.image.height, p135.image.width)
        recipe.border = false
        let pRestored = try await engine.render(data: portrait, sourceID: pid, recipe: recipe, maxEdge: 1600)
        XCTAssertEqual(pRestored.image.width, 300)
        XCTAssertEqual(pRestored.image.height, 400)

        await engine.close()
    }

    func testSwitchBorderFormatInSameSession() async throws {
        let engine = FilmEngine()
        let id = UUID()
        let data = try solidPNG(width: 400, height: 300)
        var recipe = EditRecipe()
        recipe.grain = 0; recipe.glare = 0; recipe.border = true

        var sizes: [String: (Int, Int)] = [:]
        for format in ["135", "120_6x9", "120_6x6", "120_645", "135"] {
            recipe.borderFormat = format
            let rendered = try await engine.render(data: data, sourceID: id, recipe: recipe, maxEdge: 1600)
            sizes[format] = (rendered.image.width, rendered.image.height)
            XCTAssertGreaterThan(rendered.image.width, 0)
            XCTAssertGreaterThan(rendered.image.height, 0)
        }
        // Changing crop offset on the same 4:3 source & format must also invalidate cached render cleanly.
        recipe.borderFormat = "120_6x6"
        recipe.borderCropOffset = 0.0
        let edgeLeft = try await engine.render(data: data, sourceID: id, recipe: recipe, maxEdge: 1600)
        recipe.borderCropOffset = 1.0
        let edgeRight = try await engine.render(data: data, sourceID: id, recipe: recipe, maxEdge: 1600)
        XCTAssertFalse(edgeRight.negativeReused)
        XCTAssertNotEqual(edgeLeft.image.dataProvider?.data, edgeRight.image.dataProvider?.data)
        let ratio135 = Double(sizes["135"]!.0) / Double(sizes["135"]!.1)
        let ratio6x6 = Double(sizes["120_6x6"]!.0) / Double(sizes["120_6x6"]!.1)
        XCTAssertNotEqual(ratio135, ratio6x6, accuracy: 0.1)
        await engine.close()
    }

    func testBorderCropLandscapeAndPortrait() async throws {
        let engine = FilmEngine()
        var recipe = EditRecipe()
        recipe.grain = 0; recipe.glare = 0; recipe.border = true
        for format in ["135", "120_6x9"] {
            recipe.borderFormat = format
            let lFrame = try await engine.render(data: try solidPNG(width: 400, height: 300),
                                                 sourceID: UUID(), recipe: recipe, maxEdge: 1600)
            XCTAssertGreaterThan(lFrame.image.width, lFrame.image.height, "landscape \(format)")
            let pFrame = try await engine.render(data: try solidPNG(width: 300, height: 400),
                                                 sourceID: UUID(), recipe: recipe, maxEdge: 1600)
            XCTAssertGreaterThan(pFrame.image.height, pFrame.image.width, "portrait \(format)")
        }
        await engine.close()
    }

    func testBorderPreviewExportConsistency() async throws {
        let engine = FilmEngine()
        let id = UUID()
        let data = try solidPNG(width: 1800, height: 1350)
        var recipe = EditRecipe()
        recipe.grain = 0; recipe.glare = 0; recipe.border = true; recipe.borderFormat = "135"

        let preview = try await engine.render(data: data, sourceID: id, recipe: recipe, maxEdge: 1600)
        let full = try await engine.render(data: data, sourceID: id, recipe: recipe, maxEdge: 0)
        XCTAssertGreaterThan(full.image.width, preview.image.width)
        XCTAssertGreaterThan(full.image.height, preview.image.height)
        let previewRatio = Double(preview.image.width) / Double(preview.image.height)
        let fullRatio = Double(full.image.width) / Double(full.image.height)
        XCTAssertEqual(previewRatio, fullRatio, accuracy: 0.01)
        await engine.close()
    }
}

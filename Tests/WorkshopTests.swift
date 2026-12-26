import XCTest
import UIKit
import ImageIO
import UniformTypeIdentifiers
@testable import FilmWorkshop

final class WorkshopTests: XCTestCase {
    func catalog() throws -> FilmCatalog { try FilmCatalog.load() }
    func testCatalogResourcesAndLicenses() throws {
        let c=try catalog()
        XCTAssertEqual(c.films.count,25);XCTAssertEqual(c.papers.count,9)
        XCTAssertEqual(Set(c.stocks.map(\.id)).count,34)
        for stock in c.stocks {
            let url=try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("WorkshopResources/engine/\(stock.resource)"))
            XCTAssertTrue(FileManager.default.fileExists(atPath:url.path),stock.id)
            XCTAssertNoThrow(try JSONSerialization.jsonObject(with:Data(contentsOf:url)))
        }
        for file in ["SpektraLab-GPL-3.0.txt","Profiles-CC-BY-SA-4.0.txt","metal-cpp-Apache-2.0.txt","ProductProfiles-NOTICE.md"] {
            let url=try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("WorkshopResources/Licenses/\(file)"))
            XCTAssertGreaterThan(try Data(contentsOf:url).count,1000)
        }
    }
    func testNegativePositiveNegativeAutoMatching() throws {
        let c=try catalog(); var r=EditRecipe()
        for id in ["kodak_portra_400","fujifilm_provia_100f","kodak_portra_400"] {
            let f=try XCTUnwrap(c.stock(id));r.selectFilm(f,catalog:c)
            XCTAssertEqual(r.print.scanFilm,f.isPositive)
            XCTAssertEqual(r.print.paperID,c.recommendation(for:f).paperID)
        }
    }
    func testPositiveBWPositive() throws {
        let c=try catalog();var r=EditRecipe()
        r.selectFilm(try XCTUnwrap(c.stock("fujifilm_provia_100f")),catalog:c);XCTAssertTrue(r.print.scanFilm)
        r.selectFilm(try XCTUnwrap(c.stock("ilford_hp5_plus_400")),catalog:c);XCTAssertFalse(r.print.scanFilm);XCTAssertEqual(r.print.paperID,"ilford_multigrade_iv_rc")
        r.selectFilm(try XCTUnwrap(c.stock("fujifilm_provia_100f")),catalog:c);XCTAssertTrue(r.print.scanFilm)
    }
    func testManualPrintSurvivesFilmSwitchAndRoundTrip() throws {
        let c=try catalog();var r=EditRecipe()
        r.autoMatch=false;r.print.scanFilm=true
        let saved=r.print
        r.selectFilm(try XCTUnwrap(c.stock("kodak_portra_400")),catalog:c);XCTAssertEqual(r.print,saved)
        r.selectPaper("kodak_2383");XCTAssertFalse(r.autoMatch)
        let manual=r.print
        r.selectFilm(try XCTUnwrap(c.stock("fujifilm_velvia_100")),catalog:c);XCTAssertEqual(r.print,manual)
        let encoded=try JSONEncoder().encode(r)
        XCTAssertEqual(try JSONDecoder().decode(EditRecipe.self,from:encoded),r)
    }
    func testUndoRedoRestoresFilmAndPrintAndInvalidatesRevision() throws {
        let c=try catalog();var h=RecipeHistory();let initial=h.current
        var r=initial;r.selectFilm(try XCTUnwrap(c.stock("fujifilm_provia_100f")),catalog:c);h.update(r)
        let stamp=h.revision;h.undo();XCTAssertEqual(h.current,initial);XCTAssertGreaterThan(h.revision,stamp)
        h.redo();XCTAssertEqual(h.current,r)
        var manual=r;manual.selectPaper("kodak_2383");h.update(manual);h.undo();XCTAssertEqual(h.current,r);h.redo();XCTAssertEqual(h.current,manual)
    }
    func testCineAndBWRecommendation() throws {
        let c=try catalog()
        XCTAssertEqual(c.recommendation(for:try XCTUnwrap(c.stock("kodak_vision3_500t"))).paperID,"kodak_2383")
        for f in c.films where f.kind=="bw" { XCTAssertEqual(c.recommendation(for:f).paperID,"ilford_multigrade_iv_rc") }
    }
    // Real Metal smoke: synthetic input, original C ABI and bundled kernels.
    // This proves a port executes, not numerical parity with the Python oracle.
    func testRealEngineRenderReprintInvalidationAndExportResolution() async throws {
        let data=try fixtureData();let engine=FilmEngine();let id=UUID();var r=EditRecipe();r.grain=0
        let first=try await engine.render(data:data,sourceID:id,recipe:r)
        XCTAssertEqual(first.image.width,96);XCTAssertEqual(first.image.height,64)
        let a=try XCTUnwrap(first.image.dataProvider?.data) as Data
        XCTAssertGreaterThan(Set(a).count,16)
        r.print.exposure=1.8
        let reprint=try await engine.render(data:data,sourceID:id,recipe:r)
        XCTAssertTrue(reprint.negativeReused)
        XCTAssertNotEqual(a,try XCTUnwrap(reprint.image.dataProvider?.data) as Data)
        r.exposure=1
        let shoot=try await engine.render(data:data,sourceID:id,recipe:r)
        XCTAssertFalse(shoot.negativeReused)
        r.border=true;r.dateEnabled=true
        let edge=try await engine.render(data:data,sourceID:id,recipe:r)
        XCTAssertNotEqual(edge.image.height,64)
        r.border=false;r.dateEnabled=false
        let full=try await engine.render(data:data,sourceID:id,recipe:r,maxEdge:0)
        XCTAssertEqual(full.image.width,96);XCTAssertEqual(full.image.height,64)
        await engine.close()
    }
    func testEveryFilmProfileCanRenderWithRecommendedPrint() async throws {
        let c=try catalog(),data=try fixtureData();let engine=FilmEngine();let id=UUID()
        for film in c.films {
            var r=EditRecipe();r.selectFilm(film,catalog:c);r.grain=0
            let out=try await engine.render(data:data,sourceID:id,recipe:r)
            XCTAssertGreaterThan(out.image.width,0,film.id)
        }
        await engine.close()
    }
    func testEveryPrintConfigurationCanRender() async throws {
        let c=try catalog(),data=try fixtureData();let engine=FilmEngine();let id=UUID()
        for paper in c.papers {
            var r=EditRecipe();r.grain=0
            r.selectPaper(paper.id,catalog:c)
            let out=try await engine.render(data:data,sourceID:id,recipe:r)
            XCTAssertGreaterThan(out.image.height,0,paper.id)
        }
        await engine.close()
    }
    func testSupportedDecoderInputsAndOrientation() async throws {
        let source=try XCTUnwrap(CGImageSourceCreateWithData(fixtureData() as CFData,nil))
        let cg=try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        let engine=FilmEngine();var r=EditRecipe();r.grain=0
        for type in [UTType.jpeg, .png, .heic, .tiff] {
            let data=NSMutableData()
            let dst=try XCTUnwrap(CGImageDestinationCreateWithData(data,type.identifier as CFString,1,nil))
            CGImageDestinationAddImage(dst,cg,nil);XCTAssertTrue(CGImageDestinationFinalize(dst))
            let out=try await engine.render(data:data as Data,sourceID:UUID(),recipe:r)
            XCTAssertEqual(out.image.width,96,type.identifier)
            XCTAssertEqual(out.image.height,64,type.identifier)
        }
        let rotated=NSMutableData()
        let dst=try XCTUnwrap(CGImageDestinationCreateWithData(rotated,UTType.tiff.identifier as CFString,1,nil))
        CGImageDestinationAddImage(dst,cg,[kCGImagePropertyOrientation:6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        let out=try await engine.render(data:rotated as Data,sourceID:UUID(),recipe:r)
        XCTAssertEqual(out.image.width,64);XCTAssertEqual(out.image.height,96)
        await engine.close()
    }
    func testProductNeutralPackAndLegacyRecipeDecoding() throws {
        let c=try catalog()
        let film=try XCTUnwrap(c.stock("kodak_tri_x_400"))
        let config=c.recommendation(for:film)
        XCTAssertEqual(config.neutralM,0);XCTAssertEqual(config.neutralY,68)
        let old=Data(#"{"paperID":"kodak_2383","scanFilm":true,"exposure":1,"magenta":0,"yellow":0}"#.utf8)
        let decoded=try JSONDecoder().decode(PrintConfiguration.self,from:old)
        XCTAssertTrue(decoded.scanFilm);XCTAssertEqual(decoded.paperID,"kodak_2383")
        XCTAssertEqual(decoded.neutralM,65)
    }
    func fixtureData() throws -> Data {
        var pixels=[UInt8](repeating:255,count:96*64*4)
        for y in 0..<64 { for x in 0..<96 { let i=(y*96+x)*4;pixels[i]=UInt8(x*255/95);pixels[i+1]=UInt8(y*255/63);pixels[i+2]=UInt8((x+y)*255/158) } }
        let provider=try XCTUnwrap(CGDataProvider(data:Data(pixels) as CFData))
        let cg=try XCTUnwrap(CGImage(width:96,height:64,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:96*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let data=NSMutableData();let dest=try XCTUnwrap(CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil));CGImageDestinationAddImage(dest,cg,nil);XCTAssertTrue(CGImageDestinationFinalize(dest));return data as Data
    }
}

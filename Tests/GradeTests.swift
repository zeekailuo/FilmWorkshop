import CoreGraphics
import Foundation
import XCTest
@testable import FilmWorkshop

final class GradeTests: XCTestCase {
    private func card(width: Int = 3, height: Int = 1, rgb: [Double] = [0.2, 0.4, 0.8]) throws -> CGImage {
        let pixel = rgb.map { UInt16(($0 * 65535).rounded()) } + [UInt16.max]
        let pixels = Array(repeating: pixel, count: width * height).flatMap { $0 }
        let data = pixels.withUnsafeBytes { Data($0) }
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64,
            bytesPerRow: width * 8, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: [.byteOrder16Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)],
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func pixel(_ image: CGImage, x: Int = 0, y: Int = 0) throws -> [Double] {
        let data = try XCTUnwrap(image.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        return (0..<3).map { channel in
            let offset = y * image.bytesPerRow + x * 8 + channel * 2
            return Double(UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8) / 65535
        }
    }

    func testNeutralAndBypassKeepOriginalObjectAndBytes() throws {
        let renderer = try GradeRenderer(), source = try card()
        let neutral = try renderer.apply(to: source, adjustments: .identity)
        XCTAssertTrue(neutral === source)
        var grade = GradeAdjustments(); grade.exposure = 2; grade.enabled = false
        let bypass = try renderer.apply(to: source, adjustments: grade)
        XCTAssertTrue(bypass === source)
    }

    func testMetalExposureAndSRGBContrastPivot() throws {
        let renderer = try GradeRenderer(), source = try card(rgb: [0.5, 0.5, 0.5])
        var grade = GradeAdjustments(); grade.exposure = 1
        let exposed = try pixel(renderer.apply(to: source, adjustments: grade))
        XCTAssertEqual(exposed[0], pow(0.5, 2.2) * 2 > 0 ? pow(pow(0.5, 2.2) * 2, 1 / 2.2) : 0, accuracy: 0.0001)
        grade = .identity; grade.contrast = 50
        let contrast = try pixel(renderer.apply(to: source, adjustments: grade))
        XCTAssertEqual(contrast[0], (0.5 - 0.4614) * 1.6 + 0.4614, accuracy: 0.0001)
        XCTAssertEqual(grade.uniforms.midGrey, 0.4614, accuracy: 0.00001)
        XCTAssertEqual(MemoryLayout<GradeUniforms>.stride, 208)
        XCTAssertEqual(MemoryLayout<GradeUniforms>.offset(of: \GradeUniforms.midGrey), 196)
    }

    func testMetalPerChannelCurveAndColorBalanceActuallyChangePixels() throws {
        let renderer = try GradeRenderer(), source = try card()
        var grade = GradeAdjustments()
        grade.curves.blue.points = [.init(x: 0, y: 1), .init(x: 1, y: 0)]
        let curved = try pixel(renderer.apply(to: source, adjustments: grade))
        XCTAssertEqual(curved[0], 0.2, accuracy: 0.0001)
        XCTAssertEqual(curved[1], 0.4, accuracy: 0.0001)
        XCTAssertEqual(curved[2], 0.2, accuracy: 0.0001)
        grade = .identity
        grade.colorBalance.master = .init(hue: 0, saturation: 1, luminance: 0)
        let balanced = try pixel(renderer.apply(to: card(rgb: [0.5, 0.5, 0.5]), adjustments: grade))
        XCTAssertEqual(balanced[0], 0.75, accuracy: 0.0001)
        XCTAssertEqual(balanced[1], 0.375, accuracy: 0.0001)
        XCTAssertEqual(balanced[2], 0.375, accuracy: 0.0001)
    }

    func testMetalVignettePreservesCentreAndDarkensCorners() throws {
        let renderer = try GradeRenderer(), source = try card(width: 21, height: 21, rgb: [0.5, 0.5, 0.5])
        var grade = GradeAdjustments(); grade.vignette = -100
        let result = try renderer.apply(to: source, adjustments: grade)
        XCTAssertEqual(try pixel(result, x: 10, y: 10)[0], 0.5, accuracy: 0.0001)
        XCTAssertLessThan(try pixel(result)[0], 0.2)
        XCTAssertEqual(result.colorSpace?.name, CGColorSpace.sRGB)
        XCTAssertEqual(result.width, source.width)
        XCTAssertEqual(result.height, source.height)
    }

    func testWideAndTallGradesUseFullFrameCoordinatesAcrossTileBoundaries() throws {
        let renderer = try GradeRenderer()
        var grade = GradeAdjustments()
        grade.vignette = -100
        for (w, h) in [(9003, 9), (9, 9003)] {
            let source = try card(width: w, height: h, rgb: [0.5, 0.5, 0.5])
            let result = try renderer.apply(to: source, adjustments: grade)
            func sample(_ position: Int) throws -> Double {
                try pixel(result, x: w > h ? position : w / 2, y: w > h ? h / 2 : position)[0]
            }
            XCTAssertEqual(try sample(4501), 0.5, accuracy: 0.0001)
            XCTAssertLessThan(try sample(8192), try sample(4501))
            XCTAssertEqual(try sample(8192), try sample(8191), accuracy: 0.001)
            XCTAssertEqual(try sample(8192), try sample(9002 - 8192), accuracy: 0.0001)
        }
    }

    func testEveryExposedToneParameterAffectsFinishedPixels() throws {
        let renderer = try GradeRenderer(), source = try card(rgb: [0.2, 0.4, 0.7])
        let reference = try pixel(source)
        let changes: [(WritableKeyPath<GradeAdjustments, Double>, Double)] = [
            (\.brightness, 30), (\.exposure, 1), (\.contrast, 30), (\.highlights, -60),
            (\.shadows, 60), (\.blackPoint, 10), (\.whitePoint, 10),
            (\.temperature, 60), (\.tint, 60), (\.saturation, -60)
        ]
        for (key, value) in changes {
            var grade = GradeAdjustments(); grade[keyPath: key] = value
            let result = try pixel(renderer.apply(to: source, adjustments: grade))
            XCTAssertGreaterThan(zip(reference, result).map { abs($0 - $1) }.max() ?? 0, 0.001, "\(key) must change actual pixels")
        }
    }

    func testCurveKnotsStayOrderedAndDoNotOvershoot() {
        var curve = GradeCurve()
        let first = curve.insert(.init(x: 0.3, y: 0.4))
        curve.insert(.init(x: 0.7, y: 0.6))
        curve.move(first, to: .init(x: 0.9, y: 0.5))
        XCTAssertLessThan(curve.points[first].x, curve.points[first + 1].x)
        var previous = -Double.infinity
        for i in 0...1000 {
            let y = curve.evaluate(Double(i) / 1000)
            XCTAssertTrue((0...1).contains(y))
            XCTAssertGreaterThanOrEqual(y + 1e-10, previous)
            previous = y
        }
        curve.remove(0)
        XCTAssertEqual(curve.points.first?.x, 0)
        XCTAssertEqual(GradeCurveSet().tables().count, 256 * 5)
    }

    func testGradeRoundTripAndOlderMissingValuesDefaultToNeutral() throws {
        var grade = GradeAdjustments(); grade.temperature = 27; grade.exposure = 0.5
        grade.curves.red.insert(.init(x: 0.4, y: 0.6))
        grade.colorBalance.shadows = .init(hue: 220, saturation: 0.2, luminance: -0.1)
        let restored = try JSONDecoder().decode(GradeAdjustments.self, from: JSONEncoder().encode(grade))
        XCTAssertEqual(restored, grade)
        let earlier = try JSONDecoder().decode(GradeAdjustments.self, from: Data("{}".utf8))
        XCTAssertTrue(earlier.isNeutral)
    }
}

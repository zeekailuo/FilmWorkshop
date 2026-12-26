// Local readback verifier for the isolated iPhone acceptance fixture.
// Does not access a phone, user photo library, network or signing material.
// Usage: swift Scripts/verify-device-export.swift <JPEG> <originalPNG> <beforeJSON> <afterJSON>
import Foundation
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

struct ReadbackFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    guard condition() else { throw ReadbackFailure(message) }
}

func fixtureRecipe(_ path: String) throws -> [String: Any] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    guard let records = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
          let fixture = records.first(where: { $0["name"] as? String == "WorkshopTestScene_4.png" }),
          let recipe = fixture["recipe"] as? [String: Any] else {
        throw ReadbackFailure("Missing saved fixture recipe in \(path)")
    }
    return recipe
}

do {
    let paths = Array(CommandLine.arguments.dropFirst())
    try check(paths.count == 4, "Usage: swift Scripts/verify-device-export.swift <new.jpg> <fixture.png> <before.json> <after.json>")
    let before = try fixtureRecipe(paths[2]), after = try fixtureRecipe(paths[3])
    guard let beforeGrade = before["grade"] as? [String: Any],
          let afterGrade = after["grade"] as? [String: Any],
          let curves = beforeGrade["curves"] as? [String: Any],
          let master = curves["master"] as? [String: Any],
          let points = master["points"] as? [[String: Double]] else {
        throw ReadbackFailure("Missing persisted Grade/curve points")
    }
    try check((beforeGrade["brightness"] as? NSNumber)?.doubleValue == 18, "Before state did not contain committed brightness 18")
    try check(NSDictionary(dictionary: beforeGrade).isEqual(to: afterGrade), "Grade changed across restart/read-only tool inspection/export")
    try check(points.contains(where: { abs(($0["x"] ?? -1) - 0.5) < 0.025 && abs(($0["y"] ?? -1) - 0.6) < 0.025 }), "Expected saved non-identity master-curve point near (0.5, 0.6) was absent")
    // These conditions make source-pixel equality the correct export claim.
    try check((after["border"] as? Bool) == false, "Fixture border must remain off")
    try check((after["quarterTurns"] as? NSNumber)?.intValue == 0, "Fixture rotation must remain zero")

    let jpegURL = URL(fileURLWithPath: paths[0]), originalURL = URL(fileURLWithPath: paths[1])
    let data = try Data(contentsOf: jpegURL)
    try check(data.count > 4 && data.prefix(2) == Data([0xff, 0xd8]), "Output is not JPEG bytes")
    guard let jpeg = CGImageSourceCreateWithData(data as CFData, nil),
          let original = CGImageSourceCreateWithURL(originalURL as CFURL, nil),
          let jpegType = CGImageSourceGetType(jpeg),
          let properties = CGImageSourceCopyPropertiesAtIndex(jpeg, 0, nil) as? [String: Any],
          let sourceProperties = CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [String: Any],
          let image = CGImageSourceCreateImageAtIndex(jpeg, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
        throw ReadbackFailure("ImageIO failed to read or fully decode the JPEG/original")
    }
    try check((jpegType as String) == UTType.jpeg.identifier, "ImageIO type is not JPEG")
    try check(CGImageSourceGetCount(jpeg) == 1, "Unexpected JPEG image count")
    try check(CGImageSourceGetStatus(jpeg) == .statusComplete, "ImageIO reports incomplete/corrupt JPEG")
    let width = (sourceProperties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue
    let height = (sourceProperties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue
    try check(image.width == width && image.height == height, "Export dimensions differ from actual fixture-original pixels")
    try check(((properties[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1) == 1, "JPEG must use normal pixel orientation; ImageIO may omit the default orientation tag")
    let profile = properties[kCGImagePropertyProfileName as String] as? String ?? ""
    try check(profile.lowercased().contains("srgb"), "JPEG does not declare expected sRGB profile")
    try check(image.colorSpace?.model == .rgb, "Decoded JPEG is not RGB")
    try check(image.colorSpace?.copyICCData() != nil, "Decoded output has no readable ICC profile")
    print("PASS: process-restart Grade persistence, brightness 18, saved non-identity master curve, fully decoded \(image.width) × \(image.height) JPEG, normal orientation (default tag may be omitted), \(profile), \(data.count) bytes")
} catch {
    fputs("FAIL: \(error)\n", stderr)
    exit(1)
}

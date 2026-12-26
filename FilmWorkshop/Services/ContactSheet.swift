import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import Foundation

/// Geometry in output pixels, with frame 1 at the top left.
struct ContactSheetLayout {
    let columns: Int
    let rows: Int
    let width = 2400
    let height: Int
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    let margin: CGFloat
    let caption: CGFloat

    init(count: Int) {
        columns = max(1, Int(ceil(sqrt(Double(count)))))
        rows = max(1, Int(ceil(Double(count) / Double(columns))))
        cellWidth = CGFloat(width) / (CGFloat(columns) + 0.06)
        cellHeight = cellWidth * 0.82
        margin = cellWidth * 0.03
        caption = cellWidth * 0.085
        height = Int(ceil(CGFloat(rows) * cellHeight + 2 * margin))
    }

    func makeCanvas() throws -> CGContext {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw EngineFailure(message: "无法建立印样画布。")
        }
        context.setFillColor(gray: 0.075, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        return context
    }

    private func origin(at index: Int) -> CGPoint {
        CGPoint(x: margin * 2 + CGFloat(index % columns) * cellWidth,
                y: CGFloat(height) - margin - CGFloat(index / columns + 1) * cellHeight)
    }

    func place(_ image: CGImage, at index: Int, in context: CGContext) {
        let origin = origin(at: index)
        let box = CGRect(x: origin.x, y: origin.y + caption, width: cellWidth - 2 * margin, height: cellHeight - caption - margin)
        let scale = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        context.draw(image, in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
    }

    func labeled(_ base: CGImage, films: [String], includeFilm: Bool) throws -> CGImage {
        let context = try makeCanvas()
        context.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Menlo" as CFString, cellWidth * 0.036, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            kCTFontAttributeName as NSAttributedString.Key: font,
            kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(srgbRed: 0.91, green: 0.78, blue: 0.54, alpha: 1)
        ]
        for (index, film) in films.enumerated() {
            let origin = origin(at: index)
            let number = String(format: "%02d", index + 1)
            let label = includeFilm ? number + "   " + film : number
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: attributes))
            context.textPosition = CGPoint(x: origin.x, y: origin.y + caption * 0.35)
            CTLineDraw(CTLineCreateTruncatedLine(line, cellWidth - 2 * margin, .end, nil) ?? line, context)
        }
        guard let image = context.makeImage() else { throw EngineFailure(message: "无法生成印样图片。") }
        return image
    }

    static func writeJPEG(_ image: CGImage) throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent("胶片接触印样-\(UUID().uuidString).jpg")
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw EngineFailure(message: "无法创建印样文件。")
        }
        CGImageDestinationAddImage(dst, image, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else {
            try? FileManager.default.removeItem(at: url)
            throw EngineFailure(message: "写入印样文件失败。")
        }
        return url
    }
}

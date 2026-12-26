import SwiftUI
import ImageIO
import UniformTypeIdentifiers

enum SignatureCorner: String, CaseIterable {
    case topLeft = "左上", topRight = "右上", bottomLeft = "左下", bottomRight = "右下"
}

struct SignatureStamp: Equatable {
    let image: CGImage
    var corner: SignatureCorner
    var widthFraction: CGFloat
    var opacity: CGFloat

    // Top-left coordinates shared by the on-screen preview and the export pass.
    func rect(in canvas: CGSize) -> CGRect {
        let inset = min(canvas.width, canvas.height) * 0.035
        let scale = min(canvas.width * widthFraction / CGFloat(image.width),
                        (canvas.height - 2 * inset) / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let right = corner == .topRight || corner == .bottomRight
        let bottom = corner == .bottomLeft || corner == .bottomRight
        return CGRect(x: right ? canvas.width - inset - size.width : inset,
                      y: bottom ? canvas.height - inset - size.height : inset,
                      width: size.width, height: size.height)
    }

    func draw(in context: CGContext, canvas: CGSize) {
        var target = rect(in: canvas)
        target.origin.y = canvas.height - target.maxY
        context.saveGState()
        context.setAlpha(opacity)
        context.draw(image, in: target)
        context.restoreGState()
    }

    static func importPNG(from url: URL, to file: URL) throws -> CGImage {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let decoded = try readPNG(data)
        try data.write(to: file, options: .atomic)
        return decoded
    }

    static func readPNG(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw EngineFailure(message: "无法读取签名，请选择有效的 PNG 图片。")
        }
        return image
    }
}

import UIKit
import Observation
import ImageIO

@MainActor @Observable final class ThumbnailCache {
    private var images = [UUID: UIImage]()
    @ObservationIgnored private var order = [UUID]()
    @ObservationIgnored private var bytes = 0
    private let limit: Int
    private(set) var generation = 0

    struct Request: Hashable {
        let id: UUID?
        let revision: UUID?
        let generation: Int
    }

    func request(_ photo: PhotoRecord?) -> Request {
        Request(id: photo?.id, revision: photo?.thumbnailRevision, generation: generation)
    }

    init(limit: Int = 48 * 1024 * 1024) { self.limit = limit }

    private func cost(_ image: UIImage) -> Int {
        guard let frame = image.cgImage else { return 480 * 480 * 4 }
        return frame.bytesPerRow * frame.height
    }

    subscript(id: UUID) -> UIImage? {
        get {
            guard let image = images[id] else { return nil }
            if order.last != id {
                order.removeAll { $0 == id }
                order.append(id)
            }
            return image
        }
        set {
            order.removeAll { $0 == id }
            if let old = images.removeValue(forKey: id) { bytes -= cost(old) }
            guard let image = newValue else { return }
            images[id] = image
            order.append(id)
            bytes += cost(image)
            while (bytes > limit || order.count > 128) && order.count > 1 {
                if let old = images.removeValue(forKey: order.removeFirst()) { bytes -= cost(old) }
            }
        }
    }

    func resumeRequests() { generation &+= 1 }

    func removeAll(reload: Bool = true) {
        images.removeAll()
        order.removeAll()
        bytes = 0
        if reload { resumeRequests() }
    }

    @concurrent static func read(_ url: URL) async -> CGImage? {
        guard let bytes = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    @concurrent static func resize(_ frame: CGImage) async -> Data? {
        let scale = min(1, 480 / CGFloat(max(frame.width, frame.height)))
        let width = max(1, Int(CGFloat(frame.width) * scale))
        let height = max(1, Int(CGFloat(frame.height) * scale))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = ctx.makeImage() else { return nil }
        return UIImage(cgImage: small).jpegData(compressionQuality: 0.8)
    }
}

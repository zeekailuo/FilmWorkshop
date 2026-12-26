// iOS compute-only wrapper for the GPL-3.0-or-later SpektraLab Layer 2
// adaptation in Grade.metal. FilmEngine owns this object on its serial actor.

import Foundation
@preconcurrency import CoreImage
import Metal
import CoreGraphics

struct GradeRenderingError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// A grade operates on the finished spectral print, never on the scene or
/// negative. Both interactive output and original-size export call this path.
/// No Metal object escapes the owning FilmEngine actor.
final class GradeRenderer {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState
    private let curveTable: MTLTexture
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(bundle: Bundle = .main) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw GradeRenderingError(message: "设备无法建立 Metal 调色环境")
        }
        guard let resources = bundle.resourceURL else { throw GradeRenderingError(message: "调色资源目录缺失") }
        let url = resources.appendingPathComponent("WorkshopResources/grade.metallib")
        let library = try device.makeLibrary(URL: url)
        guard let function = library.makeFunction(name: "workshopGrade") else {
            throw GradeRenderingError(message: "调色 Metal 核函数缺失")
        }
        self.device = device
        self.queue = queue
        self.pipeline = try device.makeComputePipelineState(function: function)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float,
            width: GradeCurve.tableSize, height: 5, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let curveTable = device.makeTexture(descriptor: descriptor) else {
            throw GradeRenderingError(message: "曲线表无法分配")
        }
        self.curveTable = curveTable
    }

    func apply(to image: CGImage, adjustments: GradeAdjustments, resource: MTLResource? = nil) throws -> CGImage {
        // Identity is the original object and original bytes, without an extra
        // quantisation, ColorSync conversion or GPU round trip.
        guard adjustments.enabled && !adjustments.isNeutral else { return image }
        guard image.width > 0 && image.height > 0 else { throw GradeRenderingError(message: "调色图像尺寸无效") }
        let large = image.width * image.height >= 8_000_000
        let columns = min(image.width, 8192)
        let rows = min(image.height, large ? 256 : 8192)
        let native = resource as? MTLTexture
        let nativeTexture = native?.device.registryID == device.registryID ? native : nil
        let staging = nativeTexture == nil ? try tileTexture(width: columns, height: rows, usage: .shaderRead) : nil
        let output = try tileTexture(width: columns, height: rows, usage: .shaderWrite)
        let buffer = resource as? MTLBuffer
        var encoded: CFData?
        if staging != nil, buffer == nil, image.bitsPerComponent == 16, image.bitsPerPixel == 64,
           image.alphaInfo == .last, image.bitmapInfo.contains(.byteOrder16Little),
           image.colorSpace?.name == CGColorSpace.sRGB {
            encoded = image.dataProvider?.data
        }
        // Both alternatives may have padded rows. Keep the owner alive throughout upload.
        defer { withExtendedLifetime((encoded, buffer)) {} }
        let bytes: UnsafeRawPointer? = buffer.map { UnsafeRawPointer($0.contents()) }
            ?? encoded.flatMap { CFDataGetBytePtr($0).map(UnsafeRawPointer.init) }
        let tables = adjustments.curves.tables()
        tables.withUnsafeBytes { bytes in
            curveTable.replace(region: MTLRegionMake2D(0, 0, GradeCurve.tableSize, 5), mipmapLevel: 0,
                withBytes: bytes.baseAddress!, bytesPerRow: GradeCurve.tableSize * 4)
        }
        let byteCount = image.width * image.height * 8
        let mapped = large ? try RenderScratch(byteCount: byteCount) : nil
        let small = large ? nil : NSMutableData(length: byteCount)
        guard let destination = mapped?.memory ?? small?.mutableBytes else {
            throw GradeRenderingError(message: "无法分配调色像素")
        }
        for row in stride(from: 0, to: image.height, by: rows) {
            try Task.checkCancellation()
            let count = min(rows, image.height - row)
            for x in stride(from: 0, to: image.width, by: columns) {
                let width = min(columns, image.width - x)
                try autoreleasepool {
                    let region = MTLRegionMake2D(0, 0, width, count)
                    if let staging {
                        upload(image, bytes: bytes, x: x, y: row, region: region, into: staging)
                    }
                    guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
                        throw GradeRenderingError(message: "无法开始 Metal 调色")
                    }
                    var uniforms = adjustments.uniforms
                    var frame = SIMD4(UInt32(x), UInt32(row), UInt32(image.width), UInt32(image.height))
                    var readOrigin = nativeTexture == nil ? SIMD2<UInt32>.zero : SIMD2(UInt32(x), UInt32(row))
                    encoder.setComputePipelineState(pipeline)
                    encoder.setTexture(nativeTexture ?? staging, index: 0)
                    encoder.setTexture(output, index: 1)
                    encoder.setTexture(curveTable, index: 2)
                    encoder.setBytes(&uniforms, length: MemoryLayout<GradeUniforms>.stride, index: 0)
                    encoder.setBytes(&frame, length: MemoryLayout.size(ofValue: frame), index: 1)
                    encoder.setBytes(&readOrigin, length: MemoryLayout.size(ofValue: readOrigin), index: 2)
                    let groupWidth = pipeline.threadExecutionWidth
                    let groupHeight = max(1, pipeline.maxTotalThreadsPerThreadgroup / groupWidth)
                    encoder.dispatchThreads(region.size,
                        threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1))
                    encoder.endEncoding()
                    command.commit()
                    command.waitUntilCompleted()
                    guard command.status == .completed else {
                        throw GradeRenderingError(message: command.error?.localizedDescription ?? "Metal 调色未完成")
                    }
                    output.getBytes(destination.advanced(by: (row * image.width + x) * 8), bytesPerRow: image.width * 8,
                                    from: region, mipmapLevel: 0)
                }
            }
        }
        guard let provider = mapped?.provider() ?? small.flatMap({ CGDataProvider(data: $0 as CFData) }),
              let result = CGImage(width: image.width, height: image.height, bitsPerComponent: 16,
                bitsPerPixel: 64, bytesPerRow: image.width * 8, space: colorSpace,
                bitmapInfo: [.byteOrder16Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)],
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw GradeRenderingError(message: "调色输出无法创建")
        }
        return result
    }

    private func tileTexture(width: Int, height: Int, usage: MTLTextureUsage) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Unorm,
            width: width, height: height, mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw GradeRenderingError(message: "调色纹理内存不足")
        }
        return texture
    }

    private func upload(_ image: CGImage, bytes: UnsafeRawPointer?, x: Int, y: Int,
                        region: MTLRegion, into texture: MTLTexture) {
        if let bytes {
            texture.replace(region: region, mipmapLevel: 0,
                            withBytes: bytes.advanced(by: y * image.bytesPerRow + x * 8), bytesPerRow: image.bytesPerRow)
        } else {
            let width = region.size.width, height = region.size.height
            var pixels = [UInt16](repeating: 0, count: width * height * 4)
            context.render(CIImage(cgImage: image), toBitmap: &pixels, rowBytes: width * 8,
                bounds: CGRect(x: x, y: image.height - y - height, width: width, height: height),
                format: .RGBA16, colorSpace: colorSpace)
            pixels.withUnsafeBytes {
                texture.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 8)
            }
        }
    }
}

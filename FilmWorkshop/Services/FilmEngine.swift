import Foundation
import Accelerate
@preconcurrency import CoreImage
import ImageIO
import Metal
import UIKit
import UniformTypeIdentifiers

struct EngineFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
/// Unlinked storage for a large pixel plane. A CGDataProvider may retain it
/// until ImageIO finishes consuming those rows on a different thread.
final class RenderScratch {
    let memory: UnsafeMutableRawPointer
    let byteCount: Int

    init(byteCount: Int) throws {
        self.byteCount = byteCount
        let directory = FileManager.default.temporaryDirectory
        let freeSpace = try directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let freeSpace, freeSpace < byteCount { throw EngineFailure(message: "临时空间不足，无法完成原尺寸导出") }
        var template = Array(directory.appendingPathComponent("film-pixels-XXXXXX").path.utf8CString)
        let fd = mkstemp(&template)
        guard fd >= 0 else { throw EngineFailure(message: "无法创建冲洗临时文件") }
        unlink(template)
        defer { Darwin.close(fd) }
        guard ftruncate(fd, off_t(byteCount)) == 0,
              let base = mmap(nil, byteCount, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), base != MAP_FAILED
        else { throw EngineFailure(message: "设备空间不足，无法准备原尺寸冲洗") }
        memory = base
    }

    deinit { munmap(memory, byteCount) }

    func provider() -> CGDataProvider? {
        let owner = Unmanaged.passRetained(self)
        guard let provider = CGDataProvider(dataInfo: owner.toOpaque(), data: memory, size: byteCount,
            releaseData: { owner, _, _ in
                if let owner { Unmanaged<RenderScratch>.fromOpaque(owner).release() }
            }) else { owner.release(); return nil }
        return provider
    }
}

struct RenderedFrame: @unchecked Sendable {
    let image: CGImage
    let elapsedMS: Double
    let negativeReused: Bool
}
// Every C ABI call is serialized on this actor. No pointer crosses its boundary.
actor FilmEngine {
    private var engine: OpaquePointer?
    private var session: OpaquePointer?
    private var sourceID: UUID?
    private var sourceEdge: Int = 0
    private var sourceNaturalSize: (width: Int, height: Int)?
    private var appliedCrop: FilmGate.CropRect?
    private var appliedPreviewEdge: Int = 1600
    private var appliedRecipe: EditRecipe?
    #if DEBUG
    private var afterApplyingParameters: (@Sendable () -> Void)?
    func observeNextParameterUpdate(_ action: @escaping @Sendable () -> Void) {
        afterApplyingParameters = action
    }
    #endif
    private var cachedPrint: CGImage?
    private var cachedWire: String?
    private var gradeRenderer: GradeRenderer?
    private let context = CIContext(options: [.cacheIntermediates: false])

    private static func desiredCrop(for recipe: EditRecipe, frameWidth: Int, frameHeight: Int) -> FilmGate.CropRect? {
        guard recipe.border, let gate = FilmGate.aspectRatio(for: recipe.borderFormat) else { return nil }
        return FilmGate.cropRect(width: frameWidth, height: frameHeight, gateRatio: gate, offset: recipe.borderCropOffset)
    }

    private static func decodeInputCIImage(data: Data) -> CIImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let typeID = CGImageSourceGetType(source) as String?,
           let type = UTType(typeID),
           type.conforms(to: .rawImage),
           let rawFilter = CIRAWFilter(imageData: data, identifierHint: typeID) {
            rawFilter.isDraftModeEnabled = false
            rawFilter.scaleFactor = 1.0
            if let output = rawFilter.outputImage, !output.extent.isEmpty {
                return output
            }
        }
        return CIImage(data: data, options: [.applyOrientationProperty: true])
    }

    private func resetSession() {
        if let session { spk_session_release(session) }
        session = nil
        sourceID = nil
        sourceEdge = 0
        sourceNaturalSize = nil
        appliedCrop = nil
        appliedRecipe = nil
        cachedPrint = nil
        cachedWire = nil
    }

    private func failure() -> EngineFailure {
        let message = spk_last_error(engine).map { String(cString: $0) } ?? "SpektraLab 引擎未返回错误详情"
        return EngineFailure(message: message)
    }
    func close() {
        resetSession()
        if let engine { spk_engine_destroy(engine) }; engine = nil
        context.clearCaches()
        gradeRenderer = nil
    }
    private func prepare() throws {
        guard engine == nil else { return }
        guard let resources = Bundle.main.resourceURL?.appendingPathComponent("WorkshopResources/engine"),
              FileManager.default.fileExists(atPath: resources.appendingPathComponent("spektrafilm.metallib").path) else {
            throw EngineFailure(message: "引擎资源缺失，请重新构建工程")
        }
        engine = spk_engine_create(resources.path, nil)
        guard engine != nil else { throw failure() }
    }
    nonisolated func renderForExport(data: Data, sourceID: UUID, recipe: EditRecipe) async throws -> RenderedFrame {
        try await RenderScheduler.shared.run(.export) {
            try await self.fullFrame(data, sourceID, recipe, progress: nil)
        }
    }

    nonisolated func exportFile(data: Data, sourceID: UUID, recipe: EditRecipe, preset: ExportRecipe,
                                signature: SignatureStamp?, progress: @escaping ExportProgress) async throws -> ExportResult {
        try await RenderScheduler.shared.run(.export) {
            progress(.check)
            let metadata = SourcePhotoMetadata.read(data)
            try ExportSpace.check(width: metadata.orientedWidth ?? 0, height: metadata.orientedHeight ?? 0,
                                  recipe: preset, input: true, available: ExportSpace.available)
            try Task.checkCancellation()
            let frame = try await self.fullFrame(data, sourceID, recipe, progress: progress)
            try Task.checkCancellation()
            try ExportSpace.check(width: frame.image.width, height: frame.image.height, recipe: preset,
                                  input: false, available: ExportSpace.available)
            let url = try EditorModel.writeExport(frame.image, source: data, recipe: preset, signature: signature, progress: progress)
            let file = TemporaryExport(url)
            try Task.checkCancellation()
            let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard bytes > 0 else { throw EngineFailure(message: "导出文件为空，请重试。") }
            return ExportResult(file: file, width: frame.image.width, height: frame.image.height, bytes: Int64(bytes))
        }
    }

    private func fullFrame(_ data: Data, _ id: UUID, _ recipe: EditRecipe, progress: ExportProgress?) throws -> RenderedFrame {
        close()
        defer { close() }
        return try renderNow(data: data, sourceID: id, recipe: recipe, maxEdge: 0, progress: progress)
    }

    nonisolated func render(data: Data, sourceID id: UUID, recipe: EditRecipe, maxEdge: Int = 1600,
                            priority: RenderScheduler.Priority = .editor) async throws -> RenderedFrame {
        try await RenderScheduler.shared.run(maxEdge == 0 ? .export : priority) {
            try await self.renderNow(data: data, sourceID: id, recipe: recipe, maxEdge: maxEdge, progress: nil)
        }
    }

    private func renderNow(data: Data, sourceID id: UUID, recipe: EditRecipe, maxEdge: Int,
                           progress: ExportProgress?) throws -> RenderedFrame {
        progress?(.decode)
        try Task.checkCancellation()
        try prepare()
        let wirePreviewEdge = maxEdge > 0 ? min(max(maxEdge, 800), 8192) : 1600
        var wireParams = recipe.wire(previewLongEdge: wirePreviewEdge)
        let metadata = maxEdge == 0 ? SourcePhotoMetadata.read(data) : nil
        let largeExport = Double(metadata?.pixelWidth ?? 0) * Double(metadata?.pixelHeight ?? 0) >= 8_000_000
        if largeExport && !recipe.border {
            wireParams["striped"] = true
            wireParams["strip_rows"] = 192
        }
        let delta = try JSONSerialization.data(withJSONObject: wireParams, options: [.sortedKeys])
        let json = String(decoding: delta, as: UTF8.self)
        // A Layer 2 edit never re-develops or reprints the physical image.
        if sourceID == id, sourceEdge == maxEdge, cachedWire == json, let cachedPrint,
           let natural = sourceNaturalSize,
           Self.desiredCrop(for: recipe, frameWidth: natural.width, frameHeight: natural.height) == appliedCrop {
            let start = CFAbsoluteTimeGetCurrent()
            return .init(image: try graded(cachedPrint, recipe.grade),
                         elapsedMS: (CFAbsoluteTimeGetCurrent() - start) * 1000, negativeReused: true)
        }
        cachedPrint = nil; cachedWire = nil
        let needsReopen: Bool
        if session == nil || sourceID != id || sourceEdge != maxEdge {
            needsReopen = true
        } else if let natural = sourceNaturalSize {
            needsReopen = Self.desiredCrop(for: recipe, frameWidth: natural.width, frameHeight: natural.height) != appliedCrop
        } else {
            needsReopen = true
        }
        if needsReopen {
            resetSession()
            guard var image = Self.decodeInputCIImage(data: data) else {
                throw EngineFailure(message: "系统无法解码这张照片。RAW 格式的支持取决于设备和 iOS。")
            }
            let frameWidth = Int(image.extent.width.rounded(.down))
            let frameHeight = Int(image.extent.height.rounded(.down))
            let desiredCrop = Self.desiredCrop(for: recipe, frameWidth: frameWidth, frameHeight: frameHeight)
            // Product-side gate adaptation: the engine's overscan stage
            // requires the frame to match the film gate's shape (±5 %). Crop
            // the decoded image non-destructively — original file untouched,
            // identical for preview and full render. The engine's own check
            // stays authoritative.
            if let crop = desiredCrop {
                image = image.cropped(to: CGRect(
                    x: image.extent.origin.x + CGFloat(crop.x),
                    y: image.extent.origin.y + CGFloat(crop.y),
                    width: CGFloat(crop.width), height: CGFloat(crop.height)))
            }
            let edge = max(image.extent.width, image.extent.height)
            if maxEdge > 0 && edge > CGFloat(maxEdge) {
                let s = CGFloat(maxEdge) / edge
                image = image.transformed(by: .init(scaleX: s, y: s))
            }
            let w = Int(image.extent.width.rounded(.down)), h = Int(image.extent.height.rounded(.down))
            guard w > 0, h > 0 else { throw EngineFailure(message: "照片尺寸无效") }
            // Core Image explicitly converts embedded profiles to scene-linear sRGB.
            // This is the input contract, not a film-look approximation.
            let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
            // Normalize the origin after gate cropping. Render only the required
            // band in Core Image coordinates, retaining its linear RGB precision.
            let normalized = image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
            session = try openImage(normalized, width: w, height: h, space: colorSpace, json: json, useBands: largeExport)
            guard session != nil else { throw failure() }
            sourceID = id
            sourceEdge = maxEdge
            sourceNaturalSize = (frameWidth, frameHeight)
            appliedCrop = desiredCrop
            appliedPreviewEdge = wirePreviewEdge
        } else {
            let previous = appliedRecipe?.wire(previewLongEdge: appliedPreviewEdge) ?? [:]
            let changes = wireParams.filter { (key, value) in
                (value as? AnyHashable) != (previous[key] as? AnyHashable)
            }
            if !changes.isEmpty {
                let deltaData = try JSONSerialization.data(withJSONObject: changes, options: [.sortedKeys])
                let deltaJSON = String(decoding: deltaData, as: UTF8.self)
                var reply: UnsafeMutablePointer<CChar>?
                let status = spk_set_params(session, deltaJSON, &reply)
                if let reply { spk_string_free(reply) }
                guard status == SPK_OK else {
                    let error = failure()
                    resetSession()
                    throw error
                }
            }
            appliedPreviewEdge = wirePreviewEdge
        }
        // Track the native session independently of the last published frame.
        // Even an interrupted reprint must compute the next delta from these values.
        appliedRecipe = recipe
        #if DEBUG
        afterApplyingParameters?()
        afterApplyingParameters = nil
        #endif
        try Task.checkCancellation()
        var result = spk_result()
        var resultReleased = false
        progress?(.develop)
        let status = spk_reprint(session, maxEdge == 0 ? "full" : "live", &result)
        defer { if !resultReleased { spk_result_free(&result) } }
        guard status == SPK_OK, let rgba = result.rgba16 else {
            let error = failure()
            spk_result_free(&result)
            resultReleased = true
            resetSession()
            throw error
        }
        try Task.checkCancellation()
        // The iOS adapter returns a +1 texture or, for an oversized canvas,
        // its +1 shared buffer. The CG provider keeps the pitched pixels alive.
        guard let owner = result.texture,
              let provider = CGDataProvider(dataInfo: owner, data: rgba,
                  size: Int(result.row_stride_px) * Int(result.height) * 8,
                  releaseData: { owner, _, _ in
                      if let owner { Unmanaged<AnyObject>.fromOpaque(owner).release() }
                  }) else { throw EngineFailure(message: "无法读取引擎输出图像") }
        resultReleased = true
        guard let cg = CGImage(width: Int(result.width), height: Int(result.height), bitsPerComponent: 16, bitsPerPixel: 64,
                               bytesPerRow: Int(result.row_stride_px) * 8,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: [.byteOrder16Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)],
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw EngineFailure(message: "无法创建引擎输出图像")
        }
        let elapsedMS = result.elapsed_ms, reused = result.negative_was_cached != 0
        if maxEdge == 0 { close() }
        else { cachedPrint = cg; cachedWire = json }
        let resource = Unmanaged<AnyObject>.fromOpaque(owner).takeUnretainedValue() as? MTLResource
        return .init(image: try graded(cg, recipe.grade, resource: resource), elapsedMS: elapsedMS, negativeReused: reused)
    }
    private func openImage(_ image: CIImage, width: Int, height: Int, space: CGColorSpace,
                           json: String, useBands: Bool) throws -> OpaquePointer? {
        if !useBands {
            var pixels = [Float](repeating: 0, count: width * height * 4)
            context.render(image, toBitmap: &pixels, rowBytes: width * 16,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: space)
            return pixels.withUnsafeBufferPointer { pointer in
                var input = spk_image(data: pointer.baseAddress, width: UInt32(width), height: UInt32(height), channels: 4)
                return spk_open(engine, &input, json, nil)
            }
        }
        // Large inputs use the upstream three-channel file-backed upload.
        // The staging mapping is unlinked immediately and survives only this call.
        let staging = try RenderScratch(byteCount: width * height * 12)
        defer { withExtendedLifetime(staging) {} }
        let rgb = staging.memory.bindMemory(to: Float.self, capacity: width * height * 3)
        try Self.renderLinearRGBBands(image, context: context, width: width, height: height, space: space, into: rgb)
        var input = spk_image(data: UnsafePointer(rgb), width: UInt32(width), height: UInt32(height), channels: 3)
        return spk_open(engine, &input, json, nil)
    }
    static func renderLinearRGBBands(_ image: CIImage, context: CIContext, width: Int, height: Int,
                                     space: CGColorSpace, into rgb: UnsafeMutablePointer<Float>) throws {
        let bandRows = min(256, height)
        var band = [Float](repeating: 0, count: width * bandRows * 4)
        for y in stride(from: 0, to: height, by: bandRows) {
            try Task.checkCancellation()
            let rows = min(bandRows, height - y)
            // Bitmap rows start at the top; Core Image bounds start at the bottom.
            context.render(image, toBitmap: &band, rowBytes: width * 16,
                           bounds: CGRect(x: 0, y: height - y - rows, width: width, height: rows), format: .RGBAf, colorSpace: space)
            vDSP_mmov(band, rgb + y * width * 3, 3, vDSP_Length(width * rows), 4, 3)
        }
    }

    private func graded(_ image: CGImage, _ grade: GradeAdjustments, resource: MTLResource? = nil) throws -> CGImage {
        guard grade.enabled && !grade.isNeutral else { return image }
        if gradeRenderer == nil { gradeRenderer = try GradeRenderer() }
        return try gradeRenderer!.apply(to: image, adjustments: grade, resource: resource)
    }
}

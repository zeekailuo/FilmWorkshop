import UIKit
import ImageIO
import Photos
import UniformTypeIdentifiers

extension EditorModel {
    nonisolated static func writeExport(_ image: CGImage, source data: Data,
                                        recipe exportRecipe: ExportRecipe, signature: SignatureStamp?,
                                        progress: ExportProgress? = nil) throws -> URL {
        try Task.checkCancellation()
        progress?(.convert)
        let fileType: UTType
        switch exportRecipe.format {
        case .jpeg: fileType = .jpeg
        case .heic: fileType = .heic
        case .png: fileType = .png
        case .tiff: fileType = .tiff
        }
        let url = URL.temporaryDirectory.appendingPathComponent("FilmWorkshop-\(UUID().uuidString).\(fileType.preferredFilenameExtension ?? exportRecipe.format.rawValue)")
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: url) } }
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, fileType.identifier as CFString, 1, nil) else {
            throw EngineFailure(message: "无法建立导出文件")
        }
        let converted = try Self.converted(image, colorSpace: exportRecipe.colorSpace,
                                           bitsPerComponent: exportRecipe.bitsPerComponent,
                                           keepsAlpha: exportRecipe.format.lossless, signature: signature)
        try Task.checkCancellation()
        progress?(.encode)
        let properties = Self.exportProperties(
            from: data,
            exportRecipe: exportRecipe,
            pixelWidth: converted.width,
            pixelHeight: converted.height)
        CGImageDestinationAddImage(dst, converted, properties as CFDictionary)
        try Task.checkCancellation()
        guard CGImageDestinationFinalize(dst) else { throw EngineFailure(message: "导出写入失败") }
        try Task.checkCancellation()
        completed = true
        return url
    }

    nonisolated static func addFileToPhotos(_ url: URL) async throws {
        let authStatus = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard authStatus == .authorized || authStatus == .limited else {
            throw EngineFailure(message: "未获得系统相册写入权限，请在系统设置中允许仅添加照片，或通过分享保存。")
        }
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: url, options: nil)
        }
    }

    /// Copy only explicitly selected fields. Never pass through opaque maker
    /// notes, serial numbers, free-text location fields or source ICC tags.
    nonisolated static func exportProperties(from sourceData: Data,
                                             exportRecipe: ExportRecipe,
                                             pixelWidth: Int,
                                             pixelHeight: Int) -> [CFString: Any] {
        var properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 1,
            kCGImagePropertyPixelWidth: pixelWidth,
            kCGImagePropertyPixelHeight: pixelHeight,
        ]
        if !exportRecipe.format.lossless {
            properties[kCGImageDestinationLossyCompressionQuality] = exportRecipe.quality
        }
        guard exportRecipe.includeMetadata,
              let source = CGImageSourceCreateWithData(sourceData as CFData, nil),
              let rawMeta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return properties
        }
        let policy = exportRecipe.effectivePrivacy
        func copy(_ dictionary: CFString, _ keys: [CFString]) {
            guard let source = rawMeta[dictionary] as? [CFString: Any] else { return }
            let selected = source.filter { keys.contains($0.key) }
            if !selected.isEmpty { properties[dictionary] = selected }
        }
        var exif = [CFString]()
        var tiff = [CFString]()
        var iptc = [CFString]()
        if policy.camera { tiff += [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel] }
        if policy.lens {
            exif += [kCGImagePropertyExifLensMake, kCGImagePropertyExifLensModel, kCGImagePropertyExifLensSpecification,
                     kCGImagePropertyExifFocalLength, kCGImagePropertyExifFocalLenIn35mmFilm]
            copy(kCGImagePropertyExifAuxDictionary, [kCGImagePropertyExifAuxLensModel, kCGImagePropertyExifAuxLensInfo])
        }
        if policy.exposure {
            exif += [kCGImagePropertyExifISOSpeedRatings, kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber,
                     kCGImagePropertyExifExposureBiasValue, kCGImagePropertyExifExposureProgram, kCGImagePropertyExifFlash,
                     kCGImagePropertyExifShutterSpeedValue, kCGImagePropertyExifApertureValue, kCGImagePropertyExifMeteringMode,
                     kCGImagePropertyExifWhiteBalance]
        }
        if policy.time {
            exif += [kCGImagePropertyExifDateTimeDigitized, kCGImagePropertyExifDateTimeOriginal,
                     kCGImagePropertyExifOffsetTimeOriginal, kCGImagePropertyExifSubsecTimeOriginal]
            tiff.append(kCGImagePropertyTIFFDateTime)
            iptc += [kCGImagePropertyIPTCDateCreated, kCGImagePropertyIPTCTimeCreated]
        }
        if policy.copyright {
            tiff += [kCGImagePropertyTIFFCopyright, kCGImagePropertyTIFFArtist]
            iptc += [kCGImagePropertyIPTCCopyrightNotice, kCGImagePropertyIPTCByline, kCGImagePropertyIPTCCredit]
        }
        if policy.location {
            var gps = [kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLatitudeRef, kCGImagePropertyGPSLongitude,
                       kCGImagePropertyGPSLongitudeRef, kCGImagePropertyGPSAltitude, kCGImagePropertyGPSAltitudeRef,
                       kCGImagePropertyGPSImgDirection, kCGImagePropertyGPSImgDirectionRef]
            if policy.time { gps += [kCGImagePropertyGPSTimeStamp, kCGImagePropertyGPSDateStamp] }
            copy(kCGImagePropertyGPSDictionary, gps)
        }
        copy(kCGImagePropertyExifDictionary, exif)
        copy(kCGImagePropertyTIFFDictionary, tiff)
        copy(kCGImagePropertyIPTCDictionary, iptc)
        if var fields = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            fields[kCGImagePropertyExifPixelXDimension] = pixelWidth
            fields[kCGImagePropertyExifPixelYDimension] = pixelHeight
            properties[kCGImagePropertyExifDictionary] = fields
        }
        if var fields = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            fields[kCGImagePropertyTIFFOrientation] = 1
            fields[kCGImagePropertyTIFFSoftware] = "Film Workshop"
            properties[kCGImagePropertyTIFFDictionary] = fields
        }
        return properties
    }

    /// Converts an engine frame into the recipe's colour space and bit
    /// depth. Lossy formats composite onto opaque pixels; PNG/TIFF keep the
    /// alpha the engine produced.
    nonisolated static func converted(_ image: CGImage, colorSpace: ExportColorSpace,
                          bitsPerComponent: Int, keepsAlpha: Bool, signature: SignatureStamp? = nil) throws -> CGImage {
        let targetSpace: CGColorSpace
        switch colorSpace {
        case .sRGB: targetSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        case .displayP3: targetSpace = CGColorSpace(name: CGColorSpace.displayP3)!
        case .proPhotoRGB:
            // ProPhoto RGB ships as ROMM RGB (Reference Output Medium Metric).
            guard let proPhoto = CGColorSpace(name: "kCGColorSpaceROMMRGB" as CFString) else {
                throw EngineFailure(message: "此系统不支持 ProPhoto RGB")
            }
            targetSpace = proPhoto
        }
        let bits = min(max(bitsPerComponent, 8), 16)
        let width = image.width, height = image.height
        let alphaInfo: CGImageAlphaInfo = keepsAlpha ? .premultipliedLast : .noneSkipLast
        let byteOrder: CGBitmapInfo = bits == 16 ? .byteOrder16Little : .byteOrder32Little
        // Large exports use an unlinked mapping directly as the ImageIO
        // provider. Avoid a second anonymous full-frame bitmap / COW copy.
        let stride = width * 4 * (bits / 8)
        let scratch = width * height >= 8_000_000 ? try RenderScratch(byteCount: stride * height) : nil
        defer { withExtendedLifetime(scratch) {} }
        guard let context = CGContext(data: scratch?.memory, width: width, height: height,
                                      bitsPerComponent: bits, bytesPerRow: stride,
                                      space: targetSpace,
                                      bitmapInfo: byteOrder.rawValue | alphaInfo.rawValue) else {
            throw EngineFailure(message: "无法建立\(colorSpace.displayName)转换缓冲")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        signature?.draw(in: context, canvas: CGSize(width: width, height: height))
        if let scratch {
            context.flush()
            guard let provider = scratch.provider(),
                  let result = CGImage(width: width, height: height, bitsPerComponent: bits,
                                       bitsPerPixel: bits * 4, bytesPerRow: stride, space: targetSpace,
                                       bitmapInfo: context.bitmapInfo, provider: provider, decode: nil,
                                       shouldInterpolate: true, intent: .defaultIntent) else {
                throw EngineFailure(message: "无法读取原尺寸转换结果")
            }
            return result
        }
        guard let converted = context.makeImage() else {
            throw EngineFailure(message: "色彩空间转换失败")
        }
        return converted
    }
}

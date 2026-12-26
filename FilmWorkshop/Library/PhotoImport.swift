import SwiftUI
import PhotosUI
import Photos
import UniformTypeIdentifiers
import CryptoKit

extension WorkshopStore {
    nonisolated private static func captureDate(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: text)
    }

    func fillMissingCaptureDate(_ id: UUID, from metadata: SourcePhotoMetadata) async {
        guard metadata.captureDate != nil else { return }
        await beginWrite()
        defer { endWrite() }
        guard recoveryNotice == nil, let i = photos.firstIndex(where: { $0.id == id }), photos[i].takenAt == nil,
              let date = Self.captureDate(metadata.captureDate) else { return }
        var next = photos
        next[i].takenAt = date
        _ = await saveChanges(next)
    }

    func importPicker(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty, !importing else { return }
        importing = true
        defer { importing = false }
        for item in items {
            do {
                let id = item.itemIdentifier
                let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
                let asset = (access == .authorized || access == .limited) ? id.flatMap {
                    PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject
                } : nil
                if let id, let known = photos.first(where: { $0.assetID == id }),
                   asset != nil || known.pickerFile.map({ FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }) == true { continue }
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw EngineFailure(message: "照片未能传入。如果原件只在 iCloud，请先在系统照片中下载后重试。")
                }
                try await importPickedPhoto(data, identifier: id, accessibleAsset: asset)
            } catch { message = error.localizedDescription }
        }
    }

    func importPickedPhoto(_ data: Data, identifier: String?, accessibleAsset: PHAsset? = nil) async throws {
        let root = self.root
        let needsCopy = accessibleAsset == nil
        let (ext, path, staged, thumbnail) = try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let type = CGImageSourceGetType(source), let ext = UTType(type as String)?.preferredFilenameExtension,
                  let thumbnail = CaptureIngest.thumbnail(data) else { throw EngineFailure(message: "无法解码所选照片") }
            guard needsCopy else { return (ext, nil as String?, nil as URL?, thumbnail) }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let folder = root.appendingPathComponent("ImportedOriginals", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try data.write(to: staged, options: .atomic)
            return (ext, "ImportedOriginals/" + digest + "." + ext, staged, thumbnail)
        }.value
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }
        await beginWrite()
        defer { endWrite() }
        let existing = photos.firstIndex { identifier != nil && $0.assetID == identifier }
        let sameFile = photos.firstIndex { path != nil && $0.pickerFile == path }
        let name = accessibleAsset.flatMap { asset -> String? in
            guard #available(iOS 27, *) else { return nil }
            return PHAssetResource.assetResources(for: asset).first?.filename
        }
        var record = (existing ?? sameFile).map { photos[$0] }
            ?? PhotoRecord(name: name ?? "Photo_\(photos.count + 1).\(ext)", format: ext.uppercased(), assetID: identifier)
        var installed: URL?
        if let path, let staged {
            let final = root.appendingPathComponent(path)
            if !FileManager.default.fileExists(atPath: final.path) {
                try FileManager.default.moveItem(at: staged, to: final)
                installed = final
            }
            record.pickerFile = path
        }
        if record.assetID == nil { record.assetID = identifier }
        var next = photos
        if let i = existing ?? sameFile {
            guard record.pickerFile != photos[i].pickerFile || record.assetID != photos[i].assetID else { return }
            next[i] = record
        } else {
            record.takenAt = accessibleAsset?.creationDate ?? Self.captureDate(SourcePhotoMetadata.read(data).captureDate)
            if let size = UIImage(data: thumbnail)?.size, size.height > 0 { record.thumbnailAspect = size.width / size.height }
            next.insert(record, at: 0)
        }
        do { try await write(next) }
        catch {
            if let installed, !photos.contains(where: { $0.pickerFile == path }) {
                try? FileManager.default.removeItem(at: installed)
            }
            throw error
        }
        if !record.edited { setThumbnail(thumbnail, id: record.id) }
        if !needsCopy { originals = [record.id: data] }
    }
    func importFiles(_ urls: [URL]) async {
        guard !importing else { return }
        importing = true
        defer { importing = false }
        for url in urls {
            do {
                let input = try await Task.detached(priority: .userInitiated) { try Self.prepareFile(url) }.value
                await beginWrite()
                defer { endWrite() }
                let (record, data, thumbnail) = input
                try await write([record] + photos)
                originals = [record.id: data]
                setThumbnail(thumbnail, id: record.id)
            } catch { message = error.localizedDescription }
        }
    }

    nonisolated static func prepareFile(_ url: URL) throws -> (PhotoRecord, Data, Data) {
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let thumbnail = CaptureIngest.thumbnail(data) else { throw EngineFailure(message: "系统无法解码此格式") }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        var record = PhotoRecord(name: url.lastPathComponent, format: url.pathExtension.uppercased(), bookmark: bookmark)
        record.takenAt = captureDate(SourcePhotoMetadata.read(data).captureDate)
        return (record, data, thumbnail)
    }

    #if DEBUG
    func installFile(_ input: (PhotoRecord, Data, Data)) {
        let (record, data, thumbnail) = input
        let previous = photos
        photos.insert(record, at: 0)
        do { try persistLibrary() } catch { photos = previous; message = error.localizedDescription; return }
        originals = [record.id: data]
        setThumbnail(thumbnail, id: record.id)
    }

    #endif

    func data(for record: PhotoRecord, localPreviewOnly: Bool = false) async throws -> Data {
        if let data = originals[record.id] { return data }
        if let file = record.pickerFile {
            return try await Self.readPickedFile(at: root.appendingPathComponent(file))
        }
        if let file = record.originalFile {
            return try await Self.readCapture(at: root.appendingPathComponent(file))
        }
        if let bookmark = record.bookmark {
            return try await Self.readBookmarkedFile(bookmark)
        }
        guard let assetID = record.assetID else { throw EngineFailure(message: "原件标识缺失，请重新导入") }
        let permission = localPreviewOnly
            ? PHPhotoLibrary.authorizationStatus(for: .readWrite)
            : await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard permission == .authorized || permission == .limited,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [assetID], options: nil).firstObject else {
            throw EngineFailure(message: "无法访问原照片。请在设置中允许访问这张照片，或重新导入。")
        }
        return try await withCheckedThrowingContinuation { continuation in
            let options = PHImageRequestOptions(); options.version = .current; options.isNetworkAccessAllowed = !localPreviewOnly
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: EngineFailure(message: (info?[PHImageErrorKey] as? Error)?.localizedDescription ?? "原照片不可用")) }
            }
        }
    }
    @concurrent private static func readCapture(at url: URL) async throws -> Data {
        do {
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            throw EngineFailure(message: "拍摄的原始文件已丢失，无法重新冲洗。")
        }
    }

    @concurrent private static func readPickedFile(at url: URL) async throws -> Data {
        try Data(contentsOf: url, options: .mappedIfSafe)
    }

    @concurrent private static func readBookmarkedFile(_ bookmark: Data) async throws -> Data {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url)
    }
}

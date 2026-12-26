import SwiftUI
import ImageIO

struct PhotoRecord: Codable, Identifiable, Sendable, Equatable {
    var id = UUID()
    var name: String
    var format: String
    var assetID: String?
    var bookmark: Data?
    /// Store-root-relative file for app-managed capture originals (camera
    /// photos live under `Originals/`). Library and file imports leave this
    /// nil and resolve through pickerFile, assetID or bookmark. Optional with a
    /// synthesized default so existing Library.json files keep decoding.
    var originalFile: String?
    var captureFormat: CaptureFormat?
    /// App-owned representation delivered by PhotosPicker when PhotoKit cannot reopen the asset.
    var pickerFile: String?
    var edited = false
    var modified = Date()
    var addedAt: Date? = .now
    var takenAt: Date?
    var favorite: Bool?
    var thumbnailRevision: UUID?
    var thumbnailAspect: Double?
    var recipe = EditRecipe()
}

@MainActor @Observable final class WorkshopStore {
    var photos: [PhotoRecord] = []
    var originals: [UUID: Data] = [:]
    let thumbnails = ThumbnailCache()
    let captureSaves = CaptureSaveCoordinator()
    private var repository: LibraryRepository
    private(set) var libraryRevision: UInt64 = 0
    private(set) var loading = false
    private(set) var writing = false
    @ObservationIgnored private var writers: [CheckedContinuation<Void, Never>] = []
    var deleted: [DeletedPhoto] { repository.deleted }
    private(set) var recoveryNotice: String?
    var canRepair: Bool { repository.canRepair }
    private var thumbnailWrites = 0
    var message: String?
    var importing = false
    var settingsClip: RecipeClip?
    var batchUndo: [UUID: PhotoRecord] = [:]
    @ObservationIgnored private var thumbnailJob: Task<Void, Never>?
    var catalog: FilmCatalog
    let root: URL

    init(rootURL: URL? = nil, deferred: Bool = false) {
        #if DEBUG
        let hostRoot = UserDefaults.isWorkshopUnitTestHost ? URL.temporaryDirectory.appendingPathComponent("FilmWorkshop-UnitHost") : nil
        #else
        let hostRoot: URL? = nil
        #endif
        root = rootURL ?? hostRoot ?? URL.applicationSupportDirectory.appendingPathComponent(ProcessInfo.processInfo.arguments.contains("--uitest-fixture") ? "FilmWorkshop-UITest" : "FilmWorkshop", isDirectory: true)
        repository = LibraryRepository(root: root)
        #if DEBUG
        if rootURL == nil, ProcessInfo.processInfo.arguments.contains("--uitest-fixture"),
           ProcessInfo.processInfo.arguments.contains("--uitest-reset") {
            // Only the explicitly isolated test library; never the real one.
            try? FileManager.default.removeItem(at: root)
            UserDefaults.workshop.removePersistentDomain(forName: UserDefaults.workshopTestSuite)
        }
        #endif
        do { catalog = try FilmCatalog.load() }
        catch { catalog = FilmCatalog(stocks: []); message = "胶片目录加载失败：\(error.localizedDescription)" }
        loading = deferred
        if !deferred {
            photos = repository.load()
            message = repository.recover(&photos) ?? message
            recoveryNotice = repository.issue
        }
    }

    func openLibrary() async {
        guard loading, !writing else { return }
        await beginWrite()
        defer { loading = false; endWrite() }
        let (opened, records, notice) = await LibraryRepository.open(root: root)
        repository = opened
        photos = records
        recoveryNotice = opened.issue
        message = notice ?? message
        #if DEBUG
        if recoveryNotice == nil { seedUITestFixture() }
        #endif
    }

    // Serialize from snapshot selection through publication, including concurrent
    // camera saves and picker callbacks. Readers see only committed snapshots.
    func beginWrite() async {
        if writing { await withCheckedContinuation { writers.append($0) } }
        else { writing = true }
    }

    func endWrite() {
        if writers.isEmpty { writing = false }
        else { writers.removeFirst().resume() }
    }

    func write(_ records: [PhotoRecord], change: LibraryRepository.Change = .save) async throws {
        precondition(writing)
        let (updated, saved) = try await repository.applying(change, to: records)
        repository = updated
        photos = saved
        libraryRevision &+= 1
        recoveryNotice = updated.issue
    }

    func confirmRecovery() async {
        await beginWrite()
        defer { endWrite() }
        guard canRepair else { return }
        do {
            try await write(photos, change: .repair)
            let (updated, records, notice) = await LibraryRepository.open(root: root)
            repository = updated
            photos = records
            libraryRevision &+= 1
            recoveryNotice = updated.issue
            message = notice
        } catch { message = "无法恢复图库，原文件已保留。\(error.localizedDescription)" }
    }

    #if DEBUG && targetEnvironment(simulator)
    @ObservationIgnored private var simulatedEditFailure = ProcessInfo.processInfo.arguments.contains("--uitest-fail-edit")
    #endif

    /// A rendered frame can refresh a cache without being a user edit.
    func update(_ id: UUID, recipe: EditRecipe, image: UIImage?, expected: EditRecipe? = nil) async throws {
        await beginWrite()
        defer { endWrite() }
        guard let i = photos.firstIndex(where: { $0.id == id }) else {
            throw EngineFailure(message: "照片已不在图库中，无法保存编辑。")
        }
        guard photos[i].recipe != recipe else { return }
        // Compare under the write lock, after any queued saves have finished.
        if let expected, photos[i].recipe != expected {
            throw EngineFailure(message: "这张照片已有更新。放弃当前草稿后可载入最新编辑。")
        }
        #if DEBUG && targetEnvironment(simulator)
        if simulatedEditFailure, root.lastPathComponent == "FilmWorkshop-UITest" {
            simulatedEditFailure = false
            throw CocoaError(.fileWriteOutOfSpace)
        }
        #endif
        let old = thumbnailURL(id)
        var next = photos
        next[i].recipe = recipe
        next[i].edited = true
        next[i].modified = .now
        next[i].thumbnailRevision = UUID()
        try await write(next)
        if batchUndo[id] != nil { batchUndo.removeAll() }
        thumbnails[id] = nil
        try? FileManager.default.removeItem(at: old)
        if let image { cachePreview(image, id: id, recipe: recipe) }
    }

    func cachePreview(_ image: UIImage, id: UUID, recipe: EditRecipe) {
        guard let frame = image.cgImage,
              let item = photos.first(where: { $0.id == id }), item.recipe == recipe else { return }
        Task { [weak self] in
            let bytes = await ThumbnailCache.resize(frame)
            guard let self, let bytes, let current = photos.first(where: { $0.id == id }),
                  current.recipe == recipe, current.thumbnailRevision == item.thumbnailRevision else { return }
            setThumbnail(bytes, id: id)
        }
    }

    func thumbnailURL(_ id: UUID) -> URL {
        thumbnailURL(id, revision: photos.first(where: { $0.id == id })?.thumbnailRevision)
    }

    private func thumbnailURL(_ record: PhotoRecord) -> URL {
        thumbnailURL(record.id, revision: record.thumbnailRevision)
    }

    private func thumbnailURL(_ id: UUID, revision: UUID?) -> URL {
        return root.appendingPathComponent(id.uuidString + (revision.map { "-" + $0.uuidString } ?? "") + ".jpg")
    }

    func setThumbnail(_ data: Data, id: UUID) {
        guard let preview = UIImage(data: data) else { return }
        do {
            try data.write(to: thumbnailURL(id), options: .atomic)
            thumbnails[id] = preview
            if let i = photos.firstIndex(where: { $0.id == id }), preview.size.height > 0 {
                photos[i].thumbnailAspect = Double(preview.size.width / preview.size.height)
            }
            thumbnailWrites += 1
            if thumbnailWrites == 1 || thumbnailWrites.isMultiple(of: 64) {
                let gb = UserDefaults.workshop.object(forKey: "ThumbnailCacheLimitGB") as? Int ?? 5
                if gb > 0 { trimThumbnailCacheIfNeeded(limitBytes: Int64(gb) * 1_000_000_000) }
            }
        } catch { message = "缩略图写入失败：\(error.localizedDescription)" }
    }

    @ObservationIgnored private var heavyExports = 0

    /// Coalesce visible cells. The disk key includes the recipe revision, so
    /// a cache fill never rewrites Library.json or accepts an obsolete frame.
    func refreshThumbnail(_ id: UUID) async {
        guard heavyExports == 0 else { return }
        while let job = thumbnailJob {
            await job.value
            if Task.isCancelled { return }
        }
        guard heavyExports == 0, !Task.isCancelled, thumbnails[id] == nil, let photo = photos.first(where: { $0.id == id }) else { return }
        let job = Task(priority: .utility) { @MainActor in
            defer { thumbnailJob = nil }
            let url = thumbnailURL(photo)
            if let cached = await ThumbnailCache.read(url) {
                if let live = photos.first(where: { $0.id == id }), live.thumbnailRevision == photo.thumbnailRevision,
                   thumbnails[id] == nil { thumbnails[id] = UIImage(cgImage: cached) }
                return
            }
            do {
                try Task.checkCancellation()
                let data = try await self.data(for: photo, localPreviewOnly: true)
                try Task.checkCancellation()
                let bytes: Data?
                if photo.edited {
                    let engine = FilmEngine()
                    do {
                        let frame = try await engine.render(data: data, sourceID: id, recipe: photo.recipe, maxEdge: 480, priority: .thumbnail)
                        bytes = await ThumbnailCache.resize(frame.image)
                    } catch {
                        await engine.close()
                        throw error
                    }
                    await engine.close()
                } else {
                    bytes = try await RenderScheduler.shared.run(.thumbnail) { CaptureIngest.thumbnail(data) }
                }
                try Task.checkCancellation()
                guard let bytes, let current = photos.first(where: { $0.id == id }),
                      current.recipe == photo.recipe, current.thumbnailRevision == photo.thumbnailRevision,
                      thumbnails[id] == nil else { return }
                setThumbnail(bytes, id: id)
            } catch {
                // Missing or offline originals can be retried when the tile next appears.
            }
        }
        thumbnailJob = job
        await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
    }

    func startExport() {
        heavyExports += 1
        releaseCaches()
    }

    func finishExport() {
        heavyExports -= 1
        if heavyExports == 0 { thumbnails.resumeRequests() }
    }

    func releaseCaches() {
        thumbnailJob?.cancel()
        originals.removeAll()
        thumbnails.removeAll(reload: heavyExports == 0)
    }

    @discardableResult
    func forget(_ ids: Set<UUID>) async -> Bool {
        await beginWrite()
        defer { endWrite() }
        let removed = photos.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return true }
        let remaining = photos.filter { !ids.contains($0.id) }
        let thumbnailsToRemove = removed.map { thumbnailURL($0) }
        do {
            try await write(remaining, change: .remove(removed))
        } catch {
            message = "未能移除，本次选择和原件已保留。\(error.localizedDescription)"
            return false
        }
        if !ids.isDisjoint(with: batchUndo.keys) { batchUndo.removeAll() }
        for id in ids { originals[id] = nil; thumbnails[id] = nil }
        for url in thumbnailsToRemove { try? FileManager.default.removeItem(at: url) }
        if !repository.retiring.isEmpty { message = "部分原件待归档，重新打开图库时会继续处理。" }
        return true
    }

    func deletedPreview(_ item: DeletedPhoto) async -> UIImage? {
        let record = repository.previewSource(item)
        let data = try? await RenderScheduler.shared.run(.thumbnail) {
            let bytes = try await self.data(for: record, localPreviewOnly: true)
            try Task.checkCancellation()
            return CaptureIngest.thumbnail(bytes)
        }
        guard let data, !Task.isCancelled else { return nil }
        return UIImage(data: data)
    }

    func recoverDeleted(_ ids: Set<UUID>, permanently: Bool = false) async throws {
        await beginWrite()
        defer { endWrite() }
        try await write(photos, change: permanently ? .erase(ids) : .restore(ids))
        if repository.cleanupNeeded { message = "记录已更新，部分归档文件未能清理，请检查存储空间。" }
    }

    func commitCapture(_ record: PhotoRecord, thumbnailData: Data? = nil) async throws {
        await beginWrite()
        defer { endWrite() }
        if let existing = photos.first(where: { $0.id == record.id }) {
            guard existing.originalFile == record.originalFile else { throw EngineFailure(message: "拍摄标识已被占用") }
            return
        }
        do { try await write([record] + photos) }
        catch {
            message = "拍摄记录保存失败：\(error.localizedDescription)。原件已保留，可重试保存。"
            throw error
        }
        if let thumbnailData { setThumbnail(thumbnailData, id: record.id) }
    }

    #if DEBUG
    // Synchronous setup for isolated fixtures and legacy migration tests.
    func persistLibrary() throws { try repository.save(photos) }
    #endif

    /// Attaches an auto-developed frame as the record thumbnail without
    /// marking the record edited (auto-development is not a user edit).
    @discardableResult
    func attachDevelopedThumbnail(_ id: UUID, recipe: EditRecipe, image: UIImage) async -> Bool {
        await beginWrite()
        defer { endWrite() }
        guard let index = photos.firstIndex(where: { $0.id == id }) else { return false }
        var next = photos
        next[index].recipe = recipe
        next[index].thumbnailRevision = UUID()
        do {
            try await write(next)
            if let data = image.jpegData(compressionQuality: 0.75), let small = CaptureIngest.thumbnail(data) {
                setThumbnail(small, id: id)
            }
            return true
        } catch {
            message = "保存自动冲洗结果失败：\(error.localizedDescription)"
            return false
        }
    }

}

import SwiftUI
import ImageIO
import Photos
import UniformTypeIdentifiers

@MainActor @Observable final class EditorModel {
    private(set) var history: RecipeHistory
    private var savedHistory: RecipeHistory
    private(set) var saving = false
    private(set) var saveError: String?
    private(set) var exportStep: ExportStep?
    private(set) var cancellingExport = false
    @ObservationIgnored private var exportTask: Task<ExportResult, Error>?
    private(set) var image: UIImage?
    private(set) var original: UIImage?
    private(set) var histogram = RGBHistogram()
    private(set) var metadata = SourcePhotoMetadata()
    private(set) var busy = false
    private(set) var isExporting = false
    private(set) var error: String?
    private(set) var status = "准备胶片引擎"
    /// Render generations are independent of history revisions: unconfirmed
    /// drafts, cancellation, retry and export can all change the generation.
    private(set) var scheduleRevision: UInt64 = 0
    private(set) var renderedRevision: UInt64?
    private(set) var output: TemporaryExport?
    var exportURL: URL? { output?.url }
    private(set) var isSavingToPhotos = false
    private(set) var savedToPhotosURL: URL?
    private var data: Data?
    private var pending: Task<Void, Never>?
    private let engine = FilmEngine()
    /// Gallery/development preview size (CAM-12). Never limits the export,
    /// which always re-renders from the original at maxEdge 0.
    nonisolated static let validPreviewEdges = [1600, 1920, 2400, 2560]

    nonisolated static func configuredPreviewLongEdge(defaults: UserDefaults = .workshop) -> Int {
        let stored = defaults.integer(forKey: "PreviewLongEdge")
        return validPreviewEdges.contains(stored) ? stored : 1600
    }

    private var detailRequested = false
    private var previewLongEdge: Int {
        let base = Self.configuredPreviewLongEdge()
        return detailRequested ? min(3200, base * 2) : base
    }

    func requestDetail(_ zoom: CGFloat) {
        let detail = zoom > 1.25
        guard detail != detailRequested, !isExporting, !stopped else { return }
        detailRequested = detail
        if max(metadata.orientedWidth ?? 0, metadata.orientedHeight ?? 0) > Self.configuredPreviewLongEdge() {
            schedule()
        }
    }
    private var draft: RecipeHistory?
    private var gestureRecipe: EditRecipe?
    private var renderedRecipe: EditRecipe?
    private var stopped = false
    let record: PhotoRecord
    let store: WorkshopStore

    var recipe: EditRecipe { gestureRecipe ?? draft?.current ?? history.current }
    var isEditing: Bool { draft != nil }
    var canUndo: Bool { !(draft ?? history).undoStack.isEmpty || gestureRecipe.map { $0 != (draft ?? history).current } == true }
    var canRedo: Bool { !(draft ?? history).redoStack.isEmpty }
    var originalLocationDescription: String {
        if record.originalFile != nil { return "相机拍摄 · App 内原件" }
        if record.pickerFile != nil { return "系统照片库 · 本机导入副本" }
        if record.assetID != nil { return "系统照片库" }
        if record.bookmark != nil { return "文件引用" }
        return "未记录"
    }

    init(record: PhotoRecord, store: WorkshopStore) {
        self.record = record; self.store = store; history = .init(record.recipe)
        savedHistory = .init(record.recipe)
    }

    func refreshSavedRecipe() {
        guard !stopped, !saving, !isExporting, gestureRecipe == nil,
              recipe == savedHistory.current, history.current == savedHistory.current,
              let latest = store.photos.first(where: { $0.id == record.id })?.recipe,
              latest != savedHistory.current else { return }
        history = RecipeHistory(latest)
        savedHistory = history
        if isEditing { draft = history }
        discardExport()
        schedule()
    }

    func retryPreview() async {
        if data == nil { await load() } else { schedule() }
    }

    func load() async {
        guard data == nil, !stopped else { return }
        error = nil
        status = "读取原照片"
        do {
            let sourceData = try await store.data(for: record)
            guard !stopped, !Task.isCancelled else { return }
            let edge = previewLongEdge
            let preview = try await RenderScheduler.shared.run(.editor) {
                await Self.readOriginalPreview(sourceData, maxEdge: edge)
            }
            guard !stopped, !Task.isCancelled, data == nil else { return }
            data = sourceData
            metadata = preview.metadata
            await store.fillMissingCaptureDate(record.id, from: metadata)
            guard !stopped else { return }
            if let image = preview.image { original = UIImage(cgImage: image) }
            schedule()
        } catch {
            guard !stopped, !Task.isCancelled else { return }
            self.error = error.localizedDescription; status = "原照片读取失败"
        }
    }

    @concurrent static func readOriginalPreview(_ data: Data, maxEdge: Int) async -> (metadata: SourcePhotoMetadata, image: CGImage?) {
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let metadata = SourcePhotoMetadata.read(source, byteCount: data.count)
        guard let source, !Task.isCancelled else { return (metadata, nil) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return (metadata, CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
    }

    /// The view confirms/cancels the current tool before selecting another.
    /// Calling begin twice is harmless and does not erase the current draft.
    func beginTool() {
        guard draft == nil, !isExporting, !stopped else { return }
        draft = RecipeHistory(history.current)
    }

    func editingGesture(_ active: Bool) {
        if active {
            if gestureRecipe == nil { gestureRecipe = recipe }
        } else if let next = gestureRecipe {
            gestureRecipe = nil
            recordChange(next)
            schedule()
        }
    }

    private func recordChange(_ next: EditRecipe) {
        if draft != nil { draft?.update(next) }
        else { history.update(next) }
    }

    func change(_ edit: (inout EditRecipe) -> Void) {
        guard !saving, !isExporting, !stopped else { return }
        var next = recipe; edit(&next)
        guard next != recipe else { return }
        if gestureRecipe != nil { gestureRecipe = next }
        else { recordChange(next) }
        discardExport()
        schedule()
    }

    /// Assemble a candidate without consuming any undo/redo state. Only
    /// publish it after the index and its fallback have been written.
    @discardableResult
    func confirmTool() async -> Bool {
        guard !saving, !isExporting, !stopped else { return false }
        editingGesture(false)
        var candidate = history
        if let draft {
            for step in draft.undoStack.dropFirst() { candidate.update(step) }
            candidate.update(draft.current)
        }
        let next = candidate.current
        let wasEditing = isEditing
        saving = true
        defer { saving = false }
        do {
            if next != savedHistory.current {
                try await store.update(record.id, recipe: next, image: renderedRecipe == next ? image : nil, expected: savedHistory.current)
            }
            saveError = nil
            history = candidate
            savedHistory = candidate
            draft = nil
            if wasEditing, renderedRecipe != next || busy { schedule() }
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }

    func keepDraft() { saveError = nil }

    func discardUnsaved() {
        guard !saving else { return }
        saveError = nil
        if let latest = store.photos.first(where: { $0.id == record.id })?.recipe,
           latest != savedHistory.current {
            savedHistory = RecipeHistory(latest)
        }
        history = savedHistory
        draft = nil
        gestureRecipe = nil
        discardExport()
        schedule()
    }

    func cancelTool() {
        guard draft != nil, !isExporting, !stopped else { return }
        draft = nil; gestureRecipe = nil; discardExport()
        invalidateRequests()
        // Even if the currently displayed image already matches, the status
        // may still belong to a cancelled draft. Re-accept the cached frame.
        schedule()
    }

    /// Caller supplies only the defaults belonging to the selected tool;
    /// other physical and post-print settings remain intact.
    func resetTool(_ reset: (inout EditRecipe) -> Void) { change(reset) }

    func undo() {
        guard canUndo, !isExporting, !stopped else { return }
        editingGesture(false)
        if draft != nil { draft?.undo() } else { history.undo() }
        discardExport()
        schedule()
    }

    func redo() {
        guard canRedo, !isExporting, !stopped else { return }
        if draft != nil { draft?.redo() } else { history.redo() }
        discardExport()
        schedule()
    }

    private func invalidateRequests() {
        samplingGesture = false
        scheduleRevision &+= 1
        pending?.cancel(); pending = nil
        busy = false
    }

    /// A single in-flight render samples a continuous gesture. The final
    /// frame always goes through the normal, configured-resolution path.
    private var samplingGesture = false
    private func sampleGesture(_ data: Data) {
        guard !samplingGesture else { return }
        invalidateRequests()
        samplingGesture = true
        let generation = scheduleRevision
        busy = true
        error = nil
        status = "调整中…"
        pending = Task {
            do {
                while !Task.isCancelled, gestureRecipe != nil, generation == scheduleRevision {
                    try await Task.sleep(for: .milliseconds(65))
                    guard let latest = gestureRecipe else { return }
                    let frame = try await engine.render(data: data, sourceID: record.id, recipe: latest, maxEdge: 960)
                    try Task.checkCancellation()
                    guard !stopped, generation == scheduleRevision else { return }
                    if gestureRecipe == latest {
                        image = UIImage(cgImage: frame.image)
                        histogram = RGBHistogram.measure(frame.image)
                        renderedRecipe = nil
                        renderedRevision = nil
                        status = "快速预览 · 松手后精细冲洗"
                        break
                    }
                }
            } catch { /* The final render owns error reporting. */ }
            if generation == scheduleRevision {
                samplingGesture = false
                pending = nil
                busy = false
            }
        }
    }

    func schedule() {
        guard !isExporting, !stopped else { return }
        if let data, gestureRecipe != nil { sampleGesture(data); return }
        invalidateRequests()
        guard let data else { return }
        let requestedRecipe = recipe, generation = scheduleRevision
        busy = true; error = nil; status = "正在进行光谱胶片冲洗…"
        pending = Task {
            do {
                try await Task.sleep(for: .milliseconds(180))
                let output = try await engine.render(data: data, sourceID: record.id, recipe: requestedRecipe, maxEdge: previewLongEdge)
                try Task.checkCancellation()
                guard !stopped, scheduleRevision == generation, recipe == requestedRecipe else { return }
                image = UIImage(cgImage: output.image)
                histogram = RGBHistogram.measure(output.image)
                renderedRecipe = requestedRecipe; renderedRevision = generation; busy = false; pending = nil
                status = "预览 \(output.image.width) × \(output.image.height) · \(Int(output.elapsedMS)) ms" + (output.negativeReused ? " · 复用底片" : "")
                if !isEditing, history.current == requestedRecipe {
                    if history.current != savedHistory.current, !saving, saveError == nil {
                        await confirmTool()
                    } else if record.originalFile != nil, let image {
                        store.cachePreview(image, id: record.id, recipe: requestedRecipe)
                    }
                }
            } catch is CancellationError { /* A later generation owns the status. */ }
            catch {
                guard !stopped, !Task.isCancelled, scheduleRevision == generation, recipe == requestedRecipe else { return }
                busy = false; pending = nil; self.error = error.localizedDescription; status = "冲洗失败 · 当前参数尚未成像"
            }
        }
    }

    func stop() {
        guard !stopped else { return }
        // Parent UI explicitly confirms before normal navigation. If it fails
        // to do so, an unconfirmed tool is discarded, never silently saved.
        draft = nil; gestureRecipe = nil
        stopped = true; isExporting = false
        invalidateRequests()
        exportTask?.cancel()
        discardExport()
        data = nil
        image = nil
        original = nil
        let engine = engine
        Task { await engine.close() }
    }

    func discardExport() {
        if output != nil, let preview = image?.cgImage {
            status = "预览 \(preview.width) × \(preview.height)"
        }
        output = nil
        savedToPhotosURL = nil
    }

    func cancelExport() {
        guard let exportTask, isExporting else { return }
        cancellingExport = true
        status = "正在取消，等待当前步骤安全结束…"
        exportTask.cancel()
    }

    func export(signature: SignatureStamp? = nil, privacy: ExportPrivacy? = nil) async {
        guard let data, !busy, !saving, !isSavingToPhotos, !stopped else { return }
        invalidateRequests()
        let requestedRecipe = recipe, generation = scheduleRevision
        var preset = ExportRecipeStore().defaultRecipe
        if let privacy { preset.privacy = privacy; preset.includeMetadata = privacy != .none }
        let exportRecipe = preset
        busy = true
        isExporting = true
        error = nil
        output = nil
        savedToPhotosURL = nil
        exportStep = .queued
        status = ExportStep.queued.label
        store.startExport()
        defer {
            store.finishExport()
            exportTask = nil
            exportStep = nil
            cancellingExport = false
            if !stopped, scheduleRevision == generation { busy = false; isExporting = false }
        }
        let trace = ExportTrace()
        let progress: ExportProgress = { [weak self] step in
            trace.begin(step)
            Task { @MainActor [weak self] in
                guard let self, self.isExporting, !self.cancellingExport, self.scheduleRevision == generation,
                      step.rawValue > (self.exportStep?.rawValue ?? -1) else { return }
                self.exportStep = step
                self.status = step.label + "…"
            }
        }
        let task = Task { [engine, id = record.id] in
            try await engine.exportFile(data: data, sourceID: id, recipe: requestedRecipe, preset: exportRecipe,
                                        signature: signature, progress: progress)
        }
        exportTask = task
        do {
            let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try Task.checkCancellation()
            guard !stopped, scheduleRevision == generation, recipe == requestedRecipe else { trace.finish(.cancelled); return }
            if cancellingExport { throw CancellationError() }
            trace.finish(.ok)
            output = result.file
            let size = ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file)
            status = "已导出 \(result.width) × \(result.height) · \(size) · \(exportRecipe.summary)"
        } catch {
            trace.finish(error is CancellationError || cancellingExport ? .cancelled : .failed)
            guard !stopped, scheduleRevision == generation else { return }
            if error is CancellationError || cancellingExport {
                status = "已取消导出，编辑已保留"
            } else {
                self.error = error.localizedDescription
                status = "导出失败 · \(trace.current.metric.rawValue) · 可重试"
            }
        }
    }

    func finishSharing(_ file: TemporaryExport) {
        guard output === file else { return }
        output = nil
        status = "已分享"
    }

    func saveExportToPhotos() async {
        guard let file = output, !isSavingToPhotos, !stopped else { return }
        let url = file.url
        defer { withExtendedLifetime(file) {} }
        isSavingToPhotos = true
        error = nil
        defer { isSavingToPhotos = false }
        do {
            try await Self.addFileToPhotos(url)
            guard output === file, !stopped else { return }
            output = nil
            savedToPhotosURL = url
            status = "已存入系统相册"
        } catch {
            self.error = "存入系统相册失败：\(error.localizedDescription)"
        }
    }
}

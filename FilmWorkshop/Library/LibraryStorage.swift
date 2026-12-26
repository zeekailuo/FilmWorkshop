import Foundation

extension WorkshopStore {
    // MARK: - Storage (CAM-10)

    struct StorageReport: Equatable, Sendable {
        /// Bytes of the app-managed capture originals.
        var originals: Int64 = 0
        /// Bytes retired by record removal (kept until an explicit purge).
        var removedOriginals: Int64 = 0
        var importedOriginals: Int64 = 0
        /// Bytes of the rebuildable thumbnail cache.
        var thumbnails: Int64 = 0
        /// Bytes of the edit-record sidecar.
        var sidecar: Int64 = 0
        var total: Int64 { originals + importedOriginals + removedOriginals + thumbnails + sidecar }
    }

    // Both legacy <id>.jpg and <id>-<revision>.jpg are rebuildable.
    // A user-supplied JPEG, symlink or directory must never be swept up.
    private func isThumbnail(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "jpg" else { return false }
        let stem = url.deletingPathExtension().lastPathComponent
        guard UUID(uuidString: String(stem.prefix(36))) != nil,
              stem.count == 36 || (stem.count == 73 && stem.dropFirst(36).first == "-"
                  && UUID(uuidString: String(stem.suffix(36))) != nil) else { return false }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values?.isRegularFile == true && values?.isSymbolicLink != true
    }

    /// Real on-disk usage — no fixed numbers.
    func storageReport() -> StorageReport {
        var report = StorageReport()
        report.originals = directorySize(root.appendingPathComponent("Originals"), excluding: "Removed")
        report.importedOriginals = directorySize(root.appendingPathComponent("ImportedOriginals"))
        report.removedOriginals = directorySize(root.appendingPathComponent("Originals/Removed"))
        let thumbnails = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        for url in thumbnails where isThumbnail(url) {
            report.thumbnails += fileSize(url)
        }
        report.sidecar = thumbnails.filter { $0.pathExtension == "json" }.reduce(0) { $0 + fileSize($1) }
        return report
    }

    /// Removes the rebuildable thumbnail cache only. Records, originals,
    /// recipes and exports are untouched; visible thumbnails reload on demand.
    func clearThumbnailCache() {
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var removed = 0
        for url in items where isThumbnail(url) {
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        thumbnails.removeAll()
        message = removed > 0 ? "已清理 \(removed) 个缩略图缓存，将在查看时按需重建。" : "暂无缩略图缓存可清理。"
    }

    /// Trims oldest rebuildable `.jpg` thumbnail cache files so cache stays
    /// within the user's configured budget without ever touching originals,
    /// retired originals, or `Library.json` sidecars.
    @discardableResult
    func trimThumbnailCacheIfNeeded(limitBytes: Int64) -> Int {
        guard limitBytes > 0 else { return 0 }
        let items = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        struct CacheEntry {
            let url: URL
            let id: UUID?
            let size: Int64
            let modified: Date
        }
        var entries: [CacheEntry] = []
        var total: Int64 = 0
        for url in items where isThumbnail(url) {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate ?? .distantPast
            let id = UUID(uuidString: String(url.lastPathComponent.prefix(36)))
            entries.append(CacheEntry(url: url, id: id, size: size, modified: modified))
            total += size
        }
        guard total > limitBytes else { return 0 }
        entries.sort { $0.modified < $1.modified }
        var removedCount = 0
        for entry in entries {
            guard total > limitBytes else { break }
            if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                total -= entry.size
                removedCount += 1
                if let id = entry.id, thumbnailURL(id) == entry.url { thumbnails[id] = nil }
            }
        }
        return removedCount
    }

    /// Explicit bulk purge also covers archives from before recoverable rows.
    @discardableResult
    func purgeRemovedOriginals() async -> Int64 {
        await beginWrite()
        defer { endWrite() }
        guard recoveryNotice == nil else { return 0 }
        let directory = root.appendingPathComponent("Originals/Removed", isDirectory: true)
        let size = directorySize(directory)
        guard size > 0 else { return 0 }
        do {
            try await write(photos, change: .purgeArchives)
            let remaining = directorySize(directory)
            if remaining > 0 { message = "部分归档原件未能清理，请检查存储空间后重试。" }
            return max(0, size - remaining)
        } catch {
            message = "清除已移除原件失败：\(error.localizedDescription)"
            return 0
        }
    }

    private func directorySize(_ directory: URL, excluding name: String? = nil) -> Int64 {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) else { return 0 }
        var total: Int64 = 0
        for url in items {
            if let name, url.lastPathComponent == name { continue }
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                total += directorySize(url)
            } else {
                total += fileSize(url)
            }
        }
        return total
    }

    private func fileSize(_ url: URL) -> Int64 {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { Int64($0) } ?? 0
    }
}

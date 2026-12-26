import Foundation
import ImageIO

struct DeletedPhoto: Codable, Identifiable, Sendable {
    let record: PhotoRecord
    let deletedAt: Date
    var id: UUID { record.id }
}

/// The manifest and the list of unreferenced files awaiting retirement are
/// one atomic write. No original moves before that write commits.
struct LibraryRepository: Sendable {
    private struct Manifest: Codable {
        let version: Int
        let photos: [PhotoRecord]
        let retiring: Set<String>
        var deleted: [DeletedPhoto]?
        var archiveNames: [String: String]?
    }

    private struct UnsupportedVersion: LocalizedError {
        var errorDescription: String? { "图库由更新版本创建，请升级后再打开。" }
    }

    private let root: URL
    private var fm: FileManager { .default }
    private var index: URL { root.appendingPathComponent("Library.json") }
    private var backup: URL { root.appendingPathComponent("Library.backup.json") }
    private var lastRead: Data?
    // Ranges refer only to the last successfully committed bytes. Retain
    // the original value array by copy-on-write, never a second JSON buffer.
    private struct RowCache: Sendable {
        var records: [PhotoRecord] = []
        var slices: [UUID: (index: Int, range: Range<Int>)] = [:]
    }
    private var rowCache = RowCache()
    private(set) var retiring = Set<String>()
    private(set) var deleted: [DeletedPhoto] = []
    private var archiveNames: [String: String] = [:]
    private var archive: URL { root.appendingPathComponent("Originals/Removed", isDirectory: true) }
    private(set) var issue: String?
    private(set) var canRepair = false

    init(root: URL) { self.root = root }

    private func readIfPresent(_ file: URL) throws -> Data? {
        do { return try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    /// Unversioned arrays are the original v0 format. Retain the old bytes
    /// until the next intentional edit instead of migrating on launch.
    private mutating func parse(_ bytes: Data) throws -> (records: [PhotoRecord], invalid: Int, pending: Set<String>) {
        let decoder = JSONDecoder()
        if let manifest = try? decoder.decode(Manifest.self, from: bytes) {
            guard [1, 2].contains(manifest.version) else { throw UnsupportedVersion() }
            if Set(manifest.photos.map(\.id)).count == manifest.photos.count,
               manifest.retiring.allSatisfy(Self.managed) {
                try readTrash(manifest, active: manifest.photos)
                return (manifest.photos, 0, manifest.retiring)
            }
        } else if let legacy = try? decoder.decode([PhotoRecord].self, from: bytes),
                  Set(legacy.map(\.id)).count == legacy.count {
            return (legacy, 0, [])
        }
        // Only damaged indexes need the more expensive per-entry salvage.
        let json = try JSONSerialization.jsonObject(with: bytes)
        let rows: [Any]
        let pending: Set<String>
        if let legacy = json as? [Any] {
            rows = legacy
            pending = []
        } else if let object = json as? [String: Any] {
            guard let version = object["version"] as? Int, [1, 2].contains(version) else { throw UnsupportedVersion() }
            guard let list = object["photos"] as? [Any], let paths = object["retiring"] as? [String],
                  paths.allSatisfy(Self.managed) else { throw CocoaError(.fileReadCorruptFile) }
            rows = list
            pending = Set(paths)
        } else { throw CocoaError(.fileReadCorruptFile) }

        var ids = Set<UUID>()
        var records = [PhotoRecord]()
        for row in rows {
            guard let fields = row as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: fields),
                  let record = try? decoder.decode(PhotoRecord.self, from: data),
                  ids.insert(record.id).inserted else { continue }
            records.append(record)
        }
        if !rows.isEmpty, records.isEmpty { throw CocoaError(.fileReadCorruptFile) }
        if var fields = json as? [String: Any] {
            fields["photos"] = []
            let header = try decoder.decode(Manifest.self, from: JSONSerialization.data(withJSONObject: fields))
            try readTrash(header, active: records)
        }
        return (records, rows.count - records.count, pending)
    }

    private mutating func readTrash(_ header: Manifest, active: [PhotoRecord]) throws {
        guard header.version == 2 else { return }
        guard let rows = header.deleted, let names = header.archiveNames,
              Set(rows.map(\.id)).count == rows.count,
              Set(rows.map(\.id)).isDisjoint(with: active.map(\.id)),
              names.keys.allSatisfy(Self.managed),
              Set(names.values).count == names.count,
              names.values.allSatisfy({ !$0.contains("/") && !["", ".", ".."].contains($0) }),
              Set(names.keys).isSubset(of: Self.references(rows.map(\.record)).union(header.retiring))
        else { throw CocoaError(.fileReadCorruptFile) }
        deleted = rows
        archiveNames = names
    }

    mutating func load() -> [PhotoRecord] {
        let timer = WorkshopDiagnostics.Span(.library)
        defer { timer.end(issue == nil ? .ok : .failed) }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            lastRead = try readIfPresent(index)
            guard let bytes = lastRead else {
                if try readIfPresent(backup) != nil { throw CocoaError(.fileReadNoSuchFile) }
                return []
            }
            let result = try parse(bytes)
            retiring = result.pending
            if result.invalid > 0 {
                issue = "图库中有 \(result.invalid) 条记录无法读取。已保留原索引，可查看 \(result.records.count) 条有效记录。"
                canRepair = !result.records.isEmpty
            } else {
                finishRetirement(referencing: result.records)
            }
            return result.records
        } catch is UnsupportedVersion {
            issue = UnsupportedVersion().errorDescription
        } catch {
            issue = "图库索引读取失败，已暂停写入。\(error.localizedDescription)"
            if let saved = try? Data(contentsOf: backup), let result = try? parse(saved), result.invalid == 0 {
                // A previous generation may still reference retired files.
                // Never execute its move list when the active index is unreadable.
                issue = "图库索引不可用，正查看备份中的 \(result.records.count) 条记录。"
                canRepair = true
                return result.records
            }
        }
        return []
    }

    mutating func save(_ photos: [PhotoRecord], removed: [PhotoRecord] = [],
                       keeping: [DeletedPhoto]? = nil, repair: Bool = false) throws {
        let timer = WorkshopDiagnostics.Span(.save)
        var committed = false
        defer { timer.end(committed ? .ok : .failed) }
        let trash = removed.map { DeletedPhoto(record: $0, deletedAt: .now) } + (keeping ?? deleted)
        guard Set(trash.map(\.id)).count == trash.count,
              Set(trash.map(\.id)).isDisjoint(with: photos.map(\.id)) else {
            throw EngineFailure(message: "最近删除中有重复记录，已取消写入。")
        }
        guard Set(photos.map(\.id)).count == photos.count else {
            throw EngineFailure(message: "图库中存在重复的记录标识，已取消写入。")
        }
        guard issue == nil || (repair && canRepair) else { throw EngineFailure(message: issue ?? "图库只读") }
        let old = try readIfPresent(index)
        guard old == lastRead else { throw EngineFailure(message: "图库已发生变化，请重新打开后再保存。") }
        let live = Self.references(photos)
        let removedPaths = Self.references(removed).filter(Self.managed)
        let pending = retiring.union(removedPaths).subtracting(live)
        let retained = Self.references(trash.map(\.record)).union(pending).subtracting(live)
        var names = archiveNames.filter { retained.contains($0.key) }
        var reserved = Set(names.values)
        for path in pending where names[path] == nil {
            let basename = root.appendingPathComponent(path).lastPathComponent
            let name = reserved.contains(basename) || fm.fileExists(atPath: archive.appendingPathComponent(basename).path)
                ? UUID().uuidString + "-" + basename : basename
            reserved.insert(name)
            names[path] = name
        }
        let (next, cache) = try encode(photos, pending: pending, trash: trash, names: names)
        if let old {
            let copy = repair ? root.appendingPathComponent("Library.damaged-\(UUID()).json") : backup
            try old.write(to: copy, options: .atomic)
        }
        try next.write(to: index, options: .atomic)
        // Seed a fallback for the first write. Never let the fallback
        // resurrect records whose originals have just been retired.
        if old == nil || repair || !removed.isEmpty || keeping != nil {
            try? next.write(to: backup, options: .atomic)
        }
        committed = true
        deleted = trash
        archiveNames = names
        lastRead = next
        rowCache = cache
        issue = nil
        canRepair = false
        retiring = pending
        finishRetirement(referencing: photos)
    }

    static func references(_ photos: [PhotoRecord]) -> Set<String> {
        Set(photos.flatMap { [$0.originalFile, $0.pickerFile].compactMap { $0 } })
    }

    private static func managed(_ path: String) -> Bool {
        let parts = path.components(separatedBy: "/")
        return parts.count == 2 && ["Originals", "ImportedOriginals"].contains(parts[0])
            && !["", ".", "..", "Removed"].contains(parts[1])
    }

    private func encode(_ photos: [PhotoRecord], pending: Set<String>,
                        trash: [DeletedPhoto], names: [String: String]) throws -> (Data, RowCache) {
        let encoder = JSONEncoder()
        guard photos.count >= 500 else {
            let manifest = Manifest(version: 2, photos: photos, retiring: pending, deleted: trash, archiveNames: names)
            return (try encoder.encode(manifest), RowCache())
        }

        // Same v2 JSON schema at either size. Encode every user field with
        // Codable. Only the fixed envelope and delimiters are assembled here.
        struct Header: Encodable {
            let version = 2
            let retiring: Set<String>
            let deleted: [DeletedPhoto]
            let archiveNames: [String: String]
        }
        var bytes = try encoder.encode(Header(retiring: pending, deleted: trash, archiveNames: names))
        guard bytes.popLast() == 0x7d else { throw CocoaError(.fileWriteUnknown) }
        bytes.reserveCapacity(lastRead?.count ?? bytes.count)
        bytes.append(contentsOf: #","photos":["#.utf8)
        var cache = RowCache(records: photos)
        cache.slices.reserveCapacity(photos.count)
        for (index, record) in photos.enumerated() {
            if index > 0 { bytes.append(0x2c) }
            let start = bytes.count
            if let old = lastRead, let entry = rowCache.slices[record.id],
               rowCache.records[entry.index] == record {
                bytes.append(old[entry.range])
            } else {
                bytes.append(try encoder.encode(record))
            }
            cache.slices[record.id] = (index, start..<bytes.count)
        }
        bytes.append(contentsOf: "]}".utf8)
        return (bytes, cache)
    }

    private func sameFile(_ a: URL, _ b: URL) -> Bool {
        guard let lhs = try? fm.attributesOfItem(atPath: a.path),
              let rhs = try? fm.attributesOfItem(atPath: b.path),
              let inode = lhs[.systemFileNumber] as? NSNumber, let device = lhs[.systemNumber] as? NSNumber,
              lhs[.type] as? FileAttributeType == .typeRegular,
              rhs[.type] as? FileAttributeType == .typeRegular else { return false }
        return inode == rhs[.systemFileNumber] as? NSNumber && device == rhs[.systemNumber] as? NSNumber
    }

    private mutating func finishRetirement(referencing photos: [PhotoRecord]) {
        retiring.subtract(Self.references(photos))
        for path in retiring {
            let source = root.appendingPathComponent(path)
            guard fm.fileExists(atPath: source.path) else { retiring.remove(path); continue }
            do {
                try fm.createDirectory(at: archive, withIntermediateDirectories: true)
                var target = archive.appendingPathComponent(archiveNames[path] ?? source.lastPathComponent)
                if fm.fileExists(atPath: target.path) {
                    // Restore interrupted after linking the original but before
                    // committing the active row. Keep the archived link only.
                    if sameFile(source, target), archiveNames[path] != nil {
                        try fm.removeItem(at: source)
                        retiring.remove(path)
                        continue
                    }
                    // Another file arrived between committing the intent and retrying it.
                    // Durably redirect the move before touching either original.
                    target = archive.appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent)
                    var names = archiveNames
                    names[path] = target.lastPathComponent
                    guard try readIfPresent(index) == lastRead else { continue }
                    let (bytes, cache) = try encode(photos, pending: retiring, trash: deleted, names: names)
                    try bytes.write(to: index, options: .atomic)
                    lastRead = bytes
                    rowCache = cache
                    archiveNames = names
                    try? bytes.write(to: backup, options: .atomic)
                }
                try fm.moveItem(at: source, to: target)
                retiring.remove(path)
            } catch { /* Retry the durable intent on the next open. */ }
        }
    }

    func previewSource(_ item: DeletedPhoto) -> PhotoRecord {
        var record = item.record
        if let path = record.pickerFile ?? record.originalFile, !retiring.contains(path),
           let name = archiveNames[path] {
            record.pickerFile = "Originals/Removed/" + name
        }
        return record
    }

    enum Change: Sendable {
        case save, remove([PhotoRecord]), restore(Set<UUID>), erase(Set<UUID>), purgeArchives, repair
    }

    @concurrent func applying(_ change: Change, to records: [PhotoRecord]) async throws -> (Self, [PhotoRecord]) {
        var next = self
        next.cleanupNeeded = false
        var photos = records
        switch change {
        case .save: try next.save(photos)
        case .repair: try next.save(photos, repair: true)
        case .remove(let removed): try next.save(photos, removed: removed)
        case .restore(let ids): try next.take(ids, restore: true, photos: &photos)
        case .erase(let ids): try next.take(ids, restore: false, photos: &photos)
        case .purgeArchives:
            // Even a pre-v2 archive without corresponding deleted rows must
            // not be swept by a stale instance of the store.
            guard issue == nil, try readIfPresent(index) == lastRead else {
                throw EngineFailure(message: "图库已变化，请重新打开后再清理。")
            }
            let live = Self.references(photos)
            let ids = Set(deleted.filter { !Self.references([$0.record]).subtracting(live).isEmpty }.map(\.id))
            try next.take(ids, restore: false, photos: &photos)
            if fm.fileExists(atPath: archive.path) {
                do { try fm.removeItem(at: archive); next.cleanupNeeded = false }
                catch { next.cleanupNeeded = true }
            }
        }
        return (next, photos)
    }

    private mutating func take(_ ids: Set<UUID>, restore: Bool, photos: inout [PhotoRecord]) throws {
        let selected = deleted.filter { ids.contains($0.id) }.map(\.record)
        guard !selected.isEmpty else { return }
        let keep = deleted.filter { !ids.contains($0.id) }
        let paths = Self.references(selected).filter(Self.managed)
        let live = Self.references(photos)
        let shared = Self.references(keep.map(\.record))
        var installed: [URL] = []
        var obsolete: [URL] = []
        do {
            for path in paths.subtracting(live) {
                if !restore && shared.contains(path) { continue }
                let destination = root.appendingPathComponent(path)
                let archived = archiveNames[path].map { archive.appendingPathComponent($0) }
                if retiring.contains(path) {
                    guard restore, fm.fileExists(atPath: destination.path) else {
                        throw EngineFailure(message: "原件仍在等待归档，请检查存储空间后重新打开图库。")
                    }
                    continue
                }
                guard let archived else { throw EngineFailure(message: "找不到对应的归档记录，已保留所选项目。") }
                if restore {
                    guard fm.fileExists(atPath: archived.path) else { throw EngineFailure(message: "归档原件缺失，已保留记录。") }
                    try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: destination.path) {
                        guard fm.contentsEqual(atPath: archived.path, andPath: destination.path) else {
                            throw EngineFailure(message: "已有同名原件，未覆盖文件。")
                        }
                    } else {
                        // Keep the archive valid until the new index commits.
                        try fm.linkItem(at: archived, to: destination)
                        installed.append(destination)
                    }
                }
                obsolete.append(archived)
            }
            if restore { photos.insert(contentsOf: selected, at: 0) }
            try save(photos, keeping: keep)
        } catch {
            for url in installed { try? fm.removeItem(at: url) }
            throw error
        }
        for url in obsolete where fm.fileExists(atPath: url.path) {
            do { try fm.removeItem(at: url) }
            catch { cleanupNeeded = true }
        }
    }

    private(set) var cleanupNeeded = false

    @concurrent static func open(root: URL) async -> (Self, [PhotoRecord], String?) {
        var repo = Self(root: root)
        var records = repo.load()
        let notice = repo.recover(&records)
        return (repo, records, notice)
    }

    mutating func recover(_ photos: inout [PhotoRecord]) -> String? {
        guard issue == nil || photos.isEmpty else { return nil }
        let folder = root.appendingPathComponent("Originals", isDirectory: true)
        let references = Self.references(photos + deleted.map(\.record)).union(retiring)
        var known = Set(photos.map(\.id) + deleted.map(\.id))
        var recovered: [PhotoRecord] = []
        for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
            let path = "Originals/" + file.lastPathComponent
            guard !references.contains(path), file.lastPathComponent != "Removed",
                  let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 0 else { continue }
            let record = CaptureIngest.pending(file: file, root: root)
                ?? PhotoRecord(name: "已恢复拍摄 \(recovered.count + 1)", format: file.pathExtension.uppercased(), originalFile: path)
            if known.insert(record.id).inserted { recovered.append(record) }
        }
        photos.insert(contentsOf: recovered.sorted { $0.modified > $1.modified }, at: 0)
        guard issue == nil else { return nil }
        if !recovered.isEmpty {
            do { try save(photos) }
            catch { return "原件已保留，重建索引失败。\(error.localizedDescription)" }
        }
        CaptureIngest.cleanPending(root: root, saved: known)
        return recovered.isEmpty ? nil : "已恢复 \(recovered.count) 份未登记的拍摄原件。"
    }
}

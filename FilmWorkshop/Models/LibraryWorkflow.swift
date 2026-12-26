import Foundation
import UniformTypeIdentifiers
import UIKit

// Adapted from SpektraLab v2.4.2 MacImageQuery and Model/SettingsClipboard.swift.
// GPL-3.0-or-later. PhotoRecord and EditRecipe own the iOS fields.
enum PhotoFilter: Hashable, Sendable {
    case all, edited, favorite, captured, imported, raw, film(String)

    func includes(_ photo: PhotoRecord) -> Bool {
        switch self {
        case .all: true
        case .edited: photo.edited
        case .favorite: photo.favorite == true
        case .captured: photo.originalFile != nil
        case .imported: photo.originalFile == nil
        case .raw: UTType(filenameExtension: photo.format.lowercased())?.conforms(to: .rawImage) == true
        case .film(let id): photo.recipe.film.stockID == id
        }
    }

    func title(in catalog: FilmCatalog) -> String {
        switch self {
        case .all: "全部"
        case .edited: "已编辑"
        case .favorite: "收藏"
        case .captured: "相机拍摄"
        case .imported: "导入"
        case .raw: "RAW"
        case .film(let id): catalog.stock(id)?.name ?? id
        }
    }
}

enum PhotoSort: String, CaseIterable, Sendable {
    case modified = "最近编辑", taken = "拍摄日期", added = "添加日期", name = "名称"

    func ordered(_ photos: [PhotoRecord], descending: Bool) -> [PhotoRecord] {
        func date(_ p: PhotoRecord) -> Date? {
            switch self {
            case .added: p.addedAt
            case .taken: p.takenAt
            default: p.modified
            }
        }
        return photos.sorted { a, b in
            if self == .name {
                let order = a.name.localizedStandardCompare(b.name)
                return descending ? order == .orderedDescending : order == .orderedAscending
            }
            guard let left = date(a) else { return false }
            guard let right = date(b) else { return true }
            return descending ? left > right : left < right
        }
    }
}

struct LibraryQuery: Equatable, Sendable {
    let revision: UInt64
    let filter: PhotoFilter
    let search: String
    let sort: PhotoSort
    let descending: Bool

    struct Page: Sendable {
        var records: [PhotoRecord] = []
        var counts: [PhotoFilter: Int] = [:]
        var films: [String] = []
    }

    @concurrent func run(_ photos: [PhotoRecord]) async throws -> Page {
        var counts: [PhotoFilter: Int] = [.all: photos.count]
        var raw: [String: Bool] = [:]
        var films = Set<String>()
        var records: [PhotoRecord] = []
        records.reserveCapacity(photos.count)
        for (index, record) in photos.enumerated() {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            if record.edited { counts[.edited, default: 0] += 1 }
            if record.favorite == true { counts[.favorite, default: 0] += 1 }
            counts[record.originalFile == nil ? .imported : .captured, default: 0] += 1
            let isRaw = raw[record.format] ?? PhotoFilter.raw.includes(record)
            raw[record.format] = isRaw
            if isRaw { counts[.raw, default: 0] += 1 }
            let stock = record.recipe.film.stockID
            films.insert(stock)
            counts[.film(stock), default: 0] += 1
            if filter == .raw ? isRaw : filter.includes(record),
               search.isEmpty || record.name.localizedCaseInsensitiveContains(search) {
                records.append(record)
            }
        }
        try Task.checkCancellation()
        return Page(records: sort.ordered(records, descending: descending), counts: counts, films: films.sorted())
    }
}

enum RecipeGroup: String, CaseIterable {
    case stock = "胶片与相纸", exposure = "曝光", filters = "冲印滤色", effects = "胶片效果",
         edge = "片边与日期", grade = "成片调色"
}

struct RecipeClip {
    let name: String
    let settings: EditRecipe
    let groups: Set<RecipeGroup>

    func applied(to target: EditRecipe) -> EditRecipe {
        var result = target
        if groups.contains(.stock) {
            result.film = settings.film
            result.autoMatch = settings.autoMatch
            result.print.paperID = settings.print.paperID
            result.print.scanFilm = settings.print.scanFilm
            result.print.neutralC = settings.print.neutralC
            result.print.neutralM = settings.print.neutralM
            result.print.neutralY = settings.print.neutralY
        }
        if groups.contains(.exposure) {
            result.exposure = settings.exposure
            result.print.exposure = settings.print.exposure
        }
        if groups.contains(.filters) {
            result.print.magenta = settings.print.magenta
            result.print.yellow = settings.print.yellow
        }
        if groups.contains(.effects) {
            result.grain = settings.grain
            result.halation = settings.halation
            result.glare = settings.glare
            result.dir = settings.dir
            result.gamma = settings.gamma
            result.preflash = settings.preflash
            result.filmFormatMM = settings.filmFormatMM
        }
        if groups.contains(.edge) {
            result.border = settings.border
            result.borderFormat = settings.borderFormat
            result.fog = settings.fog
            result.leaks = settings.leaks
            result.dateEnabled = settings.dateEnabled
            result.dateText = settings.dateText
            result.dateSize = settings.dateSize
            result.dateEV = settings.dateEV
            result.dateCorner = settings.dateCorner
        }
        if groups.contains(.grade) { result.grade = settings.grade }
        return result
    }
}

extension WorkshopStore {
    func toggleFavorite(_ ids: Set<UUID>, enabled: Bool) async {
        await beginWrite()
        defer { endWrite() }
        var next = photos
        for i in photos.indices where ids.contains(photos[i].id) { next[i].favorite = enabled }
        _ = await saveChanges(next)
    }

    func saveChanges(_ records: [PhotoRecord]) async -> Bool {
        do { try await write(records); return true }
        catch {
            message = "保存图库修改失败：\(error.localizedDescription)"
            return false
        }
    }

    func pasteSettings(to ids: Set<UUID>) async {
        guard let clip = settingsClip else { return }
        await beginWrite()
        defer { endWrite() }
        var records = photos
        var undo: [UUID: PhotoRecord] = [:]
        for i in photos.indices where ids.contains(photos[i].id) {
            let photo = photos[i]
            let next = clip.applied(to: photo.recipe)
            guard next != photo.recipe else { continue }
            undo[photo.id] = photo
            records[i].recipe = next
            records[i].edited = true
            records[i].modified = .now
            records[i].thumbnailRevision = UUID()
        }
        guard !undo.isEmpty else { message = "选中的照片已经使用这些设置。"; return }
        guard await saveChanges(records) else { return }
        batchUndo = undo
        for id in undo.keys { thumbnails[id] = nil }
    }

    func undoPaste() async {
        guard !batchUndo.isEmpty else { return }
        await beginWrite()
        defer { endWrite() }
        var records = photos
        for i in photos.indices {
            guard let old = batchUndo[photos[i].id] else { continue }
            records[i].recipe = old.recipe
            records[i].edited = old.edited
            records[i].modified = old.modified
            records[i].thumbnailRevision = UUID()
        }
        guard await saveChanges(records) else { return }
        for id in batchUndo.keys { thumbnails[id] = nil }
        batchUndo = [:]
    }

    func tableSize(for id: UUID) -> CGSize? {
        guard let photo = photos.first(where: { $0.id == id }) else { return nil }
        let image = thumbnails[id]?.size
        let aspect = image.map { $0.width / max(1, $0.height) } ?? photo.thumbnailAspect ?? 1
        let long = max(1, photo.recipe.filmFormatMM)
        return aspect >= 1 ? CGSize(width: long, height: long / aspect) : CGSize(width: long * aspect, height: long)
    }

    func loadTable() throws -> LightTableModel {
        let url = root.appendingPathComponent("lighttable.json")
        if FileManager.default.fileExists(atPath: url.path) {
            let stored = try JSONDecoder().decode(StoredTable.self, from: Data(contentsOf: url))
            guard stored.schemaVersion <= 2 else { throw EngineFailure(message: "此观片台由更新版本保存。") }
            return stored.model(portrait: stored.portrait, size: tableSize(for:))
        }
        var table = LightTableModel()
        table.orient(portrait: true)
        return table
    }

    func saveTable(_ table: LightTableModel) throws {
        try JSONEncoder().encode(StoredTable(table)).write(to: root.appendingPathComponent("lighttable.json"), options: .atomic)
    }
}

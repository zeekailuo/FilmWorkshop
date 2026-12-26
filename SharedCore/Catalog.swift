import Foundation

struct Stock: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let brand: String
    let iso: Int?
    let stage: String
    let kind: String
    let targetPrint: String?
    let resource: String
    let source: String
    var isPositive: Bool { kind == "positive" }
    var category: String {
        switch kind { case "bw": "黑白"; case "positive": "正片"; case "cine": "电影"; default: "负片" }
    }
}

struct FilmBrandGroup: Identifiable {
    let isPositive: Bool
    let brand: String
    let films: [Stock]
    var title: String { "\(isPositive ? "正片" : "负片") · \(brand)" }
    var id: String { title }
}

struct FilmCatalog: Codable, Sendable {
    let stocks: [Stock]
    var neutralFilters: [String: [String: [String: [Double]]]] = [:]
    var films: [Stock] { stocks.filter { $0.stage == "filming" } }
    var papers: [Stock] { stocks.filter { $0.stage == "printing" } }
    func filmGroups(matching include: (Stock) -> Bool = { _ in true }) -> [FilmBrandGroup] {
        let matching = films.filter(include)
        return [true, false].flatMap { positive in
            let brands = Dictionary(grouping: matching.filter { $0.isPositive == positive }, by: \.brand)
            return brands.sorted { $0.key < $1.key }.map { brand, films in
                FilmBrandGroup(isPositive: positive, brand: brand, films: films)
            }
        }
    }
    func printName(for recipe: EditRecipe) -> String {
        recipe.print.scanFilm ? "直接扫描胶片" : stock(recipe.print.paperID)?.name ?? recipe.print.paperID
    }
    func stock(_ id: String) -> Stock? { stocks.first { $0.id == id } }
    static func load(bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(forResource: "Catalog", withExtension: "json", subdirectory: "WorkshopResources") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
    func recommendation(for film: Stock) -> PrintConfiguration {
        var result = configuration(paperID: film.targetPrint ?? (film.kind == "bw" ? "ilford_multigrade_iv_rc" : "kodak_portra_endura"), filmID: film.id)
        result.scanFilm = film.isPositive
        return result
    }
    func configuration(paperID: String, filmID: String) -> PrintConfiguration {
        var result = PrintConfiguration(paperID: paperID)
        let base = filmID == "cinestill_800t" ? "kodak_vision3_500t" : filmID
        if let pack = neutralFilters[paperID]?["TH-KG3"]?[base], pack.count == 3 {
            result.neutralC = pack[0]; result.neutralM = pack[1]; result.neutralY = pack[2]
        }
        return result
    }
}

struct FilmSelection: Codable, Equatable, Sendable {
    var stockID = "kodak_portra_400"
}
struct PrintConfiguration: Codable, Equatable, Sendable {
    var paperID = "kodak_portra_endura"
    var scanFilm = false
    var exposure = 1.0
    var magenta = 0.0
    var yellow = 0.0
    var neutralC = 0.0
    var neutralM = 65.0
    var neutralY = 55.0
}
struct EditRecipe: Codable, Equatable, Sendable {
    var film = FilmSelection()
    var print = PrintConfiguration()
    var autoMatch = true
    var exposure = 0.0
    var grain = 1.0
    var halation = 1.0
    var dir = 1.0
    var gamma = 1.0
    var border = false
    var borderFormat = "135"
    /// Position of the film-gate crop window along the trimmed axis
    /// (0 leading … 0.5 centre … 1 trailing). Product-side only: it shapes
    /// the engine input for gate-conformant renders and never alters the
    /// original file. See FilmGate.
    var borderCropOffset = 0.5
    var fog = 0.0
    var leaks = 0.0
    var dateEnabled = false
    var dateText = "26 11 01"
    var dateSize = 1.0
    var dateEV = 0.0
    var dateCorner = "br"
    var quarterTurns = 0
    var filmFormatMM = 36.0
    var preflash = 0.0
    var glare = 1.0
    var grade = GradeAdjustments()

    mutating func selectFilm(_ stock: Stock, catalog: FilmCatalog) {
        film.stockID = stock.id
        if autoMatch {
            let rec = catalog.recommendation(for: stock)
            print.paperID = rec.paperID
            print.scanFilm = rec.scanFilm
            print.neutralC = rec.neutralC; print.neutralM = rec.neutralM; print.neutralY = rec.neutralY
        }
    }
    mutating func selectPaper(_ id: String, catalog: FilmCatalog? = nil) {
        if let config = catalog?.configuration(paperID: id, filmID: film.stockID) {
            print.neutralC = config.neutralC; print.neutralM = config.neutralM; print.neutralY = config.neutralY
        }
        print.paperID = id
        print.scanFilm = false
        autoMatch = false
    }
    mutating func recommend(catalog: FilmCatalog) {
        guard let stock = catalog.stock(film.stockID) else { return }
        let rec = catalog.recommendation(for: stock)
        print.paperID = rec.paperID; print.scanFilm = rec.scanFilm; autoMatch = true
        print.neutralC = rec.neutralC; print.neutralM = rec.neutralM; print.neutralY = rec.neutralY
    }
    // Complete persisted state. FilmEngine computes a delta against the last
    // successful application so print edits do not invalidate shoot caches.
    func wire() -> [String: Any] {
        wire(previewLongEdge: 1600)
    }

    func wire(previewLongEdge: Int) -> [String: Any] {
        let clampedPreview = min(max(previewLongEdge, 800), 8192)
        return ["film_stock": film.stockID, "print_stock": print.paperID,
         "scan_film": print.scanFilm, "exposure_compensation_ev": exposure,
         "grain_active": grain > 0, "grain_amount": grain,
         "halation_active": halation > 0, "halation_amount": halation,
         "dir_couplers_active": dir > 0, "dir_couplers_amount": dir,
         "density_curve_gamma": gamma, "print_exposure": print.exposure,
         "m_filter_shift": print.magenta, "y_filter_shift": print.yellow,
         "filter_shift_scale": 40.0, "c_filter_neutral": print.neutralC,
         "m_filter_neutral": print.neutralM, "y_filter_neutral": print.neutralY,
         "input_color_space": "sRGB", "input_cctf_decoding": false,
         "output_color_space": "sRGB", "output_cctf_encoding": true,
         "preview_long_edge": clampedPreview, "overscan_active": border,
         "overscan_format": borderFormat, "overscan_mode": "strip",
         "overscan_fog": fog, "overscan_leaks": leaks,
         "date_imprint_active": dateEnabled, "date_imprint_text": dateText,
         "date_imprint_size": dateSize, "date_imprint_ev": dateEV,
         "date_imprint_corner": dateCorner, "geometry_quarter_turns": quarterTurns]
            .merging(["film_format_mm": filmFormatMM, "preflash_exposure": preflash,
                      "glare_active": glare > 0, "glare_amount": glare]) { _, new in new }
    }
}

// Preserve every v0.1 sidecar when adding physical format and Layer 2.
extension EditRecipe {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case film, print, autoMatch, exposure, grain, halation, dir, gamma, border, borderFormat
        case borderCropOffset
        case fog, leaks, dateEnabled, dateText, dateSize, dateEV, dateCorner, quarterTurns
        case filmFormatMM, preflash, glare, grade
    }
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        film = try c.decodeIfPresent(FilmSelection.self, forKey: .film) ?? film
        print = try c.decodeIfPresent(PrintConfiguration.self, forKey: .print) ?? print
        autoMatch = try c.decodeIfPresent(Bool.self, forKey: .autoMatch) ?? autoMatch
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? exposure
        grain = try c.decodeIfPresent(Double.self, forKey: .grain) ?? grain
        halation = try c.decodeIfPresent(Double.self, forKey: .halation) ?? halation
        dir = try c.decodeIfPresent(Double.self, forKey: .dir) ?? dir
        gamma = try c.decodeIfPresent(Double.self, forKey: .gamma) ?? gamma
        border = try c.decodeIfPresent(Bool.self, forKey: .border) ?? border
        borderFormat = try c.decodeIfPresent(String.self, forKey: .borderFormat) ?? borderFormat
        borderCropOffset = try c.decodeIfPresent(Double.self, forKey: .borderCropOffset) ?? borderCropOffset
        fog = try c.decodeIfPresent(Double.self, forKey: .fog) ?? fog
        leaks = try c.decodeIfPresent(Double.self, forKey: .leaks) ?? leaks
        dateEnabled = try c.decodeIfPresent(Bool.self, forKey: .dateEnabled) ?? dateEnabled
        dateText = try c.decodeIfPresent(String.self, forKey: .dateText) ?? dateText
        dateSize = try c.decodeIfPresent(Double.self, forKey: .dateSize) ?? dateSize
        dateEV = try c.decodeIfPresent(Double.self, forKey: .dateEV) ?? dateEV
        dateCorner = try c.decodeIfPresent(String.self, forKey: .dateCorner) ?? dateCorner
        quarterTurns = try c.decodeIfPresent(Int.self, forKey: .quarterTurns) ?? quarterTurns
        filmFormatMM = try c.decodeIfPresent(Double.self, forKey: .filmFormatMM) ?? 35.0
        preflash = try c.decodeIfPresent(Double.self, forKey: .preflash) ?? preflash
        glare = try c.decodeIfPresent(Double.self, forKey: .glare) ?? glare
        grade = try c.decodeIfPresent(GradeAdjustments.self, forKey: .grade) ?? grade
    }
}

struct RecipeHistory: Sendable {
    private(set) var current = EditRecipe()
    private(set) var undoStack: [EditRecipe] = []
    private(set) var redoStack: [EditRecipe] = []
    private(set) var revision: UInt64 = 0
    init(_ recipe: EditRecipe = .init()) { current = recipe }
    mutating func update(_ recipe: EditRecipe) {
        guard recipe != current else { return }
        undoStack.append(current); if undoStack.count > 100 { undoStack.removeFirst() }
        redoStack.removeAll(); current = recipe; revision &+= 1
    }
    mutating func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(current); current = previous; revision &+= 1
    }
    mutating func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(current); current = next; revision &+= 1
    }
}

// Recipe files written by early v0.1 builds lack the explicit neutral pack.
// Keep the original engine defaults when upgrading those sidecars.
extension PrintConfiguration {
    private enum CodingKeys: String, CodingKey {
        case paperID, scanFilm, exposure, magenta, yellow, neutralC, neutralM, neutralY
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        paperID = try c.decodeIfPresent(String.self, forKey: .paperID) ?? paperID
        scanFilm = try c.decodeIfPresent(Bool.self, forKey: .scanFilm) ?? scanFilm
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? exposure
        magenta = try c.decodeIfPresent(Double.self, forKey: .magenta) ?? magenta
        yellow = try c.decodeIfPresent(Double.self, forKey: .yellow) ?? yellow
        neutralC = try c.decodeIfPresent(Double.self, forKey: .neutralC) ?? neutralC
        neutralM = try c.decodeIfPresent(Double.self, forKey: .neutralM) ?? neutralM
        neutralY = try c.decodeIfPresent(Double.self, forKey: .neutralY) ?? neutralY
    }
}

import Foundation

extension UserDefaults {
    #if DEBUG
    // Hosted unit tests launch the app too. Keep its initial gallery and camera
    // preferences separate from the owner's library and from UI test fixtures.
    static let isWorkshopUnitTestHost = !ProcessInfo.processInfo.arguments.contains("--uitest-fixture")
        && (ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil)
    static let workshopTestSuite = "FilmWorkshop.UITest.Preferences"
    #endif

    static var workshop: UserDefaults {
        #if DEBUG
        if isWorkshopUnitTestHost { return UserDefaults(suiteName: "FilmWorkshop.UnitTest.Preferences")! }
        if ProcessInfo.processInfo.arguments.contains("--uitest-fixture") {
            return UserDefaults(suiteName: workshopTestSuite)!
        }
        #endif
        return .standard
    }
}

/// Export recipe (CAM-13). All formats and colour spaces are free; the
/// recipes drive the editor's existing export path — there is no second
/// exporter.
enum ExportFileFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case jpeg, heic, png, tiff

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .jpeg: "JPEG"
        case .heic: "HEIF"
        case .png: "PNG"
        case .tiff: "TIFF"
        }
    }
    var lossless: Bool { self == .png || self == .tiff }
    var defaultBitsPerComponent: Int { self == .tiff ? 16 : 8 }
}

enum ExportColorSpace: String, Codable, CaseIterable, Sendable, Identifiable {
    case sRGB, displayP3, proPhotoRGB

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        case .proPhotoRGB: "ProPhoto RGB"
        }
    }
}

struct ExportPrivacy: Codable, Equatable, Sendable {
    var camera = true
    var lens = true
    var exposure = true
    var time = true
    var location = false
    var copyright = true

    static let withoutLocation = Self()
    static let all = Self(location: true)
    static let none = Self(camera: false, lens: false, exposure: false, time: false, copyright: false)

    var title: String {
        switch self {
        case .none: "不含拍摄信息"
        case .all: "保留全部（含位置）"
        case .withoutLocation: "移除位置"
        default: location ? "自定义（含位置）" : "自定义（无位置）"
        }
    }
}

struct ExportRecipe: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var format: ExportFileFormat = .jpeg
    var colorSpace: ExportColorSpace = .sRGB
    var quality = 0.96
    /// TIFF stays 16-bit by default; JPEG/HEIF/PNG use 8-bit.
    var bitsPerComponent = 8
    var includeMetadata = true
    var privacy = ExportPrivacy.withoutLocation
    var effectivePrivacy: ExportPrivacy { includeMetadata ? privacy : .none }
    var isBuiltin = false
    var isDefault = false

    private enum CodingKeys: String, CodingKey {
        case id, name, format, colorSpace, quality, bitsPerComponent, includeMetadata, privacy, isBuiltin, isDefault
    }

    init(id: UUID = UUID(),
         name: String,
         format: ExportFileFormat = .jpeg,
         colorSpace: ExportColorSpace = .sRGB,
         quality: Double = 0.96,
         bitsPerComponent: Int = 8,
         includeMetadata: Bool = true,
         privacy: ExportPrivacy = .withoutLocation,
         isBuiltin: Bool = false,
         isDefault: Bool = false) {
        self.id = id
        self.name = name
        self.format = format
        self.colorSpace = colorSpace
        self.quality = quality
        self.bitsPerComponent = bitsPerComponent
        self.includeMetadata = includeMetadata
        self.privacy = privacy
        self.isBuiltin = isBuiltin
        self.isDefault = isDefault
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        format = try c.decodeIfPresent(ExportFileFormat.self, forKey: .format) ?? .jpeg
        colorSpace = try c.decodeIfPresent(ExportColorSpace.self, forKey: .colorSpace) ?? .sRGB
        quality = try c.decodeIfPresent(Double.self, forKey: .quality) ?? 0.96
        bitsPerComponent = try c.decodeIfPresent(Int.self, forKey: .bitsPerComponent) ?? format.defaultBitsPerComponent
        includeMetadata = try c.decodeIfPresent(Bool.self, forKey: .includeMetadata) ?? true
        privacy = try c.decodeIfPresent(ExportPrivacy.self, forKey: .privacy) ?? .withoutLocation
        isBuiltin = try c.decodeIfPresent(Bool.self, forKey: .isBuiltin) ?? false
        isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
    }

    var summary: String {
        let base = "\(format.displayName) · \(colorSpace.displayName) · \(bitsPerComponent) 位"
        let q = format.lossless ? "" : " · \(Int((quality * 100).rounded()))%"
        return includeMetadata ? base + q : base + q + " · 不含 EXIF"
    }
}

/// Persisted recipe list with a default selection. Built-in recipes are
/// re-seeded on decode; user copies can be renamed, customized, or deleted.
@MainActor @Observable final class ExportRecipeStore {
    static let storageKey = "ExportRecipes.v1"

    private let defaults: UserDefaults
    private(set) var recipes: [ExportRecipe]

    init(defaults: UserDefaults = .workshop) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let loaded = try? JSONDecoder().decode([ExportRecipe].self, from: data), !loaded.isEmpty {
            recipes = loaded
        } else {
            recipes = ExportRecipeStore.builtinRecipes()
            persist()
        }
    }

    func reload() {
        if let data = defaults.data(forKey: Self.storageKey),
           let loaded = try? JSONDecoder().decode([ExportRecipe].self, from: data), !loaded.isEmpty {
            recipes = loaded
        }
    }

    static func builtinRecipes() -> [ExportRecipe] {
        var jpeg = ExportRecipe(name: "JPEG sRGB", format: .jpeg, colorSpace: .sRGB, isBuiltin: true)
        jpeg.isDefault = true
        let jpegP3 = ExportRecipe(name: "JPEG Display P3", format: .jpeg, colorSpace: .displayP3, isBuiltin: true)
        let heifP3 = ExportRecipe(name: "HEIF Display P3", format: .heic, colorSpace: .displayP3, isBuiltin: true)
        var tiff = ExportRecipe(name: "16 位 TIFF ProPhoto", format: .tiff, colorSpace: .proPhotoRGB,
                                bitsPerComponent: 16, isBuiltin: true)
        tiff.quality = 1.0
        let png = ExportRecipe(name: "PNG sRGB", format: .png, colorSpace: .sRGB, isBuiltin: true)
        return [jpeg, jpegP3, heifP3, tiff, png]
    }

    var defaultRecipe: ExportRecipe {
        recipes.first(where: \.isDefault) ?? recipes[0]
    }

    func setDefault(_ id: UUID) {
        guard let index = recipes.firstIndex(where: { $0.id == id }) else { return }
        for i in recipes.indices { recipes[i].isDefault = (i == index) }
        persist()
    }

    /// Duplicates an existing recipe as a user-owned copy (CAM-13's 新建).
    func duplicate(_ id: UUID) {
        guard let source = recipes.first(where: { $0.id == id }) else { return }
        var copy = source
        copy.id = UUID()
        copy.name = source.name + " 副本"
        copy.isBuiltin = false
        copy.isDefault = false
        recipes.append(copy)
        persist()
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = recipes.firstIndex(where: { $0.id == id }), !trimmed.isEmpty else { return }
        recipes[index].name = trimmed
        persist()
    }

    @discardableResult
    func add(name: String,
             format: ExportFileFormat,
             colorSpace: ExportColorSpace,
             quality: Double,
             bitsPerComponent: Int,
             includeMetadata: Bool,
             privacy: ExportPrivacy = .withoutLocation,
             makeDefault: Bool = false) -> ExportRecipe {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = cleanName.isEmpty ? "\(format.displayName) \(colorSpace.displayName)" : cleanName
        let validBits = format == .tiff ? ([8, 16].contains(bitsPerComponent) ? bitsPerComponent : 16) : 8
        let resolvedQuality = format.lossless ? 1.0 : min(max(quality, 0.5), 1.0)
        var recipe = ExportRecipe(
            name: resolvedName,
            format: format,
            colorSpace: colorSpace,
            quality: resolvedQuality,
            bitsPerComponent: validBits,
            includeMetadata: includeMetadata,
            privacy: privacy,
            isBuiltin: false,
            isDefault: makeDefault
        )
        if makeDefault {
            for i in recipes.indices { recipes[i].isDefault = false }
        }
        recipes.append(recipe)
        if !recipes.contains(where: \.isDefault) {
            recipe.isDefault = true
            recipes[recipes.count - 1].isDefault = true
        }
        persist()
        return recipe
    }

    func update(_ id: UUID,
                name: String,
                format: ExportFileFormat,
                colorSpace: ExportColorSpace,
                quality: Double,
                bitsPerComponent: Int,
                includeMetadata: Bool,
                privacy: ExportPrivacy? = nil) {
        guard let index = recipes.firstIndex(where: { $0.id == id }), !recipes[index].isBuiltin else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty { recipes[index].name = cleanName }
        recipes[index].format = format
        recipes[index].colorSpace = colorSpace
        recipes[index].quality = format.lossless ? 1.0 : min(max(quality, 0.5), 1.0)
        recipes[index].bitsPerComponent = format == .tiff ? ([8, 16].contains(bitsPerComponent) ? bitsPerComponent : 16) : 8
        recipes[index].includeMetadata = includeMetadata
        if let privacy { recipes[index].privacy = privacy }
        persist()
    }

    func remove(_ id: UUID) {
        guard let index = recipes.firstIndex(where: { $0.id == id }), !recipes[index].isBuiltin else { return }
        let wasDefault = recipes[index].isDefault
        recipes.remove(at: index)
        if wasDefault, !recipes.isEmpty { recipes[0].isDefault = true }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(recipes) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

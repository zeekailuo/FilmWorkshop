import SwiftUI
import Photos
import AVFoundation
import UIKit

/// Camera settings (CAM-07 overview with CAM-09/10/11/12/13 sub-pages). Every
/// control here is wired to real persisted state; nothing is presented as a
/// paid or locked feature.
struct CameraSettingsView: View {
    @Bindable var store: WorkshopStore
    let controller: CameraSessionController
    @State private var preferences: CameraPreferenceStore
    @State private var exportRecipes = ExportRecipeStore()
    @AppStorage("PreviewLongEdge") private var previewLongEdge = 1600
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    init(store: WorkshopStore, controller: CameraSessionController, preferences: CameraPreferenceStore) {
        self.store = store
        self.controller = controller
        _preferences = State(initialValue: preferences)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("拍摄") {
                    NavigationLink("拍摄格式") { formatPage }
                    NavigationLink("新照片的默认胶片") { defaultsPage }
                }
                Section("行为") {
                    Toggle("拍摄照片同时存入系统照片", isOn: saveToPhotosBinding)
                    Toggle("触感反馈", isOn: hapticsBinding)
                    Toggle("打开应用后进入相机", isOn: openToCameraBinding)
                    Toggle("构图网格", isOn: gridBinding)
                    Toggle("水平仪", isOn: levelBinding)
                }
                Section("质量与存储") {
                    NavigationLink("预览尺寸") { previewSizePage }
                    NavigationLink("导出配方") { ExportRecipesView(store: exportRecipes) }
                    NavigationLink("照片来源") { sourcesPage }
                    NavigationLink("储存空间") { storagePage }
                    #if DEBUG
                    NavigationLink("运行诊断") { DiagnosticsView() }
                    #endif
                }
                Section {
                    Text("所有拍摄与导出能力免费开放；列表中未出现的格式会说明硬件或系统原因。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("相机设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
    }

    private var saveToPhotosBinding: Binding<Bool> {
        Binding(get: { preferences.preferences.saveToPhotos },
                set: { enabled in preferences.update { prefs in prefs.saveToPhotos = enabled } })
    }
    private var hapticsBinding: Binding<Bool> {
        Binding(get: { preferences.preferences.hapticsOn },
                set: { enabled in preferences.update { prefs in prefs.hapticsOn = enabled } })
    }
    private var openToCameraBinding: Binding<Bool> {
        Binding(get: { preferences.preferences.openToCamera },
                set: { enabled in preferences.update { prefs in prefs.openToCamera = enabled } })
    }
    private var gridBinding: Binding<Bool> {
        Binding(get: { preferences.preferences.gridEnabled },
                set: { enabled in preferences.update { prefs in prefs.gridEnabled = enabled } })
    }
    private var levelBinding: Binding<Bool> {
        Binding(get: { preferences.preferences.levelEnabled },
                set: { enabled in preferences.update { prefs in prefs.levelEnabled = enabled } })
    }

    // MARK: - 拍摄格式 (CAM-08)

    private var formatPage: some View {
        List {
            ForEach(CaptureFormat.allCases) { format in
                let support = CaptureFormatSupport.evaluate(format, probe: controller.probe)
                Button {
                    preferences.update { prefs in prefs.format = format }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(format.displayName)
                            Text(support.unavailableReason ?? "可用")
                                .font(.caption)
                                .foregroundStyle(support.enabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                        }
                        Spacer()
                        if preferences.preferences.format == format, support.enabled {
                            Image(systemName: "checkmark").foregroundStyle(WorkshopTheme.gold)
                        }
                    }
                }
                .disabled(!support.enabled)
            }
            Section {
                Text("48 MP 通过真实传感器尺寸捕获得到，不放大 12 MP；RAW 家族输出真实 DNG，且不支持闪光灯。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("拍摄格式")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - 默认胶片 (CAM-11)

    private var defaultsPage: some View {
        let selectedDefaultID = preferences.preferences.defaultFilmID ?? FilmSelection().stockID
        let effectiveID = preferences.preferences.effectiveFilmID()
        let effectiveFilmName = store.catalog.stock(effectiveID)?.name ?? effectiveID
        let recipe = preferences.preferences.captureRecipe(catalog: store.catalog)
        let paperName = (recipe.autoMatch ? "推荐 · " : "手动 · ") + store.catalog.printName(for: recipe)

        return List {
            Section("当前生效") {
                sourceRow("下一次拍摄", detail: "\(effectiveFilmName) · \(paperName)")
            }
            Section("默认胶片策略") {
                Picker("策略", selection: Binding(
                    get: { preferences.preferences.filmPolicy },
                    set: { policy in preferences.update { prefs in prefs.filmPolicy = policy } })) {
                    ForEach(FilmPolicy.allCases, id: \.self) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .pickerStyle(.segmented)
            }
            ForEach(store.catalog.filmGroups()) { group in
                Section(group.title) {
                    ForEach(group.films) { film in
                        Button {
                            preferences.update { prefs in
                                prefs.defaultFilmID = film.id
                                if prefs.lastFilmID == nil { prefs.lastFilmID = film.id }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(filmSwatchColor(for: film))
                                    .frame(width: 10, height: 10)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(film.name)
                                    Text("\(film.brand) · \(film.category) · ISO \(film.iso ?? 0)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if film.id == selectedDefaultID {
                                    Image(systemName: "checkmark").foregroundStyle(WorkshopTheme.gold)
                                }
                            }
                        }
                    }
                }
            }
            Section("独立相纸") {
                Toggle("自动匹配冲印", isOn: Binding(
                    get: { preferences.preferences.autoMatchPrint },
                    set: { enabled in preferences.update { prefs in prefs.autoMatchPrint = enabled } }))
                if !recipe.autoMatch {
                    PrintChoiceMenu(recipe: recipe, catalog: store.catalog) {
                        preferences.update { $0.autoMatchPrint = true }
                    } scan: {
                        preferences.update { $0.manualScan = true }
                    } choosePaper: { paper in
                        preferences.update { $0.manualScan = false; $0.paperID = paper.id }
                    }
                }
                Text("胶片与相纸是独立选择；关闭自动匹配后保留手动相纸与冲印参数，切换胶片不会改写它们。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("新照片的默认胶片")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func filmSwatchColor(for film: Stock) -> Color {
        if film.kind == "bw" { return Color(white: 0.72) }
        if film.kind == "cine" { return .cyan }
        if film.kind == "positive" { return .purple }
        if film.brand.localizedCaseInsensitiveContains("Fuji") { return .green }
        return WorkshopTheme.gold
    }

    // MARK: - 预览尺寸 (CAM-12)

    private var previewSizePage: some View {
        let active = EditorModel.validPreviewEdges.contains(previewLongEdge) ? previewLongEdge : 1600
        return List {
            ForEach(EditorModel.validPreviewEdges, id: \.self) { size in
                Button {
                    previewLongEdge = size
                } label: {
                    HStack {
                        Text("\(size) px")
                        Spacer()
                        if active == size {
                            Image(systemName: "checkmark").foregroundStyle(WorkshopTheme.gold)
                        }
                    }
                }
                .accessibilityIdentifier("preview-size-\(size)")
                .accessibilityValue(active == size ? "selected" : "")
            }
            Section {
                Text("图库与冲洗页先使用预览尺寸以保持流畅；导出始终从原件重新生成完整尺寸，预览尺寸不影响照片原件和最终输出。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("预览尺寸")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - 照片来源 (CAM-09)

    private var sourcesPage: some View {
        let photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
        let cameraCount = store.photos.filter { $0.originalFile != nil }.count
        let systemCount = store.photos.filter { ($0.assetID != nil || $0.pickerFile != nil) && $0.originalFile == nil }.count
        let fileCount = store.photos.filter { $0.bookmark != nil && $0.originalFile == nil }.count
        let report = store.storageReport()
        let originalsSize = ByteCountFormatter.string(fromByteCount: report.originals, countStyle: .file)

        return List {
            Section("来源与本机记录") {
                sourceRow("相机拍摄（App 内原件）", detail: "\(cameraCount) 张 · \(originalsSize)")
                sourceRow("系统照片库", detail: "\(systemCount) 张 · \(photoStatus.description)")
                sourceRow("文件导入引用", detail: "\(fileCount) 张 · 原件留在原位置")
            }
            Section("原件保护") {
                Toggle("拍摄照片同时存入系统照片", isOn: saveToPhotosBinding)
                Text("从图库移除的项目可在最近删除中恢复。在最近删除中永久删除或在储存空间中清除已移除原件，会删除相关 App 内副本，可能是唯一原件。系统照片和外部文件不受影响。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("权限") {
                sourceRow("相机", detail: cameraStatus.description)
                sourceRow("照片读取", detail: photoStatus.description)
                Button("打开系统设置管理权限") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
                Text("若系统照片原件仅存于 iCloud 且未下载到本地，打开时会如实提示需要先下载，不会声称已在本地。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("照片来源")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sourceRow(_ title: String, detail: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - 储存空间 (CAM-10)

    private var storagePage: some View {
        StorageManagementView(store: store)
            .navigationTitle("储存空间")
            .navigationBarTitleDisplayMode(.inline)
    }
}

extension PHAuthorizationStatus {
    var description: String {
        switch self {
        case .authorized: "完全访问"
        case .limited: "部分访问"
        case .denied: "已拒绝（系统设置中开启）"
        case .restricted: "受系统限制"
        case .notDetermined: "尚未询问"
        @unknown default: "未知"
        }
    }
}

extension AVAuthorizationStatus {
    var description: String {
        switch self {
        case .authorized: "已授权"
        case .denied: "已拒绝（系统设置中开启）"
        case .restricted: "受系统限制"
        case .notDetermined: "尚未询问"
        @unknown default: "未知"
        }
    }
}

/// CAM-10 storage management backed by real on-disk numbers.
struct StorageManagementView: View {
    @Bindable var store: WorkshopStore
    @State private var report = WorkshopStore.StorageReport()
    @State private var confirmPurge = false
    @AppStorage("ThumbnailCacheLimitGB") private var cacheLimitGB = 5

    var body: some View {
        List {
            Section("占用") {
                bar
                row("拍摄原件", report.originals)
                row("相册导入副本", report.importedOriginals)
                row("已移除记录的原件", report.removedOriginals)
                row("缩略图缓存", report.thumbnails)
                row("编辑记录", report.sidecar)
                row("总计", report.total)
            }
            Section("缩略图缓存上限") {
                Picker("上限", selection: $cacheLimitGB) {
                    Text("5 GB").tag(5)
                    Text("10 GB").tag(10)
                    Text("20 GB").tag(20)
                    Text("不限制").tag(0)
                }
                .onChange(of: cacheLimitGB) { _, limitGB in
                    if limitGB > 0 {
                        store.trimThumbnailCacheIfNeeded(limitBytes: Int64(limitGB) * 1_000_000_000)
                        report = store.storageReport()
                    }
                }
                Text("仅限制可重建的缩略图缓存；绝不会删除拍摄原件、编辑记录或导出作品。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("清理") {
                Button("清理缩略图缓存") { store.clearThumbnailCache(); report = store.storageReport() }
                Button("清除已移除照片的原件", role: .destructive) { confirmPurge = true }
                    .disabled(report.removedOriginals == 0)
            }
            Section {
                Text("缩略图可重新生成。清除已移除照片的原件将永久删除回收目录内的本机副本，包括可能仅存于此的拍摄原件。系统照片不会被删除。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task { report = store.storageReport() }
        .refreshable { report = store.storageReport() }
        .alert("清除已移除照片的原件？", isPresented: $confirmPurge) {
            Button("清除", role: .destructive) { Task { await store.purgeRemovedOriginals(); report = store.storageReport() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将永久清除所有已归档的本机原件及对应的最近删除记录。此操作无法撤销，系统照片不受影响。")
        }
    }

    private var bar: some View {
        GeometryReader { proxy in
            HStack(spacing: 1) {
                if report.total > 0 {
                    Capsule().fill(WorkshopTheme.gold).frame(width: max(2, proxy.size.width * CGFloat(report.originals + report.importedOriginals) / CGFloat(report.total)))
                    Capsule().fill(.orange).frame(width: proxy.size.width * CGFloat(report.removedOriginals) / CGFloat(report.total))
                    Capsule().fill(.white.opacity(0.4)).frame(width: proxy.size.width * CGFloat(report.thumbnails + report.sidecar) / CGFloat(report.total))
                }
            }
        }
        .frame(height: 8)
    }

    private func row(_ title: String, _ bytes: Int64) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .font(.system(.footnote, design: .monospaced)).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 导出配方管理 (CAM-13)

struct ExportRecipesView: View {
    @Bindable var store: ExportRecipeStore
    @State private var editingTarget: ExportRecipe?
    @State private var creatingNew = false

    var body: some View {
        List {
            Section("可用导出配方") {
                ForEach(store.recipes) { recipe in
                    HStack(spacing: 12) {
                        Button {
                            store.setDefault(recipe.id)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: recipe.isDefault ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(recipe.isDefault ? WorkshopTheme.gold : .secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(recipe.name).foregroundStyle(.primary)
                                        if recipe.isBuiltin {
                                            Text("内置")
                                                .font(.caption2)
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .background(.white.opacity(0.1), in: Capsule())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(recipe.summary)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Button {
                            editingTarget = recipe
                        } label: {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看或编辑 \(recipe.name)")
                    }
                }
            }
            Section {
                Button {
                    creatingNew = true
                } label: {
                    Label("新建配方", systemImage: "plus.circle")
                }
            }
            Section {
                Text("所有导出格式（JPEG / HEIF / 16 位 TIFF / PNG）和色彩空间（sRGB / Display P3 / ProPhoto RGB）全部免费开放；点按配方名称设为默认，点击右侧信息按钮可自定义。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("导出配方")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.reload() }
        .sheet(isPresented: $creatingNew) {
            ExportRecipeEditorSheet(store: store, existing: nil)
        }
        .sheet(item: $editingTarget) { target in
            ExportRecipeEditorSheet(store: store, existing: target)
        }
    }
}

private struct ExportRecipeEditorSheet: View {
    @Bindable var store: ExportRecipeStore
    let existing: ExportRecipe?
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var format: ExportFileFormat = .jpeg
    @State private var colorSpace: ExportColorSpace = .displayP3
    @State private var quality: Double = 0.96
    @State private var bitsPerComponent: Int = 8
    @State private var privacy = ExportPrivacy.withoutLocation
    @State private var makeDefault = false

    private var isBuiltinReadOnly: Bool { existing?.isBuiltin == true }

    var body: some View {
        NavigationStack {
            Form {
                Section("配方名称") {
                    TextField("例如：HEIF P3 归档", text: $name)
                        .disabled(isBuiltinReadOnly)
                }
                Section("输出规格") {
                    Picker("文件格式", selection: $format) {
                        ForEach(ExportFileFormat.allCases) { f in
                            Text(f.displayName).tag(f)
                        }
                    }
                    .disabled(isBuiltinReadOnly)
                    .onChange(of: format) { _, newFormat in
                        bitsPerComponent = newFormat.defaultBitsPerComponent
                    }
                    Picker("色彩空间", selection: $colorSpace) {
                        ForEach(ExportColorSpace.allCases) { cs in
                            Text(cs.displayName).tag(cs)
                        }
                    }
                    .disabled(isBuiltinReadOnly)
                    if format == .tiff {
                        Picker("位深", selection: $bitsPerComponent) {
                            Text("8 位").tag(8)
                            Text("16 位").tag(16)
                        }
                        .disabled(isBuiltinReadOnly)
                    }
                    if !format.lossless {
                        VStack(alignment: .leading) {
                            HStack {
                                Text("压缩质量")
                                Spacer()
                                Text("\(Int((quality * 100).rounded()))%")
                                    .font(.system(.body, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $quality, in: 0.50...1.00, step: 0.01)
                                .disabled(isBuiltinReadOnly)
                        }
                    }
                    ExportPrivacyMenu(policy: $privacy)
                        .disabled(isBuiltinReadOnly)
                }
                if let existing {
                    Section {
                        if !existing.isDefault {
                            Button("设为默认导出配方") {
                                store.setDefault(existing.id)
                                dismiss()
                            }
                        }
                        if existing.isBuiltin {
                            Button("基于此配方新建副本") {
                                store.duplicate(existing.id)
                                dismiss()
                            }
                        } else {
                            Button("删除配方", role: .destructive) {
                                store.remove(existing.id)
                                dismiss()
                            }
                        }
                    }
                } else {
                    Section {
                        Toggle("创建后设为默认配方", isOn: $makeDefault)
                    }
                }
            }
            .navigationTitle(existing == nil ? "新建导出配方" : (isBuiltinReadOnly ? "内置配方详情" : "编辑导出配方"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if !isBuiltinReadOnly {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            if let existing {
                                store.update(
                                    existing.id,
                                    name: name,
                                    format: format,
                                    colorSpace: colorSpace,
                                    quality: quality,
                                    bitsPerComponent: bitsPerComponent,
                                    includeMetadata: privacy != .none,
                                    privacy: privacy
                                )
                            } else {
                                store.add(
                                    name: name,
                                    format: format,
                                    colorSpace: colorSpace,
                                    quality: quality,
                                    bitsPerComponent: bitsPerComponent,
                                    includeMetadata: privacy != .none,
                                    privacy: privacy,
                                    makeDefault: makeDefault
                                )
                            }
                            dismiss()
                        }
                    }
                }
            }
            .onAppear {
                if let existing {
                    name = existing.name
                    format = existing.format
                    colorSpace = existing.colorSpace
                    quality = existing.quality
                    bitsPerComponent = existing.bitsPerComponent
                    privacy = existing.effectivePrivacy
                    makeDefault = existing.isDefault
                } else {
                    name = ""
                    format = .heic
                    colorSpace = .displayP3
                    quality = 0.96
                    bitsPerComponent = 8
                    privacy = .withoutLocation
                }
            }
        }
    }
}

struct ExportPrivacyMenu: View {
    @Binding var policy: ExportPrivacy
    var body: some View {
        Menu {
            Button("移除位置") { policy = .withoutLocation }
            Button("保留全部六项（含位置）") { policy = .all }
            Button("不含拍摄信息") { policy = .none }
            Section("自定义") {
                Toggle("相机型号", isOn: $policy.camera)
                Toggle("镜头与焦距", isOn: $policy.lens)
                Toggle("曝光参数", isOn: $policy.exposure)
                Toggle("拍摄时间", isOn: $policy.time)
                Toggle("GPS 位置", isOn: $policy.location)
                Toggle("作者与版权", isOn: $policy.copyright)
            }
        } label: {
            HStack {
                Label("拍摄信息", systemImage: policy.location ? "location.fill" : "location.slash")
                Spacer()
                Text(policy.title)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
        }.font(.subheadline).accessibilityIdentifier("export-privacy")
    }
}

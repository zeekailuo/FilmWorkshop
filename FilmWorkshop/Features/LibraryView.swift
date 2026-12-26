import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @Bindable var store: WorkshopStore
    @State private var picker: [PhotosPickerItem] = []
    @State private var files = false
    @State private var repair = false
    @State private var filter = PhotoFilter.all
    @State private var showingTable = false
    @State private var initialTableIDs: [UUID] = []
    @State private var selecting = false
    @State private var selected: [UUID] = []
    @State private var contactSheet = false
    @State private var search = ""
    @State private var sort = PhotoSort.modified
    @State private var descending = true
    @State private var showingDeleted = false
    @State private var about = false
    @State private var camera = false
    @State private var didApplyLaunchDestination = false
    @State private var page = LibraryQuery.Page()
    @State private var displayedQuery: LibraryQuery?
    private var query: LibraryQuery {
        LibraryQuery(revision: store.libraryRevision, filter: filter, search: search, sort: sort, descending: descending)
    }

    var body: some View {
        let request = query
        let visible = page.records
        NavigationStack {
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("冲印房").font(.system(size: 30, weight: .bold))
                        Text("胶 片 暗 房").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 0) {
                        Button { about = true } label: { headerIcon("rectangle.split.2x1") }.accessibilityLabel("关于胶片工坊")
                        Button { camera = true } label: { headerIcon("camera") }.accessibilityLabel("打开相机拍摄").disabled(store.recoveryNotice != nil)
                        PhotosPicker(selection: $picker, maxSelectionCount: 12, matching: .images,
                                     preferredItemEncoding: .current, photoLibrary: .shared()) {
                            headerIcon("plus")
                        }.accessibilityLabel("导入照片").accessibilityIdentifier("library-header-import").disabled(store.importing || store.recoveryNotice != nil)
                    }.buttonStyle(.plain).tint(WorkshopTheme.gold).foregroundStyle(WorkshopTheme.gold)
                }.padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 24)
                HStack {
                    Text("照片库").font(.system(size: 32, weight: .semibold))
                    Spacer()
                    if !store.deleted.isEmpty {
                        Button { showingDeleted = true } label: {
                            Image(systemName: "trash").frame(width: 44, height: 44)
                        }.accessibilityLabel("最近删除").accessibilityIdentifier("recently-deleted")
                    }
                    Button { guard !selecting || displayedQuery == request else { return }; openTable(selecting ? selected : []) } label: {
                        StandLoupeGlyph().frame(width: 26, height: 26).frame(width: 44, height: 44)
                    }.accessibilityLabel("观片台")
                }.padding(.horizontal,22)
                HStack {
                    filterMenu
                    Text("\(visible.count) 张").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    sortMenu
                    Button(selecting ? "完成" : "多选") { selecting.toggle(); selected.removeAll() }
                        .disabled(store.recoveryNotice != nil)
                }.font(.subheadline).padding(.horizontal,22).padding(.vertical,12)
                if let notice = store.recoveryNotice {
                    VStack {
                        Text("图库只读 · " + notice).font(.footnote)
                        if store.canRepair {
                            Button("恢复可读记录") { repair = true }
                        }
                    }.padding(.horizontal)
                    .confirmationDialog("保留当前索引副本，并以可读的记录重建图库？", isPresented: $repair, titleVisibility: .visible) {
                        Button("保留副本并恢复") { Task { await store.confirmRecovery() } }
                    }
                }
                Divider().overlay(.white.opacity(0.05))
                if store.photos.count > 6 || !search.isEmpty {
                    HStack { Image(systemName:"magnifyingglass"); TextField("搜索照片",text:$search)
                        if !search.isEmpty {
                            Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .accessibilityLabel("清除搜索")
                        }
                    }.font(.subheadline).foregroundStyle(.secondary).padding(10).background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:10)).padding(.horizontal,22).padding(.top,12)
                }
                if displayedQuery == nil {
                    Spacer()
                    ProgressView("正在整理照片…")
                    Spacer()
                } else if visible.isEmpty {
                    Spacer()
                    VStack(spacing: 18) {
                        Image(systemName: "photo.stack").font(.system(size: 48, weight: .ultraLight)).foregroundStyle(WorkshopTheme.gold)
                        Text(store.photos.isEmpty ? "把光影，交给胶片" : "没有匹配的照片").font(.title3)
                        Text(store.photos.isEmpty ? "从照片或文件导入，开始你的第一次冲洗。" : "可切换筛选条件或搜索名称。")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(5)
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVGrid(columns: [.init(.flexible(),spacing:12),.init(.flexible(),spacing:12)],spacing:22) {
                            ForEach(visible) { photo in
                                if selecting {
                                    Button {
                                        if let index = selected.firstIndex(of: photo.id) { selected.remove(at: index) }
                                        else { selected.append(photo.id) }
                                    } label: { tile(photo) }.buttonStyle(.plain)
                                        .accessibilityLabel(photo.name)
                                        .accessibilityValue(selected.firstIndex(of: photo.id).map { "第\($0 + 1)张" } ?? "未选择")
                                } else {
                                    NavigationLink { EditorView(model: .init(record: photo, store: store)) } label: { tile(photo) }.buttonStyle(.plain)
                                        .contextMenu {
                                            Button(photo.favorite == true ? "取消收藏" : "收藏照片") {
                                                Task { await store.toggleFavorite([photo.id], enabled: photo.favorite != true) }
                                            }.disabled(store.recoveryNotice != nil)
                                            Button("放上观片台") { openTable([photo.id]) }
                                        }
                                }
                            }
                        }.padding(22)
                        .disabled(displayedQuery?.revision != request.revision)
                    }
                }
                if !store.batchUndo.isEmpty {
                    Button("撤销批量套用（\(store.batchUndo.count) 张）") { Task { await store.undoPaste() } }
                        .accessibilityIdentifier("undo-batch-paste")
                }
                if store.importing { ProgressView("读取照片…").padding() }
                HStack(spacing:12) {
                    if selecting {
                        Button { contactSheet = true } label: {
                            Label("接触印样（\(selected.count)）", systemImage: "square.grid.3x3").frame(maxWidth: .infinity)
                        }.disabled(selected.isEmpty).accessibilityIdentifier("contact-sheet")
                        Menu {
                            Button("放上观片台") { openTable(selected) }
                            Button("收藏所选照片") { Task { await store.toggleFavorite(Set(selected), enabled: true) } }
                            Button("取消收藏所选照片") { Task { await store.toggleFavorite(Set(selected), enabled: false) } }
                            Button("套用已复制的设置") { Task { await store.pasteSettings(to: Set(selected)) } }
                                .disabled(store.settingsClip == nil)
                        } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("所选照片操作").disabled(selected.isEmpty)
                        Button { Task { if await store.forget(Set(selected)) { selected.removeAll(); selecting = false } } } label: {
                            Image(systemName: "trash")
                        }.disabled(selected.isEmpty).accessibilityLabel("移除 \(selected.count) 项编辑记录")
                    } else {
                        PhotosPicker(selection: $picker,maxSelectionCount:12,matching:.images,preferredItemEncoding:.current,photoLibrary:.shared()) { Label("导入照片",systemImage:"plus.circle").frame(maxWidth:.infinity) }
                    }
                    Button { files = true } label: { Image(systemName:"folder").font(.title2) }.accessibilityLabel("从文件导入")
                }.font(.system(size:18,weight:.medium)).padding(16).overlay(RoundedRectangle(cornerRadius:12).stroke(WorkshopTheme.gold,lineWidth:1)).padding(.horizontal,22).padding(.vertical,14)
                .disabled(store.importing || store.recoveryNotice != nil || (selecting && displayedQuery != request))
                HStack { Spacer(); Label("照片库",systemImage:"photo.stack").foregroundStyle(WorkshopTheme.gold); Spacer(); Text("本地暗房 · v0.1").foregroundStyle(.secondary); Spacer() }.font(.caption).padding(.bottom,8)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                WorkshopDiagnostics.record(.memory)
                store.releaseCaches()
            }
            .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
                WorkshopDiagnostics.record(.thermal)
            }
            .background(Color.black).toolbar(.hidden,for:.navigationBar)
            .navigationDestination(isPresented: $showingTable) { LightTableView(store: store, initialIDs: initialTableIDs) }
            .task(id: request) {
                if displayedQuery?.search != request.search, !request.search.isEmpty {
                    try? await Task.sleep(for: .milliseconds(120))
                }
                guard let next = try? await request.run(store.photos), !Task.isCancelled, query == request else { return }
                if !selected.isEmpty {
                    let visibleIDs = Set(next.records.map(\.id))
                    selected.removeAll { !visibleIDs.contains($0) }
                }
                page = next
                displayedQuery = request
            }
            .onChange(of: filter) { selected.removeAll() }
            .onChange(of: search) { selected.removeAll() }
            .onChange(of: picker) { _, items in Task { await store.importPicker(items); picker = [] } }
            .fileImporter(isPresented:$files,allowedContentTypes:[.image],allowsMultipleSelection:true) { result in
                switch result { case .success(let urls): Task { await store.importFiles(urls) }; case .failure(let error): store.message = error.localizedDescription }
            }
            .alert("胶片工坊",isPresented:Binding(get:{store.message != nil},set:{if !$0 {store.message=nil}})) { Button("好",role:.cancel){} } message: { Text(store.message ?? "") }
            .sheet(isPresented: $contactSheet) {
                let records = Dictionary(uniqueKeysWithValues: store.photos.map { ($0.id, $0) })
                ContactSheetView(store: store, records: selected.compactMap { records[$0] })
            }
            .sheet(isPresented: $showingDeleted) { RecentlyDeletedView(store: store) }
            .sheet(isPresented:$about) { AboutView() }
            .fullScreenCover(isPresented:$camera) { CameraView(store: store) }
            .task {
                guard !didApplyLaunchDestination else { return }
                didApplyLaunchDestination = true
                // "打开应用后进入相机" preference (CAM-07); single source of
                // truth is the persisted CameraPreferences.
                if store.recoveryNotice == nil, CameraPreferenceStore().preferences.openToCamera { camera = true }
            }
        }
    }
    nonisolated private func headerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 22, weight: .medium))
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private func openTable(_ ids: [UUID]) {
        initialTableIDs = ids
        showingTable = true
    }

    private var filterMenu: some View {
        Menu {
            ForEach([PhotoFilter.all, .edited, .favorite, .captured, .imported, .raw], id: \.self) { option in
                filterButton(option, count: page.counts[option] ?? 0)
            }
            Section("胶片型号") {
                ForEach(page.films, id: \.self) { id in filterButton(.film(id), count: page.counts[.film(id)] ?? 0) }
            }
        } label: { Label(filter.title(in: store.catalog), systemImage: "line.3.horizontal.decrease") }
        .accessibilityIdentifier("gallery-filter")
    }

    private func filterButton(_ option: PhotoFilter, count: Int) -> some View {
        Button {
            filter = option
        } label: {
            let title = "\(option.title(in: store.catalog)) · \(count)"
            if filter == option { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序依据", selection: $sort) {
                ForEach(PhotoSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("排列方向", selection: $descending) {
                Text("升序").tag(false)
                Text("降序").tag(true)
            }
        } label: { Image(systemName: "arrow.up.arrow.down") }.accessibilityLabel("图库排序")
    }

    func tile(_ photo: PhotoRecord) -> some View {
        VStack(alignment:.leading,spacing:9) {
            ZStack(alignment:.topTrailing) {
                GeometryReader { g in
                    if let image = store.thumbnails[photo.id] { Image(uiImage:image).resizable().scaledToFill().frame(width:g.size.width,height:g.size.height).clipped() }
                    else { Color(white:0.1).overlay(Image(systemName:"photo")) }
                }.aspectRatio(4/3,contentMode:.fit).clipShape(RoundedRectangle(cornerRadius:9))
                if photo.edited { Image(systemName:"slider.horizontal.3").font(.caption2).padding(6).background(.black.opacity(0.65),in:Circle()).padding(6) }
                if selecting {
                    if let index = selected.firstIndex(of: photo.id) {
                        Text("\(index + 1)").font(.caption.bold()).foregroundStyle(.black).padding(6)
                            .background(WorkshopTheme.gold, in: Circle()).padding(5)
                    } else {
                        Image(systemName: "circle").padding(8).foregroundStyle(.white)
                    }
                }
            }
            Text(photo.name).font(.system(size:12)).lineLimit(1).truncationMode(.middle).foregroundStyle(.white)
            if photo.favorite == true { Image(systemName: "heart.fill").font(.caption).accessibilityLabel("已收藏") }
            Text(photo.format).font(.system(size:10,design:.monospaced)).foregroundStyle(.secondary)
        }.task(id: store.thumbnails.request(photo)) { await store.refreshThumbnail(photo.id) }
    }
}

struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("胶片工坊 · Film Workshop 0.1.0") { Text("非官方 iPhone 移植，基于 SpektraLab 1.3.4 的真实 C++/Metal 光谱引擎。") }
                Section("署名") { Text("SpektraLab：Hanze Qiu / JamesQiu2005\n物理模型与原始配置：Andrea Volpato / spektrafilm\nApple metal-cpp：Apple Inc.") }
                Section("许可证") {
                    ForEach(["FilmWorkshop-NOTICE.txt","SpektraLab-GPL-3.0.txt","Profiles-CC-BY-SA-4.0.txt","metal-cpp-Apache-2.0.txt","ProductProfiles-NOTICE.md"],id:\.self) { name in
                        NavigationLink(name) { ScrollView { Text(license(name)).font(.caption.monospaced()).padding() }.navigationTitle(name) }
                    }
                }
                Section("开源预览版") {
                    Text("支持 JPEG、HEIF、PNG 和 TIFF 导出。拍摄能力随设备变化，大图导出的内存占用仍需真机验证。")
                    Link("源代码与构建说明", destination: URL(string: "https://github.com/zeekailuo/FilmWorkshop")!)
                }
            }.navigationTitle("关于与许可").toolbar { Button("完成") { dismiss() } }
        }
    }
    func license(_ name: String) -> String {
        guard let url=Bundle.main.resourceURL?.appendingPathComponent("WorkshopResources/Licenses/\(name)"),let s=try? String(contentsOf:url,encoding:.utf8) else { return "许可证读取失败，请重新构建。" };return s
    }
}

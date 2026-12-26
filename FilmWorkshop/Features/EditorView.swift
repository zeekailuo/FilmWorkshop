import SwiftUI

private enum EditorMode: String, CaseIterable { case develop = "冲洗", edit = "编辑" }
private enum EditorTool: String, CaseIterable, Identifiable {
    case stock, decode, scene, development, format, border, date, effects
    case brightness, contrast, tone, saturation, temperature, curves, balance, vignette
    var id: String { rawValue }
    var title: String {
        switch self {
        case .stock: "冲印"; case .decode: "解码"; case .scene: "场景置位"; case .development: "显影"
        case .format: "格式"; case .border: "片边"; case .date: "日期后背"; case .effects: "效果"
        case .brightness: "亮度"; case .contrast: "对比度"; case .tone: "色调"; case .saturation: "饱和度"
        case .temperature: "色温"; case .curves: "曲线"; case .balance: "色轮"; case .vignette: "暗角"
        }
    }
    var symbol: String {
        switch self {
        case .stock: "camera.filters"; case .decode: "camera.aperture"; case .scene: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .development: "slider.horizontal.3"; case .format: "rectangle.on.rectangle"; case .border: "film"
        case .date: "calendar"; case .effects: "sparkles"; case .brightness: "sun.max"; case .contrast: "circle.lefthalf.filled"
        case .tone: "circle.lefthalf.striped.horizontal"; case .saturation: "rainbow"; case .temperature: "thermometer.medium"
        case .curves: "point.topleft.down.to.point.bottomright.curvepath"; case .balance: "circle.grid.3x3"; case .vignette: "circle.dashed"
        }
    }
    var inDevelopment: Bool { self == .decode || self == .scene }
    var panelHeight: CGFloat {
        switch self { case .stock: 292; case .curves, .balance: 310; case .border, .date: 270; case .effects, .development: 248; default: 182 }
    }
    func reset(_ r: inout EditRecipe) {
        let d = EditRecipe()
        switch self {
        case .stock: r.film = d.film; r.print = d.print; r.autoMatch = true
        case .development: r.exposure=0; r.dir=1; r.gamma=1
        case .format: r.filmFormatMM=36
        case .border: r.border=false; r.borderFormat="135"; r.borderCropOffset=0.5; r.fog=0; r.leaks=0
        case .date: r.dateEnabled=false; r.dateSize=1; r.dateEV=0; r.dateCorner="br"
        case .effects: r.grain=1; r.halation=1; r.preflash=0; r.glare=1
        case .brightness: r.grade.brightness=0; r.grade.exposure=0
        case .contrast: r.grade.contrast=0
        case .tone: r.grade.highlights=0; r.grade.shadows=0; r.grade.blackPoint=0; r.grade.whitePoint=0
        case .saturation: r.grade.saturation=0
        case .temperature: r.grade.temperature=0; r.grade.tint=0
        case .curves: r.grade.curves = .init()
        case .balance: r.grade.colorBalance = .init()
        case .vignette: r.grade.vignette=0; r.grade.vignetteMidpoint=50
        case .decode, .scene: break
        }
    }
}

struct EditorView: View {
    @State var model: EditorModel
    var backLabel = "返回照片库"
    @State private var copyingSettings = false
    @Environment(\.dismiss) private var dismiss
    @State private var mode = EditorMode.develop
    @State private var selected: EditorTool?
    private enum AfterSave { case closeTool, leave, tool(EditorTool), mode(EditorMode) }
    @State private var afterSave = AfterSave.closeTool
    @State private var privacy: ExportPrivacy?
    @State private var expanded = false
    @State private var compare = false
    @State private var histogram = true
    @State private var signature: SignatureStamp?
    @State private var sharing: TemporaryExport?
    @State private var exporting = false
    @State private var showingInfo = false
    @State private var showingCamera = false
    @State private var exportRecipes = ExportRecipeStore()
    @State private var managingExportRecipes = false
    @State private var search = ""
    @State private var showingStockSearch = false
    @State private var category = "全部"
    @State private var favoritesOnly = false
    @State private var effect = "颗粒"
    @AppStorage("favoriteFilms") private var favorites = ""
    var catalog: FilmCatalog { model.store.catalog }
    private var tools: [EditorTool] {
        mode == .develop ? [.stock,.decode,.scene,.development,.format,.border,.date,.effects]
                         : [.brightness,.contrast,.tone,.saturation,.temperature,.curves,.balance,.vignette]
    }
    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                toolbar.padding(.horizontal, 10).padding(.bottom, 10)
                preview.frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.store.recoveryNotice == nil {
                    stockStatus
                    toolStrip
                } else {
                    Text("图库只读 · 可查看和导出，请返回照片库处理恢复提示")
                        .font(.footnote).padding()
                }
                if let selected, expanded {
                    ScrollView {
                        parameterPanel(selected).padding(.horizontal, 16).padding(.vertical, 16)
                    }
                    .frame(height: min(selected.panelHeight, geometry.size.height * 0.40))
                    .id(selected)
                    .accessibilityIdentifier("parameter-panel")
                    .background(.black)
                }
                bottomBar.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
            }
            .background(.black)
        }
        .toolbar(.hidden, for: .navigationBar)
        .disabled(model.saving)
        .overlay { if model.saving { ProgressView("保存编辑…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
        .alert("编辑尚未保存", isPresented: Binding(get: { model.saveError != nil }, set: { _ in })) {
            Button("重试保存") { saveThen(afterSave) }
            Button("继续编辑", role: .cancel) { model.keepDraft(); afterSave = .closeTool }
            Button("放弃未保存的修改", role: .destructive) {
                model.discardUnsaved()
                perform(afterSave)
            }
        } message: { Text((model.saveError ?? "") + "\n草稿和撤销记录仍在本页。") }
        .task { await model.load() }
        .onDisappear { if !showingCamera { model.stop() } }
        .sheet(isPresented: $copyingSettings) {
            RecipeCopySheet(name: model.record.name) { groups in
                model.store.settingsClip = RecipeClip(name: model.record.name, settings: model.recipe, groups: groups)
            }
        }
        .sheet(isPresented: $exporting, onDismiss: { privacy = nil; model.discardExport() }) { exportSheet }
        .sheet(isPresented: $showingInfo) { infoSheet }
        .fullScreenCover(isPresented: $showingCamera, onDismiss: { model.refreshSavedRecipe() }) { CameraView(store: model.store) }
    }
    private func select(_ tool: EditorTool) {
        if selected == nil { perform(.tool(tool)) } else { saveThen(.tool(tool)) }
    }

    private func saveThen(_ action: AfterSave) {
        guard !model.saving else { return }
        afterSave = action
        Task {
            if await model.confirmTool() { perform(action) }
        }
    }

    private func perform(_ action: AfterSave) {
        afterSave = .closeTool
        selected = nil
        expanded = false
        switch action {
        case .leave: dismiss()
        case .tool(let tool): selected = tool; expanded = true; model.beginTool()
        case .mode(let next): mode = next
        case .closeTool: break
        }
    }

    private func finishTool(apply: Bool) {
        if apply { saveThen(.closeTool) }
        else { model.cancelTool(); perform(.closeTool) }
    }
    private var toolbar: some View {
        HStack(spacing: 4) {
            Button { saveThen(.leave) } label: {
                Image(systemName: "chevron.left").font(.system(size: 22)).frame(width: 38, height: 44)
            }.accessibilityLabel(backLabel)
            Picker("处理模式", selection: Binding(get: { mode }, set: { saveThen(.mode($0)) })) {
                ForEach(EditorMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).frame(maxWidth: 170).accessibilityIdentifier("editor-mode")
            Spacer(minLength: 2)
            Button { showingInfo = true } label: { Image(systemName: "photo.stack").frame(width: 38, height: 44) }
                .accessibilityLabel("照片信息")
            Button { showingCamera = true } label: { Image(systemName: "camera").frame(width: 38, height: 44) }
                .accessibilityLabel("打开相机拍摄").disabled(model.store.recoveryNotice != nil)
            Menu {
                Button("顺时针旋转 90°") { model.change { $0.quarterTurns = ($0.quarterTurns + 1) % 4 } }
                Text("自由裁剪与透视 · 开发中")
            } label: { Image(systemName: "crop").frame(width: 38, height: 44) }.accessibilityLabel("裁剪与旋转").disabled(model.store.recoveryNotice != nil)
        }
        .font(.system(size: 21, weight: .regular)).foregroundStyle(.white)
        .disabled(model.isExporting)
    }
    private var preview: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
            if let image = model.image ?? model.original {
                ZoomCanvas(image: image, original: model.original, split: compare, zoomChanged: model.requestDetail)
                    .accessibilityIdentifier("photo-preview")
            } else if model.error == nil { ProgressView("读取原照片").frame(maxWidth: .infinity, maxHeight: .infinity) }
            if histogram {
                RGBHistogramView(bins: model.histogram)
                    .frame(width: 126, height: 70).padding(8)
                    .background(Color(white: 0.11).opacity(0.94), in: RoundedRectangle(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(0.17), lineWidth: 0.5))
                    .padding(.trailing, 10).padding(.top, 6)
                    .accessibilityIdentifier("rgb-histogram")
                    .onTapGesture { histogram = false }
            }
            VStack(alignment: .leading, spacing: 3) {
                Spacer()
                HStack(spacing: 5) {
                    if model.busy { ProgressView().controlSize(.mini).tint(.white) }
                    Text(model.status).lineLimit(1).font(.system(size: 9, design: .monospaced))
                    Spacer(minLength: 0)
                }
                if let error = model.error {
                    HStack { Text(error).font(.caption2).lineLimit(2); Button("重试") { Task { await model.retryPreview() } } }.foregroundStyle(.orange)
                }
            }
            .padding(9).foregroundStyle(.white.opacity(0.8)).allowsHitTesting(model.error != nil)
        }.clipped()
    }
    private var stockStatus: some View {
        Button { if selected == .stock && expanded { finishTool(apply: true) } else { select(.stock) } } label: {
            HStack(spacing: 6) {
                Circle().fill(WorkshopTheme.gold).frame(width: 5, height: 5)
                Text(catalog.stock(model.recipe.film.stockID)?.name ?? "选择胶片").foregroundStyle(.white)
                Text("·").foregroundStyle(.secondary)
                Text(model.recipe.print.scanFilm ? "胶片扫描" : catalog.stock(model.recipe.print.paperID)?.name ?? "选择相纸").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Image(systemName: expanded ? "chevron.down" : "chevron.up").font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
            }.font(.system(size: 11, weight: .medium)).lineLimit(1).frame(height: 42).padding(.horizontal, 14)
                .background(.black).overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.15)).frame(height: 0.5) }
        }.buttonStyle(.plain).accessibilityLabel("胶片与相纸，展开选择")
    }
    private var toolStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(tools) { tool in
                        Button { select(tool) } label: {
                            VStack(spacing: 7) {
                                Image(systemName: tool.symbol).font(.system(size: 27, weight: .regular))
                                    .frame(width: 58, height: 58)
                                    .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 17))
                                    .overlay(RoundedRectangle(cornerRadius: 17).stroke(selected == tool ? .white : .clear, lineWidth: 2))
                                Text(tool.title).font(.system(size: 12, weight: .semibold))
                                Text(tool.inDevelopment ? "开发中" : "").font(.system(size: 8)).foregroundStyle(.secondary).frame(height: 10)
                            }.foregroundStyle(.white).frame(width: 62)
                        }.buttonStyle(.plain).id(tool).accessibilityIdentifier("tool-\(tool.rawValue)")
                    }
                }.padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 7)
            }
            .accessibilityIdentifier("tool-strip")
            .onChange(of: selected) { _, value in if let value { withAnimation(.snappy) { proxy.scrollTo(value, anchor: .center) } } }
            .onChange(of: mode) { _, _ in if let first = tools.first { proxy.scrollTo(first, anchor: .leading) } }
        }.frame(height: 106).overlay(alignment: .bottom) { Rectangle().fill(.white.opacity(0.15)).frame(height: 0.5) }
    }
    private var bottomBar: some View {
        HStack(spacing: 10) {
            if let selected {
                roundButton("取消本次工具修改", symbol: "xmark") { finishTool(apply: false) }.accessibilityIdentifier("cancel-tool")
                roundButton("重置当前工具", symbol: "trash") { model.resetTool { selected.reset(&$0) } }
                roundButton("撤销", symbol: "arrow.uturn.backward") { model.undo() }.disabled(!model.canUndo)
                Spacer(minLength: 0)
                Text(selected.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Button { finishTool(apply: true) } label: {
                    Image(systemName: "checkmark").font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.black).frame(width: 44, height: 44).background(.white, in: Circle())
                }.accessibilityLabel("确认本次工具修改").accessibilityIdentifier("confirm-tool")
            } else {
                roundButton("撤销", symbol: "arrow.uturn.backward") { model.undo() }.disabled(!model.canUndo)
                roundButton("重做", symbol: "arrow.uturn.forward") { model.redo() }.disabled(!model.canRedo)
                Menu {
                    Toggle("RGB 直方图", isOn: $histogram)
                    Button("恢复全部默认值", role: .destructive) { model.change { $0 = EditRecipe() } }
                        .disabled(model.store.recoveryNotice != nil)
                    Button("复制冲洗设置") { copyingSettings = true }
                    if model.store.recoveryNotice == nil, let clip = model.store.settingsClip {
                        Button("粘贴来自「\(clip.name)」的设置") { model.change { $0 = clip.applied(to: $0) } }
                    }
                } label: { Image(systemName: "ellipsis").frame(width: 40, height: 40).background(Color(white: 0.12), in: Circle()) }
                    .accessibilityLabel("更多照片操作")
                roundButton("分屏原图对比", symbol: "rectangle.lefthalf.filled") { compare.toggle() }
                Spacer(minLength: 0)
                Button { exporting = true } label: {
                    Text("导出").font(.system(size: 17, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 31).frame(height: 42).background(WorkshopTheme.gold, in: Capsule())
                }.disabled(model.busy || model.image == nil).accessibilityIdentifier("export")
            }
        }.foregroundStyle(.white).disabled(model.isExporting)
    }
    private func roundButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 17)).frame(width: 40, height: 40).background(Color(white: 0.12), in: Circle()) }.accessibilityLabel(title)
    }
    @ViewBuilder private func parameterPanel(_ tool: EditorTool) -> some View {
        switch tool {
        case .stock: VStack(spacing: 20) { filmPanel; printPanel }
        case .development:
            VStack(spacing: 18) {
                ruler("胶片曝光", key: \.exposure, range: -8...8, unit: " EV")
                ruler("DIR 扩散", key: \.dir, range: 0...1.7, unit: " ×")
                ruler("显影曲线 γ", key: \.gamma, range: 0.2...4)
            }
        case .decode: developmentNotice("RAW 解码", "RAW 专用色温、色偏和镜头校正正在适配。当前按原件记录进行系统解码；后期白平衡在“编辑 → 色温”中单独调整。")
        case .scene: developmentNotice("场景置位", "上游已有物理场景纬度求解接口，本轮尚未接入分析和触摸控制。它与冲印后高光／阴影调整是不同阶段。")
        case .format: formatPanel
        case .border: borderPanel
        case .date: datePanel
        case .effects: effectsPanel
        case .brightness:
            HStack(spacing: 20) {
                gradeSlider("亮度", key: \.brightness, range: -50...50)
                gradeSlider("曝光", key: \.exposure, range: -3...3, unit: " EV")
            }
        case .contrast: gradeSlider("对比度", key: \.contrast, range: -50...50)
        case .tone:
            VStack(spacing: 24) {
                HStack(spacing: 20) { gradeSlider("高光", key: \.highlights, range: -100...100); gradeSlider("阴影", key: \.shadows, range: -100...100) }
                HStack(spacing: 20) { gradeSlider("黑点", key: \.blackPoint, range: 0...50); gradeSlider("白点", key: \.whitePoint, range: 0...50) }
            }
        case .saturation: gradeSlider("饱和度", key: \.saturation, range: -100...100, colors: [.gray,.red,.yellow,.green,.cyan,.blue,.purple])
        case .temperature:
            HStack(spacing: 20) {
                gradeSlider("色温", key: \.temperature, range: -100...100, colors: [.blue,.gray,.yellow])
                gradeSlider("着色", key: \.tint, range: -100...100, colors: [.green,.gray,.purple])
            }
        case .curves: GradeCurveEditor(onEditingChanged: model.editingGesture, curves: binding(\.grade.curves), histogram: model.histogram)
        case .balance: GradeBalanceEditor(onEditingChanged: model.editingGesture, balance: binding(\.grade.colorBalance))
        case .vignette:
            HStack(spacing: 20) {
                gradeSlider("暗角", key: \.vignette, range: -100...100)
                gradeSlider("中点", key: \.vignetteMidpoint, range: 0...100, reset: 50)
            }
        }
    }
    private func developmentNotice(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 14) { Text("\(title) · 开发中").font(.headline); Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var formatPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach([("Super 8",5.79),("110",17.0),("APS",30.2),("135",36.0),("645",56.0),("6×7",69.0),("6×9",84.0)], id: \.0) { name, mm in
                        Button { model.change { $0.filmFormatMM = mm } } label: {
                            VStack(alignment: .leading, spacing: 12) { Image(systemName: "film").font(.system(size: 24)); Text(name).bold(); Text("长边 \(mm, specifier: "%.1f") mm").font(.caption).foregroundStyle(.secondary) }
                                .padding(14).frame(width: 118, alignment: .leading).background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 14))
                                .overlay(RoundedRectangle(cornerRadius: 14).stroke(model.recipe.filmFormatMM == mm ? .white : .clear, lineWidth: 2))
                        }.buttonStyle(.plain)
                    }
                }.padding(2)
            }
            Text("物理底片长边控制颗粒与光晕尺度；与片边画幅、照片裁剪分别保存。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private var effectsPanel: some View {
        VStack(spacing: 22) {
            Picker("物理效果", selection: $effect) { ForEach(["颗粒","光晕","眩光","预闪"], id: \.self) { Text($0) } }.pickerStyle(.segmented)
            switch effect {
            case "光晕": ruler("光晕", key: \.halation, range: 0...4, unit: " ×")
            case "眩光": ruler("相纸眩光", key: \.glare, range: 0...30, unit: " ×")
            case "预闪": ruler("放大机预闪", key: \.preflash, range: 0...1)
            default: ruler("颗粒", key: \.grain, range: 0...2, unit: " ×")
            }
            Text("真实物理效果随所选胶片／相纸和画幅变化；0 为关闭。独立 Bloom 与防光晕控制尚待适配。").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var borderPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            Toggle("真实胶片片边", isOn: binding(\.border)).accessibilityIdentifier("border-enabled")
            if model.recipe.border {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { ForEach(["135","135_half","135_xpan","120_645","120_6x6","120_6x7","120_6x8","120_6x9","120_6x12","120_6x17"], id: \.self) { format in
                        Button { model.change { $0.borderFormat = format } } label: {
                            VStack(spacing: 10) { Image(systemName: "film").font(.largeTitle); Text(format.replacingOccurrences(of: "120_", with: "").replacingOccurrences(of: "135_half", with: "半格").replacingOccurrences(of: "135_xpan", with: "XPan")).font(.caption.bold()) }
                                .frame(width: 76, height: 82).background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(model.recipe.borderFormat == format ? .white : .clear, lineWidth: 2))
                        }.buttonStyle(.plain)
                    } }.padding(2)
                }
                ruler("画幅裁剪位置", key: \.borderCropOffset, range: 0...1)
                ruler("片基雾度", key: \.fog, range: 0...4, unit: " ×")
                ruler("边缘漏光", key: \.leaks, range: 0...4, unit: " ×")
            }
            Text("引擎要求画面与片格形状一致：不符合比例的照片会在冲洗前按片格非破坏性裁剪（原件不变），裁剪位置可调。齿孔与片边文字由原引擎生成，并参与导出。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private var datePanel: some View {
        VStack(spacing: 18) {
            Toggle("日期打印", isOn: binding(\.dateEnabled)).accessibilityIdentifier("date-enabled")
            if model.recipe.dateEnabled {
                TextField("日期字符", text: binding(\.dateText)).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                Picker("角落", selection: binding(\.dateCorner)) { Text("左上").tag("tl"); Text("右上").tag("tr"); Text("左下").tag("bl"); Text("右下").tag("br") }.pickerStyle(.segmented)
                ruler("大小", key: \.dateSize, range: 0.4...3, unit: " ×")
                ruler("亮度", key: \.dateEV, range: -2...8, unit: " EV")
            }
            Text("上游原生点阵曝光；LCD 和拍摄数据字样属于后续新增样式。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func binding<T>(_ key: WritableKeyPath<EditRecipe,T>) -> Binding<T> {
        Binding(get: { model.recipe[keyPath: key] }, set: { v in model.change { $0[keyPath: key] = v } })
    }
    private func ruler(_ title: String, key: WritableKeyPath<EditRecipe,Double>, range: ClosedRange<Double>, unit: String = "") -> some View {
        RulerControl(title: title, value: binding(key), range: range, unit: unit, onEditingChanged: model.editingGesture)
    }
    private func gradeSlider(_ title: String, key: WritableKeyPath<GradeAdjustments,Double>, range: ClosedRange<Double>, reset: Double = 0, unit: String = "", colors: [Color] = [.black,.gray,.white]) -> some View {
        GradientParameterSlider(title: title, value: Binding(get: { model.recipe.grade[keyPath: key] }, set: { v in model.change { $0.grade[keyPath: key] = v } }), range: range, reset: reset, unit: unit, colors: colors, onEditingChanged: model.editingGesture)
    }
    private var infoSheet: some View {
        NavigationStack {
            List {
                Section("原件") {
                    infoRow("文件", model.record.name)
                    infoRow("拍摄时间", model.metadata.captureDate ?? "未记录")
                    infoRow("相机", model.metadata.camera ?? "未记录")
                    infoRow("曝光", model.metadata.exposure ?? "未记录")
                    infoRow("格式", model.metadata.format ?? model.record.format)
                    infoRow("像素", model.metadata.dimensionsDescription)
                    infoRow("来源", model.originalLocationDescription)
                    infoRow("原色彩配置", model.metadata.colorProfile ?? "未记录")
                }
                Section("当前冲洗") {
                    infoRow("胶片", catalog.stock(model.recipe.film.stockID)?.name ?? model.recipe.film.stockID)
                    infoRow("相纸", model.recipe.print.scanFilm ? "胶片扫描" : catalog.stock(model.recipe.print.paperID)?.name ?? model.recipe.print.paperID)
                    infoRow("预览", model.image.map { "\(Int($0.size.width)) × \(Int($0.size.height))" } ?? "尚未成像")
                    infoRow("导出", "从原件全尺寸重冲洗；片边可能扩展画布")
                    infoRow("状态", model.status)
                    infoRow("工具", model.isEditing ? "暂存；确认后写入编辑记录" : "已确认参数")
                }
            }.navigationTitle("照片信息").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { showingInfo = false } }
        }.presentationDetents([.large])
    }
    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) { Text(title).foregroundStyle(.secondary); Spacer(minLength: 16); Text(value).multilineTextAlignment(.trailing) }.font(.subheadline)
    }
    private var exportSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    Text(model.record.name).font(.headline)
                    HStack(spacing: 12) {
                        Text(exportRecipes.defaultRecipe.summary).font(.title3.bold())
                        Spacer()
                        Menu("更改配方") {
                            ForEach(exportRecipes.recipes) { exportRecipe in
                                Button {
                                    exportRecipes.setDefault(exportRecipe.id)
                                } label: {
                                    if exportRecipe.isDefault {
                                        Label("\(exportRecipe.name) · \(exportRecipe.summary)", systemImage: "checkmark")
                                    } else {
                                        Text("\(exportRecipe.name) · \(exportRecipe.summary)")
                                    }
                                }
                            }
                            Menu("新建副本") {
                                ForEach(exportRecipes.recipes) { exportRecipe in
                                    Button(exportRecipe.name) { exportRecipes.duplicate(exportRecipe.id) }
                                }
                            }
                            Button("管理配方") { managingExportRecipes = true }
                        }
                        Button("管理") { managingExportRecipes = true }
                            .font(.subheadline)
                    }
                    .disabled(model.isExporting || model.isSavingToPhotos)
                    .onAppear { exportRecipes.reload() }
                    .sheet(isPresented: $managingExportRecipes, onDismiss: { exportRecipes.reload() }) {
                        NavigationStack {
                            ExportRecipesView(store: exportRecipes)
                                .toolbar {
                                    ToolbarItem(placement: .confirmationAction) {
                                        Button("完成") { managingExportRecipes = false }
                                    }
                                }
                        }
                    }
                    infoRow("原件像素", model.metadata.dimensionsDescription)
                    ExportPrivacyMenu(policy: Binding(
                        get: { privacy ?? exportRecipes.defaultRecipe.effectivePrivacy },
                        set: { privacy = $0; model.discardExport() }))
                        .disabled(model.isExporting || model.isSavingToPhotos)
                    Text("按原尺寸重新冲印。此处的拍摄信息选择仅用于本次导出，签名和片上日期会保留在画面中。")
                        .font(.caption).foregroundStyle(.secondary)
                    ExportSignaturePanel(root: model.store.root, preview: model.image, stamp: $signature)
                        .disabled(model.isExporting || model.isSavingToPhotos)
                    Button { Task { await model.export(signature: signature, privacy: privacy) } } label: {
                        Text(model.busy ? "冲印中…" : "生成原始尺寸导出").font(.headline).frame(maxWidth: .infinity).padding().background(WorkshopTheme.gold, in: Capsule()).foregroundStyle(.black)
                    }.disabled(model.busy || model.isSavingToPhotos)
                    if model.isExporting {
                        HStack {
                            ProgressView()
                            Text(model.status).font(.footnote)
                            Spacer()
                            Button("取消导出") { model.cancelExport() }.disabled(model.cancellingExport)
                        }
                    }
                    if let file = model.output {
                        HStack(spacing: 12) {
                            Button { sharing = file } label: {
                                Label("保存到文件或分享", systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            Button {
                                Task { await model.saveExportToPhotos() }
                            } label: {
                                Label(model.isSavingToPhotos ? "写入相册…" : "存入系统相册", systemImage: "photo.badge.plus")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(WorkshopTheme.gold)
                            .foregroundStyle(.black)
                        }.disabled(model.isSavingToPhotos)
                    } else if model.savedToPhotosURL != nil {
                        Label("已存入系统相册", systemImage: "checkmark.circle.fill")
                    }
                    if !model.isExporting { Text(model.status).font(.caption).monospacedDigit() }
                    if let error = model.error { Text(error).font(.caption).foregroundStyle(.orange) }
                    Text("所有导出格式与色彩空间免费开放；导出会从原照片按当前配方全尺寸重新渲染。").font(.caption).foregroundStyle(.secondary)
                }.padding(22)
            }
            .sheet(item: $sharing) { file in
                ExportActivity(file: file) { model.finishSharing(file) }
            }
            .onChange(of: signature) { model.discardExport() }
            .onChange(of: exportRecipes.defaultRecipe) { model.discardExport() }
            .navigationTitle("导出").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { exporting = false }.disabled(model.isExporting || model.isSavingToPhotos) }
        }.presentationDetents([.large]).presentationBackground(Color(white: 0.1)).interactiveDismissDisabled(model.isExporting || model.isSavingToPhotos)
    }
    var filmPanel: some View {
        let favoriteIDs = Set(favorites.split(separator: ",").map(String.init))
        let groups = catalog.filmGroups { film in
            (category == "全部" || category == film.category || (category == "负片" && !film.isPositive))
                && (search.isEmpty || film.name.localizedCaseInsensitiveContains(search))
                && (!favoritesOnly || favoriteIDs.contains(film.id))
        }
        return VStack(alignment:.leading,spacing:8) {
            HStack {
                Menu("胶片 · \(category)") { ForEach(["全部","正片","负片","黑白","电影"],id:\.self) { kind in Button(kind) { category=kind } } }
                Spacer()
                Button { showingStockSearch.toggle(); if !showingStockSearch { search = "" } } label: { Image(systemName:"magnifyingglass").frame(width:30,height:28) }.accessibilityLabel("搜索胶片")
                Button { favoritesOnly.toggle() } label: { Image(systemName:favoritesOnly ? "star.fill" : "star").frame(width:30,height:28) }.accessibilityLabel("仅显示收藏")
            }.font(.caption)
            if showingStockSearch { TextField("搜索胶片",text:$search).font(.caption).padding(8).background(.white.opacity(0.06),in:RoundedRectangle(cornerRadius:8)) }
            FilmBrowser(groups: groups, selectedID: model.recipe.film.stockID) { film in
                stockCard(film,selected:model.recipe.film.stockID==film.id) { model.change { $0.selectFilm(film,catalog:catalog) } }
                    .contextMenu {
                        Text("\(film.name) · \(film.category)")
                        Text("真实配置：\(film.resource)")
                        Button("收藏 / 取消收藏",systemImage:"star") {
                            var updated = favoriteIDs
                            if !updated.insert(film.id).inserted { updated.remove(film.id) }
                            favorites = updated.sorted().joined(separator: ",")
                        }
                    }
            }
            PrintChoiceMenu(recipe: model.recipe, catalog: catalog) {
                model.change { $0.recommend(catalog: catalog) }
            } scan: {
                model.change { $0.print.scanFilm = true; $0.autoMatch = false }
            } choosePaper: { paper in
                model.change { $0.selectPaper(paper.id, catalog: catalog) }
            }
            Text("印相相纸").font(.caption).foregroundStyle(.secondary)
            paperCards
            Text("原创包装示意 · 长按收藏；效果样片缓存待接入").font(.system(size:9)).foregroundStyle(.secondary)
        }
    }
    func stockCard(_ stock: Stock,selected: Bool,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            VStack(alignment:.leading,spacing:4) {
                ZStack(alignment:.topLeading) {
                    RoundedRectangle(cornerRadius:5).fill(stock.brand.lowercased().contains("fuji") ? Color(red:0.47,green:0.66,blue:0.43) : (stock.kind=="bw" ? Color(white:0.45) : WorkshopTheme.gold))
                    VStack(alignment:.leading,spacing:3) {
                        HStack(spacing:4) { ForEach(0..<7,id:\.self) { _ in RoundedRectangle(cornerRadius:1).fill(.black.opacity(0.65)).frame(height:4) } }
                        Spacer(minLength:0)
                        Text(stock.brand.uppercased()).font(.system(size:11,weight:.black,design:.monospaced)).minimumScaleFactor(0.6)
                        Text(stock.stage=="printing" ? "PHOTO PAPER" : "\(stock.iso.map(String.init) ?? "—") · \(stock.category)").font(.system(size:7,design:.monospaced))
                    }.foregroundStyle(.black.opacity(0.85)).padding(6)
                }.frame(height:38).rotationEffect(.degrees(stock.stage=="printing" ? 0 : -4)).padding(.horizontal,8).padding(.top,5)
                Text(stock.name).font(.system(size:11,weight:.medium)).foregroundStyle(.white).lineLimit(2).frame(height:28,alignment:.topLeading)
            }.padding(6).frame(width:110).background(Color.white.opacity(0.035),in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).stroke(selected ? .white : Color.white.opacity(0.13),lineWidth:selected ? 2 : 0.5))
        }.buttonStyle(.plain).accessibilityLabel(stock.name).accessibilityIdentifier(stock.id).accessibilityAddTraits(selected ? .isSelected : [])
    }
    var paperCards: some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:10) { ForEach(catalog.papers) { paper in
                stockCard(paper,selected:model.recipe.print.paperID==paper.id && !model.recipe.print.scanFilm) { model.change { $0.selectPaper(paper.id,catalog:catalog) } }
            } }.padding(2)
        }
    }
    var printPanel: some View {
        VStack(alignment:.leading,spacing:20) {
            Toggle("自动匹配冲印",isOn:Binding(get:{model.recipe.autoMatch},set:{ on in model.change { $0.autoMatch=on; if on { $0.recommend(catalog:catalog) } } })).font(.headline)
            Toggle("直接扫描胶片",isOn:Binding(get:{model.recipe.print.scanFilm},set:{ on in model.change { $0.print.scanFilm=on; $0.autoMatch=false } }))
            if !model.recipe.autoMatch {
                Text("手动组合已保留。负片直接扫描可能呈现真实负像。")
                    .font(.caption2).foregroundStyle(WorkshopTheme.gold)
                Button("应用推荐冲印") { model.change { $0.recommend(catalog:catalog) } }.font(.caption)
            }
            ruler("印相曝光",key:\.print.exposure,range:0.05...20,unit:" ×")
            ruler("品红滤色",key:\.print.magenta,range:-1...1)
            ruler("黄色滤色",key:\.print.yellow,range:-1...1)
            Text("相纸与扫描模式独立保存。印相参数修改由引擎复用已显影的底片缓存。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

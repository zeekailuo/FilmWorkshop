import SwiftUI

struct LightTableView: View {
    let store: WorkshopStore
    var initialIDs: [UUID] = []
    @State private var table = LightTableModel()
    @State private var history: [LightTableModel] = []
    @State private var selected: UUID?
    @State private var picking = false
    @State private var editing = false
    @State private var loaded = false
    @State private var error: String?

    @State private var viewport = LightTableViewport()
    @State private var fingers: LightTableFingers?
    @State private var touchStart: CGPoint?
    @State private var dragID: UUID?
    @State private var dragDelta = CGSize.zero
    @State private var navigating = false
    @State private var loupePoint: CGPoint?
    @State private var lensPlace = LightTableLoupePlace()
    @State private var detail: UIImage?
    @State private var detailID: UUID?
    @State private var detailError: String?
    @State private var detailEngine = FilmEngine()

    private var selectedPhoto: PhotoRecord? { store.photos.first { $0.id == selected } }

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { geometry in
                let size = geometry.size
                ZStack {
                    board(viewport, size: size)
                    TouchSurface { points, end, cancelled in
                        track(points, end: end, cancelled: cancelled)
                    }.accessibilityHidden(true)
                    if let point = loupePoint {
                        lens(at: point, size: size)
                    }
                    if table.order.isEmpty && loaded {
                        Button("从图库添加") { picking = true }.buttonStyle(.borderedProminent)
                    }
                }
                .frame(width: size.width, height: size.height).clipped()
                .onChange(of: size, initial: true) { measure(size) }
                .onChange(of: table.half) { measure(size) }
                .onChange(of: table.order.isEmpty) {
                    if table.order.isEmpty { loupePoint = nil; selected = nil }
                }
            }

            Text(detailError ?? selectedPhoto?.name ?? "\(table.order.count) 张底片 · \(table.paper.name)")
                .font(.subheadline).lineLimit(1).accessibilityIdentifier("table-caption")
            HStack {
                Button { picking = true } label: { Label("加片", systemImage: "plus") }
                Spacer()
                if let selected {
                    Button { editing = true } label: { Label("冲洗", systemImage: "slider.horizontal.3") }
                    Spacer()
                    Button { change { $0.turnQuarter(selected) } } label: { Image(systemName: "rotate.right") }
                        .accessibilityLabel("旋转底片")
                    Spacer()
                    Button { change { $0.takeOff(selected) }; self.selected = nil } label: { Image(systemName: "minus.circle") }
                        .accessibilityLabel("从台面取下")
                } else {
                    Button { change { $0.tidy($0.order) } } label: { Label("整理", systemImage: "square.grid.2x2") }
                        .disabled(table.order.isEmpty)
                    Spacer()
                    Menu(table.paper.name) {
                        ForEach(LightTablePaper.allCases) { paper in
                            Button(paper.name) { change { $0.relayout(paper: paper, portrait: $0.portrait) } }
                        }
                        Button("旋转台面") { change { $0.orient(portrait: !$0.portrait) } }
                    }.accessibilityLabel("台面尺寸")
                }
                Spacer()
                Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .accessibilityLabel("撤销台面操作").disabled(history.isEmpty)
            }
            .buttonStyle(.bordered).padding(.horizontal).padding(.bottom).disabled(!loaded)
        }
        .navigationTitle("观片台").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if viewport.isZoomed {
                    Button { viewport.setZoom(1); centreLoupe() } label: {
                        Text("\(viewport.zoom, format: .number.precision(.fractionLength(1)))×")
                    }.accessibilityLabel("适应台面").accessibilityValue(String(format: "%.2f", viewport.zoom))
                }
                Button {
                    if loupePoint == nil { centreLoupe(enable: true) } else { loupePoint = nil }
                } label: {
                    Image(systemName: loupePoint == nil ? "plus.magnifyingglass" : "magnifyingglass.circle.fill")
                }.accessibilityLabel(loupePoint == nil ? "打开放大镜" : "关闭放大镜").disabled(table.order.isEmpty)
            }
        }
        .task(id: detailPhoto.map { DetailRequest(id: $0.id, modified: $0.modified) }) {
            await readDetail(detailPhoto)
        }
        .navigationDestination(isPresented: $editing) {
            if let photo = selectedPhoto { EditorView(model: .init(record: photo, store: store), backLabel: "返回观片台") }
        }
        .sheet(isPresented: $picking) {
            TablePicker(store: store, existing: Set(table.order), add: add)
        }
        .alert("观片台", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
        .onAppear {
            if !loaded {
                do { table = try store.loadTable(); loaded = true; add(initialIDs) }
                catch { self.error = error.localizedDescription }
            } else {
                for id in table.order {
                    if let size = store.tableSize(for: id) { table.setSize(id, size) }
                }
            }
        }
    }

    // Mark lengths from the Mac pad shader's ticks(), drawn once in board coordinates.
    private func tableScale(pointsPerMM scale: CGFloat) -> some View {
        Canvas { context, size in
            var marks = Path()
            for horizontal in [true, false] {
                let edge = horizontal ? size.width : size.height
                for mm in 1..<max(1, Int(edge / scale)) {
                    let cm = mm.isMultiple(of: 10)
                    let length = cm ? 4.2 : (mm.isMultiple(of: 5) ? 2.8 : 1.8)
                    let along = CGFloat(mm) * scale
                    marks.move(to: horizontal ? CGPoint(x: along, y: 0) : CGPoint(x: 0, y: along))
                    marks.addLine(to: horizontal ? CGPoint(x: along, y: length * scale) : CGPoint(x: length * scale, y: along))
                    if cm && mm.isMultiple(of: 20) {
                        let label = Text("\(mm / 10)").font(.system(size: 7)).foregroundStyle(.gray)
                        let at = horizontal ? CGPoint(x: along, y: length * scale + 5) : CGPoint(x: length * scale + 6, y: along)
                        context.draw(label, at: at)
                    }
                }
            }
            context.stroke(marks, with: .color(.black.opacity(0.32)), lineWidth: 0.45)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func measure(_ size: CGSize) {
        viewport.measure(size: size, inset: .init(top: 6, left: 6, bottom: 6, right: 6), half: table.half)
        if loupePoint != nil { centreLoupe() }
    }

    private func centreLoupe(enable: Bool = false) {
        guard enable || loupePoint != nil else { return }
        let point = selected.flatMap { table.item($0) }.map { viewport.toScreen($0.centre) } ?? viewport.middle
        lensPlace.reset()
        moveLoupe(point)
    }

    private func moveLoupe(_ point: CGPoint) {
        let p = CGPoint(x: min(max(0, point.x), viewport.size.width), y: min(max(0, point.y), viewport.size.height))
        loupePoint = p
        lensPlace.step(finger: p, view: viewport.size, radius: viewport.lensRadius, rim: viewport.lensRim,
                       dt: 1 / 60, reduce: true)
    }

    private func board(_ v: LightTableViewport, size: CGSize, sample: CGPoint? = nil) -> some View {
        let mag = sample == nil ? 1.0 : LightTable.mag
        func project(_ world: CGPoint) -> CGPoint {
            let p = v.toScreen(world)
            guard let sample else { return p }
            return CGPoint(x: size.width / 2 + (p.x - sample.x) * mag, y: size.height / 2 + (p.y - sample.y) * mag)
        }
        return ZStack {
            Color.black
            RoundedRectangle(cornerRadius: 5 * mag)
                .fill(Color(white: 0.94)).overlay { tableScale(pointsPerMM: v.s * mag) }
                .frame(width: table.half.width * 2 * v.s * mag, height: table.half.height * 2 * v.s * mag)
                .position(project(.zero))
            ForEach(table.pile) { item in
                let point = project(item.centre)
                let photo = store.photos.first { $0.id == item.id }
                let thumb = store.thumbnails[item.id]
                let image = sample != nil && detailID == item.id ? detail ?? thumb : thumb
                Group {
                    if let image { Image(uiImage: image).resizable().scaledToFit() }
                    else { Color.gray.overlay { Image(systemName: "photo") } }
                }
                .frame(width: item.w * v.s * mag, height: item.h * v.s * mag)
                .overlay { if sample == nil && selected == item.id { Rectangle().strokeBorder(WorkshopTheme.gold, lineWidth: 2) } }
                .rotationEffect(.radians(-item.rot)).shadow(radius: 1)
                .accessibilityElement(children: .ignore).accessibilityLabel(photo?.name ?? "底片")
                .accessibilityAddTraits(.isButton).accessibilityAction { selected = item.id }
                .accessibilityHidden(sample != nil)
                .position(x: point.x + (dragID == item.id ? dragDelta.width : 0),
                          y: point.y + (dragID == item.id ? dragDelta.height : 0))
                .task(id: store.thumbnails.request(photo)) {
                    guard sample == nil else { return }
                    await store.refreshThumbnail(item.id)
                    if let size = store.tableSize(for: item.id) { table.setSize(item.id, size) }
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func lens(at point: CGPoint, size: CGSize) -> some View {
        let radius = viewport.lensRadius
        let centre = lensPlace.centre(finger: point, view: size, radius: radius, rim: viewport.lensRim)
        return ZStack {
            board(viewport, size: CGSize(width: radius * 2, height: radius * 2), sample: point)
                .accessibilityHidden(true)
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(.gray, lineWidth: viewport.lensRim) }
                .shadow(radius: 4).position(centre)
            Circle().strokeBorder(.black.opacity(0.65), lineWidth: 2)
                .overlay { Circle().strokeBorder(.white, lineWidth: 1) }.frame(width: 12, height: 12).position(point)
        }
        .allowsHitTesting(false).accessibilityElement(children: .ignore)
        .accessibilityLabel("三倍放大镜").accessibilityValue(detailPhoto?.name ?? "台面")
    }

    private var detailPhoto: PhotoRecord? {
        guard !editing, let point = loupePoint, let id = table.hit(viewport.toWorld(point)) else { return nil }
        return store.photos.first { $0.id == id }
    }

    private struct DetailRequest: Equatable {
        let id: UUID
        let modified: Date
    }

    private func readDetail(_ photo: PhotoRecord?) async {
        detail = nil
        detailID = nil
        detailError = nil
        guard let photo else { await detailEngine.close(); return }
        do {
            try await Task.sleep(for: .milliseconds(100))
            let data = try await store.data(for: photo, localPreviewOnly: true)
            try Task.checkCancellation()
            let image: CGImage?
            if photo.edited {
                image = try await detailEngine.render(data: data, sourceID: photo.id, recipe: photo.recipe, maxEdge: 2560, priority: .detail).image
                await detailEngine.close()
            } else {
                image = try await RenderScheduler.shared.run(.detail) {
                    await EditorModel.readOriginalPreview(data, maxEdge: 2560).image
                }
            }
            try Task.checkCancellation()
            guard let image else { throw EngineFailure(message: "无法解码原件") }
            detail = UIImage(cgImage: image)
            detailID = photo.id
        } catch {
            await detailEngine.close()
            if !Task.isCancelled { detailError = "仅显示缩略图，请确认原件已在本机。" }
        }
    }

    private func track(_ points: [CGPoint], end: CGPoint?, cancelled: Bool) {
        guard viewport.measured else { return }
        if let p = points.first {
            if touchStart == nil {
                touchStart = p
                dragID = loupePoint == nil ? table.hit(viewport.toWorld(p)) : nil
                fingers = LightTableFingers(points, viewport)
            }
            if points.count >= 2 { navigating = true; dragID = nil; dragDelta = .zero }
            if navigating {
                fingers?.move(points, &viewport)
            } else if loupePoint != nil {
                moveLoupe(p)
            } else if dragID != nil, let start = touchStart {
                dragDelta = CGSize(width: p.x - start.x, height: p.y - start.y)
            } else {
                fingers?.move(points, &viewport)
            }
            return
        }
        if !cancelled, !navigating, loupePoint == nil, let end, let start = touchStart {
            selected = dragID
            if let id = dragID, hypot(end.x - start.x, end.y - start.y) >= 4 {
                let delta = CGVector(dx: (end.x - start.x) / viewport.s, dy: (start.y - end.y) / viewport.s)
                change { $0.toFront(id); $0.move(id, by: delta) }
            }
        }
        viewport = viewport.settled(about: end ?? viewport.middle)
        fingers = nil
        touchStart = nil
        dragID = nil
        dragDelta = .zero
        navigating = false
    }

    private func add(_ ids: [UUID]) {
        let fresh = ids.filter { !table.order.contains($0) }
        guard table.order.count + fresh.count <= LightTable.films else {
            error = "当前台面最多可放 \(LightTable.films) 张底片。"
            return
        }
        change { next in
            for id in fresh {
                if let size = store.tableSize(for: id) { next.place(id, size: size) }
            }
        }
    }

    private func change(_ apply: (inout LightTableModel) -> Void) {
        var next = table
        apply(&next)
        guard loaded, next != table else { return }
        do {
            try store.saveTable(next)
            history.append(table)
            if history.count > 30 { history.removeFirst() }
            table = next
        } catch { self.error = error.localizedDescription }
    }

    private func undo() {
        guard let last = history.last else { return }
        do {
            try store.saveTable(last)
            table = last
            history.removeLast()
            selected = nil
        } catch { self.error = error.localizedDescription }
    }
}

/// Keep one continuous UIKit touch stream as fingers join and leave the table.
private struct TouchSurface: UIViewRepresentable {
    var send: ([CGPoint], CGPoint?, Bool) -> Void

    func makeUIView(context: Context) -> Surface {
        let surface = Surface()
        surface.isMultipleTouchEnabled = true
        surface.isAccessibilityElement = false
        return surface
    }
    func updateUIView(_ view: Surface, context: Context) { view.send = send }

    final class Surface: UIView {
        var send: (([CGPoint], CGPoint?, Bool) -> Void)?
        private var active: Set<UITouch> = []

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            active.formUnion(touches)
            publish()
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { publish() }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            active.subtract(touches)
            send?(active.map { $0.location(in: self) }, touches.first?.location(in: self), false)
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            active.removeAll()
            send?([], nil, true)
        }
        private func publish() { send?(active.map { $0.location(in: self) }, nil, false) }
    }
}

/// Stand loupe outline from SpektraLab v2.4.2 DesignSystem/DrawnIcons.swift.
struct StandLoupeGlyph: View {
    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2, y: size.height / 2)
            let scale = min(size.width, size.height) / 20
            context.scaleBy(x: scale, y: scale)
            var path = Path()
            path.move(to: CGPoint(x: -4.675, y: -8.113)); path.addLine(to: CGPoint(x: 4.675, y: -8.113))
            path.move(to: CGPoint(x: -3.987, y: -8.113)); path.addLine(to: CGPoint(x: -7.562, y: 8.113))
            path.addLine(to: CGPoint(x: 7.562, y: 8.113)); path.addLine(to: CGPoint(x: 3.987, y: -8.113))
            path.move(to: CGPoint(x: -5.362, y: -1.788)); path.addLine(to: CGPoint(x: 5.362, y: -1.788))
            context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct TablePicker: View {
    let store: WorkshopStore
    let existing: Set<UUID>
    let add: ([UUID]) -> Void
    @State private var selection: [UUID] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(store.photos) { photo in
                Button {
                    if let i = selection.firstIndex(of: photo.id) { selection.remove(at: i) }
                    else { selection.append(photo.id) }
                } label: {
                    HStack {
                        if let image = store.thumbnails[photo.id] {
                            Image(uiImage: image).resizable().scaledToFit().frame(width: 48, height: 40)
                        }
                        Text(photo.name).lineLimit(1)
                        Spacer()
                        if existing.contains(photo.id) { Text("已在台面").font(.caption) }
                        else if selection.contains(photo.id) { Image(systemName: "checkmark") }
                    }
                }.disabled(existing.contains(photo.id))
                .task(id: store.thumbnails.request(photo)) { await store.refreshThumbnail(photo.id) }
            }
            .navigationTitle("添加到观片台").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("放上 \(selection.count) 张") { dismiss(); add(selection) }.disabled(selection.isEmpty)
                }
            }
        }
    }
}

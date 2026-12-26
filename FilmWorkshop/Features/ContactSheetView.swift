import SwiftUI

struct ContactSheetView: View {
    let store: WorkshopStore
    let records: [PhotoRecord]
    @Environment(\.dismiss) private var dismiss
    @State private var base: CGImage?
    @State private var result: Output?
    @State private var includesFilm = true
    @State private var progress = 0
    @State private var error: String?
    @State private var saving = false
    @State private var saved = false
    @State private var attempt = 0

    private struct Output {
        let image: CGImage
        let url: URL
        let includeFilm: Bool
    }

    private var currentOutput: Output? { result?.includeFilm == includesFilm ? result : nil }

    var body: some View {
        let request = OutputRequest(base: base, includeFilm: includesFilm)
        return NavigationStack {
            VStack(spacing: 18) {
                Spacer()
                if let currentOutput {
                    Image(decorative: currentOutput.image, scale: 1).resizable().scaledToFit()
                        .accessibilityLabel("接触印样预览")
                } else if error == nil {
                    if base != nil { ProgressView("正在排版…") }
                    else {
                        ProgressView("正在冲印 \(min(progress + 1, records.count)) / \(records.count)")
                        if records.indices.contains(progress), records[progress].assetID != nil, records[progress].originalFile == nil, records[progress].pickerFile == nil {
                            Text("仅存于 iCloud 的原件需先下载。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let error {
                    Text(error).font(.callout).foregroundStyle(.orange)
                    if currentOutput == nil { Button("重试") { attempt += 1 } }
                }
                Spacer()
                Toggle("显示胶片型号", isOn: $includesFilm)
                    .disabled(base == nil || saving)
                if let url = currentOutput?.url {
                    HStack {
                        ShareLink(item: url) { Label("分享印样", systemImage: "square.and.arrow.up") }
                        Spacer()
                        Button(saved ? "已存入相册" : "存入相册") { Task { await save(url) } }
                            .disabled(saved || saving)
                    }.buttonStyle(.bordered)
                }
            }
            .padding()
            .navigationTitle("接触印样").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(saving) }
        }
        .interactiveDismissDisabled(saving)
        .task(id: attempt) { await prepare() }
        .task(id: request) {
            if let base = request.base { await updateOutput(base, includeFilm: request.includeFilm) }
        }
        .onDisappear { discardFile() }
    }

    private func prepare() async {
        let engine = FilmEngine()
        let layout = ContactSheetLayout(count: records.count)
        progress = 0; error = nil
        do {
            let canvas = try layout.makeCanvas()
            for (index, record) in records.enumerated() {
                try Task.checkCancellation()
                progress = index
                let data = try await store.data(for: record)
                let frame = try await engine.render(data: data, sourceID: record.id, recipe: record.recipe,
                                                    maxEdge: max(1, Int(ceil(layout.cellWidth))), priority: .contact)
                layout.place(frame.image, at: index, in: canvas)
            }
            try Task.checkCancellation()
            guard let sheet = canvas.makeImage() else { throw EngineFailure(message: "无法读取印样画布。") }
            base = sheet
        } catch {
            if !Task.isCancelled {
                let name = records.indices.contains(progress) ? records[progress].name : ""
                self.error = "\(name)：\(error.localizedDescription)"
            }
        }
        await engine.close()
    }

    private func discardFile() {
        if let result { try? FileManager.default.removeItem(at: result.url) }
        result = nil
    }

    private struct OutputRequest: Equatable {
        let base: CGImage?
        let includeFilm: Bool
    }

    @concurrent private static func encode(base: CGImage, films: [String], includeFilm: Bool) async throws -> (CGImage, URL) {
        try Task.checkCancellation()
        let image = try ContactSheetLayout(count: films.count).labeled(base, films: films, includeFilm: includeFilm)
        try Task.checkCancellation()
        return (image, try ContactSheetLayout.writeJPEG(image))
    }

    private func updateOutput(_ base: CGImage, includeFilm: Bool) async {
        discardFile()
        saved = false; error = nil
        do {
            let films = records.map { store.catalog.stock($0.recipe.film.stockID)?.name ?? $0.recipe.film.stockID }
            let (sheet, file) = try await RenderScheduler.shared.run(.contact) {
                try await Self.encode(base: base, films: films, includeFilm: includeFilm)
            }
            if Task.isCancelled || includeFilm != includesFilm {
                try? FileManager.default.removeItem(at: file)
                return
            }
            result = Output(image: sheet, url: file, includeFilm: includeFilm)
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func save(_ url: URL) async {
        saving = true
        defer { saving = false }
        do {
            try await EditorModel.addFileToPhotos(url)
            saved = true; error = nil
        } catch { self.error = error.localizedDescription }
    }
}

import SwiftUI

struct RecentlyDeletedView: View {
    @Bindable var store: WorkshopStore
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<UUID> = []
    @State private var deleting = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.deleted) { item in
                        Button {
                            if !selection.insert(item.id).inserted { selection.remove(item.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selection.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title2)
                                DeletedPreview(store: store, item: item)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.record.name).foregroundStyle(.primary).lineLimit(1)
                                    Text("移除于 \(item.deletedAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text("\(item.record.format) · \(store.catalog.stock(item.record.recipe.film.stockID)?.name ?? "原配方")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }.foregroundStyle(.white)
                                Spacer()
                                if item.record.favorite == true { Image(systemName: "heart.fill") }
                            }.contentShape(Rectangle())
                        }.accessibilityIdentifier("deleted-" + item.record.name)
                            .accessibilityAddTraits(selection.contains(item.id) ? .isSelected : [])
                    }
                } footer: {
                    Text("保留至手动删除。恢复时会保留编辑、收藏和拍摄日期。系统照片和文件引用仍需原件可用。")
                }
            }
            .navigationTitle("最近删除")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(selection.count == store.deleted.count ? "取消全选" : "全选") {
                        selection = selection.count == store.deleted.count ? [] : Set(store.deleted.map(\.id))
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Button("永久删除", role: .destructive) { deleting = true }
                    Spacer()
                    Button("恢复所选（\(selection.count)）") { apply(permanently: false) }
                        .accessibilityIdentifier("restore-deleted")
                }.disabled(selection.isEmpty || store.recoveryNotice != nil).padding().background(.bar)
            }
            .disabled(store.writing)
            .interactiveDismissDisabled(store.writing)
            .alert("永久删除 \(selection.count) 项？", isPresented: $deleting) {
                Button("永久删除", role: .destructive) { apply(permanently: true) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除所选编辑记录和仅由它们使用的 App 内原件，可能是唯一副本。无法撤销。系统照片和外部文件不受影响。")
            }
            .alert("未能完成", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private func apply(permanently: Bool) {
        let ids = selection
        Task {
            do {
                try await store.recoverDeleted(ids, permanently: permanently)
                selection.removeAll()
                if store.deleted.isEmpty { dismiss() }
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct DeletedPreview: View {
    let store: WorkshopStore
    let item: DeletedPhoto
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: "photo").foregroundStyle(.secondary) }
        }
        .frame(width: 54, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityHidden(true)
        .task(id: item.id) { image = await store.deletedPreview(item) }
        .onDisappear { image = nil }
    }
}

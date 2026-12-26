import SwiftUI

struct RecipeCopySheet: View {
    let name: String
    let copy: (Set<RecipeGroup>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var groups: Set<RecipeGroup> = [.stock]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(RecipeGroup.allCases, id: \.self) { group in
                        Toggle(group.rawValue, isOn: Binding(get: { groups.contains(group) }, set: { enabled in
                            if enabled { groups.insert(group) } else { groups.remove(group) }
                        }))
                    }
                } header: { Text(name) } footer: { Text("在图库多选照片后，从「所选照片操作」套用这些设置。") }
            }
            .navigationTitle("复制冲洗设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("复制") { copy(groups); dismiss() }.disabled(groups.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

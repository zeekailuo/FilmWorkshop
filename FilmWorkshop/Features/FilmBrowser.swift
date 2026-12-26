import SwiftUI

/// Browsing a shelf does not select its first film or alter the photograph.
struct FilmBrowser<Card: View>: View {
    let groups: [FilmBrandGroup]
    let selectedID: String
    @ViewBuilder let card: (Stock) -> Card
    @State private var browsedID: String?

    var body: some View {
        if let group = groups.first(where: { $0.id == browsedID })
            ?? groups.first(where: { $0.films.contains(where: { $0.id == selectedID }) })
            ?? groups.first {
            VStack(alignment: .leading, spacing: 3) {
                Menu {
                    ForEach([true, false], id: \.self) { positive in
                        let shelves = groups.filter { $0.isPositive == positive }
                        if !shelves.isEmpty {
                            Section(positive ? "正片" : "负片") {
                                ForEach(shelves) { shelf in
                                    Button {
                                        browsedID = shelf.id
                                    } label: {
                                        if shelf.id == group.id { Label(shelf.brand, systemImage: "checkmark") }
                                        else { Text(shelf.brand) }
                                    }
                                    .accessibilityIdentifier("shelf-" + shelf.id)
                                }
                            }
                        }
                    }
                } label: {
                    Label(group.title, systemImage: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold)).padding(.vertical, 4)
                }
                .accessibilityIdentifier("film-shelf")
                .menuOrder(.fixed)
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(group.films) { film in card(film).id(film.id) }
                        }.padding(2)
                    }
                    .onChange(of: group.films.map(\.id), initial: true) { _, ids in
                        if ids.contains(selectedID) { reader.scrollTo(selectedID, anchor: .center) }
                        else if let first = ids.first { reader.scrollTo(first, anchor: .leading) }
                    }
                }
            }
        } else {
            Text("没有符合条件的胶片").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct PrintChoiceMenu: View {
    let recipe: EditRecipe
    let catalog: FilmCatalog
    let recommend: () -> Void
    let scan: () -> Void
    let choosePaper: (Stock) -> Void

    var body: some View {
        Menu {
            Button("使用胶片推荐", action: recommend)
            Button("直接扫描胶片", action: scan)
            Section("印相材料") {
                ForEach(catalog.papers) { paper in
                    Button { choosePaper(paper) } label: {
                        if !recipe.print.scanFilm && recipe.print.paperID == paper.id {
                            Label(paper.name, systemImage: "checkmark")
                        } else { Text(paper.name) }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(recipe.autoMatch ? "推荐" : "手动").foregroundStyle(.secondary)
                Text(catalog.printName(for: recipe)).lineLimit(1)
                Spacer(minLength: 2)
                Text("更换").foregroundStyle(WorkshopTheme.gold)
                Image(systemName: "chevron.down").foregroundStyle(WorkshopTheme.gold)
            }.font(.caption).padding(.vertical, 5)
        }
        .accessibilityIdentifier("print-choice")
        .menuOrder(.fixed)
    }
}

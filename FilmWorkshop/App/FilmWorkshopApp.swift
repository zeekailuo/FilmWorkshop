import SwiftUI

@main struct FilmWorkshopApp: App {
    @State private var store = WorkshopStore(deferred: true)
    init() {
        Task.detached(priority: .background) { TemporaryExport.clearExpired() }
        UISegmentedControl.appearance().selectedSegmentTintColor = .white
        UISegmentedControl.appearance().setTitleTextAttributes([.foregroundColor: UIColor.black], for: .selected)
        UISegmentedControl.appearance().setTitleTextAttributes([.foregroundColor: UIColor.lightGray], for: .normal)
    }
    var body: some Scene {
        WindowGroup {
            Group {
                if store.loading {
                    ProgressView("正在打开图库…").task { await store.openLibrary() }
                } else {
                    LibraryView(store: store)
                }
            }
                .defaultAppStorage(.workshop)
                .preferredColorScheme(.dark)
                .tint(WorkshopTheme.gold)
        }
    }
}

enum WorkshopTheme {
    static let gold = Color(red: 0.78, green: 0.66, blue: 0.42)
    static let panel = Color(white: 0.065)
    static let muted = Color(white: 0.55)
}

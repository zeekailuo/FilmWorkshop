import SwiftUI
import UIKit

/// The editor, Photos write and share sheet hold independent references.
/// Releasing the last one retires only this generated output.
final class TemporaryExport: Identifiable, Sendable {
    let url: URL
    init(_ url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url) }

    static func clearExpired(in directory: URL = .temporaryDirectory, now: Date = Date()) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        let prefix = "FilmWorkshop-"
        for file in files ?? [] {
            let name = file.deletingPathExtension().lastPathComponent
            guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
                  ["jpg", "jpeg", "heic", "png", "tiff", "tif"].contains(file.pathExtension.lowercased()),
                  let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let date = values.contentModificationDate, now.timeIntervalSince(date) > 86400 else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}

struct ExportActivity: UIViewControllerRepresentable {
    let file: TemporaryExport
    let completed: @MainActor @Sendable () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { [file, completed] _, success, _, _ in
            withExtendedLifetime(file) {
                if success { Task { @MainActor in completed() } }
            }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

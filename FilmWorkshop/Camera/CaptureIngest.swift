import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Camera capture → library ingestion. The captured original bytes are the
/// source of truth. Stage the shutter snapshot before the file in Originals.
/// The committed PhotoRecord references that file so later edits decode the
/// original instead of compounding filters over previous output.
enum CaptureIngest {
    /// Writes the original capture file and returns its store-root-relative
    /// path for `PhotoRecord.originalFile`. Throws before touching the
    /// library so a failed write never leaves a record without an original.
    nonisolated static func writeOriginal(_ data: Data, root: URL, ext: String) throws -> String {
        let directory = root.appendingPathComponent("Originals", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = UUID().uuidString + "." + ext
        try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        return "Originals/" + name
    }

    static func journal(_ id: UUID, root: URL) -> URL {
        root.appendingPathComponent("PendingCaptures/\(id.uuidString).json")
    }

    @concurrent static func stage(_ record: PhotoRecord, data: Data, root: URL) async throws {
        let span = WorkshopDiagnostics.Span(.original)
        var success = false
        defer { span.end(success ? .ok : .failed) }
        guard let path = record.originalFile, let format = record.captureFormat,
              path == "Originals/\(record.id.uuidString).\(format.fileExtension)" else { throw CocoaError(.fileWriteInvalidFileName) }
        let original = root.appendingPathComponent(path)
        let ticket = journal(record.id, root: root)
        let fm = FileManager.default
        try fm.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: ticket.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: original.path) {
            guard let saved = pending(file: original, root: root), saved.recipe == record.recipe,
                  try Data(contentsOf: original, options: .mappedIfSafe) == data else { throw CocoaError(.fileWriteFileExists) }
        } else {
            try JSONEncoder().encode(record).write(to: ticket, options: .atomic)
            try data.write(to: original, options: .atomic)
        }
        success = true
    }

    static func pending(file: URL, root: URL) -> PhotoRecord? {
        guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
              let data = try? Data(contentsOf: journal(id, root: root)),
              let record = try? JSONDecoder().decode(PhotoRecord.self, from: data),
              record.id == id, record.originalFile == "Originals/" + file.lastPathComponent,
              record.pickerFile == nil, record.bookmark == nil, record.assetID == nil else { return nil }
        return record
    }

    static func cleanPending(root: URL, saved: Set<UUID>) {
        let fm = FileManager.default
        let directory = root.appendingPathComponent("PendingCaptures")
        for entry in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            guard entry.pathExtension == "json", let id = UUID(uuidString: entry.deletingPathExtension().lastPathComponent) else { continue }
            // A journal with no original means termination before atomic installation.
            if saved.contains(id) || !CaptureFormat.allCases.contains(where: {
                fm.fileExists(atPath: root.appendingPathComponent("Originals/\(id.uuidString).\($0.fileExtension)").path)
            }) { try? fm.removeItem(at: entry) }
        }
    }

    nonisolated static func thumbnail(_ data: Data) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceThumbnailMaxPixelSize: 480, kCGImageSourceCreateThumbnailWithTransform: true]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let bytes = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, image, nil)
        return CGImageDestinationFinalize(dst) ? bytes as Data : nil
    }

    static func captureName(date: Date = .now) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "'Shot_'yyyyMMdd_HHmmss"
        return formatter.string(from: date)
    }
}

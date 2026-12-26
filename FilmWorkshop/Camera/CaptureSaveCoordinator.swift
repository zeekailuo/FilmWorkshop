import Foundation
import Observation

/// One outstanding original per library. A failure remains retryable even
/// when the camera is dismissed and presented again.
@MainActor @Observable final class CaptureSaveCoordinator {
    enum CapturePhase: Equatable {
        case idle, capturing, saving, saved
        /// The camera never produced data (interrupted, session error):
        /// retrying a save is meaningless, only a retake helps.
        case captureFailed(String)
        /// The capture produced data but persistence failed: the original
        /// bytes/file are kept and a retry must reuse the same ticket.
        case saveFailed(String)
    }

    struct CaptureSaveTicket {
        let data: Data
        let snapshot: CaptureSnapshot
        let takenAt: Date
    }

    struct Saved {
        let record: PhotoRecord
    }

    private(set) var phase: CapturePhase = .idle
    private var pending: CaptureSaveTicket?

    var canCapture: Bool {
        switch phase {
        case .idle, .saved, .captureFailed: pending == nil
        case .capturing, .saving, .saveFailed: false
        }
    }

    func begin() -> Bool {
        guard canCapture else { return false }
        phase = .capturing
        return true
    }

    func captureFailed(_ error: Error) {
        guard phase == .capturing else { return }
        phase = .captureFailed(error.localizedDescription)
    }

    func resetFailure() {
        if case .captureFailed = phase { phase = .idle }
    }

    func discardFailed() {
        guard case .saveFailed = phase else { return }
        pending = nil
        phase = .idle
    }

    func receive(_ data: Data, snapshot: CaptureSnapshot, takenAt: Date, store: WorkshopStore) async -> Saved? {
        guard phase == .capturing, pending == nil else { return nil }
        return await persist(CaptureSaveTicket(data: data, snapshot: snapshot, takenAt: takenAt), store: store)
    }

    func retry(store: WorkshopStore) async -> Saved? {
        guard case .saveFailed = phase, let pending else { return nil }
        return await persist(pending, store: store)
    }

    private func persist(_ input: CaptureSaveTicket, store: WorkshopStore) async -> Saved? {
        phase = .saving
        let ticket = input
        do {
            let record = try await commitSave(ticket, store: store)
            pending = nil
            phase = .saved
            return Saved(record: record)
        } catch {
            pending = ticket
            phase = .saveFailed(error.localizedDescription)
            return nil
        }
    }

    private func commitSave(_ ticket: CaptureSaveTicket, store: WorkshopStore) async throws -> PhotoRecord {
        let snapshot = ticket.snapshot
        let ext = snapshot.format.fileExtension
        let record = PhotoRecord(id: snapshot.id, name: CaptureIngest.captureName(date: ticket.takenAt),
                                 format: ext.uppercased(), originalFile: "Originals/\(snapshot.id.uuidString).\(ext)",
                                 captureFormat: snapshot.format, modified: ticket.takenAt, addedAt: ticket.takenAt,
                                 takenAt: ticket.takenAt, recipe: snapshot.recipe)
        try await CaptureIngest.stage(record, data: ticket.data, root: store.root)
        try await store.commitCapture(record)
        try? FileManager.default.removeItem(at: CaptureIngest.journal(record.id, root: store.root))
        // The camera and gallery request the newest visible ID on demand. They
        // never queue captured Data or block the next shutter on ImageIO.
        return record
    }
}

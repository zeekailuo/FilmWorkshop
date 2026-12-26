import Foundation

/// One high-memory job across all engine instances. Keep FIFO order within
/// each class. Cancellation never tears down a synchronous native call.
actor RenderScheduler {
    enum Priority: Int, CaseIterable, Sendable {
        case export, editor, detail, contact, thumbnail
        var metric: WorkshopDiagnostics.Stage {
            switch self {
            case .export: .export
            case .editor: .preview
            case .detail: .detail
            case .contact: .contact
            case .thumbnail: .thumbnail
            }
        }
    }

    static let shared = RenderScheduler()
    private struct Waiter {
        let id: UUID
        let priority: Priority
        let resume: CheckedContinuation<Void, Error>
    }
    private var occupied = false
    private var queue: [Waiter] = []
    var waiting: Int { queue.count }

    private func acquire(_ priority: Priority) async throws {
        try Task.checkCancellation()
        if !occupied { occupied = true; return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.append(Waiter(id: id, priority: priority, resume: continuation))
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index).resume.resume(throwing: CancellationError())
        }
    }

    private func release() {
        for priority in Priority.allCases {
            if let index = queue.firstIndex(where: { $0.priority == priority }) {
                queue.remove(at: index).resume.resume()
                return
            }
        }
        occupied = false
    }

    func run<T: Sendable>(_ priority: Priority, _ work: @Sendable () async throws -> T) async throws -> T {
        try await acquire(priority)
        defer { release() }
        try Task.checkCancellation()
        let timer = WorkshopDiagnostics.Span(priority.metric)
        do {
            let value = try await work()
            timer.end()
            return value
        } catch {
            timer.end(error is CancellationError ? .cancelled : .failed)
            throw error
        }
    }
}

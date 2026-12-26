import Foundation
import os
import ImageIO

enum ExportStep: Int, Sendable {
    case queued, check, decode, develop, convert, encode
    var label: String {
        switch self {
        case .queued: "等待当前冲洗结束"
        case .check: "检查临时空间"
        case .decode: "正在解码原件"
        case .develop: "正在进行原尺寸光谱冲印"
        case .convert: "正在转换色彩与应用签名"
        case .encode: "正在编码并写入文件"
        }
    }
    var metric: WorkshopDiagnostics.Stage {
        switch self {
        case .queued: .export
        case .check: .prepare
        case .decode: .decode
        case .develop: .develop
        case .convert: .convert
        case .encode: .encode
        }
    }
}

typealias ExportProgress = @Sendable (ExportStep) -> Void

/// Native rendering and encoding report from different executors. Record
/// transitions at the source even when the main thread has not drawn yet.
final class ExportTrace: Sendable {
    private struct State: Sendable {
        var step: ExportStep = .queued
        var timer: WorkshopDiagnostics.Span?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    var current: ExportStep { state.withLock { $0.step } }

    func begin(_ step: ExportStep) {
        let old = state.withLock { state in
            let timer = state.timer
            state.step = step
            state.timer = WorkshopDiagnostics.Span(step.metric)
            return timer
        }
        old?.end()
    }

    func finish(_ result: WorkshopDiagnostics.Result) {
        let timer = state.withLock { $0.timer }
        timer?.end(result)
    }
}

struct ExportResult: Sendable {
    let file: TemporaryExport
    let width: Int
    let height: Int
    let bytes: Int64
}

enum ExportSpace {
    // Input staging and destination conversion are sequential. Recheck using
    // actual canvas dimensions after the film gate and borders have run.
    static func check(width: Int, height: Int, recipe: ExportRecipe, input: Bool, available: Int64?) throws {
        guard let available, width > 0, height > 0 else { return }
        let pixels = Double(width) * Double(height)
        let bytesPerPixel = recipe.bitsPerComponent == 16 ? 8.0 : 4.0
        let staging = pixels >= 8_000_000 ? pixels * (input ? 12 : bytesPerPixel) : 0
        let output = pixels * (recipe.format.lossless ? bytesPerPixel : 1)
        let estimate = input ? max(staging, output) : staging + output
        guard Double(available) >= estimate else {
            let amount = ByteCountFormatter.string(fromByteCount: Int64(min(estimate, 9e18)), countStyle: .file)
            throw EngineFailure(message: "可用空间不足，此阶段预计需要约 \(amount)。请腾出空间后重试，原件和编辑均会保留。")
        }
    }

    static var available: Int64? {
        let values = try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}

import Foundation
#if DEBUG
import os
import SwiftUI
#endif

enum WorkshopDiagnostics {
    enum Stage: String, Sendable {
        case library = "打开图库", save = "保存索引", capture = "拍摄", lens = "切换镜头"
        case original = "保存原件", thumbnail = "缩略图", preview = "编辑预览", detail = "观片台", contact = "接触印样"
        case prepare = "检查空间", decode = "解码原件", develop = "光谱冲印", convert = "转换色彩与签名"
        case encode = "编码文件", export = "导出", memory = "内存警告", thermal = "温度状态变化"
    }

    enum Result: String, Sendable { case ok = "完成", failed = "失败", cancelled = "取消", started = "开始" }

    struct Span: Sendable {
        #if DEBUG
        let stage: Stage
        let start: CFAbsoluteTime
        #endif
        init(_ stage: Stage) {
            #if DEBUG
            self.stage = stage
            start = CFAbsoluteTimeGetCurrent()
            #endif
        }
        func end(_ result: Result = .ok) {
            #if DEBUG
            WorkshopDiagnostics.record(stage, result, elapsed: CFAbsoluteTimeGetCurrent() - start)
            #endif
        }
    }

    static func record(_ stage: Stage, _ result: Result = .ok, elapsed: Double = 0) {
        #if DEBUG
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprint = status == KERN_SUCCESS ? "\(info.phys_footprint >> 20) MiB" : "—"
        let peak = status == KERN_SUCCESS ? "\(info.resident_size_peak >> 20) MiB" : "—"
        let thermal = ProcessInfo.processInfo.thermalState.rawValue
        let line = "\(stage.rawValue) · \(result.rawValue) · \(Int(elapsed * 1000)) ms\n占用 \(footprint) · 驻留峰值 \(peak) · 热状态 \(thermal)"
        entries.withLock {
            $0.append(line)
            if $0.count > 120 { $0.removeFirst() }
        }
        #endif
    }

    #if DEBUG
    // Only enums, aggregate time, memory and thermal state. Never persist or log source fields.
    private static let entries = OSAllocatedUnfairLock(initialState: [String]())
    static var recent: [String] { entries.withLock { Array($0.reversed()) } }
    static func clear() { entries.withLock { $0.removeAll() } }
    #endif
}

#if DEBUG
struct DiagnosticsView: View {
    @State private var lines = WorkshopDiagnostics.recent
    var body: some View {
        List {
            Text("仅调试版可见。最近 120 条，仅保留在本次运行内。驻留峰值按进程统计，热状态从 0（正常）到 3（严重）。")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(lines.indices, id: \.self) { Text(lines[$0]).font(.caption.monospacedDigit()) }
        }
        .refreshable { lines = WorkshopDiagnostics.recent }
        .navigationTitle("运行诊断")
        .toolbar { Button("清空") { WorkshopDiagnostics.clear(); lines = [] } }
    }
}
#endif

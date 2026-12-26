import SwiftUI

/// One set of targets for native lens stops and continuous focal length changes.
struct CameraLensDial: View {
    var lenses: [CameraLens]
    var activeID: String?
    var focalLength: Double
    var range: ClosedRange<Double>?
    var select: (String) -> Void
    var zoom: (Double) -> Void

    @State private var dragOrigin: Double?
    @GestureState private var dragging = false
    private let diameter: CGFloat = 44

    var body: some View {
        HStack(spacing: 4) {
            ForEach(lenses) { lens in
                let active = lens.id == activeID
                let mm = active && focalLength > 0 ? (Int(exactly: focalLength.rounded()) ?? lens.focalLength35mm) : lens.focalLength35mm
                Button { select(lens.id) } label: {
                    VStack(spacing: -1) {
                        Text(mm > 0 ? String(mm) : lens.name)
                            .font(.system(size: 16, weight: .semibold).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.6)
                        if mm > 0 { Text("mm").font(.system(size: 9, weight: .medium)) }
                    }
                    .foregroundStyle(active ? WorkshopTheme.gold : .white)
                    .frame(width: diameter, height: diameter)
                    .background(.black.opacity(active ? 0.82 : 0.58), in: Circle())
                    .overlay { Circle().strokeBorder(active ? WorkshopTheme.gold.opacity(0.55) : .white.opacity(0.22), lineWidth: 1) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("切换到 \(lens.label) 镜头")
                .accessibilityValue(active && mm > 0 ? "\(mm) mm" : "")
                .accessibilityHint(range == nil ? "" : "左右拖动调节焦距")
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityAdjustableAction { direction in
                    guard let range else { return }
                    let step = direction == .increment ? 1.1 : 1 / 1.1
                    zoom(min(range.upperBound, max(range.lowerBound, focalLength * step)))
                }
            }
        }
        .contentShape(Rectangle())
        .highPriorityGesture(
            DragGesture(minimumDistance: 7, coordinateSpace: .local)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { value in
                    guard let range else { return }
                    if dragOrigin == nil {
                        guard abs(value.translation.width) > abs(value.translation.height) else { return }
                        dragOrigin = focalLength
                    }
                    if let dragOrigin {
                        let travel = diameter * CGFloat(max(2, lenses.count)) + 4 * CGFloat(lenses.count - 1)
                        let offset = value.translation.width / travel
                        let length = dragOrigin * pow(range.upperBound / range.lowerBound, offset)
                        zoom(min(range.upperBound, max(range.lowerBound, length)))
                    }
                }
                .onEnded { _ in dragOrigin = nil }
        )
        .onChange(of: dragging) { if !dragging { dragOrigin = nil } }
    }
}

/// Professional tool tabs (CAM-02–05).
enum ProTool: String, CaseIterable {
    case exposure = "快门·ISO"
    case focus = "对焦"
    case ev = "曝光补偿"
    case whiteBalance = "白平衡"
}

/// CAM-style tick ruler. The binding carries an already-mapped 0…1
/// position; the panel owns the physical↔normalized conversion, snapping
/// and display text. Drag emits continuous samples; the controller
/// coalesces them before touching the device.
struct CameraRuler: View {
    @Binding var normalized: Double
    var disabled = false
    @State private var dragging = false
    @State private var lastTickIndex = -1

    var body: some View {
        let position = normalized.isFinite ? min(max(normalized, 0), 1) : nil
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    let tickCount = 40
                    for index in 0...tickCount {
                        let fraction = Double(index) / Double(tickCount)
                        let x = size.width * fraction
                        let tall = index % 10 == 0
                        let height: CGFloat = tall ? 14 : (index % 5 == 0 ? 9 : 5)
                        let rect = CGRect(x: x - 0.5, y: size.height - height, width: 1, height: height)
                        context.fill(Path(rect), with: .color(.white.opacity(tall ? 0.75 : 0.35)))
                    }
                    // Centre reference mark.
                    let centre = CGRect(x: size.width / 2 - 1, y: 0, width: 2, height: size.height)
                    context.fill(Path(centre), with: .color(WorkshopTheme.gold.opacity(0.9)))
                }
                .allowsHitTesting(false)
                // Value thumb.
                if let position {
                    Circle()
                        .fill(dragging ? WorkshopTheme.gold : .white)
                        .frame(width: 10, height: 10)
                        .position(x: proxy.size.width * position, y: proxy.size.height / 2)
                        .allowsHitTesting(false)
                }
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(disabled ? nil :
                        DragGesture(minimumDistance: 0).onChanged { value in
                            if !dragging {
                                dragging = true
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                            let fraction = min(max(value.location.x / max(proxy.size.width, 1), 0), 1)
                            let tick = Int(fraction * 40)
                            if tick != lastTickIndex {
                                lastTickIndex = tick
                                UISelectionFeedbackGenerator().selectionChanged()
                            }
                            normalized = fraction
                        }
                        .onEnded { _ in
                            dragging = false
                            lastTickIndex = -1
                        })
            }
        }
        .frame(height: 28)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityElement()
        .accessibilityLabel("参数刻度尺")
        .accessibilityValue(position.map { "\(Int($0 * 100))%" } ?? "暂不可用")
        .accessibilityAdjustableAction { direction in
            guard !disabled, let position else { return }
            switch direction {
            case .increment: normalized = min(position + 0.05, 1)
            case .decrement: normalized = max(position - 0.05, 0)
            @unknown default: break
            }
        }
    }
}

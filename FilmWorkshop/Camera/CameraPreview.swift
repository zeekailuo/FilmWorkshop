import SwiftUI
import AVFoundation

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    var onTapFocus: ((CGPoint, CGPoint) -> Void)?

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    @MainActor final class Coordinator: NSObject {
        var onTapFocus: ((CGPoint, CGPoint) -> Void)?

        init(onTapFocus: ((CGPoint, CGPoint) -> Void)?) {
            self.onTapFocus = onTapFocus
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended,
                  let view = recognizer.view as? PreviewUIView else { return }
            let layerPoint = recognizer.location(in: view)
            let layer = view.previewLayer
            let hasConnection = layer.connection != nil
            let converted: CGPoint? = hasConnection ? layer.captureDevicePointConverted(fromLayerPoint: layerPoint) : nil
            let devicePoint = FocusPointMath.clampedDevicePoint(
                fromLayerPoint: layerPoint,
                viewSize: view.bounds.size,
                convertedDevicePoint: converted,
                hasActiveConnection: hasConnection
            )
            onTapFocus?(layerPoint, devicePoint)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTapFocus: onTapFocus)
    }

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.isAccessibilityElement = true
        view.accessibilityLabel = "取景画面"
        view.accessibilityTraits = .image
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        context.coordinator.onTapFocus = onTapFocus
    }
}

struct CameraGridOverlay: View {
    var body: some View {
        Canvas { context, size in
            let stroke = Path { path in
                for fraction in [1.0 / 3.0, 2.0 / 3.0] {
                    let x = size.width * fraction
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    let y = size.height * fraction
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
            }
            context.stroke(stroke, with: .color(.white.opacity(0.28)), lineWidth: 0.8)
        }
        .allowsHitTesting(false)
    }
}

/// CAM-01/CAM-06 horizon reference: a line that rotates with the device
/// roll and turns gold inside ±1°. Overlay only — never part of a capture.
struct CameraLevelOverlay: View {
    let degrees: Double

    var body: some View {
        GeometryReader { proxy in
            let length = min(proxy.size.width, proxy.size.height) * 0.42
            let level = CameraLevel.isLevel(degrees)
            Rectangle()
                .fill(level ? WorkshopTheme.gold : .white.opacity(0.75))
                .frame(width: length, height: level ? 2.5 : 1.5)
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                .rotationEffect(.degrees(degrees))
                .animation(.spring(response: 0.25), value: degrees)
            if level {
                Text("已水平")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(WorkshopTheme.gold)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2 - 14)
            }
        }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("水平仪")
        .accessibilityValue(level(degrees) ? "已水平" : "倾斜 \(Int(degrees)) 度")
    }

    private func level(_ degrees: Double) -> Bool { CameraLevel.isLevel(degrees) }
}

/// Keep live meter updates local so an open film or paper menu stays stable.
struct CameraMeterReadout: View {
    let controller: CameraSessionController

    var body: some View {
        HStack(spacing: 12) {
            CameraHistogramView(histogram: controller.histogram)
                .accessibilityLabel("实景亮度直方图")
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(controller.readout.shutterLabel)
                Text(controller.readout.isoLabel)
            }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(.white)
        }
    }
}

struct CameraHistogramView: View {
    let histogram: LumaHistogram

    var body: some View {
        Canvas { context, size in
            let peak = histogram.peak
            let barWidth = size.width / CGFloat(LumaHistogram.binCount)
            for (index, value) in histogram.bins.enumerated() {
                let height = CGFloat(value / peak) * size.height
                guard height > 0.5 else { continue }
                let rect = CGRect(x: CGFloat(index) * barWidth, y: size.height - height,
                                  width: max(0.5, barWidth - 0.5), height: height)
                context.fill(Path(rect), with: .color(.white.opacity(0.85)))
            }
        }
        .frame(width: 84, height: 30)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 4))
    }
}

import SwiftUI
import ImageIO
import UniformTypeIdentifiers

struct ExportSignaturePanel: View {
    let root: URL
    let preview: UIImage?
    @Binding var stamp: SignatureStamp?
    @State private var image: CGImage?
    @State private var corner = SignatureCorner.bottomRight
    @State private var widthFraction = 0.22
    @State private var opacity = 0.8
    @State private var enabled = false
    @State private var importing = false
    @State private var error: String?

    private var file: URL { root.appendingPathComponent("ExportSignature.png") }
    private var current: SignatureStamp? {
        guard enabled, let image else { return nil }
        return SignatureStamp(image: image, corner: corner, widthFraction: widthFraction, opacity: opacity)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if image == nil {
                LabeledContent("成片签名") { Button("导入 PNG 签名") { importing = true } }
            } else {
                Toggle("成片签名", isOn: $enabled)
            }
            if enabled {
                Button("更换 PNG 签名") { importing = true }
                if let preview {
                    Canvas { context, size in
                        context.draw(Image(uiImage: preview), in: CGRect(origin: .zero, size: size))
                        if let current {
                            context.opacity = current.opacity
                            context.draw(Image(decorative: current.image, scale: 1), in: current.rect(in: size))
                        }
                    }
                    .aspectRatio(preview.size.width / preview.size.height, contentMode: .fit)
                    .frame(maxHeight: 220)
                    .accessibilityLabel("成片签名预览")
                }
                Picker("位置", selection: $corner) {
                    ForEach(SignatureCorner.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                LabeledContent("大小", value: widthFraction.formatted(.percent.precision(.fractionLength(0))))
                Slider(value: $widthFraction, in: 0.05...0.6).accessibilityLabel("签名大小")
                LabeledContent("不透明度", value: opacity.formatted(.percent.precision(.fractionLength(0))))
                Slider(value: $opacity, in: 0.05...1).accessibilityLabel("签名不透明度")
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        }
        .onAppear {
            if let stamp {
                image = stamp.image; corner = stamp.corner; widthFraction = stamp.widthFraction
                opacity = stamp.opacity; enabled = true
            } else if FileManager.default.fileExists(atPath: file.path) {
                do { image = try SignatureStamp.readPNG(Data(contentsOf: file)) }
                catch { self.error = error.localizedDescription }
            }
        }
        .onChange(of: current) { _, next in stamp = next }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png]) { result in
            do {
                let url = try result.get()
                image = try SignatureStamp.importPNG(from: url, to: file)
                enabled = true; error = nil
            } catch let failure as CocoaError where failure.code == .userCancelled {
                return
            } catch { self.error = error.localizedDescription }
        }
    }
}

#if DEBUG
import UIKit
import SwiftUI
// Deterministic, original drawing for UI acceptance. Enabled only by the test
// launch argument, in a separate library. No user's photos enter test artifacts.
@MainActor extension WorkshopStore {
    func seedUITestFixture() {
        guard ProcessInfo.processInfo.arguments.contains("--uitest-fixture"), photos.isEmpty else { return }
        if ProcessInfo.processInfo.arguments.contains("--uitest-stored-signature") {
            let mark = UIGraphicsImageRenderer(size: CGSize(width: 108, height: 36)).image { _ in
                ("FW" as NSString).draw(at: .zero, withAttributes: [
                    .font: UIFont.italicSystemFont(ofSize: 30), .foregroundColor: UIColor.white
                ])
            }
            try? mark.pngData()?.write(to: root.appendingPathComponent("ExportSignature.png"), options: .atomic)
        }
        let renderer=UIGraphicsImageRenderer(size:CGSize(width:1200,height:800))
        let image=renderer.image { ctx in
            let c=ctx.cgContext
            let colors=[UIColor(red:0.12,green:0.37,blue:0.48,alpha:1).cgColor,UIColor(red:0.88,green:0.69,blue:0.43,alpha:1).cgColor] as CFArray
            let gradient=CGGradient(colorsSpace:CGColorSpaceCreateDeviceRGB(),colors:colors,locations:[0,1])!
            c.drawLinearGradient(gradient,start:.zero,end:CGPoint(x:0,y:800),options:[])
            UIColor(red:0.96,green:0.83,blue:0.57,alpha:1).setFill();c.fillEllipse(in:CGRect(x:790,y:130,width:120,height:120))
            for (base,color) in [(460.0,UIColor(red:0.25,green:0.38,blue:0.32,alpha:1)),(610.0,UIColor(red:0.10,green:0.24,blue:0.21,alpha:1))] {
                c.setFillColor(color.cgColor);c.beginPath();c.move(to:CGPoint(x:0,y:base))
                c.addCurve(to:CGPoint(x:1200,y:base+30),control1:CGPoint(x:350,y:base-300),control2:CGPoint(x:680,y:base+180))
                c.addLine(to:CGPoint(x:1200,y:800));c.addLine(to:CGPoint(x:0,y:800));c.closePath();c.fillPath()
            }
            c.setStrokeColor(UIColor(red:0.06,green:0.14,blue:0.12,alpha:1).cgColor);c.setLineWidth(20)
            c.move(to:CGPoint(x:220,y:800));c.addLine(to:CGPoint(x:250,y:160));c.move(to:CGPoint(x:245,y:300));c.addLine(to:CGPoint(x:90,y:110));c.strokePath()
            c.setFillColor(UIColor(red:0.13,green:0.28,blue:0.22,alpha:1).cgColor)
            for i in 0..<9 { c.fillEllipse(in:CGRect(x:Double(i*60-60),y:Double(i%3*55),width:250,height:210)) }
        }
        guard let data=image.pngData() else { return }
        let count = ProcessInfo.processInfo.arguments.contains("--uitest-seven-photos") ? 7 : 4
        for i in 1...count {
            let url=URL.temporaryDirectory.appendingPathComponent("WorkshopTestScene_\(i).png")
            do { try data.write(to:url);installFile(try Self.prepareFile(url)) } catch { message=error.localizedDescription }
        }
        #if targetEnvironment(simulator)
        // An isolated, synthetic legacy index for the next test launch.
        if root.lastPathComponent == "FilmWorkshop-UITest",
           ProcessInfo.processInfo.arguments.contains("--uitest-partial-index") {
            do {
                var rows = try JSONSerialization.jsonObject(with: JSONEncoder().encode(photos)) as? [[String: Any]] ?? []
                rows.append(["format": "PNG"])
                try JSONSerialization.data(withJSONObject: rows)
                    .write(to: root.appendingPathComponent("Library.json"), options: .atomic)
            } catch { message = error.localizedDescription }
        }
        #endif
    }
}
#if targetEnvironment(simulator)
// Exercises the production dial through XCTest touch events. The camera session
// still reports unavailable and cannot capture anything.
struct CameraLensDialFixture: View {
    @State private var length = 24.0
    private let lenses = [13, 24, 120].map { mm in
        CameraLens(id: String(mm), name: String(mm), focalLength35mm: mm, position: .back)
    }

    var body: some View {
        CameraLensDial(lenses: lenses, activeID: lenses.last { Double($0.focalLength35mm) <= length }?.id,
                       focalLength: length, range: 13...120,
                       select: { id in if let mm = Double(id) { length = mm } }, zoom: { length = $0 })
    }
}
#endif
#endif

import SwiftUI

struct RGBHistogramView: View {
    let bins: RGBHistogram
    var body: some View {
        Canvas { context, size in
            for i in 1..<4 {
                let x = size.width * CGFloat(i)/4, y = size.height * CGFloat(i)/4
                let p = Path { p in p.move(to: .init(x: x,y: 0)); p.addLine(to: .init(x: x,y: size.height)); p.move(to: .init(x: 0,y: y)); p.addLine(to: .init(x: size.width,y: y)) }
                context.stroke(p, with: .color(.gray.opacity(0.3)), lineWidth: 0.5)
            }
            func path(_ values: [Double]) -> Path {
                Path { p in
                    p.move(to: .init(x: 0,y: size.height))
                    for (index,n) in values.enumerated() {
                        p.addLine(to: .init(x: CGFloat(index)/CGFloat(values.count-1)*size.width, y: size.height*(1-CGFloat(n/bins.peak))))
                    }
                }
            }
            var fill = path(bins.luminance); fill.addLine(to: .init(x: size.width,y: size.height)); fill.closeSubpath()
            context.fill(fill, with: .color(.gray.opacity(0.4)))
            for (values, color) in [(bins.red,Color(red: 0.78,green: 0.33,blue: 0.27)),(bins.green,Color(red: 0.4,green: 0.68,blue: 0.4)),(bins.blue,Color(red: 0.3,green: 0.44,blue: 0.8))] {
                context.stroke(path(values), with: .color(color), lineWidth: 1.2)
            }
        }.accessibilityLabel("冲印结果 RGB 与亮度直方图").accessibilityValue("\(bins.sampleCount) 个采样像素")
    }
}

struct GradientParameterSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var reset: Double = 0
    var unit = ""
    var colors: [Color] = [.black,.gray,.white]
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var editing = false
    @State private var input = ""
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer(minLength: 4)
                Button { input = ""; editing = true } label: { Text(String(format: unit.isEmpty ? "%.0f" : "%.2f",value)+unit).monospacedDigit().foregroundStyle(.white.opacity(0.8)) }.accessibilityIdentifier("value-\(title)")
            }.font(.system(size: 13))
            ZStack {
                LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing).frame(height: 4).clipShape(Capsule())
                Slider(value: $value, in: range, onEditingChanged: onEditingChanged).tint(.clear)
            }
            .onTapGesture(count: 2) { value = reset }
            .accessibilityLabel(title).accessibilityValue(String(format: "%.2f",value)+unit)
            .accessibilityIdentifier("grade-\(title)")
        }
        .alert(title,isPresented: $editing) {
            TextField(String(format: "%.2f", value), text: $input).keyboardType(.numbersAndPunctuation).accessibilityLabel("数值")
            Button("应用") { if let number = Double(input),number.isFinite { value=min(range.upperBound,max(range.lowerBound,number)) } }
            .disabled(Double(input)?.isFinite != true)
            Button("恢复默认") { value=reset }
            Button("取消",role: .cancel) {}
        } message: { Text("\(range.lowerBound, specifier: "%.2f") ～ \(range.upperBound, specifier: "%.2f")\(unit)") }
    }
}

struct ZoomCanvas: View {
    let image: UIImage
    let original: UIImage?
    var split = false
    var zoomChanged: (CGFloat) -> Void = { _ in }
    @Environment(\.displayScale) private var displayScale
    @State private var zoom: CGFloat = 1
    @State private var saved: CGFloat = 1
    @State private var offset = CGSize.zero
    @State private var origin = CGSize.zero
    @State private var pressing = false
    @State private var fraction: CGFloat = 0.5
    var body: some View {
        GeometryReader { g in
            ZStack {
                ZStack {
                    Image(uiImage: pressing ? (original ?? image) : image).resizable().scaledToFit()
                    if split, !pressing, let original {
                        Image(uiImage: original).resizable().scaledToFit().frame(width: g.size.width,height: g.size.height)
                            .mask(alignment: .leading) { Rectangle().frame(width: g.size.width * fraction) }
                    }
                }.frame(width: g.size.width,height: g.size.height).scaleEffect(zoom).offset(offset)
                if split {
                    Rectangle().fill(.white).frame(width: 1).position(x: g.size.width*fraction,y: g.size.height/2)
                    Image(systemName: "arrow.left.and.right").font(.system(size: 12,weight: .bold)).frame(width: 32,height: 32)
                        .background(.white,in: Circle()).foregroundStyle(.black)
                        .position(x: g.size.width*fraction,y: g.size.height/2)
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in fraction=min(0.97,max(0.03,v.location.x/g.size.width)) })
                    VStack { HStack { Text("原图"); Spacer(); Text("成片") }; Spacer() }.font(.caption2).padding(12).allowsHitTesting(false)
                }
                if pressing { Text("原照片").font(.caption).padding(7).background(.black.opacity(0.75),in: Capsule()).frame(maxWidth: .infinity,maxHeight: .infinity,alignment: .bottomLeading).padding(12).allowsHitTesting(false) }
            }
            .contentShape(Rectangle()).clipped()
            .onChange(of: saved) { _, next in zoomChanged(next) }
            .gesture(MagnifyGesture().onChanged { zoom=max(1,min(8,saved*$0.magnification)); constrain(g.size) }.onEnded { _ in saved=zoom; constrain(g.size); origin=offset })
            .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { v in
                if zoom>1 { offset = .init(width: origin.width+v.translation.width,height: origin.height+v.translation.height); constrain(g.size) }
            }.onEnded { _ in origin=offset })
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    zoom = zoom > 1 ? 1 : min(8,max(1.01,max(image.size.width/g.size.width,image.size.height/g.size.height)/displayScale))
                    saved=zoom; offset = .zero; origin = .zero
                }
            }
            .onLongPressGesture(minimumDuration: 0.3,pressing: { pressing=$0 },perform: {})
        }.accessibilityLabel("照片预览，双指缩放，拖动查看，双击切换预览像素100%，长按查看原图")
    }
    private func constrain(_ size: CGSize) {
        let fit=min(size.width/image.size.width,size.height/image.size.height)
        let x=max(0,(image.size.width*fit*zoom-size.width)/2),y=max(0,(image.size.height*fit*zoom-size.height)/2)
        offset = .init(width:min(x,max(-x,offset.width)),height:min(y,max(-y,offset.height)))
    }
}

struct GradeCurveEditor: View {
    var onEditingChanged: (Bool) -> Void = { _ in }
    @Binding var curves: GradeCurveSet
    let histogram: RGBHistogram
    @State private var channel = GradeCurveChannel.master
    @State private var selectedPoint: Int?
    @State private var dragging: Int?
    private var color: Color {
        switch channel { case .red: .red; case .green: .green; case .blue: .blue; default: .white }
    }
    var body: some View {
        VStack(spacing: 14) {
            GeometryReader { g in
                ZStack {
                    RGBHistogramView(bins: histogram).opacity(0.6)
                    Canvas { context,size in
                        let curve=curves[channel]
                        let p=Path { p in for i in 0...256 {
                            let x=Double(i)/256,y=curve.evaluate(x)
                            let point=CGPoint(x:x*size.width,y:(1-y)*size.height)
                            if i==0 { p.move(to: point) } else { p.addLine(to: point) }
                        } }
                        context.stroke(p,with: .color(color),lineWidth: 2)
                        for (i,point) in curve.points.enumerated() {
                            let r: CGFloat = selectedPoint==i ? 6 : 4
                            context.fill(Path(ellipseIn: .init(x:point.x*size.width-r,y:(1-point.y)*size.height-r,width:r*2,height:r*2)),with: .color(color))
                        }
                    }
                }
                .overlay(Rectangle().stroke(.gray.opacity(0.4),lineWidth: 0.5))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let point=GradeCurvePoint(x: Double(min(1,max(0,v.location.x/g.size.width))),y: Double(min(1,max(0,1-v.location.y/g.size.height))))
                    var curve=curves[channel]
                    if dragging==nil { onEditingChanged(true); dragging=curve.index(near: point,tolerance:0.09) ?? curve.insert(point) }
                    if let dragging { curve.move(dragging,to:point); selectedPoint=dragging }
                    curves[channel]=curve
                }.onEnded { _ in dragging=nil; onEditingChanged(false) })
            }.frame(height: 185).accessibilityLabel("\(channel.title)曲线，轻触添加并拖动控制点").accessibilityIdentifier("curve-canvas")
            Picker("曲线通道",selection:$channel) { ForEach(GradeCurveChannel.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented).onChange(of: channel) { _,_ in selectedPoint=nil;dragging=nil }
            HStack {
                Button("删除控制点",systemImage:"minus.circle") { if let selectedPoint { curves[channel].remove(selectedPoint); self.selectedPoint=nil } }
                    .disabled(selectedPoint.map { !curves[channel].isDeletable($0) } ?? true)
                Spacer()
                Button("复位本通道") { curves[channel] = .identity; selectedPoint=nil }
            }.font(.caption)
        }
    }
}

struct GradeBalanceEditor: View {
    var onEditingChanged: (Bool) -> Void = { _ in }
    @Binding var balance: GradeColorBalance
    @State private var zone = 0
    private var selected: GradeColorZone {
        get { switch zone { case 1: balance.highlights; case 2: balance.midtones; case 3: balance.shadows; default: balance.master } }
        nonmutating set { switch zone { case 1: balance.highlights=newValue; case 2: balance.midtones=newValue; case 3: balance.shadows=newValue; default: balance.master=newValue } }
    }
    var body: some View {
        VStack(spacing: 8) {
            Picker("色轮区域",selection:$zone) { Text("全局").tag(0); Text("高光").tag(1); Text("中间调").tag(2); Text("阴影").tag(3) }.pickerStyle(.segmented)
            GeometryReader { g in
                ZStack {
                    Canvas { context,size in
                        for row in 0..<13 { for col in 0..<19 {
                            let x=Double(col)/18*2-1,y=1-Double(row)/12*2
                            let radius=min(1,hypot(x,y)),hue=atan2(y,x)/(2*Double.pi)
                            let color=Color(hue:hue<0 ? hue+1 : hue,saturation:radius*0.6,brightness:0.8)
                            context.fill(Path(ellipseIn:.init(x:CGFloat(col)*size.width/18-2,y:CGFloat(row)*size.height/12-2,width:4,height:4)),with:.color(color))
                        } }
                    }
                    Circle().fill(.white).frame(width: 18,height: 18).shadow(radius: 3)
                        .position(x: (1+cos(selected.hue * .pi/180)*selected.saturation)*g.size.width/2,y:(1-sin(selected.hue * .pi/180)*selected.saturation)*g.size.height/2)
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { v in
                    onEditingChanged(true)
                    let x=Double(v.location.x/g.size.width)*2-1,y=1-Double(v.location.y/g.size.height)*2
                    var next=selected; let angle=atan2(y,x)*180 / .pi
                    next.hue=angle<0 ? angle+360 : angle; next.saturation=min(1,hypot(x,y)); selected=next
                }.onEnded { _ in onEditingChanged(false) })
            }.padding(15).frame(height: 150).background(Color(white:0.11),in:RoundedRectangle(cornerRadius:22)).overlay(RoundedRectangle(cornerRadius:22).stroke(.white.opacity(0.5)))
                .accessibilityLabel("色轮二维控制，横纵拖动调整色相与强度").accessibilityIdentifier("color-balance-pad")
            GradientParameterSlider(title:"明度",value:Binding(get:{selected.luminance*100},set:{v in var n=selected;n.luminance=v/100;selected=n}),range:-100...100,onEditingChanged:onEditingChanged)
            Button("复位当前区域") { selected = .init() }.font(.caption)
        }
    }
}

struct RulerControl: View {
    let title:String
    @Binding var value:Double
    let range:ClosedRange<Double>
    var unit = ""
    let onEditingChanged: (Bool) -> Void
    var body: some View {
        VStack(spacing:10) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", value) + unit).monospacedDigit()
            }.font(.system(size: 13))
            GeometryReader { g in
                ZStack {
                    Canvas { context,size in
                        for i in 0...40 {
                            let x=CGFloat(i)*size.width/40, h:CGFloat=i%5==0 ? 20 : 10
                            let p=Path { $0.move(to:.init(x:x,y:(size.height-h)/2));$0.addLine(to:.init(x:x,y:(size.height+h)/2)) }
                            context.stroke(p,with:.color(.gray.opacity(i%5==0 ? 0.8 : 0.5)),lineWidth:i%5==0 ? 1.2 : 0.7)
                        }
                    }
                    let fraction = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                    // Keep end stops clear of the system back-swipe area.
                    let inset: CGFloat = 18
                    let travel = max(1, g.size.width - 2 * inset)
                    let marker = Capsule().fill(.white).frame(width: 7, height: 27)
                    marker.frame(width: 17, height: 29)
                        .contentShape(Rectangle())
                        .gesture(RulerHandlePan(value: $value, range: range, travel: travel, onEditingChanged: onEditingChanged))
                        .position(x: inset + fraction * travel, y: g.size.height / 2)
                }
            }.frame(height:36)
        }.accessibilityElement(children:.ignore).accessibilityLabel(title).accessibilityValue(String(format:"%.2f",value)+unit)
            .accessibilityAdjustableAction { direction in
                let step=(range.upperBound-range.lowerBound)/40
                value=max(range.lowerBound,min(range.upperBound,value+(direction == .increment ? step : -step)))
            }

    }
}

/// Reject vertical and ambiguous starts before the parent scroll view loses the touch.
private struct RulerHandlePan: UIGestureRecognizerRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let travel: CGFloat
    let onEditingChanged: (Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var initialValue = 0.0

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let movement = pan.translation(in: nil)
            return abs(movement.x) > 2 * abs(movement.y)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let scroll = other.view as? UIScrollView else { return false }
            return other === scroll.panGestureRecognizer && recognizer.view?.isDescendant(of: scroll) == true
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        if pan.state == .began {
            context.coordinator.initialValue = value
            onEditingChanged(true)
        }
        if pan.state == .cancelled {
            onEditingChanged(false)
            return
        }
        guard pan.state == .began || pan.state == .changed || pan.state == .ended else { return }
        let delta = pan.translation(in: nil).x / travel * (range.upperBound - range.lowerBound)
        value = min(range.upperBound, max(range.lowerBound, context.coordinator.initialValue + delta))
        if pan.state == .ended { onEditingChanged(false) }
    }
}

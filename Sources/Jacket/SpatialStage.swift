import SwiftUI
import JacketCore

/// Top-down source geometry, never a prediction of perceived distance.
struct SpatialStage: View, Equatable {
    let settings: SpatialSettings
    var custom: String? = nil
    private var s: SpatialSettings { settings }
    private var primary: Color { JacketTheme.accent }
    private var ambient: Color { .teal }
    private var pairRadius: Double { s.speakerRadiusMeters*s.sideDistanceFactor }
    private var centerRadius: Double { s.layout == .msThree ? s.speakerRadiusMeters*s.centerDistanceFactor : pairRadius }
    private var frontTitle: String {
        if s.layout == .msThree { return "Mid + Side" }
        if s.layout == .adaptive { return s.frontLayout.rawValue }
        return "虚拟双音箱"
    }
    private var rearTitle: String {
        if s.next.midSend == 0 && s.next.sideSend == 0 { return "发送关闭" }
        if s.effectiveAmbient == .multiband && s.next.diffusionAmount == 0 { return "双点 · 扩散关闭" }
        return s.effectiveAmbient.rawValue
    }
    private var details: String {
        if custom == "实测 BRIR" { return "实测位置 · 仅示意左右声道" }
        if custom != nil { return String(format:"±%.0f° · 自定义 HRIR",s.frontAngle) }
        return String(format:"±%.0f°  ·  水平距离 %.2f m",s.frontAngle,pairRadius)
    }
    var body: some View {
        HStack(spacing:20) {
            Canvas { context, size in
                let origin = CGPoint(x:size.width/2,y:size.height/2)
                let radius = min(size.width,size.height)*0.425
                let scale = radius/max(pairRadius,centerRadius)
                func point(_ degrees: Double, _ r: CGFloat) -> CGPoint {
                    let theta = degrees * .pi / 180
                    return CGPoint(x:origin.x+r*sin(theta),y:origin.y-r*cos(theta))
                }
                func circle(_ p: CGPoint, _ r: CGFloat) -> Path {
                    Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
                }
                func ray(_ a: CGPoint,_ b:CGPoint,_ color:Color,_ width:CGFloat = 1) {
                    var line = Path(); line.move(to:a); line.addLine(to:b)
                    context.stroke(line,with:.color(color),lineWidth:width)
                }
                for ratio in [0.33,0.67,1.0] {
                    context.stroke(circle(origin,radius*ratio),with:.color(.secondary.opacity(0.25)),lineWidth:0.8)
                }
                for a in stride(from:0,to:360,by:15) {
                    ray(point(Double(a),radius-3),point(Double(a),radius+1),.secondary.opacity(0.45))
                }
                for a in [0,90,180,270] { ray(origin,point(Double(a),radius),.secondary.opacity(0.22)) }
                for (label,a) in [("左",270.0),("右",90.0)] {
                    context.draw(Text(label).font(.caption).foregroundColor(.secondary),at:point(a,radius+16))
                }
                func source(_ angle:Double, _ r:Double, _ color:Color, _ solid:Bool) {
                    let p = point(angle,r)
                    ray(origin,p,color.opacity(0.4),1.2)
                    context.fill(circle(p,9),with:.color(color.opacity(0.14)))
                    context.fill(circle(p,5),with:.color(solid ? color : JacketTheme.panel))
                    if !solid { context.stroke(circle(p,5),with:.color(color),lineWidth:2.4) }
                }
                let bed = s.hasPA && (s.effectiveAmbient == .bed || s.effectiveAmbient == .quad)
                if bed && (s.next.midSend > 0 || s.next.sideSend > 0) {
                    context.stroke(circle(origin,radius-4),with:.color(ambient.opacity(0.65)),style:StrokeStyle(lineWidth:3,dash:[4,4]))
                }
                for a in s.ambientAzimuths { source(a,pairRadius*scale,ambient,false) }
                let angles = custom == "实测 BRIR" ? [-90.0,90.0] : s.frontAzimuths
                for (i,a) in angles.enumerated() { source(a,(i == 2 ? centerRadius:pairRadius)*scale,primary,true) }
                context.fill(circle(origin,10),with:.color(JacketTheme.panel))
                context.stroke(circle(origin,9),with:.color(.primary.opacity(0.8)),lineWidth:1.4)
                var nose = Path()
                let yaw = s.manualYawEnabled ? s.manualYawDeg : 0
                nose.move(to:point(yaw,15)); nose.addLine(to:point(yaw-28,6)); nose.addLine(to:point(yaw+28,6))
                nose.closeSubpath(); context.fill(nose,with:.color(.primary))
            }.frame(width:224,height:170).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:10) {
                legend(frontTitle, details, primary, true)
                if s.hasPA {
                    legend(rearTitle,s.ambientAzimuths.isEmpty ? "环境声不单独标点" :
                        String(format:"±%.0f°",s.next.ambientAngle) +
                        (s.ambientAzimuths.count == 4 ? String(format:"  ·  ±%.0f°",SpatialSettings.secondaryAmbientPointAzimuthDeg) : ""),ambient,false)
                }
                Divider()
                Text("房间  " + s.roomLabel + "   ·   " + (s.manualYawEnabled ? String(format:"手动 %.0f°",s.manualYawDeg) : s.trackingEnabled ? "追踪参考位" : "固定正前"))
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.accessibilityElement(children:.combine)
    }
    private func legend(_ title:String,_ note:String,_ color:Color,_ solid:Bool) -> some View {
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:6) {
                Image(systemName:solid ? "circle.fill":"circle").foregroundStyle(color).font(.caption.bold())
                Text(title).font(.callout.weight(.semibold))
            }
            Text(note).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

struct SideResponsePreview: View, Equatable {
    let settings: SpatialSettings

    var body: some View {
        let start = log10(20.0)
        let xs = (0...240).map { start + Double($0) / 80 }
        let cuts = [settings.bassMonoHz, settings.sideMidCrossoverHz, settings.effectiveSideHighCrossoverHz]
        ResponsePlot(title: "Side 合成增益（dB）", caption: "整曲处理参考 · 48 kHz · 含 Side 总电平 · 房间与双耳渲染前", spec: PlotSpec(
            xs: xs, ys: xs.map { max(-60, settings.sideResponseDb(at: pow(10, $0))) },
            xRange: start...(start + 3), yRange: -60...18,
            xTicks: [20.0,100,500,2000,10000,20000].map { log10($0) },
            yTicks: [-60,-40,-20,0,18],
            vMarks: cuts.map { (log10($0), Color.secondary.opacity(0.6)) },
            hMarks: [(0, Color.secondary)], shading: [], color: JacketTheme.accent,
            xLabel: { x in
                let hz = Int(pow(10, x).rounded())
                return hz >= 1000 ? "\(hz / 1000)k" : "\(hz)"
            }, yLabel: { String(Int($0)) }
        ))
    }
}

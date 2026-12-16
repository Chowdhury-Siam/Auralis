import SwiftUI

// Shared Flutter chrome metrics: app_navigation.dart, app_theme.dart and wave_seek_bar.dart.
enum NativeChrome {
  static let surface = Color(red: 25/255, green: 23/255, blue: 30/255)
  static let lowest = Color(red: 18/255, green: 16/255, blue: 23/255)
  static let high = Color(red: 48/255, green: 44/255, blue: 56/255)
  static let primary = Color(red: 199/255, green: 181/255, blue: 1)
  static let primaryContainer = Color(red: 76/255, green: 57/255, blue: 123/255)
  static let onPrimary = Color(red: 52/255, green: 35/255, blue: 89/255)
  static let onPrimaryContainer = Color(red: 234/255, green: 221/255, blue: 1)
  static let variant = Color(red: 202/255, green: 195/255, blue: 209/255)
  static let skip = Color(red: 57/255, green: 43/255, blue: 92/255)
  static let outline = Color(red: 75/255, green: 69/255, blue: 84/255)
}

struct NativeMaterialIcon: View {
  let name: String
  var size: CGFloat = 24
  var color: Color
  var body: some View {
    Canvas { context, bounds in
      let sx = bounds.width / 24, sy = bounds.height / 24
      func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x*sx, y: y*sy) }
      func polygon(_ values: [(CGFloat, CGFloat)], path: inout Path) {
        guard let start = values.first else { return }
        path.move(to: point(start.0, start.1))
        for item in values.dropFirst() { path.addLine(to: point(item.0, item.1)) }
        path.closeSubpath()
      }
      func rect(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat) -> CGRect {
        CGRect(x:x*sx,y:y*sy,width:w*sx,height:h*sy)
      }
      var path = Path()
      switch name {
      case "Home":
        polygon([(10,20),(10,14),(14,14),(14,20),(19,20),(19,11),(22,11),(12,2),(2,11),(5,11),(5,20)],path:&path)
      case "Browse":
        path.addEllipse(in: rect(2,2,20,20)); path.addEllipse(in: rect(4,4,16,16))
        polygon([(16.5,7.5),(10.5,10),(7.5,16.5),(14,13.5)],path:&path)
      case "Library", "Video":
        path.addRoundedRect(in: rect(6,2,16,16), cornerSize: CGSize(width:2*sx,height:2*sy))
        polygon([(2,6),(4,6),(4,20),(18,20),(18,22),(4,22),(2,20)],path:&path)
        if name == "Video" { polygon([(12,6),(18,10),(12,14)],path:&path) }
        else {
          polygon([(12,5),(18,5),(18,7),(14,7),(14,12.5),(12,12.5)],path:&path)
          path.addEllipse(in: rect(9,10,5,5))
        }
      case "Previous":
        polygon([(18,5),(18,19),(9,12)],path:&path); path.addRect(rect(5,5,2,14))
      case "Next":
        polygon([(6,5),(6,19),(15,12)],path:&path); path.addRect(rect(17,5,2,14))
      case "Pause":
        path.addRect(rect(6,4,4,16)); path.addRect(rect(14,4,4,16))
      case "Settings":
        path.addRect(rect(3,6,18,2)); path.addRect(rect(3,11,18,2)); path.addRect(rect(3,16,18,2))
        path.addRect(rect(7,4,4,6)); path.addRect(rect(14,9,4,6)); path.addRect(rect(7,14,4,6))
      case "Down":
        polygon([(6,10),(7.4,8.6),(12,13.2),(16.6,8.6),(18,10),(12,16)],path:&path)
      default: polygon([(8,5),(8,19),(19,12)],path:&path)
      }
      context.fill(path, with: .color(color), style: FillStyle(eoFill: true))
    }.frame(width: size, height: size).accessibilityHidden(true)
  }
}

struct NativeWaveSeek: View {
  var value: Double
  var enabled: Bool
  var playing: Bool
  var reducedMotion: Bool
  var active = NativeChrome.primary
  var inactive = NativeChrome.variant.opacity(0.24)
  var onSeek: (Double) -> Void
  @State private var drag: Double?
  @Environment(\.accessibilityReduceMotion) private var systemReduced
  var body: some View {
    GeometryReader { geo in
      let width = max(1, geo.size.width - 20)
      let fraction = min(1, max(0, drag ?? value))
      TimelineView(.animation(minimumInterval: 1/30, paused: !playing || reducedMotion || systemReduced || !enabled)) { time in
        Canvas { context, size in
          let y = size.height / 2
          let phase = playing && !reducedMotion && !systemReduced ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) / 2 : 0
          var track = Path()
          track.move(to: CGPoint(x:10,y:y)); track.addLine(to: CGPoint(x:10+width,y:y))
          context.stroke(track, with:.color(inactive), style:StrokeStyle(lineWidth:3,lineCap:.round))
          let length = CGFloat(fraction) * width
          var wave = Path(); wave.move(to: CGPoint(x:10,y:y))
          if length > 0 {
            for distance in stride(from: CGFloat(2), to: length, by: 2) {
              let taper = min(1, min(distance / 12, (length-distance) / 12))
              let dy = (reducedMotion || systemReduced) ? 0 : CGFloat(sin((Double(distance)/24-phase)*2*Double.pi))*3*taper
              wave.addLine(to: CGPoint(x:10+distance,y:y+dy))
            }
            wave.addLine(to: CGPoint(x:10+length,y:y))
            context.stroke(wave, with:.color(active), style:StrokeStyle(lineWidth:3,lineCap:.round,lineJoin:.round))
          }
          context.fill(Path(ellipseIn:CGRect(x:10+length-5,y:y-5,width:10,height:10)),with:.color(active))
        }
      }
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance:0).onChanged { event in
        if enabled { drag = min(1,max(0,Double((event.location.x-10)/width))) }
      }.onEnded { _ in
        if enabled, let drag { onSeek(drag) }
        drag = nil
      })
    }
    .accessibilityLabel("Playback position")
    .accessibilityValue("\(Int(min(1,max(0,value))*100)) percent")
    .accessibilityAdjustableAction { direction in
      guard enabled else { return }
      if direction == .increment { onSeek(min(1,value+0.02)) }
      else if direction == .decrement { onSeek(max(0,value-0.02)) }
    }
  }
}

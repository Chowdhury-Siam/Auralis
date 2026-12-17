import AppKit
import CoreText
import SwiftUI

// Auralis dialog metrics from app_popups.dart and app_theme.dart.
enum NativeTypography {
  private static let registered: Bool = {
    guard let folder=Bundle.main.resourceURL?.appendingPathComponent("fonts") else { return false }
    for face in ["Light","Regular","Semibold","Bold","ExtraBold"] {
      CTFontManagerRegisterFontsForURL(folder.appendingPathComponent("OpenSans-\(face).ttf") as CFURL,.process,nil)
    }
    return NSFont(name:"OpenSans",size:14) != nil
  }()
  static func font(size: CGFloat, weight: Font.Weight = .regular) -> Font {
    if let regular=NSFont(name:"Segoe UI",size:size) ?? NSFont(name:"SegoeUI",size:size) {
      let desired: Int
      if weight == .black || weight == .heavy {desired=11}
      else if weight == .bold {desired=9}
      else if weight == .semibold {desired=8}
      else if weight == .medium {desired=6}
      else if weight == .light || weight == .thin || weight == .ultraLight {desired=3}
      else {desired=5}
      if let family=regular.familyName,
         let face=NSFontManager.shared.font(withFamily:family,traits:[],weight:desired,size:size) {
        return .custom(face.fontName,size:size)
      }
      return .custom(regular.fontName,size:size).weight(weight)
    }
    if registered {
      let name: String
      if weight == .black || weight == .heavy { name="OpenSans-Extrabold" }
      else if weight == .bold { name="OpenSans-Bold" }
      else if weight == .semibold { name="OpenSans-Semibold" }
      else if weight == .light || weight == .ultraLight || weight == .thin { name="OpenSans-Light" }
      else { name="OpenSans" }
      if NSFont(name:name,size:size) != nil { return .custom(name,size:size) }
    }
    return .system(size:size,weight:weight)
  }
}

struct NativeDialogCard<Content: View, Actions: View>: View {
  let title: String
  let palette: NativeArtworkPalette
  var width: CGFloat = 440
  var compact = false
  @ViewBuilder var content: () -> Content
  @ViewBuilder var actions: () -> Actions
  var body: some View {
    let gutter: CGFloat = width < 360 ? 14 : 22
    VStack(spacing: 0) {
      Text(title).font(NativeTypography.font(size:compact ? 16:22,weight:.bold)).tracking(-0.35)
        .foregroundStyle(palette.onSurface).frame(maxWidth:.infinity,alignment:.leading)
        .padding(.horizontal,gutter).padding(.top,compact ? 11:18).padding(.bottom,compact ? 9:14)
        .background(LinearGradient(colors:[palette.primary.opacity(0.115),.clear],startPoint:.top,endPoint:.bottom))
      content().padding(.horizontal,gutter).padding(.bottom,compact ? 8:14)
      Divider().overlay(palette.outline.opacity(0.8))
      actions().frame(maxWidth:.infinity,alignment:.trailing)
        .padding(.horizontal,gutter).padding(.top,compact ? 4:8).padding(.bottom,compact ? 4:9)
        .background(palette.low)
    }.frame(width:width).foregroundStyle(palette.onSurface).tint(palette.primary)
      .background(palette.high,in:RoundedRectangle(cornerRadius:28))
      .clipShape(RoundedRectangle(cornerRadius:28))
      .overlay { RoundedRectangle(cornerRadius:28).strokeBorder(palette.outline,lineWidth:1) }
  }
}

struct NativeDialogActionStyle: ButtonStyle {
  let palette: NativeArtworkPalette
  var primary = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(NativeTypography.font(size:14,weight:.medium))
      .padding(.horizontal,17).frame(minWidth:64,minHeight:40)
      .foregroundStyle(primary ? palette.onPrimary:palette.primary)
      .background(primary ? palette.primary:palette.primary.opacity(configuration.isPressed ? 0.12:0), in:RoundedRectangle(cornerRadius:16))
      .overlay { RoundedRectangle(cornerRadius:16).fill(palette.onSurface.opacity(configuration.isPressed ? 0.08:0)) }
  }
}

// Existing AppKit callers retain their accessory control and result semantics;
// only their presentation changes. File-selection panels remain system panels.
@MainActor
final class NativePrompt {
  var messageText = ""
  var informativeText = ""
  var accessoryView: NSView?
  private var titles: [String] = []
  let palette: NativeArtworkPalette
  let reduced: Bool
  init(palette: NativeArtworkPalette, reduced: Bool) { self.palette=palette;self.reduced=reduced }
  func addButton(withTitle title:String) { titles.append(title) }

  private final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
  }

  private struct Accessory: NSViewRepresentable {
    let view: NSView
    func makeNSView(context:Context)->NSView { view }
    func updateNSView(_ nsView:NSView,context:Context) {}
  }

  func runModal() -> NSApplication.ModalResponse {
    let owner=NSApp.keyWindow
    let visible=owner?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:800,height:600)
    let accessorySize=accessoryView?.frame.size ?? .zero
    let width=min(max(440,accessorySize.width+44),max(320,visible.width-40))
    let bodyHeight=min(max(0,visible.height-180), max(0,accessorySize.height))
    let buttons=titles.isEmpty ? ["OK"]:titles
    let panel=Panel(contentRect:NSRect(x:0,y:0,width:width,height:200),styleMask:[.borderless],backing:.buffered,defer:false)
    panel.isOpaque=false;panel.backgroundColor = .clear;panel.hasShadow=true
    panel.level = .modalPanel;panel.isReleasedWhenClosed=false
    let finish: (Int)->Void = { index in
      NSApp.stopModal(withCode:NSApplication.ModalResponse(rawValue:1000+index))
    }
    let content=NativeDialogCard(title:messageText,palette:palette,width:width) {
      VStack(alignment:.leading,spacing:10) {
        if !informativeText.isEmpty {
          Text(informativeText).font(NativeTypography.font(size:14)).lineSpacing(3)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        if let accessoryView {
          Accessory(view:accessoryView).frame(width:min(accessorySize.width,width-44),height:bodyHeight)
        }
      }.frame(maxWidth:.infinity,alignment:.leading)
    } actions: {
      HStack(spacing:8) {
        ForEach(Array(buttons.indices.reversed()),id:\.self) { index in
          if index==0 {
            Button(buttons[index]){finish(index)}.buttonStyle(NativeDialogActionStyle(palette:palette,primary:true)).keyboardShortcut(.defaultAction)
          } else {
            Button(buttons[index]){finish(index)}.buttonStyle(NativeDialogActionStyle(palette:palette))
          }
        }
      }
    }
    let host=NSHostingView(rootView:content.onExitCommand {
      if let cancel=buttons.firstIndex(where:{$0=="Cancel" || $0=="Close"}) {finish(cancel)}
      else if buttons.count>1 {finish(buttons.count-1)}
    }.preferredColorScheme(.dark))
    panel.contentView=host
    host.layoutSubtreeIfNeeded()
    let height=min(visible.height-40,max(120,host.fittingSize.height))
    panel.setContentSize(NSSize(width:width,height:height))
    if let owner {
      panel.setFrameOrigin(NSPoint(x:owner.frame.midX-width/2,y:owner.frame.midY-height/2))
    } else {panel.center()}
    panel.alphaValue=reduced ? 1:0
    panel.makeKeyAndOrderFront(nil)
    if !reduced {
      NSAnimationContext.runAnimationGroup { ctx in ctx.duration=0.2;panel.animator().alphaValue=1 }
    }
    let response=NSApp.runModal(for:panel)
    panel.orderOut(nil)
    accessoryView?.removeFromSuperview()
    owner?.makeKey()
    return response
  }
}

struct NativePreferenceToggleStyle: ToggleStyle {
  let palette: NativeArtworkPalette
  let reduced: Bool
  func makeBody(configuration: Configuration) -> some View {
    Button {configuration.isOn.toggle()} label: {
      HStack(spacing:12) {
        configuration.label.font(NativeTypography.font(size:14,weight:.medium))
        Spacer()
        ZStack(alignment:configuration.isOn ? .trailing:.leading) {
          Capsule().fill(configuration.isOn ? palette.primary:palette.high)
          Capsule().strokeBorder(configuration.isOn ? palette.primary:palette.outline,lineWidth:2)
          Circle().fill(configuration.isOn ? palette.onPrimary:palette.variant)
            .frame(width:configuration.isOn ? 24:16,height:configuration.isOn ? 24:16)
            .overlay {
              if configuration.isOn {Image(systemName:"checkmark").font(.system(size:13,weight:.semibold)).foregroundStyle(palette.primary)}
            }.padding(configuration.isOn ? 4:8)
        }.frame(width:52,height:32)
          .animation(reduced ? nil:.easeInOut(duration:0.14),value:configuration.isOn)
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityValue(configuration.isOn ? "On":"Off")
  }
}

struct NativeChoiceControl<Value: Hashable>: View {
  let title:String
  @Binding var value:Value
  let options:[(Value,String)]
  let palette:NativeArtworkPalette
  @State private var presented=false
  private var field:some View {
    Button {presented=true} label: {
      HStack(spacing:8) {
        Text(options.first{$0.0==value}?.1 ?? "").font(NativeTypography.font(size:13,weight:.medium)).lineLimit(2)
        Spacer(minLength:0)
        NativeMaterialIcon(name:"Down",size:18,color:palette.primary)
      }.padding(.horizontal,12).padding(.vertical,8).frame(minHeight:48)
       .background(palette.high,in:RoundedRectangle(cornerRadius:14))
    }.buttonStyle(.plain).accessibilityLabel(title)
      .popover(isPresented:$presented,arrowEdge:.bottom) {
        ScrollView {
          VStack(spacing:3) {
            ForEach(options.indices,id:\.self) { i in
              let item=options[i];let selected=item.0==value
              Button {value=item.0;presented=false} label:{
                HStack {
                  Text(item.1).font(NativeTypography.font(size:14,weight:selected ? .bold:.medium))
                  Spacer()
                  if selected {Image(systemName:"checkmark").foregroundStyle(palette.onPrimaryContainer)}
                }.padding(.horizontal,12).frame(minHeight:44)
                 .foregroundStyle(selected ? palette.onPrimaryContainer:palette.onSurface)
                 .background(selected ? palette.primaryContainer:Color.clear,in:RoundedRectangle(cornerRadius:13))
              }.buttonStyle(.plain)
            }
          }.padding(7)
        }.frame(minWidth:160,idealWidth:240,maxWidth:280,maxHeight:360)
          .background(palette.high)
      }
  }
  private var label:some View {
    let icons=["Music repeat":"repeat_rounded","Library scroll direction":"swap_vert_rounded",
      "Video library order":"video_library_outlined","Music library order":"library_music_outlined",
      "Open on startup":"open_in_new_rounded","App navigation":"space_dashboard_outlined",
      "Preferred lyrics source":"lyrics_rounded","Fallback lyrics source":"lyrics_rounded",
      "Preferred translation provider":"translate_rounded","Fallback translation provider":"translate_rounded"]
    return HStack(spacing:9) {
      if let glyph=icons[title] {
        NativeMaterialIcon(name:glyph,size:20,color:palette.primary)
          .frame(width:34,height:34).background(palette.primaryContainer.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
      }
      Text(title).font(NativeTypography.font(size:14,weight:.medium))
      Spacer(minLength:0)
    }
  }
  var body:some View {
    ViewThatFits(in:.horizontal) {
      HStack(spacing:12) {
        label.frame(minWidth:110,maxWidth:.infinity,alignment:.leading)
        field.frame(minWidth:160,maxWidth:340)
      }.frame(minWidth:310)
      VStack(alignment:.leading,spacing:6) {
        label
        field
      }
    }
  }
}

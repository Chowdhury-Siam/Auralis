import AppKit
import Darwin
import SwiftUI

private let mpvGlLibrary = dlopen("/System/Library/Frameworks/OpenGL.framework/OpenGL", RTLD_LAZY | RTLD_LOCAL)

struct MpvState {
  let ready: Bool
  let paused: Bool
  let buffering: Bool
  let position: Int64
  let duration: Int64
  let speed: Double
  let outcome: String?
  let hdrInput: Bool
  let hdrWindow: Bool
  let mixSupported: Bool
  let mixed: String?
  let streamPrevious: Bool
  let streamNext: Bool

  var playing: Bool { ready && !paused && !buffering && speed > 0 }

  init(_ result: [String: Any]) {
    ready = result["ready"] as? Bool ?? false
    paused = result["paused"] as? Bool ?? true
    buffering = result["buffering"] as? Bool ?? false
    position = result["position_ms"] as? Int64 ?? 0
    duration = result["duration_ms"] as? Int64 ?? 0
    speed = result["speed"] as? Double ?? 1
    outcome = result["outcome"] as? String
    hdrInput = result["hdr_input"] as? Bool ?? false
    hdrWindow = result["hdr_window"] as? Bool ?? false
    mixSupported = result["mix_supported"] as? Bool ?? false
    mixed = result["mixed"] as? String
    streamPrevious = result["stream_previous"] as? Bool ?? false
    streamNext = result["stream_next"] as? Bool ?? false
  }
}

struct MpvTrack: Identifiable {
  let id: Int64
  let title: String?
  let language: String?
  let selected: Bool

  var label: String {
    [title.flatMap { $0.isEmpty ? nil : $0 } ?? "Track \(id)", language]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
  }
}

struct MpvControls: View {
  let library: LibraryModel
  let state: MpvState
  @State private var seek = 0.0
  @State private var seeking = false
  @State private var showTracks = false
  @State private var subtitles = false
  @State private var secondary = false
  @State private var tracks: [MpvTrack] = []

  @MainActor @ViewBuilder private func layoutControl(_ control: String) -> some View {
    switch control {
    case "audio", "subtitles":
      Button(control == "audio" ? "Audio" : "Subtitles") {
        subtitles = control == "subtitles"
        secondary = false
        tracks = library.mediaTracks(subtitles: subtitles)
        showTracks = true
      }
    case "speed":
      Menu("Speed") {
        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
          Button(String(format: "%g×", rate)) { library.mpvAction(["action": "speed", "speed": rate]) }
        }
      }
    case "zoom":
      Menu("Video Size") {
        ForEach(["fit", "crop", "stretch"], id: \.self) { mode in
          Button(mode.capitalized) { library.mpvAction(["action": "video_fit", "mode": mode]) }
        }
      }
    case "fullscreen":
      Button("Full Screen") { library.toggleVideoFullscreen(in: NSApp.keyWindow) }
    case "screenshot":
      Button("Save Frame…") { library.saveVideoFrame() }
    case "skipBack", "skipForward":
      Button(control == "skipBack" ? "Back" : "Forward") {
        library.seekPlayback(by: control == "skipBack" ? -1 : 1)
      }
    case "skipSegments":
      if let segment = library.currentSkipSegment {
        Button("Skip Segment") { library.seekPlayback(to: segment.at) }
      }
    case "customOne", "customTwo", "customThree":
      if let button = library.videoButtons[control] {
        Button(button.label) { library.mpvAction(["action": "video_command", "args": button.args]) }
      }
    default: EmptyView()
    }
  }

  var body: some View {
    VStack {
    if library.playingVideo, let layouts = library.videoTimeline?.controlLayouts, !layouts.isEmpty {
      GeometryReader { geometry in
        let window = NSApp.keyWindow?.contentLayoutRect.size ?? geometry.size
        let mode = window.width > window.height ? "landscape" : "portrait"
        VStack {
          ForEach(["top", "bottom"], id: \.self) { side in
            HStack {
              ForEach(Array((layouts["\(mode):\(side)Start"] ?? []).prefix(side == "top" ? 3 : 5)), id: \.self) {
                layoutControl($0)
              }
              Spacer()
              ForEach(Array((layouts["\(mode):\(side)End"] ?? []).prefix(side == "top" ? 3 : 5)), id: \.self) {
                layoutControl($0)
              }
            }
          }
        }
      }
      .frame(height: 56)
      .background(Color.primary.opacity(library.videoTimeline?.transparentControls == true ? 0 : 0.06))
    }
    HStack {
      Button(state.paused ? "Play" : "Pause") {
        library.mpvAction(["action": "pause", "paused": !state.paused])
      }
      Slider(value: $seek, in: 0...Double(max(1, state.duration)), onEditingChanged: { editing in
        seeking = editing
        if !editing { library.mpvAction(["action": "seek", "position_ms": Int64(seek)]) }
      }) { Text("Playback position") }
        .onAppear { seek = Double(state.position) }
        .onChange(of: state.position) { position in
          if !seeking { seek = Double(position) }
        }
      Text(String(format: "%lld:%02lld", state.position / 60_000, state.position / 1000 % 60))
        .monospacedDigit()
      Menu("Speed") {
        ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { speed in
          Button(String(format: "%g×", speed)) { library.mpvAction(["action": "speed", "speed": speed]) }
        }
      }
      Button("Audio Track") {
        subtitles = false
        secondary = false
        tracks = library.mediaTracks(subtitles: false)
        showTracks = true
      }
      Button("Subtitles") {
        subtitles = true
        secondary = false
        tracks = library.mediaTracks(subtitles: true)
        showTracks = true
      }
      Button("Second Subtitles") {
        subtitles = true
        secondary = true
        tracks = library.mediaTracks(subtitles: true, secondary: true)
        showTracks = true
      }
      .popover(isPresented: $showTracks) {
        ScrollView {
          VStack(alignment: .leading) {
            if subtitles {
              Button {
                showTracks = false
                library.mpvAction(["action": secondary ? "select_secondary_subtitle" : "select_subtitle", "id": NSNull()])
                if !secondary { library.rememberChannelTrack(subtitles: true, track: nil) }
              } label: {
                if tracks.contains(where: { $0.selected }) { Text("Off") }
                else { Label("Off", systemImage: "checkmark") }
              }
            } else if tracks.isEmpty {
              Text("No audio tracks")
            }
            ForEach(tracks) { track in
              Button {
                showTracks = false
                library.mpvAction(["action": secondary ? "select_secondary_subtitle" : subtitles ? "select_subtitle" : "select_audio", "id": track.id])
                if !secondary { library.rememberChannelTrack(subtitles: subtitles, track: track) }
              } label: {
                if track.selected { Label(track.label, systemImage: "checkmark") }
                else { Text(track.label) }
              }
            }
            if subtitles {
              Divider()
              Button("Subtitles 0.25 s Earlier") {
                library.adjustSubtitle(secondary: secondary, property: "delay", value: -0.25, relative: true)
              }
              Button("Subtitles 0.25 s Later") {
                library.adjustSubtitle(secondary: secondary, property: "delay", value: 0.25, relative: true)
              }
              Button("Reset Subtitle Delay") {
                library.adjustSubtitle(secondary: secondary, property: "delay", value: 0, relative: false)
              }
              Button("Increase Subtitle Size") {
                library.adjustSubtitle(secondary: secondary, property: "scale", value: 0.1, relative: true)
              }
              Button("Decrease Subtitle Size") {
                library.adjustSubtitle(secondary: secondary, property: "scale", value: -0.1, relative: true)
              }
              Button("Reset Subtitle Size") {
                library.adjustSubtitle(secondary: secondary, property: "scale", value: 1, relative: false)
              }
              if !secondary {
                Button("Open Subtitle File…") {
                  showTracks = false
                  library.addSubtitle()
                }
              }
            }
          }
          .padding()
        }
        .frame(minWidth: 180, maxHeight: 320)
      }
    }
    }
    .disabled(!state.ready)
  }
}

struct PlaybackKeyboard: NSViewRepresentable {
  let library: LibraryModel

  func makeNSView(context: Context) -> PlaybackKeyView {
    let view = PlaybackKeyView()
    view.library = library
    return view
  }

  func updateNSView(_ view: PlaybackKeyView, context: Context) {}
  static func dismantleNSView(_ view: PlaybackKeyView, coordinator: ()) { view.removeMonitor() }
}

final class PlaybackKeyView: NSView {
  weak var library: LibraryModel?
  private var monitor: Any?
  private var resign: NSObjectProtocol?
  private var pending: Task<Void, Never>?
  private var held: (serial: UInt64, speed: Double?)?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    removeMonitor()
    guard let window else { return }
    resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
      object: window, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.finishSpace(tap: false) }
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
      guard let self else { return event }
      return self.handle(event) ? nil : event
    }
  }

  func removeMonitor() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if let resign { NotificationCenter.default.removeObserver(resign) }
    resign = nil
    finishSpace(tap: false)
  }

  private func finishSpace(tap: Bool) {
    pending?.cancel()
    pending = nil
    let press = held
    held = nil
    guard let library, let press, press.serial == library.playbackIdentity else { return }
    if let speed = press.speed { library.setTemporaryVideoRate(speed) }
    else if tap { library.toggleVideoPlayback() }
  }

  private func handle(_ event: NSEvent) -> Bool {
    if event.keyCode == 49, event.type == .keyUp, held != nil {
      finishSpace(tap: window?.isKeyWindow == true)
      return true
    }
    guard let library, library.playingVideo, event.window === window, window?.attachedSheet == nil else { return false }
    if event.keyCode == 53, window?.styleMask.contains(.fullScreen) == true {
      if !event.isARepeat { window?.toggleFullScreen(nil) }
      return true
    }
    guard event.type == .keyDown, library.gestureEnabled("keyboard"), !(window?.firstResponder is NSTextView) else { return false }
    let keys: [UInt16: String] = [49:"SPACE", 36:"ENTER", 123:"LEFT", 124:"RIGHT", 125:"DOWN", 126:"UP"]
    if let name = keys[event.keyCode] ?? event.charactersIgnoringModifiers?.lowercased() {
      let key = (event.modifierFlags.contains(.command) ? "Meta+" : "") +
        (event.modifierFlags.contains(.control) ? "Ctrl+" : "") + (event.modifierFlags.contains(.option) ? "Alt+" : "") +
        (event.modifierFlags.contains(.shift) ? "Shift+" : "") + name
      if !event.isARepeat && library.runVideoBinding(key) { return true }
    }
    guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
    if event.keyCode == 49 {
      if !event.isARepeat {
        finishSpace(tap: false)
        let serial = library.playbackIdentity
        held = (serial, nil)
        if library.gestureEnabled("spaceHold") {
          let options = library.videoTimeline?.gestureOptions
          let delay = min(800, max(250, options?.spaceHoldMs ?? 400))
          pending = Task { [weak self, weak library] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, let library, self.held?.serial == serial,
              self.window?.isKeyWindow == true, library.playbackIdentity == serial,
              let speed = library.playingVideoRate else { return }
            self.held = (serial, speed)
            library.setTemporaryVideoRate(min(3, max(1.25, options?.boostRate ?? 2)))
          }
        }
      }
      return true
    }
    if event.isARepeat { return false }
    switch event.keyCode {
    case 123: library.seekPlayback(by: -1)
    case 124: library.seekPlayback(by: 1)
    case 125, 126:
      library.volume = min(100, max(0, library.volume + (event.keyCode == 126 ? 5 : -5)))
      Task { await library.saveVolume() }
    default:
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "f": library.toggleVideoFullscreen(in: window)
      case "n": Task { await library.advance(1) }
      case "p": Task { await library.advance(-1) }
      default: return false
      }
    }
    return true
  }
}

struct MpvSurface: NSViewRepresentable {
  let library: LibraryModel

  func makeNSView(context: Context) -> NSView {
    guard let view = MpvOutput(embeddedFrame: .zero) else { return NSView() }
    library.mpvView = view
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {}

  static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? MpvOutput)?.release() }
}

final class MpvOutput: NSOpenGLView {
  private var core: AuralisSession?
  private var timer: Timer?

  init?(embeddedFrame: NSRect) {
    let attributes: [NSOpenGLPixelFormatAttribute] = [
      NSOpenGLPixelFormatAttribute(NSOpenGLPFAOpenGLProfile), NSOpenGLPixelFormatAttribute(NSOpenGLProfileVersion3_2Core),
      NSOpenGLPixelFormatAttribute(NSOpenGLPFAAccelerated), NSOpenGLPixelFormatAttribute(NSOpenGLPFADoubleBuffer),
      NSOpenGLPixelFormatAttribute(NSOpenGLPFAColorSize), 24, 0,
    ]
    guard let format = NSOpenGLPixelFormat(attributes: attributes) else { return nil }
    super.init(frame: embeddedFrame, pixelFormat: format)
    wantsBestResolutionOpenGLSurface = true
  }

  required init?(coder: NSCoder) { return nil }

  func prepare(_ session: AuralisSession) -> Bool {
    if core === session { return true }
    guard let ctx = openGLContext, window != nil, mpvGlLibrary != nil else { return false }
    ctx.makeCurrentContext()
    defer { NSOpenGLContext.clearCurrentContext() }
    let size = convertToBacking(bounds).size
    guard size.width >= 1, size.height >= 1,
          session.mpvGL({ _, name in
            guard let name, let symbols = mpvGlLibrary else { return nil }
            return dlsym(symbols, name)
          }, width: Int32(size.width), height: Int32(size.height))
    else { return false }
    core = session
    return true
  }

  func setRendering(_ active: Bool) {
    timer?.invalidate()
    timer = nil
    if active {
      let redraw = Timer(timeInterval: 1.0 / 60.0, target: self, selector: #selector(redrawFrame), userInfo: nil, repeats: true)
      RunLoop.main.add(redraw, forMode: .common)
      timer = redraw
    }
  }

  @objc private func redrawFrame() {
    if window?.isVisible == true { needsDisplay = true }
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let core, let ctx = openGLContext else { return }
    let size = convertToBacking(bounds).size
    guard size.width >= 1, size.height >= 1 else { return }
    ctx.makeCurrentContext()
    if core.mpvGL(nil, width: Int32(size.width), height: Int32(size.height)) { ctx.flushBuffer() }
    NSOpenGLContext.clearCurrentContext()
  }

  func release() {
    setRendering(false)
    if let core, let ctx = openGLContext {
      ctx.makeCurrentContext()
      _ = core.mpvGL(nil, width: 0, height: 0)
      NSOpenGLContext.clearCurrentContext()
    }
    core = nil
  }
}

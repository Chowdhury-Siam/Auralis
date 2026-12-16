import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import SwiftUI
import WebKit

private final class VisualizerAudio: NSObject, SCStreamOutput {
  private let queue = DispatchQueue(label: "app.auralis.visualizer.samples")
  private var frame: (Data, Int)?

  func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .audio, let description = sample.formatDescription,
          let streamFormat = CMAudioFormatDescriptionGetStreamBasicDescription(description),
          let format = AVAudioFormat(streamDescription: streamFormat), format.channelCount == 1,
          format.commonFormat == .pcmFormatFloat32, sample.numSamples > 0 else { return }
    let count = min(sample.numSamples, 4096)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
    buffer.frameLength = AVAudioFrameCount(count)
    guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: Int32(sample.numSamples - count),
          frameCount: Int32(count), into: buffer.mutableAudioBufferList) == noErr,
          let pcm = buffer.floatChannelData else { return }
    frame = (Data(bytes: pcm[0], count: count * MemoryLayout<Float>.size), Int(format.sampleRate))
  }

  func attach(_ stream: SCStream) throws { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }

  func take() -> (Data, Int)? {
    queue.sync {
      defer { frame = nil }
      return frame
    }
  }
}

@MainActor
final class MacVisualizer: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate {
  @Published var status = ""
  @Published var mode = "visualizer"
  @Published var cycle = true
  @Published var names: [String] = []
  @Published var preset = ""
  let browser: WKWebView
  private let audio = VisualizerAudio()
  private var stream: SCStream?
  private var root: URL?
  private var timer: Timer?
  private var stopped = false
  private var ready = false
  private var busy = false
  private var version = ""
  private var pageSize = 0
  private var seed: UInt32 = 0
  private var position: Int64 = 0
  private var configuration = ""
  private var options: [String: Any] = [:]
  private weak var library: LibraryModel?

  override init() {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.addUserScript(WKUserScript(
      source: "window.AuralisVisuals={postMessage(value){window.webkit.messageHandlers.auralis.postMessage(value)}}",
      injectionTime: .atDocumentStart, forMainFrameOnly: true))
    browser = WKWebView(frame: .zero, configuration: config)
    super.init()
    browser.navigationDelegate = self
    config.userContentController.add(self, name: "auralis")
  }

  func start(_ library: LibraryModel) async {
    self.library = library
    do {
      guard let root = Bundle.main.resourceURL?.appendingPathComponent("visualizer") else { return }
      self.root = root
      options = await library.visualizerSettings()
      cycle = options["cycle"] as? Bool ?? true
      func read(_ file: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(file)) }
      guard let catalogue = try JSONSerialization.jsonObject(with: read("projectm/catalog.json")) as? [String: Any],
            let names = catalogue["names"] as? [String], let pageSize = catalogue["pageSize"] as? Int,
            pageSize > 0, let version = catalogue["version"] as? String else { return }
      self.names = names
      self.pageSize = pageSize
      self.version = version
      if let saved = options["rotation"] as? [String: Any], saved["catalogue"] as? String == version {
        seed = saved["seed"] as? UInt32 ?? 0
        position = saved["position"] as? Int64 ?? 0
      }
      if seed == 0 { seed = UInt32.random(in: 1...UInt32.max) }
      var html = String(decoding: try read("index.html"), as: UTF8.self)
      for (slot, file) in [("BUTTERCHURN", "butterchurn.js"), ("PRESETS", "presets.js"),
                           ("AUDIOMOTION", "audiomotion.js"), ("BRIDGE", "bridge.js")] {
        let script = String(decoding: try read(file), as: UTF8.self).replacingOccurrences(of: "</script", with: "<\\/script")
        html = html.replacingOccurrences(of: "/*__\(slot)__*/", with: script)
      }
      guard !stopped else { return }
      browser.loadHTMLString(html, baseURL: nil)
      let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
      guard !stopped, let display = content.displays.first,
            let app = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) else { return }
      let filter = SCContentFilter(display: display, includingApplications: [app], exceptingWindows: [])
      let config = SCStreamConfiguration()
      config.capturesAudio = true
      config.excludesCurrentProcessAudio = false
      config.sampleRate = 48_000
      config.channelCount = 1
      config.width = 16
      config.height = 16
      config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
      let stream = SCStream(filter: filter, configuration: config, delegate: nil)
      try audio.attach(stream)
      try await stream.startCapture()
      guard !stopped else { try? await stream.stopCapture(); return }
      self.stream = stream
      timer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
        Task { @MainActor in await self?.tick() }
      }
    } catch {
      if !stopped { status = "Allow system audio capture in macOS privacy settings to use the visualizer." }
    }
  }

  func stop() {
    stopped = true
    timer?.invalidate()
    timer = nil
    browser.configuration.userContentController.removeScriptMessageHandler(forName: "auralis")
    browser.stopLoading()
    if let stream { Task { try? await stream.stopCapture() } }
    stream = nil
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
               decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
    decisionHandler(action.request.url?.absoluteString == "about:blank" ? .allow : .cancel)
  }

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard !stopped, message.frameInfo.isMainFrame, let text = message.body as? String, text.utf8.count <= 32_768,
          let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
          let type = json["type"] as? String else { return }
    Task { await receive(type, json) }
  }

  private func encode(_ value: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
  }

  private func execute(_ value: String) async throws {
    guard !stopped else { return }
    _ = try await browser.evaluateJavaScript("window.auralisVisuals?." + value)
  }

  private func receive(_ type: String, _ json: [String: Any]) async {
    do {
      switch type {
      case "ready":
        for offset in stride(from: 0, to: names.count, by: 500) {
          let part = try encode(Array(names[offset..<min(offset + 500, names.count)]))
          try await execute("addPresetNames(\(part))")
        }
        try await execute("usePresetRotation(\(seed),\(position))")
        ready = true
      case "requestPreset":
        guard let root, let ticket = json["ticket"] as? Int, ticket >= 0,
              let index = json["index"] as? Int, names.indices.contains(index) else { return }
        let page = try Data(contentsOf: root.appendingPathComponent("projectm/page-\(index / pageSize).json"))
        guard let presets = try JSONSerialization.jsonObject(with: page) as? [[String: Any]],
              presets.indices.contains(index % pageSize) else { return }
        try await execute("deliverPreset(\(ticket),\(encode(presets[index % pageSize])))")
      case "preset":
        if let name = json["name"] as? String { status = name }
        if let next = json["rotationPosition"] as? Int64, next > position, next < (1 << 48) {
          position = next
          await library?.saveVisualizerSetting("rotation", ["catalogue": version, "seed": seed, "position": position])
        }
      case "error": status = "The graphics engine could not load the visualizer."
      default: break
      }
    } catch { if !stopped { status = "The visualizer could not load this preset." } }
  }

  private func tick() async {
    guard ready, !stopped, !busy, let library else { return }
    busy = true
    defer { busy = false }
    let active = library.visualizerPlaying && NSApp.isActive
    var state = options
    state["mode"] = mode
    state["song"] = library.currentMediaTitle ?? ""
    state["active"] = active
    state["cycle"] = cycle
    state["preset"] = preset.isEmpty ? options["preset"] : preset
    do {
      let next = try encode(state)
      if next != configuration {
        configuration = next
        try await execute("configure(\(next))")
      }
      if active, let (samples, rate) = audio.take(), samples.count >= 512, (8000...192000).contains(rate) {
        try await execute("feed('\(samples.base64EncodedString())',\(rate),{format:'float32le'})")
      }
    } catch { if !stopped { status = "The visualizer stopped responding." } }
  }

  func changePreset(_ step: Int) { Task { try? await execute("step(\(step))") } }
  func changeCycle() { Task { await library?.saveVisualizerSetting("cycle", cycle) } }
}

struct StandaloneVisualizerView: View {
  var library: LibraryModel
  @StateObject private var visualizer = MacVisualizer()
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Picker("Display", selection: $visualizer.mode) {
          Text("Visualizer").tag("visualizer")
          Text("Spectrum").tag("spectrum")
        }
        Toggle("Rotate presets", isOn: $visualizer.cycle).onChange(of: visualizer.cycle) { _ in visualizer.changeCycle() }
        Button("Previous") { visualizer.changePreset(-1) }
        Button("Next") { visualizer.changePreset(1) }
        Button("Close") { dismiss() }
      }
      Picker("ProjectM preset", selection: $visualizer.preset) {
        Text("Current").tag("")
        ForEach(visualizer.names, id: \.self) { Text($0).tag($0) }
      }
      Surface(browser: visualizer.browser)
      Text(visualizer.status)
    }
    .padding()
    .frame(minWidth: 620, minHeight: 420)
    .task { await visualizer.start(library) }
    .onDisappear { visualizer.stop() }
  }

  private struct Surface: NSViewRepresentable {
    let browser: WKWebView
    func makeNSView(context: Context) -> WKWebView { browser }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
  }
}

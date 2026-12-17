import AppKit
import AVKit
import Combine
import CryptoKit
import CoreMedia
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct NativeDeepLUsage:Identifiable,Sendable {
  let id:String
  let label:String
  let selected:Bool
  let submitted:Int64
  let billed:Int64
  let requests:Int64
  let segments:Int64
  let used:Int64?
  let limit:Int64?
  let issue:String?
}
private struct NativeDeepLFailure:LocalizedError {
  let message:String
  var errorDescription:String? {message}
}
private struct NativeDeepLKey:Codable,Sendable {
  let id:String
  let label:String
  let secret:String
  var submitted:Int64=0
  var billed:Int64=0
  var requests:Int64=0
  var segments:Int64=0
}
private struct NativeDeepLVault:Codable {
  var keys:[NativeDeepLKey]=[]
  var selected:String?
}

struct DesktopActivityMedia: Sendable {
  let id: String
  let title: String
  let artist: String
  let telegram: Bool
  let video: Bool
  let account: String?

  var wire: [String: Any] {
    ["id": id, "title": title, "artist": artist, "telegram": telegram, "video": video]
  }
}

private struct LyricDocument: Decodable, Sendable {
  struct Line: Decodable, Sendable {
    let position_ms: Int64
    let text: String
    let segments: [LyricSegment]?
  }
  let found: Bool
  let plain: String?
  let lines: [Line]?
  let translation: [String]?

  func currentIndex(at position: Int64) -> Int? {
    guard let lines else { return nil }
    var first = 0
    var last = lines.count
    while first < last {
      let midpoint = (first + last) / 2
      if lines[midpoint].position_ms <= position { first = midpoint + 1 }
      else { last = midpoint }
    }
    return first == 0 ? nil : first - 1
  }
}

struct LyricSegment: Decodable, Sendable {
  let text: String
  let start_ms: Int64?
  let end_ms: Int64?
}

@MainActor
final class LibraryModel: ObservableObject {
  enum Source: String, CaseIterable, Identifiable, Sendable {
    case music = "Music", video = "Video", savedMusic = "Saved Music", savedVideo = "Saved Video"
    var id: String { rawValue }
    var video: Bool { self == .video || self == .savedVideo }
    var saved: Bool { self == .savedMusic || self == .savedVideo }
  }

  struct Media: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
    let path: String?
  }

  struct Page: Decodable {
    let count: Int
    let revision: Int64
    let rows: [Media]
    let stale: Bool?
    let account: String?
  }

  struct Ticket: Decodable, Sendable {
    let queue: Int64
    var selected: Int
    let count: Int
    let shuffled: Bool?
  }

  struct PlayOrder: Sendable {
    let source: Source
    var ticket: Ticket
    var media: Media
    let account: String?
  }

  struct Browse: Sendable {
    let source: Source
    let offset: Int
    let count: Int
    let revision: Int64?
    let rows: [Media]
    let location: String?
    let search: String
    let account: String?
  }

  @Published var source = Source.music
  @Published var search = ""
  @Published private(set) var page: Browse?
  @Published private(set) var queue: PlayOrder?
  @Published private(set) var busy = false
  @Published private(set) var error: String?
  @Published private(set) var repeatMode = "off"
  @Published private(set) var navigationStyle = "fullWidth"
  @Published private(set) var navigationRadius = 28.0
  @Published private(set) var reducedMotion = false
  @Published private(set) var autoMix = false
  @Published private(set) var videoSeekSeconds = 10
  @Published private(set) var defaultVideoSpeed = 1.0
  @Published private(set) var startInVideo = false
  @Published private(set) var videoAutoplay = true
  @Published private(set) var videoAutoAdvance = true
  @Published private(set) var videoAutoSkip = false
  private var lastAutoSkip: Int64?
  private var channelPreferencesSerial: UInt64?
  @Published private(set) var videoPitchCorrection = true
  private struct PendingMix {
    let key: String
    let previous: PlayOrder
    let next: PlayOrder
    let url: URL
  }
  private var pendingMix: PendingMix?
  private var mixAttempt: UInt64?
  private var hdrAttempt: UInt64?
  private var usingHDRWindow = false
  private var nativeKeysSerial: UInt64?
  @Published private(set) var videoButtons: [String: VideoButton] = [:]
  @Published private(set) var videoAppearance: [String: String] = [:]
  private var videoBindings: [String: [String]] = [:]

  struct VideoButton: Decodable, Sendable {
    let label: String
    let args: [String]
  }
  @Published private(set) var deepLUsageRevision=0
  @Published private(set) var lyricText = AttributedString()
  @Published private(set) var lyricsEnabled = false
  private var lyrics: LyricDocument?
  private var lyricRevision = 0
  private var pollTicks = 0
  @Published var volume = 70.0 {
    didSet {
      player.volume = Float(volume / 100)
      if mpvSource != nil { mpvAction(["action": "volume", "volume": volume]) }
    }
  }
  @Published private(set) var mpvSource: URL?
  @Published private(set) var mpvState: MpvState?
  weak var mpvView: MpvOutput?
  let player = AVPlayer()
  private var mpvCore: AuralisSession?
  private var mpvResume: Int64 = 0
  private let service = LibraryService()
  let telegram = TelegramWorker()
  private var opened = false
  private var transport: AnyCancellable?
  private var timer: AnyCancellable?
  private var status: AnyCancellable?
  private var activityMedia: DesktopActivityMedia?
  private var activitySerial: UInt64 = 0
  private var telegramEpoch: UInt64 = 0
  private var activityWaiting = false
  private var timerWaiting = false
  private var activityPaused = true
  private var activityTicks = 0

  var offset: Int { page?.offset ?? 0 }
  var hasNextPage: Bool { page.map { $0.offset + $0.rows.count < $0.count } ?? false }
  var pageLabel: String {
    guard let page, page.count > 0 else { return "No media" }
    return "\(page.offset + 1)–\(page.offset + page.rows.count) of \(page.count)"
  }

  func start() async {
    guard !opened else { return }
    await run {
      let (initialVolume, initialRepeat, core) = try await service.initialize()
      if let initial = await Task.detached(priority:.utility,operation:{ NativeArtworkPalette.calculate(nil) }).value {
        fallbackPalette = initial; palette = initial
      }
      syncUser = try? await service.syncUsername()
      room = (try? await service.roomStatus()) ?? [:]
      repeatMode = initialRepeat
      await refreshVideoPreferences()
      if startInVideo { source = .video }
      await telegram.attach(core)
      await refreshAudioProfile()
      volume = initialVolume
      if let library = Bundle.main.privateFrameworksURL?.appendingPathComponent("Mpv.framework/Mpv").path,
         (try? await service.mpv(["action": "open", "library": library])) != nil {
        mpvCore = core
      }
      page = try await service.browse(source, offset: 0, revision: nil, refresh: true, search: search)
      opened = true
      await telegram.resumeIfSaved()
      timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect().sink { [weak self] _ in
        Task { @MainActor in
          guard let self, !self.timerWaiting else { return }
          self.timerWaiting = true
          defer { self.timerWaiting = false }
          self.pollTicks = (self.pollTicks + 1) % 4
          if self.pollTicks == 0, let disconnected = await self.telegram.pollInBackground() {
            self.stopTelegram(signedOut: disconnected)
          }
          guard !self.busy else { return }
          await self.pollMpv()
          self.applyVideoAutoSkip()
          self.updateLyricText()
          guard self.pollTicks == 0 else { return }
          await self.recordActivity()
          self.activityTicks = (self.activityTicks + 1) % 10
          let playing = self.mpvSource != nil ? self.mpvState?.playing == true : self.player.rate > 0
          if self.activityTicks == 0, playing {
            await self.saveBookmark()
          }
        }
      }
    }
  }

  func chooseFolder() async {
    await run {
      let picker = NSOpenPanel()
      picker.canChooseFiles = false
      picker.canChooseDirectories = true
      guard picker.runModal() == .OK, let url = picker.url else { return }
      try await service.selectFolder(url.path)
      page = try await service.browse(source, offset: 0, revision: nil, refresh: false, search: search)
    }
  }

  func browse(offset: Int, refresh: Bool) async {
    if !opened { await start(); return }
    await run {
      let revision = offset == 0 || page?.source != source ? nil : page?.revision
      let text = offset > 0 ? (page?.search ?? "") : String(search.prefix(256))
      page = try await service.browse(source, offset: max(0, offset), revision: revision, refresh: refresh, search: text, account: offset > 0 ? page?.account : nil)
    }
  }

  func open(_ media: Media) async {
    guard let page, page.source == source, let revision = page.revision else { return }
    await run {
      let ticket = try await service.capture(source, id: media.id, revision: revision, search: page.search, account: page.account)
      try await play(PlayOrder(source: source, ticket: ticket, media: media, account: page.account), resume: true)
    }
  }

  @Published private var fallbackPrevious = false
  @Published private var fallbackNext = false
  private var fallbackVideoURL: URL?

  private func advanceFallbackVideo(_ step: Int, ended: Bool) async throws {
    guard let source = fallbackVideoURL, let outgoing = activityMedia else { return }
    if !ended { await saveBookmark() }
    let serial = activitySerial
    let paused = !ended && player.rate == 0
    var result = try await telegram.fallbackVideo(source, step: ended ? nil : step, ended: ended)
    while result["pending"] as? Bool == true && activitySerial == serial {
      try await Task.sleep(nanoseconds: 150_000_000)
      result = try await telegram.fallbackVideo(source)
    }
    guard activitySerial == serial else { return }
    if let media = result["media"] as? [String: Any], let id = media["id"] as? String,
       let path = media["url"] as? String, let url = URL(string: path), media["account"] as? String == outgoing.account {
      let item = DesktopActivityMedia(id: id, title: media["title"] as? String ?? "",
                                     artist: media["artist"] as? String ?? "", telegram: true, video: true,
                                     account: outgoing.account)
      let position = try await service.bookmarkPosition(item)
      guard activitySerial == serial else { return }
      await startPlayback(url, position: position, media: item, paused: paused, nativeOnly: true)
    } else if let replay = result["replay"] as? String, let url = URL(string: replay) {
      await startPlayback(url, position: 0, media: outgoing, nativeOnly: true)
    } else {
      fallbackPrevious = result["previous"] as? Bool ?? false
      fallbackNext = result["next"] as? Bool ?? false
    }
  }

  // One row from the existing revision-stable queue; no library-wide fetch.
  func nextMusicPreview() async -> (Media, Int, Data?)? {
    guard var current = queue, !current.source.video, current.ticket.selected + 1 < current.ticket.count else { return nil }
    let serial = activitySerial
    let selected = current.ticket.selected
    current.ticket.selected += 1
    guard let item = try? await service.queueMedia(current) else { return nil }
    let media = DesktopActivityMedia(id:item.id,title:item.title,artist:item.artist,telegram:current.source.saved,video:false,account:current.account)
    let artwork = try? await service.artwork(media)
    guard serial == activitySerial, queue?.ticket.queue == current.ticket.queue,
      queue?.ticket.selected == selected, queue?.ticket.shuffled == current.ticket.shuffled else { return nil }
    return (item, current.ticket.count-current.ticket.selected, artwork)
  }

  struct VideoQueuePage:Sendable {
    struct Row:Decodable,Sendable {let id:String;let title:String;let artist:String?}
    let ticket:UInt64
    let count:Int
    let selected:Int
    let rows:[Row]
    let remote:Bool
  }
  func videoQueuePage(offset:Int) async throws -> VideoQueuePage {
    if let current=queue,current.source.video {
      return try await service.videoQueuePage(current,offset:offset)
    }
    guard playingVideo,let core=mpvCore else{throw AuralisError(code:"queue_unavailable")}
    let raw=try core.query(["op":"video_stream_queue_page","offset":offset,"limit":64])
    return try Self.decodeVideoQueue(raw,remote:true)
  }
  nonisolated static func decodeVideoQueue(_ raw:[String:Any],remote:Bool) throws -> VideoQueuePage {
    guard let ticket=raw["ticket"] as? UInt64,let count=raw["count"] as? Int,
          let selected=raw["selected"] as? Int,let rows=raw["rows"] as? [[String:Any]] else{throw AuralisError(code:"queue_unavailable")}
    let decoded=try JSONDecoder().decode([VideoQueuePage.Row].self,from:JSONSerialization.data(withJSONObject:rows))
    return VideoQueuePage(ticket:ticket,count:count,selected:selected,rows:decoded,remote:remote)
  }
  func selectVideoQueue(_ page:VideoQueuePage,index:Int,expectedIdentity:UInt64) async {
    guard index>=0,index<page.count,index != page.selected,playingVideo,playbackIdentity==expectedIdentity else{return}
    await run{
      if page.remote {
        guard queue==nil else{return}
        await saveBookmark()
        guard playbackIdentity==expectedIdentity else{return}
        _ = try sendMpv(["action":"select_video_queue","ticket":page.ticket,"index":index])
      }else if var current=queue,current.source.video,UInt64(current.ticket.queue)==page.ticket {
        current.ticket.selected=index
        current.media=try await service.queueMedia(current)
        guard playbackIdentity==expectedIdentity else{return}
        try await play(current,resume:false)
      }
    }
  }

  func canAdvance(_ step: Int) -> Bool {
    guard let ticket = queue?.ticket else {
      if mpvSource == nil && fallbackVideoURL != nil { return step < 0 ? fallbackPrevious : fallbackNext }
      return (step < 0 ? mpvState?.streamPrevious : mpvState?.streamNext) == true
    }
    return (0..<ticket.count).contains(ticket.selected + step) || (repeatMode == "all" && ticket.count > 1)
  }

  func changeShuffle() async {
    await run {
      guard var current = queue, !current.source.video else { return }
      let revision = activitySerial
      pendingMix = nil
      _ = try? sendMpv(["action": "cancel_mix"])
      current.ticket = try await service.shuffle(current, enabled: current.ticket.shuffled != true)
      if revision == activitySerial { queue = current }
    }
  }

  func advance(_ step: Int, ended: Bool = false) async {
    await run {
      if ended { await saveBookmark(position: 0) }
      if ended, activityMedia?.video == true, !videoAutoAdvance { return }
      pendingMix = nil
      _ = try? sendMpv(["action": "cancel_mix"])
      if queue == nil, mpvSource == nil, fallbackVideoURL != nil {
        try await advanceFallbackVideo(step, ended: ended)
        return
      }
      if queue == nil, !ended, canAdvance(step) {
        await saveBookmark()
        _ = try sendMpv(["action": "step_stream", "step": step])
        return
      }
      guard var current = queue,
            let position = try await service.queueDestination(current.ticket, step: step, repeatMode: repeatMode, automatic: ended)
      else { return }
      current.ticket.selected = position
      current.media = try await service.queueMedia(current)
      try await play(current, resume: false, savePrevious: !ended)
    }
  }

  private func recordActivity() async {
    guard !activityWaiting, let media = activityMedia else { return }
    let state = mpvSource != nil ? mpvState : nil
    let playing = mpvSource != nil ? state?.playing == true : player.timeControlStatus == .playing && player.rate > 0
    if !playing && activityPaused { return }
    let serial = activitySerial
    let frame: Any = playing ? [
      "clock_ms": UInt64(ProcessInfo.processInfo.systemUptime * 1000),
      "position_ms": state?.position ?? milliseconds(player.currentTime()),
      "duration_ms": state?.duration ?? milliseconds(player.currentItem?.duration ?? .zero),
      "speed": state?.speed ?? Double(player.rate)
    ] as [String: Any] : NSNull()
    let input: [String: Any] = ["serial": serial, "media": media.wire, "frame": frame,
                                "at_ms": UInt64(Date().timeIntervalSince1970 * 1000),
                                "expected_account": media.account.map { $0 as Any } ?? NSNull()]
    activityWaiting = true
    defer { activityWaiting = false }
    do {
      try await service.recordActivity(input)
      if activitySerial == serial { activityPaused = !playing }
    } catch {
      NSLog("Auralis could not record playback activity.")
    }
  }

  var visualizerPlaying: Bool {
    activityMedia?.video == false && (mpvSource != nil ? mpvState?.playing == true : player.rate > 0)
  }

  func visualizerSettings() async -> [String: Any] {
    (try? await service.visualizerSettings()) ?? [:]
  }

  func saveVisualizerSetting(_ key: String, _ value: Any) async {
    try? await service.saveVisualizerSetting(key, value)
  }

  func showActivity(video filter: Bool? = nil) async {
    var selected: DesktopActivityMedia?
    await run {
      var recent: [(DesktopActivityMedia, Bool)] = []
      let owner = try await service.selectedTelegramAccount()
      func collect(_ report: [String:Any], video: Bool, account: String?) {
        for row in report["recent"] as? [[String:Any]] ?? [] {
          guard let id = row["id"] as? String, let title = row["title"] as? String else { continue }
          recent.append((DesktopActivityMedia(id: id, title: title, artist: row["artist"] as? String ?? "",
            telegram: account != nil, video: video, account: account), row["watched"] as? Bool ?? false))
        }
      }
      var lines: [String] = []
      for video in [false, true] where filter == nil || filter == video {
        let label = video ? "Video" : "Music"
        let local = try await service.activityHistory(video: video)
        collect(local, video: video, account: nil)
        lines.append(activityText("Local \(label.lowercased())", local))
        if let remote = try await service.telegramActivityHistory(video: video) {
          if let owner { collect(remote, video: video, account: owner) }
          lines.append(activityText("Telegram \(label.lowercased())", remote))
        }
      }
      if let synced = try await service.syncedActivity() {
        if filter != true, let listening = synced["listening"] as? [String: Any] { lines.append(activityText("Synced listening", listening)) }
        if filter != false, let watching = synced["watching"] as? [String: Any] { lines.append(activityText("Synced watching", watching)) }
      }
      if let imported = try await service.syncedActivity(imported: true) {
        if filter != true, let listening = imported["listening"] as? [String: Any] { lines.append(activityText("Imported Flutter listening", listening)) }
        if filter != false, let watching = imported["watching"] as? [String: Any] { lines.append(activityText("Imported Flutter watching", watching)) }
      }
      let alert = NativePrompt(palette:palette,reduced:reducedMotion)
      alert.messageText = filter.map { $0 ? "Watching stats" : "Listening stats" } ?? "Playback Activity"
      let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 260))
      text.isEditable = false
      text.string = lines.joined(separator: "\n\n")
      let scroll = NSScrollView(frame: text.frame)
      scroll.documentView = text
      scroll.hasVerticalScroller = true
      let choices = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 420, height: 26))
      for item in recent { choices.addItem(withTitle: "\(item.0.title) · \(item.0.video ? "Video" : "Music")") }
      let stack = NSStackView(views: recent.isEmpty ? [scroll] : [choices, scroll])
      stack.orientation = .vertical
      stack.frame = NSRect(x: 0, y: 0, width: 420, height: recent.isEmpty ? 260 : 300)
      alert.accessoryView = stack
      alert.addButton(withTitle: "Close")
      if !recent.isEmpty {
        alert.addButton(withTitle: "Open Recent Item")
        alert.addButton(withTitle: "Toggle Watched")
      }
      let action = alert.runModal()
      if recent.indices.contains(choices.indexOfSelectedItem) {
        let (item, watched) = recent[choices.indexOfSelectedItem]
        if action == .alertSecondButtonReturn { selected = item }
        if action == .alertThirdButtonReturn && item.video { try await service.changeWatched(item, watched: !watched) }
      }
    }
    if let selected {
      do {
        if let url = try await service.historyFile(selected) {
          await playTelegram(url, media: selected)
        } else if selected.telegram, let url = try await telegram.streamHistory(selected) {
          await playTelegram(url, media: selected)
        } else { error = "This history item is unavailable." }
      } catch { self.error = "This history item is unavailable." }
    }
  }

  private func activityText(_ label: String, _ report: [String: Any]) -> String {
    let plays = report["plays"] as? Int64 ?? 0
    let minutes = (report["milliseconds"] as? Int64 ?? 0) / 60_000
    let days = (report["days"] as? [[String: Any]] ?? []).compactMap { item -> String? in
      guard let date = item["date"] as? String else { return nil }
      let plays = item["plays"] as? Int64 ?? 0
      let minutes = (item["milliseconds"] as? Int64 ?? 0) / 60_000
      return "\(date) · \(plays) plays · \(minutes) min"
    }
    let markers = report["imported_watched"] as? Int ?? 0
    let imported = markers > 0 ? ["\(markers) imported watched markers"] : []
    let rows = (report["recent"] as? [[String: Any]] ?? []).map { item in
      let title = item["title"] as? String ?? ""
      let artist = item["artist"] as? String ?? ""
      let detail = artist.isEmpty ? title : "\(title) — \(artist)"
      if label == "Synced listening", let plays = item["plays"] as? Int64, let time = item["milliseconds"] as? Int64 {
        return "\(detail) · \(plays) plays · \(time / 60_000) min"
      }
      return item["watched"] as? Bool == true ? detail + " · Watched" : detail
    }
    return (["\(label) · \(plays) plays · \(minutes) min"] + imported + days + rows).joined(separator: "\n")
  }

  @Published private(set) var mediaMetadata: [String: Any]?
  @Published private(set) var metadataMatches: [[String: Any]] = []
  var currentMediaTitle: String? { mediaMetadata?["title"] as? String ?? activityMedia?.title }
  var currentMediaIsVideo: Bool { activityMedia?.video == true }
  var currentMediaArtist: String? { mediaMetadata?["artist"] as? String ?? activityMedia?.artist }
  var musicPlaybackSnapshot: (position: Int64, duration: Int64, playing: Bool) {
    if mpvSource != nil {
      return (mpvState?.position ?? 0, mpvState?.duration ?? 0, mpvState?.playing ?? false)
    }
    return (milliseconds(player.currentTime()), player.currentItem.map { milliseconds($0.duration) } ?? 0, player.rate > 0)
  }


  func findMetadata(title: String, year: Int?, token: String, remember: Bool) async {
    let serial = activitySerial
    await run {
      guard let media = activityMedia else { return }
      let records = try await service.findMetadata(title: title, year: year, token: token, remember: remember)
      guard serial == activitySerial, activityMedia?.id == media.id else { return }
      metadataMatches = records
      if records.isEmpty { self.error = "No matching catalogue entries." }
    }
  }

  func automaticCatalogueMatch(_ title: String, _ year: Int?) async -> [String: Any]? {
    try? await service.automaticCatalogueMatch(title, year)
  }

  func unlockTmdb() async {
    let prompt = NativePrompt(palette:palette,reduced:reducedMotion)
    prompt.messageText = "Unlock synced TMDB token"
    let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    input.placeholderString = "Sync passphrase"
    prompt.accessoryView = input
    prompt.addButton(withTitle: "Unlock")
    prompt.addButton(withTitle: "Cancel")
    guard prompt.runModal() == .alertFirstButtonReturn else { return }
    let passphrase = input.stringValue
    input.stringValue = ""
    await run { try await service.loadSyncedTmdb(passphrase) }
  }

  func configureTmdbToken(_ token:String) async -> Bool {
    do {try await service.configureTmdbToken(token);return true}
    catch {return false}
  }

  func forgetTmdbToken() async {
    await run { try await service.forgetTmdbToken() }
  }

  func setMetadata(_ record: [String: Any]?) async {
    await run {
      guard let media = activityMedia else { return }
      let serial = activitySerial
      try await service.setMetadata(media, record: record)
      await readMetadata(media, serial: serial)
      if let provider = record?["tmdb_id"] as? UInt64 {
        try? await service.cachePoster(media, tmdbID: provider)
        await readArtwork(media, serial: serial)
      }
    }
  }

  private func readMetadata(_ media: DesktopActivityMedia, serial: UInt64) async {
    let record = try? await service.mediaMetadata(media)
    if serial == activitySerial { mediaMetadata = record }
  }

  private var artworkFile: URL?
  @Published private(set) var artwork: NSImage?
  @Published private(set) var palette = NativeArtworkPalette.initial
  private var fallbackPalette = NativeArtworkPalette.initial
  @Published private(set) var audioProfile: [String: Any] = [:]
  var canChangeArtwork: Bool { activityMedia != nil }

  func refreshAudioProfile() async {
    if let profile = try? await service.audioProfile() { audioProfile = profile }
  }

  func applyAudioProfile(_ profile: [String: Any]) async {
    await run {
      try await service.setAudioProfile(profile)
      await refreshAudioProfile()
    }
  }

  func changeArtwork(remove: Bool) async {
    await run {
      guard let media = activityMedia else { return }
      let serial = activitySerial
      var selected: URL?
      if !remove {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.png, .jpeg]
        guard picker.runModal() == .OK, serial == activitySerial else { return }
        selected = picker.url
      }
      try await service.setArtwork(media, file: selected)
      if serial == activitySerial { await readArtwork(media, serial: serial) }
    }
  }

  private func readArtwork(_ media: DesktopActivityMedia, serial: UInt64) async {
    var data = try? await service.artwork(media)
    if data == nil, media.video, serial == activitySerial {
      try? await service.reconcileVideoArtwork(media)
      data = try? await service.artwork(media)
      await readMetadata(media, serial: serial)
    }
    if data == nil, !media.video, serial == activitySerial, let file = artworkFile {
      data = try? await service.embeddedArtwork(file)
    }
    guard serial == activitySerial else { return }
    artwork = data.flatMap(NSImage.init(data:))
    let input = data
    let calculated = await Task.detached(priority:.utility,operation:{ NativeArtworkPalette.calculate(input) }).value
    if serial == activitySerial { palette = calculated ?? fallbackPalette }
  }

  func undoAccountArtifacts() async {
    await run {
      try await service.undoAccountArtifacts()
      await refreshAudioProfile()
      if let media = activityMedia {
        let serial = activitySerial
        await readArtwork(media, serial: serial)
        await readMetadata(media, serial: serial)
      }
    }
  }

  func transferAccount(exporting: Bool) async {
    let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    password.placeholderString = "Backup password"
    let dialog = NativePrompt(palette:palette,reduced:reducedMotion)
    dialog.messageText = exporting ? "Export Encrypted Account" : "Restore Encrypted Account"
    dialog.informativeText = exporting ? "Use a backup password of at least 10 characters." : "Enter the backup password."
    dialog.accessoryView = password
    dialog.window.initialFirstResponder = password
    dialog.addButton(withTitle: exporting ? "Export" : "Restore")
    dialog.addButton(withTitle: "Cancel")
    guard dialog.runModal() == .alertFirstButtonReturn else { return }
    let secret = password.stringValue
    password.stringValue = ""
    await run {
      if exporting {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Auralis-encrypted-account.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        await saveBookmark()
        stopTelegram(signedOut: false)
        try await telegram.exportAccount(to: url, password: secret)
      } else {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try await telegram.restoreAccount(from: url, password: secret)
        await refreshAudioProfile()
        let settings = try await service.syncPreferences()
        volume = settings.0
        repeatMode = settings.1
      }
    }
  }

  func backupAccountAvailable() async -> Bool {
    (try? await service.selectedTelegramAccount()) != nil
  }

  func exportSelectedBackup(_ sections:[String],includeTelegram:Bool) async throws -> Bool {
    guard !busy, !sections.isEmpty || includeTelegram else {return false}
    busy=true
    defer {busy=false}
    let panel=NSSavePanel()
    panel.allowedContentTypes=[.json]
    panel.nameFieldStringValue=includeTelegram ? "Auralis-encrypted-backup.json":"Auralis-backup.json"
    guard panel.runModal() == .OK,let destination=panel.url else{return false}
    if includeTelegram {
      let password=NSSecureTextField(frame:NSRect(x:0,y:0,width:300,height:24))
      password.placeholderString="Backup password"
      let dialog=NativePrompt(palette:palette,reduced:reducedMotion)
      dialog.messageText="Export Encrypted Account"
      dialog.informativeText="Use a backup password of at least 10 characters. Playback briefly pauses."
      dialog.accessoryView=password;dialog.addButton(withTitle:"Export");dialog.addButton(withTitle:"Cancel")
      guard dialog.runModal() == .alertFirstButtonReturn else{return false}
      let secret=password.stringValue;password.stringValue=""
      guard secret.count>=10 else{throw AuralisError(code:"backup_password_too_short")}
      await saveBookmark()
      stopTelegram(signedOut:false)
      try await telegram.exportAccount(to:destination,password:secret,sections:sections)
    } else {
      let snapshot=try await service.exportSelectedBackup(sections)
      try Data(snapshot.utf8).write(to:destination,options:.atomic)
    }
    return true
  }

  func exportBackup(video: Bool = false) async {
    await run {
      let account = video ? try await service.selectedTelegramAccount() : nil
      if video && account == nil {
        error = "Connect the Telegram account that owns the video history."
        return
      }
      let panel = NSSavePanel()
      panel.allowedContentTypes = [.json]
      panel.nameFieldStringValue = video ? "Auralis-video-history.json" : "Auralis-preferences.json"
      guard panel.runModal() == .OK, let destination = panel.url else { return }
      let snapshot = try await service.exportBackup(videoAccount: account)
      try Data(snapshot.utf8).write(to: destination, options: .atomic)
      error = video ? "Video history exported." : "Preference backup exported."
    }
  }

  func handoverInstalledAccount() async {
    await run {
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.prompt = "Choose Flutter Data Folder"
      guard panel.runModal() == .OK, let source = panel.url else { return }
      let imported = try await telegram.handoverInstalled(from: source)
      await refreshVideoPreferences()
      error = "Flutter account recovered. " + String(imported) + " library entries added."
    }
  }

  func restorePreferences(migrate: Bool = false) async {
    await run {
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.json]
      panel.allowsMultipleSelection = false
      guard panel.runModal() == .OK, let source = panel.url else { return }
      let (imported, restoredVolume, restoredRepeat, libraryEntries) = try await service.restorePreferences(from: source, migrate: migrate)
      volume = restoredVolume
      repeatMode = restoredRepeat
      await refreshVideoPreferences()
      error = migrate ? "Flutter data imported. \(libraryEntries) library entries added." : "\(imported) preferences restored."
    }
  }

  func changeVideoHistory(importing: Bool) async {
    await run {
      guard let account = try await service.selectedTelegramAccount() else {
        error = "Connect the Telegram account that owns the video history."
        return
      }
      var file: URL?
      if importing {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        file = selected
      }
      let (recent, watched) = try await service.changeVideoHistory(account: account, file: file)
      let verb = importing ? "imported" : "removed"
      error = "\(recent) history entries and \(watched) watched markers \(verb)."
    }
  }

  func changeMusicCollections(_ action: String) async {
    await run {
      guard let account = try await service.selectedTelegramAccount() else {
        error = "Connect the Telegram account that owns the music collections."
        return
      }
      if action == "export" {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Auralis-music-collections.json"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let text = try await service.exportMusicCollections(account: account)
        try Data(text.utf8).write(to: destination, options: .atomic)
        error = "Playlists and favorites exported."
        return
      }
      var file: URL?
      if action == "import" {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let source = panel.url else { return }
        file = source
      }
      error = try await service.changeMusicCollections(account: account, file: file)
    }
  }

  func undoPreferenceRestore() async {
    await run {
      let (count, preferences) = try await service.undoPreferenceRestore()
      volume = preferences["volume"] as? Double ?? volume
      repeatMode = preferences["repeat"] as? String ?? repeatMode
      error = count == 0 ? "No restored preferences to undo." : "\(count) restored preferences reverted."
    }
  }

  func checkUpdates() async {
    await run {
      let selection = try await service.checkUpdate()
      guard let selection else {
        error = "No standalone macOS update is available."
        return
      }
      let alert = NativePrompt(palette:palette,reduced:reducedMotion)
      alert.messageText = "Auralis \(selection.version)"
      alert.informativeText = "A standalone installer is available."
      alert.addButton(withTitle: "Download")
      alert.addButton(withTitle: "Close")
      if alert.runModal() == .alertFirstButton {
        let installer = try await service.downloadUpdate(selection)
        let ready = NativePrompt(palette:palette,reduced:reducedMotion)
        ready.messageText = "Auralis update downloaded"
        ready.informativeText = "The installer passed verification and is ready to open."
        ready.addButton(withTitle: "Open Installer")
        ready.addButton(withTitle: "Show in Finder")
        if ready.runModal() == .alertFirstButton, NSWorkspace.shared.open(installer) { return }
        NSWorkspace.shared.activateFileViewerSelecting([installer])
      }
    }
  }

  private struct DismissedQueue {
    let order: PlayOrder?
    let stream: URL?
    let media: DesktopActivityMedia
    let position: Int64
    let paused: Bool
    let serial: UInt64
    let epoch: UInt64
    let expiry: Date
  }
  private var dismissedQueue: DismissedQueue?
  @Published private(set) var queueDismissed = false
  @Published private(set) var hiddenRoomPlayer: UInt64?
  var roomPlayerHidden: Bool { inRoom && hiddenRoomPlayer == activitySerial }
  func revealRoomPlayer() {
    hiddenRoomPlayer=nil
    if dismissedQueue == nil {queueDismissed=false}
  }
  private var activeMusicStream: URL? {
    guard activityMedia?.telegram==true,activityMedia?.video==false,queue==nil else{return nil}
    let url=mpvSource ?? (player.currentItem?.asset as? AVURLAsset)?.url
    guard let url,url.scheme=="http",url.host=="127.0.0.1" else{return nil}
    return url
  }
  var canDismissMusicQueue: Bool { !busy && activityMedia?.video == false &&
    (inRoom || queue?.source.video == false || activeMusicStream != nil) }

  func dismissMusicQueue(expected: UInt64) async {
    guard canDismissMusicQueue, expected == activitySerial else { return }
    if inRoom {
      guard !roomPlayerHidden else{return}
      hiddenRoomPlayer=expected;queueDismissed=true
      Task { [weak self] in
        try? await Task.sleep(for:.seconds(6))
        guard let self,self.hiddenRoomPlayer==expected,self.dismissedQueue==nil else{return}
        self.queueDismissed=false
      }
      return
    }
    await run {
      guard let media=activityMedia, !media.video else{return}
      let order=queue,stream=activeMusicStream
      guard order != nil || stream != nil else{return}
      if let stream {
        guard let account=media.account,await telegram.isCurrentStream(stream,account:account) else{return}
      }
      let snapshot=musicPlaybackSnapshot
      let epoch=telegramEpoch
      await saveBookmark(position:snapshot.position)
      guard activitySerial==expected,telegramEpoch==epoch else{return}
      queue=nil;transport=nil;status=nil;pendingMix=nil
      releaseMpv();player.replaceCurrentItem(with:nil)
      activityMedia=nil;mediaMetadata=nil;metadataMatches=[];videoTimeline=nil
      artwork=nil;palette = .initial
      fallbackPrevious=false;fallbackNext=false
      activitySerial += 1;resetLyrics()
      let serial=activitySerial
      dismissedQueue=DismissedQueue(order:order,stream:stream,media:media,position:snapshot.position,paused:!snapshot.playing,serial:serial,epoch:epoch,expiry:Date().addingTimeInterval(6))
      queueDismissed=true
      Task { [weak self] in
        try? await Task.sleep(for:.seconds(6))
        guard let self,self.dismissedQueue?.serial==serial else{return}
        self.dismissedQueue=nil;self.queueDismissed=false
        if let stream,let account=media.account {await self.telegram.stopStreamIfCurrent(stream,account:account)}
      }
    }
  }

  func undoDismissMusicQueue() async {
    if roomPlayerHidden {revealRoomPlayer();return}
    await run {
      guard let saved=dismissedQueue else{return}
      dismissedQueue=nil;queueDismissed=false
      guard activityMedia==nil,activitySerial==saved.serial,telegramEpoch==saved.epoch,Date()<saved.expiry else{return}
      let url:URL
      if let candidate=saved.order {
        url=try await service.resolve(candidate)
        try await service.commit(candidate)
      } else if let stream=saved.stream,let account=saved.media.account,
        await telegram.isCurrentStream(stream,account:account) {url=stream}
      else {error="The Telegram stream changed. Choose the song again.";return}
      guard activitySerial==saved.serial,telegramEpoch==saved.epoch else{return}
      queue=saved.order
      await startPlayback(url,position:saved.position,media:saved.media,paused:saved.paused)
    }
  }

  func stopTelegram(signedOut: Bool) {
    fallbackVideoURL = nil
    if signedOut { telegramEpoch += 1; dismissedQueue=nil;queueDismissed=false }
    if signedOut, page?.source.saved == true { page = nil }
    if activityMedia?.telegram == true && (queue == nil || signedOut) {
      queue = nil
      transport = nil
      status = nil
      releaseMpv()
      player.replaceCurrentItem(with: nil)
      activityMedia = nil
      videoTimeline = nil
      activitySerial += 1
      resetLyrics()
    }
  }

  func playTelegram(_ url: URL, media: DesktopActivityMedia?) async {
    await run {
      let epoch = telegramEpoch
      await saveBookmark()
      let position: Int64
      if let media { position = try await service.bookmarkPosition(media) }
      else { position = 0 }
      if url.isFileURL { await telegram.stopStream() }
      guard epoch == telegramEpoch else { return }
      queue = nil
      await startPlayback(url, position: position, media: media)
    }
  }

  private func play(_ candidate: PlayOrder, resume: Bool, savePrevious: Bool = true) async throws {
    let epoch = telegramEpoch
    let url = try await service.resolve(candidate)
    let media = DesktopActivityMedia(id: candidate.media.id, title: candidate.media.title,
      artist: candidate.media.artist, telegram: candidate.source.saved, video: candidate.source.video,
      account: candidate.account)
    if savePrevious { await saveBookmark() }
    if !candidate.source.saved { await service.bindLocalMedia(media.id, url: url) }
    let position = resume || candidate.source.video ? try await service.bookmarkPosition(media) : 0
    await telegram.stopStream()
    try await service.commit(candidate)
    guard !candidate.source.saved || epoch == telegramEpoch else { return }
    queue = candidate
    await startPlayback(url, position: position, media: media)
  }

  private func startPlayback(_ url: URL, position: Int64, media: DesktopActivityMedia?, paused: Bool = false,
                             nativeOnly: Bool = false) async {
    dismissedQueue=nil;queueDismissed=false
    transport = nil
    status = nil
    fallbackVideoURL = nil
    fallbackPrevious = false
    fallbackNext = false
    player.replaceCurrentItem(with: nil)
    activityMedia = media
    activitySerial += 1
    revealRoomPlayer()
    let playbackSerial = activitySerial
    let speed = media?.video == true ? ((try? await service.videoSpeed()) ?? 1) : 1
    let paused = paused || (media?.video == true && !videoAutoplay)
    guard activitySerial == playbackSerial else { return }
    sourceStartSpeed = speed
    sourceStartPaused = paused
    pendingMix = nil
    refreshPlaybackMedia(url, media: media)
    let serial = activitySerial
    mpvState = nil
    if media?.video == true {
      videoAppearance = (try? await service.videoAppearance()) ?? videoAppearance
      guard serial == activitySerial else { return }
      if videoAppearance["hdrProfile", default: "off"] != "off",
        startMpv(url, position: position, paused: paused, hdrWindow: true) { return }
    }
    if media?.video == true, AVPlayer.eligibleForHDRPlayback, url.isFileURL || url.host == "127.0.0.1" {
      let asset = AVURLAsset(url: url)
      let hdr = await supportsNativeHDR(asset)
      guard serial == activitySerial else { return }
      if hdr {
        releaseMpv()
        await startNative(url, position: position, speed: sourceStartSpeed, paused: paused, hdrAsset: asset)
        return
      }
    }
    if nativeOnly || !startMpv(url, position: position, paused: paused) {
      releaseMpv()
      await startNative(url, position: position, speed: sourceStartSpeed, paused: paused)
    }
  }

  private func refreshPlaybackMedia(_ url: URL, media: DesktopActivityMedia?) {
    videoTimeline = nil
    lastAutoSkip = nil
    artworkFile = url.isFileURL ? url : nil
    activityPaused = true
    resetLyrics()
    artwork = nil
    palette = fallbackPalette
    mediaMetadata = nil
    metadataMatches = []
    if let media {
      let revision = activitySerial
      Task { await readArtwork(media, serial: revision) }
      Task { await readMetadata(media, serial: revision) }
      if media.video {
        Task {
          let timeline = try? await service.videoTimeline(media)
          if revision == activitySerial {
            videoTimeline = timeline
            if mpvSource != nil, let options = timeline?.subtitle_style {
              _ = try? sendMpv(["action": "subtitle_style", "options": options])
            }
            if mpvState?.ready == true, let settings = timeline?.channel_settings {
              channelPreferencesSerial = revision
              applyChannelPreferences(settings)
            }
          }
        }
      }
    }
    if let media, !media.video {
      lyricsEnabled = true
      let revision = lyricRevision
      Task { [weak self] in
        guard let self, var document = try? await self.service.readLyrics(media),
              revision == self.lyricRevision else { return }
        if !document.found, self.automaticLyrics {
          let duration=self.mpvState?.duration ?? self.milliseconds(self.player.currentItem?.duration ?? .zero)
          if let text=try? await self.service.findLyrics(media,duration:duration),revision == self.lyricRevision {
            if let saved=try? await self.service.storeLyrics(media,text:text) {document=saved}
          }
        }
        guard revision == self.lyricRevision else{return}
        self.lyrics=document.found ? document:nil
        self.updateLyricText()
        if document.found,document.translation==nil,self.automaticTranslation {
          let translated=try? await self.service.translateLyrics(media,deepL:nil)
          self.deepLUsageRevision+=1
          if let translated,revision==self.lyricRevision {self.lyrics=translated;self.updateLyricText()}
        }
      }
    }
  }

  private func supportsNativeHDR(_ asset: AVURLAsset) async -> Bool {
    guard (try? await asset.load(.isPlayable)) == true,
          let tracks = try? await asset.loadTracks(withMediaType: .video) else { return false }
    for track in tracks {
      guard let formats = try? await track.load(.formatDescriptions) else { continue }
      for format in formats {
        let transfer = CMFormatDescriptionGetExtension(format,
          extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        if transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) ||
           transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) {
          return true
        }
      }
    }
    return false
  }

  private var sourceStartSpeed = 1.0
  private var sourceStartPaused = false

  private func startMpv(_ url: URL, position: Int64, paused: Bool = false, hdrWindow: Bool = false) -> Bool {
    let audioOnly = activityMedia?.video == false && (activityMedia?.telegram == true || autoMix && queue != nil)
    guard let core = mpvCore, let view = mpvView, audioOnly || hdrWindow || view.prepare(core) else { return false }
    do {
      try sendMpv(["action": "load", "source": url.isFileURL ? url.path : url.absoluteString,
                   "position_ms": position, "volume": volume, "paused": paused,
                   "speed": activityMedia?.video == true ? sourceStartSpeed as Any : NSNull(), "audio_only": audioOnly,
                   "pitch_correction": activityMedia?.video == true ? videoPitchCorrection : true,
                   "hdr_window": hdrWindow])
      if let options = videoTimeline?.subtitle_style {
        _ = try? sendMpv(["action": "subtitle_style", "options": options])
      }
      usingHDRWindow = hdrWindow
      mpvResume = position
      mpvSource = url
      fallbackVideoURL = nil
      view.setRendering(!audioOnly && !hdrWindow)
      return true
    } catch {
      if !hdrWindow { releaseMpv() }
      return false
    }
  }

  private func startNative(_ url: URL, position: Int64, speed: Double = 1, paused: Bool = false,
                           hdrAsset: AVURLAsset? = nil) async {
    if activityMedia?.video == true, activityMedia?.telegram == true, url.host == "127.0.0.1" {
      fallbackVideoURL = url
      let serial = activitySerial
      Task {
        let state = try? await telegram.fallbackVideo(url)
        if activitySerial == serial, fallbackVideoURL == url {
          fallbackPrevious = state?["previous"] as? Bool ?? false
          fallbackNext = state?["next"] as? Bool ?? false
        }
      }
    }
    let item = hdrAsset.map { AVPlayerItem(asset: $0) } ?? AVPlayerItem(url: url)
    if activityMedia?.video == true { item.audioTimePitchAlgorithm = videoPitchCorrection ? .spectral : .varispeed }
    player.replaceCurrentItem(with: item)
    if position > 0 {
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        player.seek(to: CMTime(value: position, timescale: 1000)) { _ in done.resume() }
      }
    }
    guard player.currentItem === item else { return }
    if !paused { player.playImmediately(atRate: Float(speed)) }
    transport = NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
      .sink { [weak self] _ in Task { @MainActor in await self?.advance(1, ended: true) } }
    status = item.publisher(for: \.status).sink { [weak self, weak item] value in
      guard value == .failed else { return }
      Task { @MainActor in
        guard let self, let item, self.player.currentItem === item else { return }
        if hdrAsset != nil, self.startMpv(url,
           position: max(position, self.milliseconds(item.currentTime())), paused: paused) {
          self.player.replaceCurrentItem(with: nil)
          self.status = nil
          self.transport = nil
        } else {
          self.error = "macOS could not decode this file."
        }
      }
    }
  }

  private func pollMpv() async {
    guard let url = mpvSource else { return }
    let serial = activitySerial
    let previous = mpvState
    guard let raw = try? sendMpv(["action": "poll"]) else { return }
    let next = MpvState(raw)
    mpvState = next
    if next.ready, nativeKeysSerial != serial, let timeline = videoTimeline {
      nativeKeysSerial = serial
      _ = try? sendMpv(["action": "video_keys", "enabled": gestureEnabled("keyboard"),
        "hold": gestureEnabled("spaceHold"), "delay_ms": min(800, max(250, timeline.gestureOptions?.spaceHoldMs ?? 400)),
        "rate": min(3, max(1.25, timeline.gestureOptions?.boostRate ?? 2))])
      applyVideoTools()
      applyVideoAppearance()
    }
    for key in raw["shortcuts"] as? [String] ?? [] {
      guard serial == activitySerial else { return }
      switch key {
      case "left": seekPlayback(by: -1)
      case "right": seekPlayback(by: 1)
      case "up", "down":
        volume = min(100, max(0, volume + (key == "up" ? 5 : -5)))
        await saveVolume()
      case "previous": await advance(-1)
      case "next": await advance(1)
      default: break
      }
    }
    guard serial == activitySerial else { return }
    if next.ready, channelPreferencesSerial != serial, let settings = videoTimeline?.channel_settings {
      channelPreferencesSerial = serial
      applyChannelPreferences(settings)
    }
    if let transition = raw["stream_transition"] as? [String: Any], let current = activityMedia,
       current.telegram, let account = transition["account"] as? String, account == current.account,
       let id = transition["id"] as? String, let path = transition["url"] as? String,
       let newURL = URL(string: path) {
      if transition["manual"] as? Bool != true { await saveBookmark(position: 0) }
      guard serial == activitySerial, mpvSource == url else { return }
      let media = DesktopActivityMedia(id: id, title: transition["title"] as? String ?? "",
        artist: transition["artist"] as? String ?? "", telegram: true, video: current.video, account: account)
      activityMedia = media
      activitySerial += 1
      mpvSource = newURL
      mpvResume = next.position
      refreshPlaybackMedia(newURL, media: media)
      return
    }
    if let key = next.mixed {
      await adoptMix(key, serial: serial, position: next.position)
      return
    }
    if next.outcome == "failed" {
      let wasHDR = usingHDRWindow
      let ready = previous?.ready == true
      let position = ready ? previous?.position ?? mpvResume : mpvResume
      let paused = ready ? previous?.paused ?? sourceStartPaused : sourceStartPaused
      let speed = ready ? previous?.speed ?? sourceStartSpeed : sourceStartSpeed
      releaseMpv()
      sourceStartSpeed = speed
      sourceStartPaused = paused
      if wasHDR && startMpv(url, position: position, paused: paused) { return }
      await startNative(url, position: position, speed: speed, paused: paused)
    } else if next.outcome == "ended" || next.outcome == "stopped" {
      if next.outcome == "ended" { await advance(1, ended: true) }
      else if let previous, previous.ready { await saveBookmark(position: previous.position) }
      if serial == activitySerial { releaseMpv() }
    } else if next.ready, next.hdrInput, !next.hdrWindow, activityMedia?.video == true,
              AVPlayer.eligibleForHDRPlayback, hdrAttempt != serial {
      hdrAttempt = serial
      let before = sourceStartSpeed
      sourceStartSpeed = next.speed
      if !startMpv(url, position: next.position, paused: next.paused, hdrWindow: true) {
        sourceStartSpeed = before
      }
    } else if autoMix, next.mixSupported, next.playing, next.speed == 1 {
      await prepareMix(next, serial: serial)
    }
  }

  private func sameQueue(_ expected: PlayOrder) -> Bool {
    guard let queue else { return false }
    return queue.ticket.queue == expected.ticket.queue && queue.ticket.selected == expected.ticket.selected
      && queue.account == expected.account && queue.ticket.shuffled == expected.ticket.shuffled
  }

  private func prepareMix(_ playback: MpvState, serial: UInt64) async {
    guard mixAttempt != serial, repeatMode != "one", let current = queue, !current.source.video,
          current.ticket.count > 1, let core = mpvCore,
          (try? core.query(["op": "auto_mix_window", "duration_ms": playback.duration,
            "position_ms": playback.position])["prepare"] as? Bool) == true else { return }
    mixAttempt = serial
    let mode = repeatMode
    do {
      guard let index = try await service.queueDestination(current.ticket, step: 1, repeatMode: mode, automatic: true),
            index != current.ticket.selected else { return }
      var next = current
      next.ticket.selected = index
      next.media = try await service.queueMedia(next)
      guard next.media.id != current.media.id else { return }
      let url = try await service.resolve(next)
      guard url.isFileURL, serial == activitySerial, repeatMode == mode, sameQueue(current) else { return }
      let key = UUID().uuidString
      _ = try sendMpv(["action": "prepare_mix", "source": url.path, "key": key])
      pendingMix = PendingMix(key: key, previous: current, next: next, url: url)
    } catch { }
  }

  private func adoptMix(_ key: String, serial: UInt64, position: Int64) async {
    let prepared = pendingMix
    pendingMix = nil
    guard let prepared, key == prepared.key, serial == activitySerial, sameQueue(prepared.previous) else {
      if serial == activitySerial { releaseMpv() }
      return
    }
    do {
      await saveBookmark(position: 0)
      try await service.commit(prepared.next)
      guard serial == activitySerial, sameQueue(prepared.previous) else { return }
      let next = prepared.next
      if !next.source.saved { await service.bindLocalMedia(next.media.id, url: prepared.url) }
      guard serial == activitySerial, sameQueue(prepared.previous) else { return }
      let media = DesktopActivityMedia(id: next.media.id, title: next.media.title, artist: next.media.artist,
        telegram: next.source.saved, video: false, account: next.account)
      queue = next
      activityMedia = media
      activitySerial += 1
      mpvSource = prepared.url
      mpvResume = position
      refreshPlaybackMedia(prepared.url, media: media)
    } catch {
      if serial == activitySerial { releaseMpv() }
    }
  }

  func releaseMpv() {
    if mpvSource != nil { _ = try? sendMpv(["action": "stop"]) }
    usingHDRWindow = false
    nativeKeysSerial = nil
    mpvSource = nil
    mpvState = nil
    mpvView?.release()
  }

  func mpvAction(_ request: [String: Any]) {
    do { try sendMpv(request) }
    catch { error = "The playback command could not be completed." }
  }

  private func sendMpv(_ request: [String: Any]) throws -> [String: Any] {
    guard let core = mpvCore, let generation = try core.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "application_unavailable")
    }
    return try core.command(generation: generation, ["op": "desktop_mpv", "request": request])
  }

  func changeLyrics(importing: Bool) async {
    await run {
      guard let media = activityMedia, !media.video else { return }
      let serial = activitySerial
      var file: URL?
      if importing {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["lrc", "qrc", "txt"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        file = selected
      }
      guard serial == activitySerial else { return }
      lyricRevision += 1
      let revision = lyricRevision
      let document = try await service.changeLyrics(media, file: file)
      guard revision == lyricRevision else { return }
      lyrics = document.found ? document : nil
      updateLyricText()
    }
  }

  func findLyrics() async {
    await run {
      guard let media = activityMedia, !media.video else { return }
      let serial = activitySerial
      let duration = mpvState?.duration ?? milliseconds(player.currentItem?.duration ?? .zero)
      guard let text = try await service.findLyrics(media, duration: duration) else {
        error = "Lyrics were unavailable for this track."
        return
      }
      guard serial == activitySerial else { return }
      lyricRevision += 1
      let revision = lyricRevision
      let document = try await service.storeLyrics(media, text: text)
      guard revision == lyricRevision else { return }
      lyrics = document
      updateLyricText()
    }
  }

  func publishProviderCredential(provider: String) async {
    let prompt = NativePrompt(palette:palette,reduced:reducedMotion)
    prompt.messageText = provider == "deep_l" ? "Sync DeepL API key" : "Sync TMDB read token"
    let token = NSSecureTextField(frame: NSRect(x: 0, y: 32, width: 280, height: 24))
    let password = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    token.placeholderString = "API key or read token"
    password.placeholderString = "Existing sync passphrase"
    let fields = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 56))
    fields.addSubview(token)
    fields.addSubview(password)
    prompt.accessoryView = fields
    prompt.addButton(withTitle: "Encrypt and Queue")
    prompt.addButton(withTitle: "Cancel")
    guard prompt.runModal() == .alertFirstButtonReturn else { return }
    let secret = token.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let passphrase = password.stringValue
    token.stringValue = ""
    password.stringValue = ""
    await run {
      try await service.publishProviderCredential(provider: provider, secret: secret, passphrase: passphrase)
      error = "Provider credential queued for Online Sync."
    }
  }

  func deepLKeys(refresh:Bool=false) async throws -> [NativeDeepLUsage] {
    try await service.deepLKeys(refresh:refresh)
  }
  func addDeepLKey(label:String,secret:String) async throws -> [NativeDeepLUsage] {
    try await service.addDeepLKey(label:label,secret:secret)
  }
  func importSyncedDeepLKey(passphrase:String,label:String) async throws -> [NativeDeepLUsage] {
    let secret=try await service.syncedDeepL(passphrase)
    return try await service.addDeepLKey(label:label,secret:secret)
  }
  func selectDeepLKey(_ id:String) async throws -> [NativeDeepLUsage] {
    try await service.changeDeepLKey(id:id,remove:false)
  }
  func removeDeepLKey(_ id:String) async throws -> [NativeDeepLUsage] {
    try await service.changeDeepLKey(id:id,remove:true)
  }

  func promptDeepL() async {
    if (try? await service.deepLKeys(refresh:false))?.contains(where:{$0.selected}) == true {
      await run {
        guard let media=activityMedia,!media.video,lyrics != nil else{error="Save lyrics for this track first.";return}
        let revision=lyricRevision
        defer {deepLUsageRevision+=1}
        let result=try await service.translateWithSelectedDeepL(media)
        guard revision==lyricRevision else{return}
        if let result {lyrics=result;updateLyricText()}
        else {error="No aligned DeepL translation was available."}
      }
      return
    }
    let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    input.placeholderString = "DeepL API Free key"
    let alert = NativePrompt(palette:palette,reduced:reducedMotion)
    alert.messageText = "Translate with DeepL"
    alert.accessoryView = input
    alert.addButton(withTitle: "Translate")
    alert.addButton(withTitle: "Use Synced Key…")
    alert.addButton(withTitle: "Cancel")
    let choice = alert.runModal()
    let secret: String
    if choice == .alertSecondButtonReturn {
      let passphrase = NativePrompt(palette:palette,reduced:reducedMotion)
      passphrase.messageText = "Unlock synced DeepL key"
      input.stringValue = ""
      input.placeholderString = "Sync passphrase"
      passphrase.accessoryView = input
      passphrase.addButton(withTitle: "Translate")
      passphrase.addButton(withTitle: "Cancel")
      guard passphrase.runModal() == .alertFirstButtonReturn else { return }
      let password = input.stringValue
      input.stringValue = ""
      do { secret = try await service.syncedDeepL(password) }
      catch {
        self.error = "Could not unlock the synced DeepL key. Check the passphrase and run Online Sync."
        return
      }
    } else if choice == .alertFirstButtonReturn {
      secret = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      input.stringValue = ""
    } else { return }
    guard (8...256).contains(secret.utf8.count),
          secret.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
            (48...57).contains($0) || [45, 95, 58].contains($0) }) else {
      error = "Enter a valid DeepL API Free key."
      return
    }
    await translateLyrics(deepL: secret)
  }

  func translateLyrics(deepL: String? = nil) async {
    await run {
      guard let media = activityMedia, !media.video, lyrics != nil else {
        error = "Save lyrics for this track first."
        return
      }
      let revision = lyricRevision
      defer {deepLUsageRevision+=1}
      let result = try await service.translateLyrics(media, deepL: deepL)
      guard revision == lyricRevision else { return }
      if let result {
        lyrics = result
        updateLyricText()
      } else {
        error = "No aligned translation was available."
      }
    }
  }

  private func resetLyrics() {
    lyricRevision += 1
    lyrics = nil
    lyricsEnabled = false
    lyricText = AttributedString()
  }

  private func updateLyricText() {
    let position = mpvSource != nil ? mpvState?.position ?? 0 : milliseconds(player.currentTime())
    let index = lyrics?.currentIndex(at: position)
    let line = index.flatMap { lyrics?.lines?[$0] }
    let translated = lyrics?.translation ?? []
    var rendered = AttributedString()
    if let segments = line?.segments, !segments.isEmpty {
      for segment in segments {
        var text = AttributedString(segment.text)
        if let start = segment.start_ms {
          if start > position { text.foregroundColor = .secondary }
          else if segment.end_ms.map({ position < $0 }) ?? true {
            text.foregroundColor = .accentColor
          }
        }
        rendered.append(text)
      }
    } else {
      rendered = AttributedString(line?.text ?? lyrics?.plain ?? "")
    }
    if let index, index < translated.count, !translated[index].isEmpty {
      rendered.append(AttributedString("\n" + translated[index]))
    } else if lyrics?.plain != nil {
      let plainTranslation = translated.filter { !$0.isEmpty }.joined(separator: "\n")
      if !plainTranslation.isEmpty { rendered.append(AttributedString("\n\n" + plainTranslation)) }
    }
    if lyricText != rendered { lyricText = rendered }
  }

  private func applyChannelPreferences(_ settings: ChannelPreferences) {
    guard let encoded = try? JSONEncoder().encode(settings),
          let options = try? JSONSerialization.jsonObject(with: encoded) else { return }
    _ = try? sendMpv(["action": "channel_preferences", "options": options])
  }

  func rememberChannelTrack(subtitles: Bool, track: MpvTrack?) {
    guard let media = activityMedia, media.video, media.telegram else { return }
    Task {
      try? await service.rememberChannelTrack(media, key: subtitles ? "subtitles" : "audio",
        choice: ChannelPreferences.Track(id: track.map { String($0.id) } ?? "no",
          title: track?.title, language: track?.language))
    }
  }

  func mediaTracks(subtitles: Bool, secondary: Bool = false) -> [MpvTrack] {
    guard mpvState?.ready == true,
          let result = try? sendMpv(["action": secondary ? "secondary_subtitle_tracks" : subtitles ? "subtitle_tracks" : "audio_tracks"]),
          let tracks = result["tracks"] as? [[String: Any]] else { return [] }
    return tracks.compactMap { track in
      guard let id = track["id"] as? Int64 else { return nil }
      return MpvTrack(id: id, title: track["title"] as? String, language: track["language"] as? String,
                         selected: track["selected"] as? Bool ?? false)
    }
  }

  var canPinSeason: Bool { activityMedia?.video == true && activityMedia?.account != nil }

  func pinnedSeason() async -> Int? {
    guard let media = activityMedia, canPinSeason else { return nil }
    return try? await service.pinnedSeason(media)
  }

  func pinSeason(_ number: Int?) async {
    guard let media = activityMedia, canPinSeason else { return }
    do { try await service.pinSeason(media, number: number) }
    catch { error = "The season override could not be saved." }
  }

  func adjustSubtitle(secondary: Bool, property: String, value: Double, relative: Bool) {
    let key = (secondary ? "secondary-sub-" : "sub-") + property
    let serial = activitySerial
    Task {
      do {
        let options = try await service.adjustSubtitle(key: key, value: value, relative: relative)
        if serial == activitySerial { _ = try sendMpv(["action": "subtitle_style", "options": options]) }
      } catch { self.error = "Subtitle settings could not be updated." }
    }
  }

  func addSubtitle() {
    let serial = activitySerial
    let picker = NSOpenPanel()
    picker.allowedContentTypes = ["srt", "ass", "ssa", "vtt", "sub", "sup"].compactMap { UTType(filenameExtension: $0) }
    guard picker.runModal() == .OK, let path = picker.url?.path, serial == activitySerial else { return }
    mpvAction(["action": "add_subtitle", "path": path])
  }

  func saveBookmark(position: Int64? = nil) async {
    guard let media = activityMedia else { return }
    if mpvSource != nil, position == nil, mpvState?.ready != true { return }
    let time = position ?? mpvState?.position ?? milliseconds(player.currentTime())
    let duration = mpvState?.duration ?? milliseconds(player.currentItem?.duration ?? .zero)
    do { try await service.saveBookmark(media, position: time, duration: duration) }
    catch { self.error = "Playback position could not be saved." }
  }

  @Published private(set) var room: [String: Any] = [:]
  @Published private(set) var roomBusy = false
  private var roomTrack: String?
  private var roomEnded: String?
  private var requestedRoomTrack: String?
  private var roomStreamToken: String?

  var inRoom: Bool { room["active"] as? Bool == true }
  var recoveringRoom: Bool { room["recovering"] as? Bool == true }
  var shouldPollRoom: Bool { inRoom || recoveringRoom }

  func updateRoom(_ action: [String: Any]) async {
    guard !roomBusy else { return }
    roomBusy = true
    defer { roomBusy = false }
    do {
      room = try await service.room(action)
      if !inRoom {
        revealRoomPlayer()
        if roomTrack != nil || roomStreamToken != nil {
          stopTelegram(signedOut: false)
          await telegram.stopStream()
        }
        roomTrack = nil
        requestedRoomTrack = nil
        roomStreamToken = nil
        return
      }
      if let playback = room["playback"] as? [String: Any], playback["connected"] as? Bool == false {
        if roomTrack != nil, queue == nil {
          if mpvSource != nil, mpvState?.ready == true { mpvAction(["action": "pause", "paused": true]) }
          else { player.pause() }
        }
        return
      }
      guard let track = room["track"] as? [String: Any], let id = track["id"] as? String,
            let source = track["telegram"] as? [String: Any],
            let chat = source["chat"] as? Int64, let message = source["message"] as? Int64,
            let playback = room["playback"] as? [String: Any], let position = playback["position_ms"] as? Int64,
            let snapshot = playback["snapshot"] as? [String: Any], let playing = snapshot["playing"] as? Bool else { return }
      let mediaID = "\(chat):\(message)"
      if roomTrack != id || activityMedia?.id != mediaID {
        if requestedRoomTrack != id || roomStreamToken == nil {
          let token = UUID().uuidString.replacingOccurrences(of: "-", with: "") +
            UUID().uuidString.replacingOccurrences(of: "-", with: "")
          try await service.roomStream(id: id, token: token)
          roomStreamToken = token
          requestedRoomTrack = id
        }
        let state = try await telegram.call(["action": "poll"])
        guard let token = roomStreamToken, let address = state["stream_url"] as? String,
              address.hasSuffix("/\(token)/media"), let url = URL(string: address) else {
          if state["busy"] as? Bool == false { roomStreamToken = nil }
          return
        }
        await saveBookmark()
        queue = nil
        let media = DesktopActivityMedia(id: mediaID, title: track["title"] as? String ?? "",
          artist: track["artist"] as? String ?? "", telegram: true, video: false, account: state["account"] as? String)
        await startPlayback(url, position: position, media: media, paused: !playing)
        roomTrack = id
        roomStreamToken = nil
      } else {
        let localPosition = mpvState?.position ?? milliseconds(player.currentTime())
        let ready = mpvState.map { $0.ready && !$0.buffering } ?? (player.currentItem?.status == .readyToPlay)
        let correction = try await service.roomPlayback(id: id, position: localPosition, ready: ready,
                                                         ended: mpvState?.outcome == "ended")
        guard correction["active"] as? Bool == true, roomTrack == id,
              let target = correction["position_ms"] as? Int64,
              let playing = correction["playing"] as? Bool else { return }
        let seek = correction["seek"] as? Bool == true
        if let mpvState, mpvState.ready {
          if seek { mpvAction(["action": "seek", "position_ms": target]) }
          if mpvState.paused == playing { mpvAction(["action": "pause", "paused": !playing]) }
        } else if mpvSource == nil, ready {
          if seek { player.seek(to: CMTime(value: target, timescale: 1000)) }
          if playing { if player.rate == 0 { player.play() } }
          else { player.pause() }
        }
        if correction["notify_ended"] as? Bool == true, roomEnded != id {
          _ = try await service.room(["action": "control", "control": "ended"])
          roomEnded = id
        }
      }
    } catch {
      if action["action"] as? String != "poll" { self.error = "The room command could not be completed." }
      if let state = try? await service.roomStatus(), state["active"] as? Bool != true { room = state }
    }
  }

  struct VideoMark: Decodable, Sendable {
    let at: Int64
    let from: Int64?
    let label: String
  }

  struct ChannelPreferences: Codable, Sendable {
    struct Track: Codable, Sendable {
      let id: String
      let title: String?
      let language: String?
    }
    let audio: Track?
    let subtitles: Track?
    let volume: Double?
    let brightness: Double?
    let pictureBrightness: Double?
  }

  struct VideoGestureOptions: Decodable, Sendable {
    let disabled: [String]?
    let boostRate: Double?
    let spaceHoldMs: Int?
    let zoomSensitivity: Double?
  }

  struct VideoTimeline: Decodable, Sendable {
    let gestureOptions: VideoGestureOptions?
    let transparentControls: Bool?
    let animation: String?
    let snapshotSubtitles: Bool?
    let controlLayouts: [String: [String]]?
    let bookmarks: [VideoMark]
    let segments: [VideoMark]
    let subtitle_style: [String: String]
    let channel_settings: ChannelPreferences?
    let watched: Bool
  }

  @Published private(set) var videoTimeline: VideoTimeline?
  @Published var videoControlsLocked=false

  func changeWatched(_ watched: Bool) async {
    guard let media = activityMedia, media.video else { return }
    let serial = activitySerial
    do {
      try await service.changeWatched(media, watched: watched)
      let result = try await service.videoTimeline(media)
      if serial == activitySerial { videoTimeline = result }
    } catch { error = "Watch status could not be saved." }
  }

  private var playbackPosition: Int64 {
    mpvSource != nil ? mpvState?.position ?? 0 : milliseconds(player.currentTime())
  }

  var currentSkipSegment: VideoMark? {
    let position = playbackPosition
    return videoTimeline?.segments.first { mark in
      guard let start = mark.from else { return false }
      return start <= position && position < mark.at
    }
  }

  private func applyVideoAutoSkip() {
    guard videoAutoSkip,
          (mpvSource != nil ? mpvState?.playing == true : player.timeControlStatus == .playing) else { return }
    let end = currentSkipSegment?.at
    if let end, end != lastAutoSkip { seekPlayback(to: end) }
    lastAutoSkip = end
  }

  var playingVideo: Bool { activityMedia?.video == true }
  var playbackIdentity: UInt64 { activitySerial }

  func gestureEnabled(_ name: String) -> Bool {
    !videoControlsLocked && videoTimeline?.gestureOptions?.disabled?.contains(name) != true
  }

  func toggleVideoPlayback() {
    if mpvSource != nil {
      if let state = mpvState, state.ready { mpvAction(["action": "pause", "paused": !state.paused]) }
    } else if player.rate > 0 {
      player.pause()
    } else {
      player.play()
    }
  }

  var playingVideoRate: Double? {
    if mpvSource != nil { return mpvState.flatMap { $0.playing ? $0.speed : nil } }
    return player.rate > 0 ? Double(player.rate) : nil
  }

  func setTemporaryVideoRate(_ rate: Double) {
    if mpvSource != nil { mpvAction(["action": "speed", "speed": rate]) }
    else if player.rate > 0 { player.rate = Float(rate) }
  }

  func toggleVideoFullscreen(in window: NSWindow?) {
    if usingHDRWindow {
      // The libmpv video window owns its fullscreen state.
      mpvAction(["action": "cycle_fullscreen"])
    } else {
      window?.toggleFullScreen(nil)
    }
  }

  func saveVideoFrame() {
    guard playingVideo, mpvState?.ready == true else { return }
    let serial = activitySerial
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "auralis-frame.png"
    panel.allowedContentTypes = [.png]
    guard panel.runModal() == .OK, let url = panel.url, serial == activitySerial else { return }
    mpvAction(["action": "save_frame", "path": url.path, "subtitles": videoTimeline?.snapshotSubtitles == true])
  }

  func seekPlayback(by step: Int) {
    seekPlayback(to: playbackPosition + Int64(step * videoSeekSeconds) * 1_000)
  }

  func seekPlayback(to position: Int64) {
    if mpvSource != nil, let state = mpvState, state.ready {
      let target = max(0, min(state.duration, position))
      mpvAction(["action": "seek", "position_ms": target])
    } else if let item = player.currentItem, item.status == .readyToPlay {
      let target = max(0, min(milliseconds(item.duration), position))
      player.seek(to: CMTime(value: target, timescale: 1_000))
    }
  }

  func seekRoom(by amount: Int64) async {
    guard let playback = room["playback"] as? [String: Any], let position = playback["position_ms"] as? Int64 else { return }
    let duration = (playback["snapshot"] as? [String: Any])?["duration_ms"] as? Int64 ?? 0
    await updateRoom(["action": "control", "control": "seek",
                      "position_ms": min(duration > 0 ? duration : 86_400_000, max(0, position + amount))])
  }

  func joinRoomChannel() async {
    guard let track = room["track"] as? [String: Any], let id = track["id"] as? String else { return }
    await run { try await service.changeRoomChannel(id: id) }
  }

  func cleanupRoomChannel() async {
    guard !shouldPollRoom else { return }
    try? await service.changeRoomChannel(id: nil)
  }

  func configureRoomBot() async {
    let prompt = NativePrompt(palette:palette,reduced:reducedMotion)
    prompt.messageText = "Room delivery bot"
    prompt.informativeText = "Add the bot to the source channel before queuing a song."
    let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    input.placeholderString = "Bot token"
    prompt.accessoryView = input
    prompt.addButton(withTitle: "Connect Bot")
    prompt.addButton(withTitle: "Cancel")
    guard prompt.runModal() == .alertFirstButtonReturn else { return }
    let token = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    input.stringValue = ""
    guard (1...150).contains(token.utf8.count) else { return }
    await updateRoom(["action": "configure_bot", "token": token])
  }

  func requestRoomBot() async {
    do {
      let proof = try NativeWorker.nonce()
      await updateRoom(["action": "request_bot", "proof": proof])
    } catch {
      self.error = "The bot delivery request could not be sent."
    }
  }

  var canQueueRoomSong: Bool { activityMedia?.telegram == true && activityMedia?.video == false }

  func queueRoomSong(username: String) async {
    guard let media = activityMedia, canQueueRoomSong else { return }
    let duration = mpvState?.duration ?? milliseconds(player.currentItem?.duration ?? .zero)
    var command: [String: Any] = ["action": "queue", "id": media.id, "title": media.title,
                                  "artist": media.artist, "duration_ms": duration, "play": false]
    let handle = username.trimmingCharacters(in: .whitespacesAndNewlines)
    if !handle.isEmpty {
      command[handle.hasPrefix("https://") ? "invite" : "username"] = handle
    }
    await updateRoom(command)
  }

  @Published private(set) var syncUser: String?
  @Published private(set) var syncBusy = false

  func sync(origin: String? = nil, username: String = "", password: String = "", logout: Bool = false) async {
    guard !syncBusy else { return }
    syncBusy = true
    defer { syncBusy = false }
    do {
      let login = origin.map { ["origin": $0, "username": username, "password": password, "platform": "macos"] }
      try await service.sync(login: login, logout: logout)
      let result = try await service.syncPreferences()
      volume = result.0
      repeatMode = result.1
      await refreshVideoPreferences()
    } catch {
      self.error = "Online sync could not finish. Check the Worker address or connection and try again."
    }
    syncUser = try? await service.syncUsername()
  }

  @Published private(set) var lyricPreferences: [String:String] = [:]
  @Published private(set) var automaticLyrics = true
  @Published private(set) var automaticTranslation = true
  @Published private(set) var libraryScrollDirection = "vertical"

  func setSetupPreference(_ key:String,_ value:Any) async {
    do {
      try await service.setSetupPreference(key,value)
      await refreshVideoPreferences()
    } catch {error="Preferences could not be saved."}
  }
  func setupTelegramReady() async -> Bool { await telegram.readyForSetup() }
  func cacheEntries(video:Bool) async throws -> [NativeCacheEntry] {
    let active=activityMedia
    let roomActive=inRoom
    let records=try await service.mediaCacheEntries(video:video,active:active,roomActive:roomActive)
    let files=try await telegram.cacheEntries(video:video,protected:active?.telegram == true || roomActive)
    return (records+files).sorted{$0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending}
  }
  func removeCache(_ entries:[NativeCacheEntry]) async throws -> Int {
    guard !busy,!inRoom else {throw AuralisError(code:"cache_in_use")}
    let active=activityMedia
    let records=entries.filter{$0.record != nil}
    let files=entries.filter{$0.record == nil}
    guard !records.contains(where:{ entry in
      guard let active,let record=entry.record else{return false}
      return record.id==active.id && record.video==active.video && entry.account==(active.account ?? "")
    }),files.isEmpty || active?.telegram != true else {throw AuralisError(code:"cache_in_use")}
    busy=true
    defer {busy=false}
    var count=0
    if !records.isEmpty {count += try await service.evictMediaCache(records)}
    if !files.isEmpty && !inRoom && activityMedia?.telegram != true {
      count += (try? await telegram.removeCache(files)) ?? 0
    }
    return count
  }

  func setLyricPreference(_ key:String,_ value:String) async {
    do {
      try await service.setLyricPreference(key,value)
      lyricPreferences=try await service.lyricPreferences()
    } catch { error="Lyrics preferences could not be saved." }
  }

  @Published private(set) var savedMusicOrder = "title"
  @Published private(set) var savedVideoOrder = "title"

  var savedOrder: String { source.video ? savedVideoOrder : savedMusicOrder }

  func setSavedOrder(_ order: String, video: Bool? = nil) async {
    let source = self.source
    guard video != nil || source.saved else { return }
    do {
      try await service.setSavedOrder(order, video: video ?? source.video)
      await refreshVideoPreferences()
      if source == self.source && source.saved && source.video == (video ?? source.video) { await browse(offset: 0, refresh: false) }
    } catch { error = "Saved library order could not be changed." }
  }

  private func refreshVideoPreferences() async {
    lyricPreferences=(try? await service.lyricPreferences()) ?? lyricPreferences
    if let prefs=try? await service.setupPreferences() {
      automaticLyrics=prefs.0; automaticTranslation=prefs.1; libraryScrollDirection=prefs.2
    }
    if let chrome = try? await service.chromePreferences() {
      navigationStyle = chrome.0; navigationRadius = chrome.1; reducedMotion = chrome.2
    }
    videoAppearance = (try? await service.videoAppearance()) ?? videoAppearance
    guard let preferences = try? await service.videoPreferences() else { return }
    savedMusicOrder = preferences.musicOrder
    savedVideoOrder = preferences.videoOrder
    autoMix = preferences.autoMix
    videoAutoplay = preferences.autoplay
    videoSeekSeconds = preferences.seek
    defaultVideoSpeed = preferences.speed
    startInVideo = preferences.startInVideo
    videoAutoAdvance = preferences.advance
    videoAutoSkip = preferences.skip
    videoPitchCorrection = preferences.pitch
  }

  func setChrome(style: String? = nil, radius: Double? = nil, reduced: Bool? = nil) async {
    do {
      try await service.setChrome(style: style, radius: radius, reduced: reduced)
      let chrome = try await service.chromePreferences()
      navigationStyle = chrome.0; navigationRadius = chrome.1; reducedMotion = chrome.2
    } catch { error = "Appearance preferences could not be saved." }
  }

  func loadControlLayout() async throws -> NativeVideoControlLayout {
    try await service.controlLayout()
  }
  func saveControlLayout(key:String,slot:String?=nil,value:Any) async throws -> NativeVideoControlLayout {
    let layout=try await service.saveControlLayout(key:key,slot:slot,value:value)
    if let media=activityMedia,media.video {
      let serial=activitySerial
      let timeline=try await service.videoTimeline(media)
      if serial==activitySerial {videoTimeline=timeline}
    }
    return layout
  }
  func loadGestureOptions() async -> [String:Any] {
    (try? await service.gestureOptions()) ?? [:]
  }
  func saveGestureOptions(_ options:[String:Any]) async {
    do {
      try await service.saveGestureOptions(options)
      if let media=activityMedia,media.video {videoTimeline=try await service.videoTimeline(media)}
      nativeKeysSerial=nil
    } catch {error="Gesture preferences could not be saved."}
  }
  func setVideoAppearance(_ key: String, _ value: String) async {
    do {
      try await service.setVideoAppearance(key, value)
      videoAppearance = try await service.videoAppearance()
      applyVideoAppearance()
    } catch { error = "The video display setting could not be saved." }
  }

  private func applyVideoAppearance() {
    guard mpvSource != nil, mpvState?.ready == true else { return }
    let frame = mpvView?.bounds.size ?? .zero
    let aspect = usingHDRWindow ? 0 : Double(frame.width / max(1, frame.height))
    _ = try? sendMpv(["action": "video_ambient", "mode": videoAppearance["ambientMode", default: "off"], "aspect": aspect])
    if let assets = Bundle.main.resourceURL?.appendingPathComponent("hdr-toys") {
      _ = try? sendMpv(["action": "video_hdr", "profile": videoAppearance["hdrProfile", default: "off"], "assets": assets.path])
    }
  }

  func editVideoTools() {
    let menu=NativePrompt(palette:palette,reduced:reducedMotion)
    menu.messageText="Advanced configuration"
    menu.informativeText="Changes load when you reopen the player."
    let options=NSPopUpButton(frame:NSRect(x:0,y:0,width:396,height:34))
    options.addItems(withTitles:["Playback configuration","Keyboard bindings","Custom button 1","Custom button 2","Custom button 3"])
    menu.accessoryView=options;menu.addButton(withTitle:"Open");menu.addButton(withTitle:"Cancel")
    guard menu.runModal() == .alertFirstButtonReturn else{return}
    let index=options.indexOfSelectedItem
    if index==0 || index==1 {editVideoConfiguration(input:index==1)}
    else if (2...4).contains(index) {editVideoCommand(slot:["customOne","customTwo","customThree"][index-2])}
  }

  func editVideoConfiguration(input:Bool) {
    do {
      guard let core=mpvCore else {throw AuralisError(code:"application_unavailable")}
      guard var settings=try core.query(["op":"video_tools"])["settings"] as? [String:Any] else{return}
      let key=input ? "inputConfig":"mpvConfig"
      let filename=input ? "input.conf":"mpv.conf"
      let text=NSTextView(frame:NSRect(x:0,y:0,width:396,height:180))
      text.string=settings[key] as? String ?? ""
      text.font = .monospacedSystemFont(ofSize:13,weight:.regular)
      text.isAutomaticQuoteSubstitutionEnabled=false;text.isAutomaticDashSubstitutionEnabled=false
      let scroll=NSScrollView(frame:text.frame);scroll.documentView=text;scroll.hasVerticalScroller=true
      let prompt=NativePrompt(palette:palette,reduced:reducedMotion)
      prompt.messageText=filename;prompt.informativeText="Advanced options. Changes load when you reopen the player."
      prompt.accessoryView=scroll;prompt.addButton(withTitle:"Save");prompt.addButton(withTitle:"Cancel")
      guard prompt.runModal() == .alertFirstButtonReturn else{return}
      guard text.string.count<=32768,!text.string.contains("\0") else {error="Enter a valid configuration.";return}
      settings[key]=text.string
      guard let generation=try core.query(["op":"state"])["generation"] as? UInt64 else{return}
      _=try core.command(generation:generation,["op":"set_video_tools","settings":settings]);applyVideoTools()
    } catch {error="The advanced video settings could not be saved."}
  }

  func editVideoCommand(slot:String) {
    do {
      guard ["customOne","customTwo","customThree"].contains(slot),let core=mpvCore else{return}
      guard var settings=try core.query(["op":"video_tools"])["settings"] as? [String:Any] else{return}
      var commands=settings["commands"] as? [String:[String:Any]] ?? [:]
      let existing=commands[slot]
      let label=NSTextField(string:existing?["label"] as? String ?? "")
      label.placeholderString="Button label"
      let oldArgs=existing?["args"] as? [String] ?? []
      let oldCommand=(try? JSONSerialization.data(withJSONObject:oldArgs)).map{String(decoding:$0,as:UTF8.self)} ?? ""
      let command=NSTextField(string:oldCommand)
      command.placeholderString="JSON command arguments"
      let fields=NSStackView(views:[label,command]);fields.orientation = .vertical;fields.alignment = .leading;fields.spacing=10
      label.widthAnchor.constraint(equalToConstant:396).isActive=true;command.widthAnchor.constraint(equalToConstant:396).isActive=true
      fields.frame=NSRect(x:0,y:0,width:396,height:64)
      let prompt=NativePrompt(palette:palette,reduced:reducedMotion)
      prompt.messageText=["customOne":"Custom button 1","customTwo":"Custom button 2","customThree":"Custom button 3"][slot] ?? slot
      prompt.informativeText="Enter a button label and mpv command arguments."
      prompt.accessoryView=fields
      for title in ["Save","Remove","Cancel"]{prompt.addButton(withTitle:title)}
      let response=prompt.runModal()
      if response == .alertSecondButtonReturn {commands.removeValue(forKey:slot)}
      else if response == .alertFirstButtonReturn {
        guard let args=try JSONSerialization.jsonObject(with:Data(command.stringValue.utf8)) as? [String],!args.isEmpty,!label.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {error="Enter a valid label and command.";return}
        commands[slot]=["label":label.stringValue,"args":args]
      } else {return}
      settings["commands"]=commands
      guard let generation=try core.query(["op":"state"])["generation"] as? UInt64 else{return}
      _=try core.command(generation:generation,["op":"set_video_tools","settings":settings]);applyVideoTools()
    } catch {error="The custom command could not be saved."}
  }

  private func applyVideoTools() {
    guard let core = mpvCore, let view = try? core.query(["op": "video_tools"]),
      let settings = view["settings"] as? [String: Any] else { return }
    let commands = settings["commands"] ?? [:]
    if let json = try? JSONSerialization.data(withJSONObject: commands),
      let buttons = try? JSONDecoder().decode([String: VideoButton].self, from: json) {
      videoButtons = buttons
    }
    videoBindings = view["bindings"] as? [String: [String]] ?? [:]
    if mpvSource != nil && mpvState?.ready == true {
      _ = try? sendMpv(["action": "video_options", "options": view["options"] ?? [:],
        "bindings": gestureEnabled("keyboard") ? videoBindings : [:]])
    }
  }

  func runVideoBinding(_ key: String) -> Bool {
    guard let args = videoBindings[key], mpvSource != nil, mpvState?.ready == true else { return false }
    mpvAction(["action": "video_command", "args": args])
    return true
  }

  func setVideoBehavior(autoplay: Bool? = nil, advance: Bool? = nil, pitch: Bool? = nil, seek: Int? = nil, skip: Bool? = nil, speed: Double? = nil, startInVideo: Bool? = nil) async {
    do {
      try await service.setVideoBehavior(autoplay: autoplay, advance: advance, pitch: pitch, seek: seek, skip: skip, speed: speed, startInVideo: startInVideo)
      await refreshVideoPreferences()
    } catch { error = "Video playback settings could not be saved." }
  }

  func setAutoMix(_ enabled: Bool) async {
    do {
      try await service.setAutoMix(enabled)
      autoMix = enabled
      if !enabled { pendingMix = nil }
    } catch { error = "Auto Mix could not be saved." }
  }

  func setRepeat(_ mode: String) async {
    do {
      try await service.setRepeat(mode)
      repeatMode = mode
    } catch { error = "Repeat could not be saved." }
  }

  func saveVolume() async {
    do { try await service.saveVolume(volume) }
    catch { self.error = "Playback volume could not be saved." }
  }

  private func milliseconds(_ time: CMTime) -> Int64 {
    let seconds = time.seconds
    return seconds.isFinite && seconds > 0 && seconds <= 31_536_000 ? Int64(seconds * 1000) : 0
  }

  private func run(_ operation: () async throws -> Void) async {
    guard !busy else { return }
    busy = true
    error = nil
    defer { busy = false }
    do { try await operation() }
    catch { self.error = "The operation could not be completed. Refresh the library or check file access." }
  }
}

private actor LibraryService {
  private let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Auralis Standalone", isDirectory: true)
  private var session: AuralisSession?

  func initialize() throws -> (Double, String, AuralisSession) {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let core = try AuralisSession(storage: root.appendingPathComponent("application-v1.sqlite3").path, account: nil)
    session = core
    try? NativeWorker.restore(core, vault: root.appendingPathComponent("native-online-sync.aesgcm"))
    let preferences = try core.query(["op": "preferences"])
    return (preferences["volume"] as? Double ?? 70, preferences["repeat"] as? String ?? "off", core)
  }

  func mediaCacheEntries(video:Bool,active:DesktopActivityMedia?,roomActive:Bool) throws -> [NativeCacheEntry] {
    guard let session else {throw AuralisError(code:"application_unavailable")}
    let owner=try selectedTelegramAccount()
    var result:[NativeCacheEntry]=[]
    for account in [""]+(owner.map{[$0]} ?? []) {
      var after:String?
      repeat {
        let response=try session.query([
          "op":"media_cache_inventory","telegram":!account.isEmpty,"video":video,
          "expected_account":account.isEmpty ? NSNull():account as Any,
          "after":after as Any? ?? NSNull(),"limit":128
        ])
        let rows=response["items"] as? [[String:Any]] ?? []
        for row in rows {
          var record:NativeCacheRecord=try decode(row)
          record.video=video
          let category:NativeCacheEntry.Category
          switch record.kind {
          case "artwork","provider_artwork": category=video ? .videoThumbnails:.artwork
          case "lyrics": category = .lyrics
          case "translation": category = .translations
          default: continue
          }
          let inUse=roomActive || (active?.id==record.id && active?.video==video && (active?.account ?? "")==account)
          result.append(NativeCacheEntry(url:nil,account:account,category:category,bytes:record.bytes,modified:nil,inUse:inUse,record:record))
        }
        let next=response["after"] as? String
        if next==after {break}
        after=next
      } while after != nil
    }
    return result
  }

  func evictMediaCache(_ entries:[NativeCacheEntry]) throws -> Int {
    let owner=try selectedTelegramAccount()
    guard entries.allSatisfy({ !$0.inUse && ($0.account.isEmpty || $0.account==owner) }) else {
      throw AuralisError(code:"cache_account_changed")
    }
    var deleted=0
    // Keep entries for the same lyric document together, so selecting a
    // source and its translations is one consistent repository transaction.
    for account in Set(entries.map(\.account)) {
      for video in [false,true] {
        let records=entries.filter{$0.account==account && $0.record?.video==video}.compactMap(\.record)
        let groups=Dictionary(grouping:records,by:{$0.kind=="lyrics" || $0.kind=="translation" ? "lyrics:"+$0.id:$0.kind+":"+$0.id})
        var batch:[NativeCacheRecord]=[]
        func flush() throws {
          guard !batch.isEmpty else{return}
          let response=try write(["op":"evict_media_cache","telegram":!account.isEmpty,"video":video,
            "expected_account":account.isEmpty ? NSNull():account as Any,"selections":batch.map(\.selection)])
          deleted += response["deleted"] as? Int ?? 0
          batch.removeAll(keepingCapacity:true)
        }
        for group in groups.values {
          if batch.count+group.count>128 {try flush()}
          batch.append(contentsOf:group)
        }
        try flush()
      }
    }
    return deleted
  }

  func undoAccountArtifacts() throws {
    let account = try session?.query(["op": "telegram_session"])["saved_account"] as? String
    try write(["op": "undo_account_artifacts", "expected_account": account as Any? ?? NSNull()])
  }

  func embeddedArtwork(_ file: URL) async throws -> Data? {
    guard let session, file.isFileURL else { return nil }
    let metadata = try await AVURLAsset(url: file).load(.commonMetadata)
    for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork) {
      guard let data = try await item.load(.dataValue), data.count <= 512 * 1024 else { continue }
      _ = try session.query(["op": "validate_artwork", "data": data.base64EncodedString()])
      return data
    }
    return nil
  }

  func mediaMetadata(_ media: DesktopActivityMedia) throws -> [String: Any]? {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    return try session.query(artworkRequest(media, op: "media_metadata"))["record"] as? [String: Any]
  }

  func setMetadata(_ media: DesktopActivityMedia, record: [String: Any]?) throws {
    var request = artworkRequest(media, op: "set_media_metadata")
    request["record"] = record as Any? ?? NSNull()
    try write(request)
  }

  func cachePoster(_ media: DesktopActivityMedia, tmdbID: UInt64) async throws {
    guard let session, let generation = try session.query(["op": "state"])["generation"] as? UInt64,
          let url = try session.query(artworkRequest(media, op: "media_metadata"))["poster_url"] as? String else { return }
    let data = try await NativeWorker.poster(url)
    var command = artworkRequest(media, op: "set_provider_artwork")
    command["tmdb_id"] = tmdbID
    command["poster_url"] = url
    command["data"] = data.base64EncodedString()
    _ = try session.command(generation: generation, command)
  }

  private var tmdbVault: URL { root.appendingPathComponent("native-tmdb.aesgcm") }

  func loadSyncedTmdb(_ passphrase: String) throws {
    guard let session, let owner = try session.query(["op": "worker_state"])["owner"] as? String else {
      throw AuralisError(code: "application_unavailable")
    }
    guard let token = try NativeAccountBackup.syncedTmdb(session, passphrase: passphrase) else {
      let profile = try savedTmdbProfile()
      if profile?["owner"] as? String == owner { try forgetTmdbToken() }
      return
    }
    guard (1...4096).contains(token.utf8.count), token.utf8.allSatisfy({ byte in
      (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || [45, 95, 46].contains(byte)
    }) else { throw AuralisError(code: "invalid_synced_tmdb_token") }
    try saveTmdbToken(token, owner: owner)
  }

  func configureTmdbToken(_ token:String) throws {
    guard (1...4096).contains(token.utf8.count), token.utf8.allSatisfy({ byte in
      (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || [45,95,46].contains(byte)
    }) else {throw AuralisError(code:"invalid_metadata_lookup")}
    try saveTmdbToken(token)
  }

  private func saveTmdbToken(_ token: String, owner: String? = nil) throws {
    let data = try JSONSerialization.data(withJSONObject: ["token": token, "owner": owner as Any? ?? NSNull()])
    let protected = try KeychainVault.transform(data, account: "native-tmdb", encrypt: true)
    try protected.write(to: tmdbVault, options: .atomic)
  }

  func forgetTmdbToken() throws {
    if FileManager.default.fileExists(atPath: tmdbVault.path) {
      try FileManager.default.removeItem(at: tmdbVault)
    }
  }

  private func savedTmdbProfile() throws -> [String: Any]? {
    guard FileManager.default.fileExists(atPath: tmdbVault.path) else { return nil }
    let file = try FileHandle(forReadingFrom: tmdbVault)
    defer { try? file.close() }
    guard let protected = try file.read(upToCount: 8193), protected.count <= 8192 else {
      throw AuralisError(code: "invalid_metadata_lookup")
    }
    let data = try KeychainVault.transform(protected, account: "native-tmdb", encrypt: false)
    return try JSONSerialization.jsonObject(with: data) as? [String: Any]
  }

  private func savedTmdbToken() throws -> String? {
    guard let profile = try savedTmdbProfile() else { return nil }
    if let owner = profile["owner"] as? String {
      let state = try session?.query(["op": "worker_state"])
      guard state?["owner"] as? String == owner else { return nil }
    }
    return profile["token"] as? String
  }

  func reconcileVideoArtwork(_ media: DesktopActivityMedia) async throws {
    guard let session, let generation = try session.query(["op": "state"])["generation"] as? UInt64 else { return }
    let request = artworkRequest(media, op: "media_metadata")
    var stored = try session.query(request)
    if stored["record"] is NSNull {
      guard let token = try savedTmdbToken() else { return }
      var claim = artworkRequest(media, op: "claim_automatic_metadata")
      claim.removeValue(forKey: "video")
      claim["now_ms"] = Int64(Date().timeIntervalSince1970 * 1000)
      guard try session.command(generation: generation, claim)["claimed"] as? Bool == true else { return }
      let matches = try await tmdbMatches(title: media.title, year: nil, token: token)
      guard let match = matches["automatic"] as? [String: Any], let record = match["record"] else { return }
      try Task.checkCancellation()
      var save = artworkRequest(media, op: "set_media_metadata")
      save["record"] = record
      save["only_missing"] = true
      _ = try session.command(generation: generation, save)
      stored = try session.query(request)
    }
    if let record = stored["record"] as? [String: Any], let id = record["tmdb_id"] as? UInt64 {
      try await cachePoster(media, tmdbID: id)
    }
  }

  func automaticCatalogueMatch(_ title: String, _ year: Int?) async throws -> [String: Any]? {
    guard let token = try savedTmdbToken() else { return nil }
    let response = try await tmdbMatches(title: title, year: year, token: token)
    return (response["automatic"] as? [String: Any])?["record"] as? [String: Any]
  }

  func findMetadata(title: String, year: Int?, token: String, remember: Bool) async throws -> [[String: Any]] {
    let credential: String?
    if token.isEmpty { credential = try savedTmdbToken() } else { credential = token }
    guard let credential else { throw AuralisError(code: "missing_tmdb_token") }
    let result = try await tmdbMatches(title: title, year: year, token: credential)
    if remember, !token.isEmpty {
      try saveTmdbToken(token)
    }
    let matches = result["matches"] as? [[String: Any]] ?? []
    return matches.compactMap { $0["record"] as? [String: Any] }
  }

  private func tmdbMatches(title: String, year: Int?, token: String) async throws -> [String: Any] {
    guard let session, !token.isEmpty, token.utf8.count <= 4096,
          token.utf8.allSatisfy({ byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
              || [45, 95, 46].contains(byte)
          }),
          let plan = try? session.query(["op": "metadata_lookup", "title": title]),
          let url = plan["url"] as? String else {
      throw AuralisError(code: "invalid_metadata_lookup")
    }
    let (status, response) = try await NativeWorker.send(["method": "GET", "url": url, "token": token])
    guard status == 200 else { throw AuralisError(code: "metadata_lookup_failed") }
    var matches = try session.query(["op": "metadata_matches", "title": title,
      "year": year as Any? ?? NSNull(), "response": response])
    if !(matches["automatic"] is [String: Any]), let animePlan = plan["anime"] as? [String: Any],
       let (status, anime) = try? await NativeWorker.send(animePlan), status == 200 {
      try Task.checkCancellation()
      var input: [String: Any] = ["op": "metadata_matches", "title": title,
        "year": year as Any? ?? NSNull(), "response": response, "anime": anime]
      matches = try session.query(input)
      if let alias = matches["alternate_url"] as? String,
         let (code, alternate) = try? await NativeWorker.send(["method": "GET", "url": alias, "token": token]),
         code == 200 {
        try Task.checkCancellation()
        input["alternate"] = alternate
        matches = try session.query(input)
      }
    }
    guard let automatic = matches["automatic"] as? [String: Any], let record = automatic["record"] as? [String: Any],
          let seasonURL = try session.query(["op": "metadata_season", "record": record])["url"] as? String else {
      return matches
    }
    let (seasonStatus, season) = try await NativeWorker.send(["method": "GET", "url": seasonURL, "token": token])
    if seasonStatus == 200 {
      let resolved = try session.query(["op": "metadata_season", "record": record, "response": season])
      let id = record["tmdb_id"] as? UInt64
      matches["automatic"] = resolved
      if let rows = matches["matches"] as? [[String: Any]] {
        matches["matches"] = rows.map { item in
          ((item["record"] as? [String: Any])?["tmdb_id"] as? UInt64) == id ? resolved : item
        }
      }
    }
    return matches
  }

  func audioProfile() throws -> [String: Any] {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    return try session.query(["op": "audio_profile"])["profile"] as? [String: Any] ?? [:]
  }

  func setAudioProfile(_ profile: [String: Any]) throws {
    try write(["op": "set_audio_profile", "profile": profile])
  }

  private func artworkRequest(_ media: DesktopActivityMedia, op: String) -> [String: Any] {
    ["op": op, "id": media.id, "telegram": media.telegram, "video": media.video,
     "expected_account": media.account as Any? ?? NSNull()]
  }

  func artwork(_ media: DesktopActivityMedia) throws -> Data? {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    let result = try session.query(artworkRequest(media, op: "artwork"))
    if let encoded = result["compressed"] as? String,
       let bytes = try? NativeAccountBackup.decodePortable(encoded, limit: 512 * 1024),
       (try? session.query(["op": "validate_artwork", "data": bytes.base64EncodedString()])) != nil {
      return bytes
    }
    let value = result["artwork"] as? [String: Any]
    return (value?["data"] as? String).flatMap { Data(base64Encoded: $0) }
  }

  func setArtwork(_ media: DesktopActivityMedia, file: URL?) throws {
    var request = artworkRequest(media, op: "set_artwork")
    if let file {
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      guard let bytes = try handle.read(upToCount: 512 * 1024 + 1), bytes.count <= 512 * 1024 else {
        throw AuralisError(code: "artwork_too_large")
      }
      request["data"] = bytes.base64EncodedString()
    }
    try write(request)
  }

  func room(_ action: [String: Any]) async throws -> [String: Any] {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    return try await NativeWorker.room(session, vault: root.appendingPathComponent("native-online-sync.aesgcm"), action)
  }

  func changeRoomChannel(id: String?) async throws {
    guard let session, let generation = try session.query(["op": "state"])["generation"] as? UInt64 else { return }
    var result = try session.command(generation: generation,
      ["op": "desktop_room_channel", "id": id as Any? ?? NSNull()])
    guard let lease = result["lease"] as? UInt64 else { return }
    defer { _ = try? session.command(generation: generation, ["op": "room_channel_abort", "lease": lease]) }
    let deadline = ProcessInfo.processInfo.systemUptime + 60
    while result["done"] as? Bool != true {
      guard ProcessInfo.processInfo.systemUptime < deadline else { throw AuralisError(code: "room_channel_timeout") }
      try await Task.sleep(for: .milliseconds(125))
      result = try session.command(generation: generation, ["op": "desktop_room_channel_poll", "lease": lease])
    }
  }

  func roomStream(id: String, token: String) throws {
    try write(["op": "online_room_stream", "id": id, "token": token])
  }

  func roomPlayback(id: String, position: Int64, ready: Bool, ended: Bool) throws -> [String: Any] {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    return try session.query(["op": "online_room_playback", "id": id, "position_ms": position,
      "now_ms": Int64(ProcessInfo.processInfo.systemUptime * 1000), "ready": ready, "ended": ended])
  }

  func roomStatus() throws -> [String: Any] {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    return try session.query(["op": "online_room", "now_ms": 0])
  }

  func sync(login: [String: String]?, logout: Bool) async throws {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    try await NativeWorker.exchange(session, vault: root.appendingPathComponent("native-online-sync.aesgcm"), login: login, logout: logout)
  }

  func publishProviderCredential(provider: String, secret: String, passphrase: String) throws {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    try NativeAccountBackup.publishCredential(session, provider: provider, secret: secret, passphrase: passphrase)
  }

  private var deepLQuota:[String:(used:Int64,limit:Int64)]=[:]
  private var deepLIssues:[String:String]=[:]
  private var deepLRateLimited:[String:Date]=[:]
  private var deepLVaultURL:URL {
    let state=try? session?.query(["op":"worker_state"])
    if let owner=state?["owner"] as? String {
      let digest=SHA256.hash(data:Data(owner.utf8)).map{String(format:"%02x",$0)}.joined()
      return root.appendingPathComponent("native-deepl-"+digest+".aesgcm")
    }
    return root.appendingPathComponent("native-deepl.aesgcm")
  }
  private func readDeepLVault(at location:URL?=nil) throws -> NativeDeepLVault {
    let path=location ?? deepLVaultURL
    guard FileManager.default.fileExists(atPath:path.path) else{return NativeDeepLVault()}
    let file=try FileHandle(forReadingFrom:path)
    defer{try? file.close()}
    guard let encrypted=try file.read(upToCount:64*1024+1),encrypted.count<=64*1024 else {
      throw NativeDeepLFailure(message:"Could not read the saved DeepL keys.")
    }
    let data=try KeychainVault.transform(encrypted,account:"deepl",encrypt:false)
    let vault=try JSONDecoder().decode(NativeDeepLVault.self,from:data)
    guard vault.keys.count<=10 else{throw NativeDeepLFailure(message:"Invalid DeepL key vault.")}
    return vault
  }
  private func saveDeepLVault(_ vault:NativeDeepLVault,at location:URL?=nil) throws {
    let path=location ?? deepLVaultURL
    let data=try JSONEncoder().encode(vault)
    let encrypted=try KeychainVault.transform(data,account:"deepl",encrypt:true)
    try encrypted.write(to:path,options:.atomic)
    try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:path.path)
  }
  private func deepLUsage(_ vault:NativeDeepLVault)->[NativeDeepLUsage] {
    vault.keys.map {key in
      NativeDeepLUsage(id:key.id,label:key.label,selected:key.id==vault.selected,submitted:key.submitted,
        billed:key.billed,requests:key.requests,segments:key.segments,used:deepLQuota[key.id]?.used,
        limit:deepLQuota[key.id]?.limit,issue:deepLIssues[key.id])
    }
  }
  private func fetchDeepLQuota(_ secret:String) async throws -> (used:Int64,limit:Int64) {
    let url=URL(string:"https://api-free.deepl.com/v2/usage")!
    let configuration=URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource=12
    let network=URLSession(configuration:configuration,delegate:WorkerRedirects(),delegateQueue:nil)
    defer{network.invalidateAndCancel()}
    var request=URLRequest(url:url,timeoutInterval:8)
    request.setValue("DeepL-Auth-Key "+secret,forHTTPHeaderField:"Authorization")
    let (stream,reply)=try await network.bytes(for:request)
    guard let http=reply as? HTTPURLResponse,http.url==url,http.statusCode==200 else {
      throw NativeDeepLFailure(message:"Could not verify the DeepL API Free key or account quota.")
    }
    var data=Data()
    for try await byte in stream {
      guard data.count<64*1024 else{throw NativeDeepLFailure(message:"Invalid DeepL quota response.")}
      data.append(byte)
    }
    guard let json=try JSONSerialization.jsonObject(with:data) as? [String:Any],
      let used=json["character_count"] as? Int64,let limit=json["character_limit"] as? Int64,used>=0,limit>=0 else {
      throw NativeDeepLFailure(message:"DeepL returned an invalid account quota.")
    }
    return (used,limit)
  }
  func deepLKeys(refresh:Bool) async throws -> [NativeDeepLUsage] {
    let vault=try readDeepLVault()
    let path=deepLVaultURL
    if refresh {
      for key in vault.keys {
        do {
          let quota=try await fetchDeepLQuota(key.secret)
          guard path==deepLVaultURL else{break}
          let current=try readDeepLVault()
          guard current.keys.contains(where:{$0.id==key.id}) else{continue}
          deepLQuota[key.id]=quota;deepLIssues[key.id]=nil
        } catch {
          deepLIssues[key.id]="Could not refresh account quota."
        }
      }
    }
    return deepLUsage(try readDeepLVault())
  }
  func addDeepLKey(label:String,secret:String) async throws -> [NativeDeepLUsage] {
    let label=label.trimmingCharacters(in:.whitespacesAndNewlines)
    let secret=secret.trimmingCharacters(in:.whitespacesAndNewlines)
    guard !label.isEmpty,label.utf16.count<=60 else{throw NativeDeepLFailure(message:"Enter an account label of up to 60 characters.")}
    guard secret.range(of:"^[A-Za-z0-9-]{12,128}:fx$",options:.regularExpression) != nil else {
      throw NativeDeepLFailure(message:"Enter a DeepL API Free key ending in :fx.")
    }
    func validate(_ vault:NativeDeepLVault) throws {
      guard vault.keys.count<10 else{throw NativeDeepLFailure(message:"You can save up to 10 DeepL keys.")}
      guard !vault.keys.contains(where:{$0.secret==secret}) else{throw NativeDeepLFailure(message:"This DeepL key is already saved.")}
    }
    let path=deepLVaultURL
    try validate(readDeepLVault())
    let quota=try await fetchDeepLQuota(secret)
    guard path==deepLVaultURL else{throw NativeDeepLFailure(message:"The sync account changed. Add the key again.")}
    var vault=try readDeepLVault()
    try validate(vault)
    let key=NativeDeepLKey(id:UUID().uuidString,label:label,secret:secret)
    vault.keys.append(key);if vault.selected==nil{vault.selected=key.id}
    try saveDeepLVault(vault);deepLQuota[key.id]=quota
    return deepLUsage(vault)
  }
  func changeDeepLKey(id:String,remove:Bool) throws -> [NativeDeepLUsage] {
    var vault=try readDeepLVault()
    guard vault.keys.contains(where:{$0.id==id}) else{return deepLUsage(vault)}
    if remove {
      vault.keys.removeAll{$0.id==id}
      if vault.selected==id{vault.selected=vault.keys.first?.id}
    }else{vault.selected=id}
    try saveDeepLVault(vault)
    if remove {deepLQuota[id]=nil;deepLIssues[id]=nil;deepLRateLimited[id]=nil}
    return deepLUsage(vault)
  }
  private func selectedDeepLKey() throws -> NativeDeepLKey? {
    let vault=try readDeepLVault()
    return vault.keys.first{$0.id==vault.selected}
  }
  private func recordDeepL(_ id:String,at path:URL,submitted:Int64=0,billed:Int64=0,requests:Int64=0,segments:Int64=0) {
    do {
      var vault=try readDeepLVault(at:path)
      guard let index=vault.keys.firstIndex(where:{$0.id==id}) else{return}
      func add(_ old:Int64,_ count:Int64)->Int64 {min(Int64.max-count,old)+count}
      vault.keys[index].submitted=add(vault.keys[index].submitted,submitted)
      vault.keys[index].billed=add(vault.keys[index].billed,billed)
      vault.keys[index].requests=add(vault.keys[index].requests,requests)
      vault.keys[index].segments=add(vault.keys[index].segments,segments)
      try saveDeepLVault(vault,at:path)
      if let quota=deepLQuota[id]{deepLQuota[id]=(min(Int64.max-billed,quota.used)+billed,quota.limit)}
    }catch{deepLIssues[id]="Could not save the local usage count."}
  }
  func translateWithSelectedDeepL(_ media:DesktopActivityMedia) async throws -> LyricDocument? {
    guard let key=try selectedDeepLKey() else{throw NativeDeepLFailure(message:"Select a DeepL API Free key first.")}
    return try await translateLyricsPass(media,deepL:key.secret)
  }

  func syncedDeepL(_ passphrase: String) throws -> String {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    return try NativeAccountBackup.syncedDeepL(session, passphrase: passphrase)
  }

  func syncUsername() throws -> String? {
    try session?.query(["op": "worker_state"])["username"] as? String
  }

  func pinnedSeason(_ media: DesktopActivityMedia) throws -> Int? {
    guard let session, let account = media.account,
          let chat = media.id.split(separator: ":").first.flatMap({ Int64($0) }) else { return nil }
    return try session.query(["op": "video_season_pins", "chat": chat,
                              "expected_account": account])[media.id] as? Int
  }

  func pinSeason(_ media: DesktopActivityMedia, number: Int?) throws {
    guard let account = media.account else { return }
    try write(["op": "set_video_season_pin", "id": media.id, "expected_account": account,
               "season": number as Any? ?? NSNull()])
  }

  func adjustSubtitle(key: String, value: Double, relative: Bool) throws -> [String: String] {
    let options = try write(["op": "adjust_subtitle_style", "key": key, "value": value, "relative": relative])
    return options.compactMapValues { $0 as? String }
  }

  func controlLayout() throws -> NativeVideoControlLayout {
    guard let session else{throw AuralisError(code:"application_unavailable")}
    return NativeVideoControlLayout(try session.query(["op":"video_presentation"]))
  }
  func saveControlLayout(key:String,slot:String?,value:Any) throws -> NativeVideoControlLayout {
    let result=try write(["op":"set_video_presentation","key":key,"slot":slot as Any? ?? NSNull(),"value":value])
    return NativeVideoControlLayout(result)
  }
  func gestureOptions() throws -> [String:Any] {
    (try session?.query(["op":"video_presentation"])["gestureOptions"] as? [String:Any]) ?? [:]
  }
  func saveGestureOptions(_ options:[String:Any]) throws {
    try write(["op":"set_video_presentation","key":"gestureOptions","value":options])
  }
  func videoAppearance() throws -> [String: String] {
    let result = try session?.query(["op": "video_presentation"]) ?? [:]
    return result.compactMapValues { $0 as? String }
  }

  func setVideoAppearance(_ key: String, _ value: String) throws {
    try write(["op": "set_video_presentation", "key": key, "value": value])
  }

  func setupPreferences() throws -> (Bool,Bool,String) {
    let prefs=try session?.query(["op":"preferences"]) ?? [:]
    return (prefs["automatic_lyrics"] as? Bool ?? true,
            prefs["automatic_translation"] as? Bool ?? true,
            prefs["library_scroll_direction"] as? String ?? "vertical")
  }
  func setSetupPreference(_ key:String,_ value:Any) throws {
    guard let session,["automatic_lyrics","automatic_translation","library_scroll_direction"].contains(key) else {
      throw AuralisError(code:"invalid_preference")
    }
    var preferences=try session.query(["op":"preferences"])
    preferences[key]=value
    try write(["op":"set_preferences","preferences":preferences])
  }

  func lyricPreferences() throws -> [String:String] {
    let prefs = try session?.query(["op":"preferences"]) ?? [:]
    return ["lyrics_first":prefs["lyrics_first"] as? String ?? "lrclib",
      "lyrics_fallback":prefs["lyrics_fallback"] as? String ?? "none",
      "translation_first":prefs["translation_first"] as? String ?? "google",
      "translation_fallback":prefs["translation_fallback"] as? String ?? "none",
      "translation_direction":prefs["translation_direction"] as? String ?? "japaneseEnglish"]
  }

  func setLyricPreference(_ key:String,_ value:String) throws {
    guard let session else { throw AuralisError(code:"application_unavailable") }
    var prefs=try session.query(["op":"preferences"])
    let fallbackKey=key=="lyrics_first" ? "lyrics_fallback" : "translation_fallback"
    if (key=="lyrics_first" || key=="translation_first"), prefs[fallbackKey] as? String == value {
      prefs[fallbackKey]=prefs[key] ?? NSNull()
    }
    prefs[key]=value=="none" ? NSNull() : value as Any
    try write(["op":"set_preferences","preferences":prefs])
  }

  func chromePreferences() throws -> (String, Double, Bool) {
    let prefs = try session?.query(["op": "preferences"])
    return (prefs?["navigation_style"] as? String ?? "fullWidth", prefs?["navigation_radius"] as? Double ?? 28,
      prefs?["reduced_motion"] as? Bool ?? false)
  }

  func setChrome(style: String?, radius: Double?, reduced: Bool?) throws {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    var prefs = try session.query(["op": "preferences"])
    if let style { prefs["navigation_style"] = style }
    if let radius { prefs["navigation_radius"] = min(40,max(0,radius)) }
    if let reduced { prefs["reduced_motion"] = reduced }
    try write(["op": "set_preferences", "preferences": prefs])
  }

  func videoPreferences() throws -> (autoMix: Bool, autoplay: Bool, advance: Bool, pitch: Bool, seek: Int, skip: Bool, speed: Double, startInVideo: Bool, musicOrder: String, videoOrder: String) {
    let settings = try session?.query(["op": "preferences"])
    return (settings?["auto_mix"] as? Bool ?? false, settings?["video_autoplay"] as? Bool ?? true,
      settings?["video_auto_advance"] as? Bool ?? true, settings?["video_pitch_correction"] as? Bool ?? true,
      settings?["video_seek_seconds"] as? Int ?? 10, settings?["video_auto_skip"] as? Bool ?? false,
      settings?["video_speed"] as? Double ?? 1, settings?["default_interface"] as? String == "video",
      settings?["library_sort"] as? String ?? "title", settings?["video_library_sort"] as? String ?? "title")
  }

  func setSavedOrder(_ sort: String, video: Bool) throws {
    try write(["op": "set_library_order", "video": video, "sort": sort])
  }

  func setVideoBehavior(autoplay: Bool?, advance: Bool?, pitch: Bool?, seek: Int?, skip: Bool?, speed: Double?, startInVideo: Bool?) throws {
    try write(["op": "set_video_behavior", "autoplay": autoplay as Any? ?? NSNull(),
      "auto_advance": advance as Any? ?? NSNull(), "pitch_correction": pitch as Any? ?? NSNull(),
      "seek_seconds": seek as Any? ?? NSNull(), "auto_skip": skip as Any? ?? NSNull(),
      "speed": speed as Any? ?? NSNull(), "start_in_video": startInVideo as Any? ?? NSNull()])
  }

  func setAutoMix(_ enabled: Bool) throws {
    try write(["op": "set_auto_mix", "enabled": enabled])
  }

  func syncPreferences() throws -> (Double, String) {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    let state = try session.query(["op": "preferences"])
    return (state["volume"] as? Double ?? 70, state["repeat"] as? String ?? "off")
  }

  func mpv(_ request: [String: Any]) throws {
    try write(["op": "desktop_mpv", "request": request])
  }

  func checkUpdate() async throws -> DesktopUpdate? {
    guard let session else { throw AuralisError(code: "closed") }
    let url = URL(string: "https://api.github.com/repos/Chowdhury-Siam/Auralis/releases/latest")!
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("Auralis-Standalone", forHTTPHeaderField: "User-Agent")
    let (bytes, response) = try await URLSession.shared.bytes(for: request)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url
    else { throw AuralisError(code: "release_unavailable") }
    var body = Data()
    for try await byte in bytes {
      guard body.count < 2 * 1024 * 1024 else { throw AuralisError(code: "release_too_large") }
      body.append(byte)
    }
    let release = try JSONSerialization.jsonObject(with: body)
    let result = try session.query(["op": "standalone_update", "platform": "macos_arm64", "release": release])
    guard let update = result["update"] as? [String: Any],
      let version = update["version"] as? String,
      let location = (update["url"] as? String).flatMap(URL.init(string:)),
      let size = update["size"] as? Int64,
      let digest = update["sha256"] as? String else { return nil }
    return DesktopUpdate(version: version, url: location, size: size, sha256: digest)
  }

  func downloadUpdate(_ asset: DesktopUpdate) async throws -> URL {
    guard let session, UpdateTransfer.trusted(asset.url) else { throw AuralisError(code: "release_unavailable") }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 600
    let network = URLSession(configuration: configuration)
    defer { network.finishTasksAndInvalidate() }
    let (temporary, response) = try await network.download(from: asset.url, delegate: UpdateTransfer(size: asset.size))
    defer { try? FileManager.default.removeItem(at: temporary) }
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
          let final = http.url, UpdateTransfer.trusted(final)
    else { throw AuralisError(code: "release_unavailable") }
    _ = try session.query(["op": "verify_update_artifact", "path": temporary.path,
                           "size": asset.size, "sha256": asset.sha256])
    let folder = root.appendingPathComponent("updates").appendingPathComponent(UUID().uuidString)
    let destination = folder.appendingPathComponent(asset.url.lastPathComponent)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: temporary, to: destination)
    return destination
  }

  func selectFolder(_ path: String) throws {
    _ = try index(.music, ["op": "set_folder", "path": path])
  }

  func browse(_ source: LibraryModel.Source, offset: Int, revision: Int64?, refresh: Bool, search: String,
              account: String? = nil) throws -> LibraryModel.Browse {
    let location: String?
    if source.saved {
      location = nil
    } else {
      if refresh { _ = try index(source, ["op": "refresh"]) }
      location = try index(source, ["op": "folder"])["folder"] as? String
      if location == nil {
        return LibraryModel.Browse(source: source, offset: 0, count: 0, revision: nil, rows: [],
                                   location: nil, search: search, account: nil)
      }
    }
    let raw = try index(source, ["op": "page", "video": source.video, "limit": 64,
                                 "offset": offset, "search": search, "revision": revision.map { $0 as Any } ?? NSNull()],
                        account: account)
    if raw["stale"] as? Bool == true { throw AuralisError(code: "stale") }
    let page: LibraryModel.Page = try decode(raw)
    return LibraryModel.Browse(source: source, offset: offset, count: page.count,
                               revision: page.revision, rows: page.rows, location: location, search: search, account: page.account)
  }

  func capture(_ source: LibraryModel.Source, id: String, revision: Int64, search: String, account: String?) throws -> LibraryModel.Ticket {
    try decode(index(source, ["op": "capture", "video": source.video, "id": id, "revision": revision, "search": search],
                     account: account))
  }

  func shuffle(_ queue: LibraryModel.PlayOrder, enabled: Bool) throws -> LibraryModel.Ticket {
    try decode(index(queue.source, ["op": "queue", "command": [
      "operation": "queue_shuffle", "queue": queue.ticket.queue, "enabled": enabled
    ]], account: queue.account))
  }

  func videoQueuePage(_ queue:LibraryModel.PlayOrder,offset:Int) throws -> LibraryModel.VideoQueuePage {
    let raw=try index(queue.source,["op":"queue","command":["operation":"queue_window","queue":queue.ticket.queue,"offset":offset,"limit":64]],account:queue.account)
    var page=raw
    page["ticket"]=UInt64(queue.ticket.queue);page["count"]=queue.ticket.count;page["selected"]=queue.ticket.selected
    return try LibraryModel.decodeVideoQueue(page,remote:false)
  }
  func queueMedia(_ queue: LibraryModel.PlayOrder) throws -> LibraryModel.Media {
    let raw = try index(queue.source, ["op": "queue", "command": [
      "operation": "queue_window", "queue": queue.ticket.queue, "offset": queue.ticket.selected, "limit": 1
    ]], account: queue.account)
    guard let row = (raw["rows"] as? [[String: Any]])?.first else { throw AuralisError(code: "missing_media") }
    return try decode(row)
  }

  func resolve(_ queue: LibraryModel.PlayOrder) throws -> URL {
    let path = queue.source.saved
      ? try index(queue.source, ["op": "locate", "video": queue.source.video, "id": queue.media.id],
                  account: queue.account)["path"] as? String
      : queue.media.path
    guard let path, path.hasPrefix("/"), FileManager.default.isReadableFile(atPath: path) else {
      throw AuralisError(code: "missing_media")
    }
    return URL(fileURLWithPath: path)
  }

  func commit(_ queue: LibraryModel.PlayOrder) throws {
    _ = try index(queue.source, ["op": "queue", "command": [
      "operation": "queue_select", "queue": queue.ticket.queue, "position": queue.ticket.selected
    ]], account: queue.account)
  }

  func changeWatched(_ media: DesktopActivityMedia, watched: Bool) throws {
    var request = artworkRequest(media, op: "set_watched")
    request.removeValue(forKey: "video")
    request["watched"] = watched
    try write(request)
  }

  func rememberChannelTrack(_ media: DesktopActivityMedia, key: String,
                            choice: LibraryModel.ChannelPreferences.Track) throws {
    guard let owner = media.account else { return }
    let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(choice))
    try write(["op":"set_video_channel_preference","id":media.id,
               "expected_account":owner,"key":key,"value":value])
  }

  func videoTimeline(_ media: DesktopActivityMedia) throws -> LibraryModel.VideoTimeline {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    let value = try session.query(["op": "video_timeline", "id": media.id, "telegram": media.telegram,
      "expected_account": media.account.map { $0 as Any } ?? NSNull()])
    return try JSONDecoder().decode(LibraryModel.VideoTimeline.self, from: JSONSerialization.data(withJSONObject: value))
  }

  func bindLocalMedia(_ id: String, url: URL) {
    guard url.isFileURL else { return }
    _ = try? write(["op": "bind_local_media", "id": id, "path": url.path])
  }

  func bookmarkPosition(_ media: DesktopActivityMedia) throws -> Int64 {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    return try session.query(["op": "playback_bookmark", "video": media.video, "telegram": media.telegram,
                              "expected_account": media.account.map { $0 as Any } ?? NSNull(),
                              "id": media.id])["position_ms"] as? Int64 ?? 0
  }

  func saveBookmark(_ media: DesktopActivityMedia, position: Int64, duration: Int64) throws {
    try write(["op": "save_playback_bookmark", "telegram": media.telegram, "video": media.video,
               "expected_account": media.account.map { $0 as Any } ?? NSNull(),
               "bookmark": ["id": media.id, "position_ms": position, "duration_ms": duration]])
  }

  func recordActivity(_ input: [String: Any]) throws {
    try write(["op": "record_playback_activity", "input": input])
  }

  func activityHistory(video: Bool) throws -> [String: Any] {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    return try session.query(["op": "playback_activity_history", "telegram": false, "video": video, "limit": 20])
  }

  func syncedActivity(imported: Bool = false) throws -> [String: Any]? {
    guard let session else { return nil }
    let result = try session.query(["op": imported ? "imported_flutter_activity" : "worker_activity"])
    return result["available"] as? Bool == true ? result : nil
  }

  func historyFile(_ media: DesktopActivityMedia) throws -> URL? {
    let source: LibraryModel.Source = media.telegram ? (media.video ? .savedVideo : .savedMusic) : (media.video ? .video : .music)
    let result = try index(source, ["op": media.telegram ? "locate" : "find", "id": media.id, "video": media.video],
                           account: media.account)
    guard let path = result["path"] as? String, FileManager.default.isReadableFile(atPath: path) else { return nil }
    if !media.telegram { bindLocalMedia(media.id, url: URL(fileURLWithPath: path)) }
    return URL(fileURLWithPath: path)
  }

  func telegramActivityHistory(video: Bool) throws -> [String: Any]? {
    guard let session, let account = try session.query(["op": "telegram_session"])["saved_account"] as? String else { return nil }
    return try session.query(["op": "playback_activity_history", "telegram": true, "video": video,
                              "limit": 20, "expected_account": account])
  }

  func exportSelectedBackup(_ sections:[String]) throws -> String {
    guard let session else {throw AuralisError(code:"application_unavailable")}
    let account=try selectedTelegramAccount()
    let value=try session.query(["op":"export_selected_backup",
      "root":root.appendingPathComponent("telegram").path,
      "expected_account":account as Any? ?? NSNull(),
      "created_at":ISO8601DateFormatter().string(from:Date()),"device_seed":NativeWorker.nonce(),
      "sections":sections])
    guard let text=value["text"] as? String else{throw AuralisError(code:"invalid_backup")}
    return text
  }

  func exportBackup(videoAccount: String?) throws -> String {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    let stamp = ISO8601DateFormatter().string(from: Date())
    let request = videoAccount.map { ["op": "export_video_history", "created_at": stamp, "expected_account": $0] }
      ?? ["op": "export_preference_backup", "created_at": stamp]
    let result = try session.query(request)
    guard let text = result["text"] as? String else { throw AuralisError(code: "invalid_backup") }
    return text
  }

  func selectedTelegramAccount() throws -> String? {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    return try session.query(["op": "telegram_session"])["saved_account"] as? String
  }

  func changeVideoHistory(account: String, file: URL?) throws -> (Int, Int) {
    guard let session, let generation = try session.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "application_unavailable")
    }
    let request: [String: Any]
    if let file {
      request = ["op": "import_video_history", "text": try readBackup(file), "expected_account": account]
    } else {
      request = ["op": "undo_video_history_import", "expected_account": account]
    }
    let result = try session.command(generation: generation, request)
    return (result["recent"] as? Int ?? 0, result["watched"] as? Int ?? 0)
  }

  func exportMusicCollections(account: String) throws -> String {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    let stamp = ISO8601DateFormatter().string(from: Date())
    let result = try session.query(["op": "export_music_collections", "created_at": stamp,
                                    "root": root.appendingPathComponent("telegram").path, "expected_account": account])
    guard let text = result["text"] as? String else { throw AuralisError(code: "invalid_backup") }
    return text
  }

  func changeMusicCollections(account: String, file: URL?) throws -> String {
    guard let session, let generation = try session.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "application_unavailable")
    }
    var request: [String: Any] = ["op": file == nil ? "undo_music_collections_import" : "import_music_collections",
                                  "root": root.appendingPathComponent("telegram").path, "expected_account": account]
    if let file { request["text"] = try readBackup(file) }
    let result = try session.command(generation: generation, request)
    if result["changed_since_import"] as? Bool == true {
      return "The music collections were edited after the import. Undo would remove those edits."
    }
    let playlists = result["playlists"] as? Int ?? 0
    let favorites = result["favorites"] as? Int ?? 0
    let items = result["items"] as? Int ?? 0
    let verb = file == nil ? "removed" : "added"
    return "\(playlists) playlists, \(favorites) favorites, and \(items) playlist entries \(verb)."
  }

  private func readBackup(_ url: URL, limit: Int = 8 * 1024 * 1024) throws -> String {
    let input = try FileHandle(forReadingFrom: url)
    defer { try? input.close() }
    guard let data = try input.read(upToCount: limit + 1), data.count <= limit,
          let text = String(data: data, encoding: .utf8) else { throw AuralisError(code: "invalid_backup") }
    return text
  }

  func restorePreferences(from url: URL, migrate: Bool = false) throws -> (Int, Double, String, Int) {
    guard let session, let generation = try session.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "application_unavailable")
    }
    var command: [String: Any] = ["op": migrate ? "migrate_flutter_data_file" : "restore_preference_backup"]
    if migrate {
      command["source"] = url.path
      command["root"] = root.appendingPathComponent("telegram").path
      command["expected_account"] = try session.query(["op": "telegram_session"])["saved_account"] ?? NSNull()
    } else {
      command["text"] = try readBackup(url)
    }
    let result = try session.command(generation: generation, command)
    let preferences = try session.query(["op": "preferences"])
    return (result["imported"] as? Int ?? 0, preferences["volume"] as? Double ?? 70,
            preferences["repeat"] as? String ?? "off", result["library_entries"] as? Int ?? 0)
  }

  func undoPreferenceRestore() throws -> (Int, [String: Any]) {
    guard let session, let generation = try session.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "application_unavailable")
    }
    let result = try session.command(generation: generation, ["op": "undo_preference_restore"])
    return (result["undone"] as? Int ?? 0, try session.query(["op": "preferences"]))
  }

  func readLyrics(_ media: DesktopActivityMedia) throws -> LyricDocument {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    let request = lyricsRequest("saved_lyrics", media)
    let saved = try decode(session.query(request))
    guard media.telegram, let account = media.account,
          let generation = try session.query(["op": "state"])["generation"] as? UInt64 else { return saved }
    do {
      let record = try session.query(["op": "worker_lyrics", "id": media.id, "expected_account": account])
      guard let compressed = record["compressed"] as? String, let revision = record["portable_revision"] as? String,
            let text = String(data: try NativeAccountBackup.decodePortable(compressed, limit: 2 * 1024 * 1024), encoding: .utf8)
      else { return saved }
      return try decode(session.command(generation: generation, ["op": "install_synced_lyrics", "id": media.id,
        "expected_account": account, "text": text, "portable_revision": revision]))
    } catch {
      return saved
    }
  }

  func changeLyrics(_ media: DesktopActivityMedia, file: URL?) throws -> LyricDocument {
    let text = try file.map { try readBackup($0, limit: 256 * 1024) }
    return try storeLyrics(media, text: text, qrc: file?.pathExtension.lowercased() == "qrc", publish: file != nil)
  }

  func storeLyrics(_ media: DesktopActivityMedia, text: String?, qrc: Bool = false, publish: Bool = false) throws -> LyricDocument {
    guard let session, let generation = try session.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "application_unavailable")
    }
    var request = lyricsRequest("save_lyrics", media)
    request["text"] = text.map { $0 as Any } ?? NSNull()
    request["qrc"] = qrc
    request["publish"] = publish
    return try decode(session.command(generation: generation, request))
  }

  func findLyrics(_ media: DesktopActivityMedia, duration: Int64) async throws -> String? {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    let configured = try session.query(["op": "configured_lyric_sources"])
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource = 8
    let network = URLSession(configuration: configuration)
    defer { network.invalidateAndCancel() }
    for provider in configured["sources"] as? [String] ?? [] {
      var query: [String: Any] = ["op": "lyric_lookup", "source": provider,
        "title": media.title, "artist": media.artist, "duration_ms": duration]
      guard let address = try session.query(query)["url"] as? String,
            let url = URL(string: address) else { continue }
      do {
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("Auralis-Standalone", forHTTPHeaderField: "User-Agent")
        let (stream, reply) = try await network.bytes(for: request)
        guard let http = reply as? HTTPURLResponse, http.statusCode == 200, http.url == url else { continue }
        var data = Data()
        for try await byte in stream {
          guard data.count < 1024 * 1024 else { throw AuralisError(code: "lyrics_too_large") }
          data.append(byte)
        }
        query["op"] = "lyric_response"
        query["response"] = try JSONSerialization.jsonObject(with: data)
        if let text = try session.query(query)["lyrics"] as? String, !text.isEmpty { return text }
      } catch {
        try Task.checkCancellation()
      }
    }
    return nil
  }

  func translateLyrics(_ media:DesktopActivityMedia,deepL:String?) async throws -> LyricDocument? {
    if let deepL{return try await translateLyricsPass(media,deepL:deepL)}
    let preferences=try lyricPreferences()
    let first=preferences["translation_first"],fallback=preferences["translation_fallback"]
    let selected=try? selectedDeepLKey()
    if first=="deepL" || first=="deepl" {
      var result:LyricDocument?
      if let selected {result=try await translateLyricsPass(media,deepL:selected.secret)}
      if fallback != "none" {return try await translateLyricsPass(media,deepL:nil) ?? result}
      return result
    }
    let result=try await translateLyricsPass(media,deepL:nil)
    if (fallback=="deepL" || fallback=="deepl"),let selected {
      return try await translateLyricsPass(media,deepL:selected.secret) ?? result
    }
    return result
  }

  private func translateLyricsPass(_ media: DesktopActivityMedia, deepL: String?) async throws -> LyricDocument? {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    var prepare = lyricsRequest("prepare_lyric_translation", media)
    prepare["deepl"] = deepL != nil
    let plan = try session.query(prepare)
    guard let count = plan["line_count"] as? Int,
          let revision = plan["revision"] as? String, let direction = plan["direction"] as? String else {
      throw AuralisError(code: "invalid_translation_plan")
    }
    var lines = plan["translation"] as? [String] ?? Array(repeating: "", count: count)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource = 6
    let network = URLSession(configuration: configuration, delegate: WorkerRedirects(), delegateQueue: nil)
    defer { network.invalidateAndCancel() }
    let deadline = DispatchTime.now().uptimeNanoseconds + 45_000_000_000
    let trackingPath=deepLVaultURL
    let trackedKey = deepL.flatMap { secret in (try? readDeepLVault(at:trackingPath))?.keys.first{$0.secret==secret} }
    var changed = false
    for batch in plan["requests"] as? [[String: Any]] ?? [] {
      try Task.checkCancellation()
      if DispatchTime.now().uptimeNanoseconds >= deadline { break }
      guard let address = batch["url"] as? String, let url = URL(string: address),
            let indices = batch["indices"] as? [Int], let provider = batch["provider"] as? String,
            indices.contains(where: { lines[$0].isEmpty }) else { continue }
      do {
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("Auralis-Standalone", forHTTPHeaderField: "User-Agent")
        var submitted: Int64=0
        if let deepL, var body = batch["body"] as? [String: Any] {
          let texts=body["text"] as? [String] ?? []
          submitted=Int64(texts.reduce(0){$0+$1.unicodeScalars.count})
          if let key=trackedKey {
            guard trackingPath==deepLVaultURL,try readDeepLVault(at:trackingPath).keys.contains(where:{$0.id==key.id}) else{break}
            if deepLRateLimited[key.id].map({$0>Date()}) == true {break}
            if let quota=deepLQuota[key.id],submitted>max(0,quota.limit-quota.used){deepLIssues[key.id]="This request exceeds the remaining account quota.";break}
          }
          body["show_billed_characters"]=true
          request.httpMethod = "POST"
          request.setValue("DeepL-Auth-Key \(deepL)", forHTTPHeaderField: "Authorization")
          request.setValue("application/json", forHTTPHeaderField: "Content-Type")
          request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let key=trackedKey {recordDeepL(key.id,at:trackingPath,submitted:submitted,requests:1)}
        let (stream, reply) = try await network.bytes(for: request)
        guard let http = reply as? HTTPURLResponse,http.url==url else{continue}
        if let key=trackedKey,http.statusCode==429 {
          deepLRateLimited[key.id]=Date().addingTimeInterval(30);deepLIssues[key.id]="DeepL is receiving too many requests.";break
        }
        if let key=trackedKey,http.statusCode==456 {
          if let quota=deepLQuota[key.id]{deepLQuota[key.id]=(quota.limit,quota.limit)}
          deepLIssues[key.id]="Account quota exhausted.";break
        }
        guard http.statusCode==200 else{continue}
        var data = Data()
        for try await byte in stream {
          guard data.count < 1024 * 1024 else { throw AuralisError(code: "translation_too_large") }
          data.append(byte)
        }
        let response = try JSONSerialization.jsonObject(with: data)
        let result = try session.query(["op": "lyric_translation_response", "provider": provider,
                                        "count": indices.count, "response": response])
        if let translations = result["lines"] as? [String] {
          if let key=trackedKey {
            let entries=(response as? [String:Any])?["translations"] as? [[String:Any]] ?? []
            let texts=(batch["body"] as? [String:Any])?["text"] as? [String] ?? []
            let billed=entries.enumerated().reduce(Int64(0)){sum,item in
              let reported=item.element["billed_characters"] as? Int64
              let estimate=item.offset<texts.count ? Int64(texts[item.offset].unicodeScalars.count):0
              let value=reported.map{max(0,$0)} ?? estimate
              return min(Int64.max-value,sum)+value
            }
            recordDeepL(key.id,at:trackingPath,billed:billed,segments:Int64(translations.count))
          }
          for (index, translated) in zip(indices, translations) where lines[index].isEmpty {
            lines[index] = translated
            changed = true
          }
        }
      } catch {
        try Task.checkCancellation()
      }
    }
    if !changed {
      return lines.contains(where: { !$0.isEmpty }) ? try readLyrics(media) : nil
    }
    guard let generation = try session.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "application_unavailable")
    }
    var request = lyricsRequest("save_lyric_translation", media)
    request["revision"] = revision
    request["direction"] = direction
    request["lines"] = lines
    return try decode(session.command(generation: generation, request))
  }

  private func lyricsRequest(_ op: String, _ media: DesktopActivityMedia) -> [String: Any] {
    ["op": op, "id": media.id, "telegram": media.telegram,
     "expected_account": media.account.map { $0 as Any } ?? NSNull()]
  }

  func queueDestination(_ ticket: LibraryModel.Ticket, step: Int, repeatMode: String, automatic: Bool) throws -> Int? {
    guard let session else { throw AuralisError(code: "application_unavailable") }
    return try session.query(["op": "queue_destination", "count": ticket.count, "selected": ticket.selected,
                              "step": step, "repeat": repeatMode, "automatic": automatic])["index"] as? Int
  }

  func setRepeat(_ mode: String) throws { try write(["op": "set_repeat", "repeat": mode]) }

  func visualizerSettings() throws -> [String: Any] {
    try session?.query(["op": "visualizer_settings"]) ?? [:]
  }

  func saveVisualizerSetting(_ key: String, _ value: Any) throws {
    try write(["op": "set_visualizer_preference", "key": key, "value": value])
  }

  func videoSpeed() throws -> Double {
    try session?.query(["op": "preferences"])["video_speed"] as? Double ?? 1
  }

  func saveVolume(_ volume: Double) throws { try write(["op": "set_volume", "volume": volume]) }

  @discardableResult
  private func write(_ request: [String: Any]) throws -> [String: Any] {
    guard let session, let generation = try session.query(["op": "state"])["generation"] as? UInt64 else {
      throw AuralisError(code: "application_unavailable")
    }
    return try session.command(generation: generation, request)
  }

  private func index(_ source: LibraryModel.Source, _ request: [String: Any], account: String? = nil) throws -> [String: Any] {
    let repository = root.appendingPathComponent("telegram", isDirectory: true).path
    if source.saved {
      guard let session, let generation = try session.query(["op": "state"])["generation"] as? UInt64 else {
        throw AuralisError(code: "application_unavailable")
      }
      return try session.command(generation: generation, ["op": "desktop_saved_library", "root": repository,
        "account": account.map { $0 as Any } ?? NSNull(), "request": request])
    }
    return try AuralisSession.mediaIndex(root: repository, request: ["op": "device", "request": request])
  }

  private func decode<T: Decodable>(_ object: [String: Any]) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object))
  }
}


private struct DesktopUpdate: Sendable {
  let version: String
  let url: URL
  let size: Int64
  let sha256: String
}

private final class UpdateTransfer: NSObject, URLSessionDownloadDelegate {
  let size: Int64

  init(size: Int64) { self.size = size }

  static func trusted(_ url: URL) -> Bool {
    url.scheme == "https" && (url.port == nil || url.port == 443) && url.user == nil &&
      ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(url.host ?? "")
  }

  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(request.url.map(Self.trusted) == true ? request : nil)
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                  totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
    if totalBytesWritten > size || (totalBytesExpectedToWrite >= 0 && totalBytesExpectedToWrite != size) {
      downloadTask.cancel()
    }
  }

  func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

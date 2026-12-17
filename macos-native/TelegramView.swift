import AppKit
import Darwin
import Security
import SwiftUI
import UniformTypeIdentifiers

struct TelegramView: View {
  private struct Channel: Identifiable, Decodable, Equatable {
    let id: Int64
    let title: String
  }
  private struct Track: Identifiable, Decodable {
    let id: String
    let title: String
    let artist: String?
    let album: String?
    let members: Int?

    func activity(video: Bool, account: String?) -> DesktopActivityMedia {
      DesktopActivityMedia(id: id, title: title, artist: artist ?? "", telegram: true, video: video, account: account)
    }
  }

  let play: (URL, DesktopActivityMedia?) async -> Void
  let stopped: (Bool) -> Void
  let worker: TelegramWorker
  let tmdbMatch: (String, Int?) async -> [String: Any]?
  var embedded = false
  var initialVideo = false
  var onClose: (() -> Void)? = nil
  @Environment(\.dismiss) private var dismiss

  private func closeView() {
    if let onClose { onClose() } else { dismiss() }
  }
  @State private var streamToken: String?
  @State private var streamMedia: DesktopActivityMedia?
  @State private var savedMedia: DesktopActivityMedia?
  @State private var apiId = ""
  @State private var apiHash = ""
  @State private var challenge = ""
  @State private var channels: [Channel] = []
  @State private var showHiddenChannels = false
  @State private var hiddenChannels: Set<Int64> = []
  @State private var preferredChannels: [Int64] = []

  private var visibleChannels: [Channel] {
    let usable = channels.filter { showHiddenChannels || !hiddenChannels.contains($0.id) }
    return usable.enumerated().sorted { left, right in
      let l = preferredChannels.firstIndex(of: left.element.id) ?? Int.max
      let r = preferredChannels.firstIndex(of: right.element.id) ?? Int.max
      return l == r ? left.offset < right.offset : l < r
    }.map(\.element)
  }
  @State private var selected: Int64?
  @State private var musicMembership: String?
  @State private var playlistCover: NSImage?
  @State private var playlistNames: [String] = []
  @State private var items: [Track] = []
  @State private var track: String?
  @State private var status = "Disconnected"
  @State private var video = false
  @State private var connected = false
  @State private var account: String?
  @State private var busy = false
  @State private var pending = false
  @State private var downloading = false
  @State private var path: String?
  @State private var saved = false
  @State private var editing = false
  @State private var editTitle = ""
  @State private var editArtist = ""
  @State private var editAlbum = ""
  @State private var offset = 0
  @State private var catalogueRevision: Int64?
  @State private var catalogueProjection: String?
  @State private var catalogueGroup: String?
  @State private var seriesTicket: UInt64?
  @State private var seriesRevision: Int64?
  @State private var seriesLabels: [String] = []
  @State private var edition = -1
  @State private var count = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        TextField("Telegram API ID", text: $apiId)
        SecureField("Telegram API hash", text: $apiHash)
        Button("Connect") { Task { await connect() } }.disabled(connected || busy)
      }
      Text(status).foregroundStyle(.secondary)
      HStack {
        SecureField("Phone number, code, email, or password", text: $challenge)
        Button("Continue Sign-in") { Task {
          let value = challenge
          challenge = ""
          await perform(["action": "submit", "value": value])
        } }
        .disabled(!connected || busy || pending || challenge.isEmpty)
        Button("Sign Out") { Task { await perform(["action": "sign_out"]) } }
          .disabled(!connected || busy || pending)
      }
      HStack {
        Button("Find Channels") { Task { await perform(["action": "discover"]) } }
        Picker("Channel", selection: $selected) {
          Text("Choose Channel").tag(nil as Int64?)
          ForEach(visibleChannels) { Text($0.title).tag(Optional($0.id)) }
        }
        Toggle("Video", isOn: $video)
      }
      .disabled(!connected)
      .onChange(of: selected) { _ in reset() }
      .onChange(of: video) { _ in reset() }
      Toggle("Show hidden channels", isOn: $showHiddenChannels)
      .onChange(of: showHiddenChannels) { _ in
        if !visibleChannels.contains(where: { $0.id == selected }) { selected = visibleChannels.first?.id }
      }
      .task(id: (account ?? "") + ":" + String(video)) {
        guard let owner = account else {
          hiddenChannels = []
          preferredChannels = []
          return
        }
        let mode = video
        let policy = try? await worker.channelPreferences(account: owner, video: mode)
        if account == owner && video == mode {
          hiddenChannels = Set(policy?.hidden ?? [])
          preferredChannels = policy?.preferred ?? []
          if !visibleChannels.contains(where: { $0.id == selected }) { selected = visibleChannels.first?.id }
        }
      }
      if video && !saved {
        Button("Browse Video Collections") { Task {
          guard let revision = await worker.catalogueRevision() else { return }
          clearCatalogue()
          catalogueRevision = revision
          seriesTicket = nil
          await browse(next: false)
        } }.disabled(items.isEmpty || busy)
        Button("Refresh Collection Matches") { Task { await refreshCatalogueProviders() } }
          .disabled(items.isEmpty || busy)
        Button("Browse Video Seasons") { Task { await prepareSeries() } }
          .disabled(items.isEmpty || busy)
        if seriesTicket != nil {
          Picker("Season or edition", selection: $edition) {
            Text("All editions").tag(-1)
            ForEach(Array(seriesLabels.enumerated()), id: \.offset) { label in
              Text(label.element).tag(label.offset)
            }
          }
          .onChange(of: edition) { _ in Task { await browse(next: false) } }
        }
      }
      if !video && !saved {
        Picker("Music collection", selection: $musicMembership) {
          Text("All Music").tag(nil as String?)
          Text("Favorites").tag(Optional(""))
          ForEach(playlistNames, id: \.self) { title in
            Text("Playlist · \(title)").tag(Optional(title))
          }
        }
        .disabled(!connected || busy)
        .onChange(of: musicMembership) { _ in reset() }
        if let name = musicMembership, !name.isEmpty, let owner = account {
          HStack {
            if let playlistCover {
              Image(nsImage: playlistCover).resizable().scaledToFit().frame(width: 48, height: 48)
            }
            Button("Set Cover…") { Task {
              let picker = NSOpenPanel()
              picker.allowedContentTypes = [.png, .jpeg]
              guard picker.runModal() == .OK, let url = picker.url else { return }
              do {
                try await worker.setPlaylistCover(name, account: owner, url: url)
                await readPlaylistCover(name, account: owner)
              } catch { status = "The playlist cover could not be saved." }
            } }
            if playlistCover != nil {
              Button("Remove Cover") { Task {
                do {
                  try await worker.setPlaylistCover(name, account: owner, url: nil)
                  await readPlaylistCover(name, account: owner)
                } catch { status = "The playlist cover could not be removed." }
              } }
            }
          }
          .task(id: owner + ":" + name) { await readPlaylistCover(name, account: owner) }
        }

      }
      HStack {
        Button("Index Channel") {
          guard let selected else { return }
          Task { await perform(["action": "publish", "chat": selected, "video": video]) }
        }
        .disabled(selected == nil || busy || pending)
        Button("Show Indexed Media") { Task { saved = false; reset(); await browse(next: false) } }
          .disabled(selected == nil || busy || pending)
        Button("Show Saved Files") { Task { saved = true; await browse(next: false) } }
          .disabled(!connected || busy || pending)
      }
      List(items, selection: $track) { item in
        HStack(spacing: 12) {
          Image(systemName: video ? "film" : "music.note")
            .frame(width: 42, height: 42)
            .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
          VStack(alignment: .leading, spacing: 4) {
            Text(item.title).fontWeight(.semibold).lineLimit(2)
            if let artist = item.artist, !artist.isEmpty { Text(artist).font(.caption).foregroundStyle(.secondary) }
          }
          Spacer()
        }.padding(.vertical, 5).tag(item.id)
      }
      HStack {
        Button("Edit Music…") {
          guard let item = items.first(where: { $0.id == track }) else { return }
          editTitle = item.title
          editArtist = item.artist ?? ""
          editAlbum = item.album ?? ""
          editing = true
        }.disabled(video || saved || track == nil || busy || pending)
        Button("Next Page") { Task { await browse(next: true) } }
          .disabled(busy || pending || offset + 64 >= count)
        Button(items.first(where: { $0.id == track })?.members != nil ? "Open Collection" :
               saved ? "Play Selection" : "Save Selected File") { Task {
          guard let track, let item = items.first(where: { $0.id == track }) else { return }
          if item.members != nil {
            catalogueGroup = item.id
            await browse(next: false)
            return
          }
          let media = item.activity(video: video, account: account)
          if saved {
            let request: [String: Any] = ["action": "saved_path", "video": video, "id": track]
            if let result = try? await worker.call(request), let path = result["path"] as? String {
              await play(URL(fileURLWithPath: path), media)
              closeView()
            } else { status = "The saved file is unavailable." }
            return
          }
          guard let selected, let message = track.split(separator: ":").last.flatMap({ Int64($0) }) else { return }
          await perform(["action": "save", "chat": selected, "message": message, "video": video])
        } }
        .disabled((!saved && selected == nil) || track == nil || busy || pending)
        Button("Stream Selection") { Task {
          guard !saved, let selected, let track,
                let message = track.split(separator: ":").last.flatMap({ Int64($0) }) else { return }
          var bytes = [UInt8](repeating: 0, count: 32)
          let random = bytes.withUnsafeMutableBytes { raw in
            SecRandomCopyBytes(kSecRandomDefault, raw.count, raw.baseAddress!)
          }
          guard random == errSecSuccess else { status = "Could not start the stream."; return }
          let token = bytes.map { String(format: "%02x", $0) }.joined()
          streamToken = token
          streamMedia = items.first(where: { $0.id == track })?.activity(video: video, account: account)
          var request: [String: Any] = ["action": "stream", "chat": selected, "message": message,
                                       "video": video, "token": token]
          let remoteRevision = await worker.musicStreamRevision()
          let pinnedRevision = (catalogueRevision ?? seriesRevision).map { [$0] } ?? remoteRevision
          if let position = items.firstIndex(where: { $0.id == track }), let revision = pinnedRevision {
            let random = bytes.withUnsafeMutableBytes { raw in
              SecRandomCopyBytes(kSecRandomDefault, raw.count, raw.baseAddress!)
            }
            guard random == errSecSuccess else { status = "Could not start the stream."; return }
            request["queue"] = ["position": offset + position, "revision": revision,
              "membership": video ? NSNull() : musicMembership as Any? ?? NSNull(),
              "series_ticket": seriesTicket as Any? ?? NSNull(), "edition": edition >= 0 ? edition as Any : NSNull(),
              "projection": catalogueProjection as Any? ?? NSNull(),
              "seed": bytes.map { String(format: "%02x", $0) }.joined()]
          }
          await perform(request)
        } }
        .disabled(saved || selected == nil || track == nil || busy || pending ||
                  items.first(where: { $0.id == track })?.members != nil)
        if downloading {
          Button("Cancel Download") { Task { await perform(["action": "cancel_download"]) } }
            .disabled(busy)
        }
        Button("Resume Shared Music Queue") { Task {
          guard let owner = account else { return }
          do {
            guard let queue = try await worker.portableMusicQueue(account: owner),
                  let tracks = queue["tracks"] as? [[String: Any]],
                  let selection = queue["selected"] as? Int, tracks.indices.contains(selection),
                  let id = tracks[selection]["id"] as? String, account == owner else {
              status = "There is no shared music queue."
              return
            }
            var bytes = [UInt8](repeating: 0, count: 64)
            guard bytes.withUnsafeMutableBytes({ raw in
              SecRandomCopyBytes(kSecRandomDefault, raw.count, raw.baseAddress!)
            }) == errSecSuccess else { return }
            let token = bytes.prefix(32).map { String(format: "%02x", $0) }.joined()
            let seed = bytes.suffix(32).map { String(format: "%02x", $0) }.joined()
            streamToken = token
            streamMedia = DesktopActivityMedia(id: id, title: tracks[selection]["title"] as? String ?? "",
              artist: tracks[selection]["artist"] as? String ?? "", telegram: true, video: false, account: owner)
            await perform(["action": "resume_music", "queue": queue, "token": token, "seed": seed])
          } catch { status = "The shared queue could not be opened." }
        } }.disabled(!connected || busy || pending)
        Button("Stop Stream") { Task {
          streamToken = nil
          await perform(["action": "stop_stream"])
          stopped(false)
        } }.disabled(!connected)
        Button("Play Saved File") { Task {
          guard let path else { return }
          await play(URL(fileURLWithPath: path), savedMedia)
          closeView()
        } }
        .disabled(path == nil)
        Spacer()
        Button("Close") { closeView() }
      }
    }
    .padding(20)
    .frame(width: embedded ? nil : 720, height: embedded ? nil : 580)
    .sheet(isPresented: $editing) {
      NativeDialogCard(title:"Edit music details",palette:.initial,width:440) {
        VStack(alignment:.leading,spacing:10) {
          TextField("Title",text:$editTitle)
          TextField("Artist",text:$editArtist)
          TextField("Album",text:$editAlbum)
        }
      } actions:{
        HStack(spacing:8) {
          Button("Restore Original"){Task {await saveMusicEdit(restore:true)}}.buttonStyle(NativeDialogActionStyle(palette:.initial))
          Button("Cancel"){editing=false}.buttonStyle(NativeDialogActionStyle(palette:.initial))
          Button("Save"){Task {await saveMusicEdit(restore:false)}}.buttonStyle(NativeDialogActionStyle(palette:.initial,primary:true))
            .disabled(editTitle.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
      }
    }
    .task {
      while !Task.isCancelled {
        do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { break }
        if connected, catalogueRevision != nil, catalogueGroup == nil {
          await refreshCatalogueProviders(scheduled: true)
        }
      }
    }
    .task {
      video = initialVideo
      if let snapshot = try? await worker.call(["action": "poll"]) { apply(snapshot) }
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 450_000_000)
        if connected && !Task.isCancelled { await perform(["action": "poll"]) }
      }
    }

  }

  private func clearCatalogue() {
    catalogueRevision = nil
    catalogueProjection = nil
    catalogueGroup = nil
  }

  private func reset() {
    clearCatalogue()
    seriesTicket = nil
    seriesRevision = nil
    seriesLabels = []
    edition = -1
    items = []
    track = nil
    offset = 0
    count = 0
  }

  private func connect() async {
    let hash = apiHash.trimmingCharacters(in: .whitespacesAndNewlines)
    apiHash = ""
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let snapshot = try await worker.open(apiId: UInt32(apiId), apiHash: hash)
      apply(snapshot)
    } catch { status = "Could not connect. Check Telegram credentials and the bundled TDLib." }
  }

  private func perform(_ request: [String: Any]) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do { apply(try await worker.call(request)) }
    catch { status = "Telegram could not complete this action." }
  }

  private func saveMusicEdit(restore: Bool) async {
    guard !video, !saved, let selected, let track else { return }
    editing = false
    let text: (String) -> Any = { value in
      if restore { return NSNull() }
      return String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(512))
    }
    await perform(["action": "edit_music", "chat": selected, "id": track,
                   "title": text(editTitle), "artist": text(editArtist), "album": text(editAlbum)])
    await browse(next: false)
  }

  private func browse(next: Bool) async {
    guard !busy, saved || selected != nil else { return }
    let chat = selected
    let useSaved = saved
    let previousAccount = account
    busy = true
    defer { busy = false }
    let mode = video
    let start = next ? offset + 64 : 0
    do {
      var membership = mode || useSaved ? nil : musicMembership
      if start == 0 && !mode && !useSaved {
        let collections = try await worker.call(["action": "music_collections"])
        guard account == previousAccount, connected else { return }
        playlistNames = collections["names"] as? [String] ?? []
        if let name = membership, !name.isEmpty, !playlistNames.contains(name) {
          membership = nil
          musicMembership = nil
        }
      }
      let response: [String: Any]
      if mode, !useSaved, let chat, let revision = catalogueRevision {
        response = try await worker.call(["action": "catalogue_page", "chat": chat, "revision": revision,
          "offset": start, "group": catalogueGroup as Any? ?? NSNull(),
          "projection": catalogueProjection as Any? ?? NSNull()])
      } else if mode, !useSaved, let chat, let ticket = seriesTicket, let revision = seriesRevision {
        response = try await worker.call(["action": "series_page", "chat": chat, "ticket": ticket,
          "revision": revision, "edition": edition >= 0 ? edition as Any : NSNull(), "offset": start])
      } else {
        response = try await worker.browse(chat: useSaved ? nil : chat, video: mode, offset: start,
                                           membership: membership)
      }
      guard account == previousAccount, connected, (useSaved || chat == selected),
            mode == video, mode || useSaved || membership == musicMembership else { return }
      if response["stale"] as? Bool == true {
        reset()
        status = "The channel changed. Open the first page again."
        return
      }
      items = try decode(response["rows"] ?? [])
      if let projection = response["projection"] as? String { catalogueProjection = projection }
      offset = start
      count = response["count"] as? Int ?? 0
      track = nil
    } catch { status = "Could not read the indexed channel." }
  }

  @MainActor private func readPlaylistCover(_ name: String, account owner: String) async {
    let bytes = try? await worker.playlistCover(name, account: owner)
    guard musicMembership == name, account == owner else { return }
    playlistCover = bytes.flatMap { NSImage(data: $0) }
  }

  private func refreshCatalogueProviders(scheduled: Bool = false) async {
    guard video, !saved, !busy, let chat = selected, let owner = account,
          let revision = await worker.catalogueRevision() else { return }
    busy = true
    defer { busy = false }
    do {
      var updated = 0
      var result: [String: Any] = [:]
      while !Task.isCancelled && account == owner && selected == chat && video && !saved {
        let plan = try await worker.call(["action": "catalogue_refresh_plan", "chat": chat,
          "revision": revision, "expected_account": owner, "scheduled": scheduled])
        if plan["due"] as? Bool == false { return }
        var results: [String: [String: Any]] = [:]
        for candidate in plan["candidates"] as? [[String: Any]] ?? [] {
          guard let title = candidate["title"] as? String, let id = candidate["id"] as? String else { continue }
          guard account == owner, selected == chat, video, !saved else { busy = false; return }
          let year = candidate["year"] as? Int
          let anime = try await worker.catalogueAnime(title: year.map { "\(title) (\($0))" } ?? title)
          let tmdb: [String: Any]?
          if anime?["base"] is NSNumber { tmdb = nil } else { tmdb = await tmdbMatch(title, year) }
          guard anime != nil || tmdb != nil else {
            busy = false
            status = "Collection refresh paused. Refresh again to continue."
            return
          }
          results[id] = try await worker.catalogueEvidence(tmdb: tmdb, anime: anime)
        }
        guard account == owner, selected == chat, video, !saved else { busy = false; return }
        result = try await worker.call(["action": "catalogue_refresh_commit", "chat": chat, "revision": revision,
          "expected_account": owner, "offset": plan["offset"] ?? 0, "results": results])
        updated += result["updated"] as? Int ?? 0
        let next = result["next"] as? Int ?? 0
        let total = result["total"] as? Int ?? 0
        status = "Refreshing collection matches · \(next) of \(total)"
        if next >= total { break }
        try await Task.sleep(nanoseconds: 2_000_000_000)
      }
      busy = false
      guard account == owner, selected == chat, video, !saved else { return }
      clearCatalogue()
      catalogueRevision = revision
      catalogueProjection = result["projection"] as? String
      seriesTicket = nil
      await browse(next: false)
      status = "Matched \(updated) collections. Checked \(result["next"] as? Int ?? 0) of \(result["total"] as? Int ?? 0)."
    } catch {
      busy = false
      status = "Could not refresh collection matches."
    }
  }

  private func prepareSeries() async {
    guard let chat = selected, let name = channels.first(where: { $0.id == chat })?.title,
          video, !busy else { return }
    do {
      clearCatalogue()
      let result = try await worker.prepareSeries(chat: chat, title: name)
      guard selected == chat, video else { return }
      seriesLabels = (result["editions"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
      seriesTicket = result["ticket"] as? UInt64
      seriesRevision = result["revision"] as? Int64
      edition = -1
      await browse(next: false)
    } catch { status = "Could not open seasons for this channel." }
  }

  private func decode<T: Decodable>(_ object: Any) throws -> T {
    try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object))
  }

  private func apply(_ result: [String: Any]) {
    let state = result["state"] as? String ?? ""
    connected = state != "authorizationStateClosed"
    let nextAccount = result["account"] as? String
    if nextAccount != account || !connected {
      playlistNames = []
      musicMembership = nil
    }
    account = nextAccount
    if !connected {
      reset()
      streamToken = nil
      if result["signed_out"] as? Bool == true { stopped(true) }
    }
    pending = result["busy"] as? Bool ?? false
    let download = result["download"] as? [String: Any]
    downloading = connected && download != nil
    let updated: [Channel] = (try? decode(result["channels"] ?? [])) ?? []
    if channels != updated {
      channels = updated
      if !visibleChannels.contains(where: { $0.id == selected }) { selected = visibleChannels.first?.id }
    }
    path = result["saved_path"] as? String
    if let raw = result["saved_media"] as? [String: Any],
       let media: Track = try? decode(raw), let isVideo = raw["video"] as? Bool {
      savedMedia = media.activity(video: isVideo, account: account)
    } else {
      savedMedia = nil
    }
    if let token = streamToken, let text = result["stream_url"] as? String,
       let url = URL(string: text), url.path == "/\(token)/media" {
      streamToken = nil
      Task { await play(url, streamMedia); closeView() }
    }
    if let error = result["error"] as? String {
      status = error == "telegram_download_stalled" ? "Download stalled. Select the file to retry." : "Telegram request failed."
      return
    }
    if let download {
      let bytes = download["bytes"] as? UInt64 ?? 0
      if let size = download["size"] as? UInt64, size > 0 {
        status = "Downloading… " + String(min(99, Int(Double(min(bytes, size)) * 100 / Double(size)))) + "%"
      } else {
        status = bytes == 0 ? "Preparing download…" : "Downloading… " + String(bytes / 1024) + " KB"
      }
      return
    }
    if pending { status = "Working…"; return }
    if path != nil { status = "File saved to your Telegram account’s downloads."; return }
    switch state {
    case "authorizationStateReady": status = "Connected to Telegram"
    case "authorizationStateWaitPhoneNumber": status = "Enter your phone number with country code."
    case "authorizationStateWaitCode": status = "Enter the code from Telegram."
    case "authorizationStateWaitPassword": status = "Enter your Telegram password."
    case "authorizationStateWaitEmailAddress": status = "Enter your Telegram email address."
    case "authorizationStateWaitEmailCode": status = "Enter the code from your email."
    case "authorizationStateClosed": status = "Disconnected"
    default: status = "Connecting to Telegram…"
    }
  }
}

struct DesktopHomeMix: Decodable, Sendable {
  struct Track: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let artist: String
  }
  let account: String
  let tracks: [Track]
  let familiar: Bool
}

actor TelegramWorker {
  private let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Auralis Standalone", isDirectory: true)
  private var core: AuralisSession?
  private var transportOpen = false
  private var revision: Any?
  private var disconnected: Bool?
  private var closedSnapshot: [String: Any]?

  func attach(_ core: AuralisSession) {
    self.core = core
  }

  func readyForSetup() -> Bool {
    transportOpen && ((try? call(["action":"poll"]))?["state"] as? String == "authorizationStateReady")
  }

  private func cacheRoot() throws -> (URL,String) {
    guard let core,let account=try core.query(["op":"telegram_session"])["saved_account"] as? String,
          account.count==64, account.allSatisfy({$0.isASCII && $0.isHexDigit}) else {
      throw AuralisError(code:"telegram_unavailable")
    }
    let path=root.appendingPathComponent("telegram/accounts/\(account)/cache",isDirectory:true)
    guard path.standardizedFileURL.path==path.resolvingSymlinksInPath().standardizedFileURL.path else {
      throw AuralisError(code:"invalid_cache_path")
    }
    return (path,account)
  }

  func cacheEntries(video:Bool,protected:Bool) throws -> [NativeCacheEntry] {
    guard let (folder,account)=try? cacheRoot() else {return []}
    let keys:Set<URLResourceKey>=[.isRegularFileKey,.isSymbolicLinkKey,.isDirectoryKey,.fileSizeKey,.contentModificationDateKey]
    let folders:[String:NativeCacheEntry.Category]=video
      ? ["videos":.playback,"video":.playback,"thumbnails":.videoThumbnails,"video_thumbnails":.videoThumbnails]
      : ["music":.playback,"audio":.playback,"audios":.playback,"photos":.artwork]
    let snapshot=transportOpen ? try? call(["action":"poll"]) : nil
    let inUse=protected || snapshot?["busy"] as? Bool==true || snapshot?["stream_url"] as? String != nil
    var result:[NativeCacheEntry]=[]
    for (directory,category) in folders {
      let base=folder.appendingPathComponent(directory,isDirectory:true)
      guard base.standardizedFileURL.path==base.resolvingSymlinksInPath().standardizedFileURL.path,
            let enumerator=FileManager.default.enumerator(at:base,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles]) else{continue}
      for case let file as URL in enumerator {
        guard let values=try? file.resourceValues(forKeys:keys) else{continue}
        if values.isSymbolicLink==true {enumerator.skipDescendants();continue}
        guard values.isRegularFile==true,let size=values.fileSize,size>=0 else{continue}
        result.append(NativeCacheEntry(url:file,account:account,category:category,bytes:Int64(size),
            modified:values.contentModificationDate,inUse:inUse))
      }
    }
    return result.sorted{$0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending}
  }

  func removeCache(_ entries:[NativeCacheEntry]) throws -> Int {
    guard !entries.isEmpty else{return 0}
    let (folder,account)=try cacheRoot()
    guard entries.allSatisfy({$0.account==account && !$0.inUse && $0.record==nil && $0.url != nil}) else{throw AuralisError(code:"cache_account_changed")}
    let wasOpen=transportOpen
    if wasOpen {
      let current=try call(["action":"poll"])
      guard current["state"] as? String=="authorizationStateReady",current["busy"] as? Bool==false,
            current["stream_url"] as? String==nil else{throw AuralisError(code:"cache_in_use")}
      transportOpen=false
      do { _ = try command(["op":"desktop_telegram","request":["action":"suspend_for_backup"]]) }
      catch {resumeIfSaved();throw error}
    }
    defer { if wasOpen {resumeIfSaved()} }
    let fresh=try cacheEntries(video:false,protected:false)+cacheEntries(video:true,protected:false)
    let valid=Dictionary(fresh.map{($0.id,$0)},uniquingKeysWith:{ first,_ in first })
    var count=0
    for item in entries {
      guard let current=valid[item.id],let url=current.url,current.account==account,current.bytes==item.bytes,
            current.modified==item.modified,url.path.hasPrefix(folder.path+"/"),
            url.resolvingSymlinksInPath().path==url.path else{continue}
      do { try FileManager.default.removeItem(at:url);count+=1 } catch {continue}
    }
    return count
  }

  func resumeIfSaved() {
    guard !transportOpen, core != nil,
          FileManager.default.fileExists(atPath: root.appendingPathComponent("credentials.aesgcm").path) else { return }
    _ = try? open(apiId: nil, apiHash: "")
  }

  func exportAccount(to url: URL, password: String, sections: [String]? = nil) throws {
    guard let core, let account = try core.query(["op": "telegram_session"])["saved_account"] as? String else {
      throw AuralisError(code: "telegram_unavailable")
    }
    let credentials = try KeychainVault.readTelegramVault(in: root)
    let telegramRoot = root.appendingPathComponent("telegram", isDirectory: true)
    let database = telegramRoot.appendingPathComponent("accounts").appendingPathComponent(account)
      .appendingPathComponent("database")
    let stamp = ISO8601DateFormatter().string(from: Date())
    var request:[String:Any] = ["op": "export_account_data", "root": telegramRoot.path, "device_seed": NativeWorker.nonce(),
                               "expected_account": account, "created_at": stamp]
    if let sections {request["op"]="export_selected_backup";request["sections"]=sections}
    let data = try core.query(request)
    guard let backup = data["text"] as? String else { throw AuralisError(code: "account_backup_unavailable") }
    let payload: String
    do {
      defer {
        transportOpen = false
        resumeIfSaved()
      }
      _ = try command(["op": "desktop_telegram", "request": ["action": "suspend_for_backup"]])
      let result = try core.query(["op": "capture_account_backup", "database": database.path,
        "backup": backup, "credentials": JSONSerialization.jsonObject(with: credentials), "include_native": sections == nil])
      guard let text = result["payload"] as? String else { throw AuralisError(code: "account_backup_unavailable") }
      payload = text
    }
    let encrypted = try NativeAccountBackup(core).seal(payload, password: password)
    try encrypted.write(to: url, atomically: true, encoding: .utf8)
  }

  func handoverInstalled(from source: URL) throws -> Int {
    guard !transportOpen else { throw AuralisError(code: "telegram_already_connected") }
    let lease = try FileHandle(forUpdating: source.appendingPathComponent("session.lock"))
    defer { try? lease.close() }
    guard Darwin.lockf(lease.fileDescriptor, F_TLOCK, 0) == 0 else {
      throw AuralisError(code: "close_flutter_before_handover")
    }
    var credentials = try KeychainVault.readTelegramVault(in: source)
    defer { credentials.resetBytes(in: 0..<credentials.count) }
    guard let value = String(data: credentials, encoding: .utf8) else {
      throw AuralisError(code: "invalid_telegram_vault")
    }
    let transfer = try command(["op": "handover_installed_account", "source": source.path,
                                "target": root.path, "credentials": value])
    do {
      try KeychainVault.storeTelegramVault(in: root, plaintext: credentials)
    } catch {
      if !FileManager.default.fileExists(atPath: root.appendingPathComponent("credentials.aesgcm").path) {
        for path in (transfer["created"] as? [String] ?? []).reversed() {
          try? FileManager.default.removeItem(atPath: path)
        }
      }
      throw error
    }
    _ = try open(apiId: nil, apiHash: "")
    guard let settings = transfer["settings"] as? String, let account = transfer["account"] as? String else {
      throw AuralisError(code: "invalid_telegram_handover")
    }
    let merge = try command(["op": "migrate_flutter_data_file", "source": settings,
      "root": root.appendingPathComponent("telegram").path, "expected_account": account])
    return merge["library_entries"] as? Int ?? 0
  }

  func restoreAccount(from url: URL, password: String) throws {
    guard let core else { throw AuralisError(code: "application_unavailable") }
    let payload = try NativeAccountBackup(core).open(url, password: password)
    let inspected = try core.query(["op": "inspect_account_backup", "payload": payload])
    guard let backup = inspected["backup"] as? String else { throw AuralisError(code: "invalid_account_backup") }
    let telegramRoot = root.appendingPathComponent("telegram")
    let selected = try core.query(["op": "telegram_session"])["saved_account"] as? String
    if let account = inspected["account"] as? String, account != selected {
      let vault = root.appendingPathComponent("credentials.aesgcm")
      guard !FileManager.default.fileExists(atPath: vault.path) else {
        throw AuralisError(code: "existing_telegram_vault")
      }
      let database = telegramRoot.appendingPathComponent("accounts").appendingPathComponent(account)
        .appendingPathComponent("database")
      let installation = try command(["op": "install_account_backup", "payload": payload,
                                       "account": account, "database": database.path])
      guard let credentials = installation["credentials"] as? String else { throw AuralisError(code: "invalid_account_backup") }
      do { try KeychainVault.storeTelegramVault(in: root, plaintext: Data(credentials.utf8)) }
      catch {
        if !FileManager.default.fileExists(atPath: vault.path) { try? FileManager.default.removeItem(at: database) }
        throw error
      }
      _ = try open(apiId: nil, apiHash: "")
    }
    let account = try core.query(["op": "telegram_session"])["saved_account"] ?? NSNull()
    _ = try command(["op": "restore_account_data", "text": backup,
                     "root": telegramRoot.path, "expected_account": account,
                     "artifacts": inspected["native"] ?? NSNull()])
  }

  func pollInBackground() -> Bool? {
    if transportOpen { _ = try? call(["action": "poll"]) }
    let result = disconnected
    disconnected = nil
    return result
  }

  func open(apiId: UInt32?, apiHash: String) throws -> [String: Any] {
    guard core != nil else { throw AuralisError(code: "application_unavailable") }
    if transportOpen { return try call(["action": "poll"]) }
    let credentials: Data
    if FileManager.default.fileExists(atPath: root.appendingPathComponent("credentials.aesgcm").path) {
      credentials = try KeychainVault.readTelegramVault(in: root)
    } else {
      guard let apiId, apiHash.count == 32 else { throw AuralisError(code: "telegram_identity_required") }
      var key = Data(count: 32)
      let random = key.withUnsafeMutableBytes { bytes in
        SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
      }
      guard random == errSecSuccess else { throw AuralisError(code: "random_unavailable") }
      let plan = try command(["op": "prepare_telegram_sign_in", "request": [
        "existing": [String: Any](), "api_id": apiId, "api_hash": apiHash, "database_key": key.base64EncodedString()
      ]])
      credentials = try JSONSerialization.data(withJSONObject: plan["credentials"] ?? NSNull())
      try KeychainVault.storeTelegramVault(in: root, plaintext: credentials)
    }
    guard let text = String(data: credentials, encoding: .utf8),
          let library = Bundle.main.privateFrameworksURL?.appendingPathComponent("libtdjson.dylib").path
    else { throw AuralisError(code: "telegram_unavailable") }
    _ = try command(["op": "bootstrap_telegram_account", "credentials": text])
    let snapshot = try call(["action": "open", "library": library,
                          "root": root.appendingPathComponent("telegram").path, "credentials": text,
                          "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.472"])
    transportOpen = true
    closedSnapshot = nil
    return snapshot
  }

  func browse(chat: Int64?, video: Bool, offset: Int, membership: String? = nil) throws -> [String: Any] {
    var request: [String: Any] = ["action": chat == nil ? "saved" : "browse", "video": video,
                                  "offset": offset, "revision": offset == 0 ? NSNull() : revision ?? NSNull()]
    if let chat {
      request["chat"] = chat
      request["search"] = ""
      if let membership { request["membership"] = membership }
    }
    let result = try call(request)
    revision = result["revision"]
    return result
  }

  func dailyMix() throws -> DesktopHomeMix? {
    guard let core, transportOpen else { return nil }
    let state = try call(["action": "poll"])
    guard state["state"] as? String == "authorizationStateReady",
          let account = state["account"] as? String else { return nil }
    let recent = try core.query(["op": "playback_activity_history", "telegram": true,
      "video": false, "limit": 12, "expected_account": account])["recent"] as? [[String: Any]] ?? []
    let date = Calendar.current.dateComponents([.year, .month, .day], from: Date())
    let day = (date.year ?? 2026) * 10000 + (date.month ?? 1) * 100 + (date.day ?? 1)
    let hidden = (try? core.query(["op": "channel_preferences", "expected_account": account,
      "video": false])["hidden"] as? [Int64]) ?? []
    let result = try call(["action": "home_mix", "day": day,
      "recent_ids": recent.compactMap { $0["id"] as? String }, "hidden_channels": hidden, "expected_account": account])
    return try JSONDecoder().decode(DesktopHomeMix.self, from: JSONSerialization.data(withJSONObject: result))
  }

  func playDailyMix(_ mix: DesktopHomeMix, selected: Int, shuffle: Bool) async throws -> (URL, DesktopActivityMedia)? {
    let tracks = shuffle ? mix.tracks.shuffled() : mix.tracks
    guard tracks.indices.contains(selected) else { return nil }
    let state = try call(["action": "poll"])
    guard state["account"] as? String == mix.account else { return nil }
    let token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    let seed = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    let queue: [String: Any] = ["tracks": tracks.map { ["id": $0.id, "title": $0.title, "artist": $0.artist] },
      "selected": selected, "shuffled": shuffle]
    var result = try call(["action": "resume_music", "queue": queue, "token": token, "seed": seed])
    for _ in 0..<40 {
      guard result["account"] as? String == mix.account else { return nil }
      if let value = result["stream_url"] as? String, let url = URL(string: value),
         url.path == "/\(token)/media" {
        let track = tracks[selected]
        return (url, DesktopActivityMedia(id: track.id, title: track.title, artist: track.artist,
          telegram: true, video: false, account: mix.account))
      }
      guard result["busy"] as? Bool == true else { return nil }
      try await Task.sleep(nanoseconds: 250_000_000)
      result = try call(["action": "poll"])
    }
    return nil
  }

  func portableMusicQueue(account: String) throws -> [String: Any]? {
    guard let core else { return nil }
    if let state = try? core.query(["op": "queue_manifests", "expected_account": account]),
       let owner = state["owner"] as? String {
      let projected = try core.query(["op": "project_queue_manifests", "expected_account": account,
        "expected_worker": owner, "records": NativeWorker.portableManifestRecords(state)])
      if let queue = projected["queue"] as? [String: Any] { return queue }
      if projected["explicit_current"] as? Bool == true { return nil }
    }
    return try core.query(["op": "portable_queue", "expected_account": account])["queue"] as? [String: Any]
  }

  func playlistCover(_ name: String, account: String) throws -> Data? {
    guard let core else { return nil }
    let result = try core.query(["op": "playlist_artwork", "name": name, "expected_account": account])
    if let encoded = result["compressed"] as? String,
       let bytes = try? NativeAccountBackup.decodePortable(encoded, limit: 1536 * 1024),
       (try? core.query(["op": "validate_playlist_artwork", "data": bytes.base64EncodedString()])) != nil {
      return bytes
    }
    let artwork = result["artwork"] as? [String: Any]
    return (artwork?["data"] as? String).flatMap { Data(base64Encoded: $0) }
  }

  func setPlaylistCover(_ name: String, account: String, url: URL?) throws {
    var request: [String: Any] = ["op": "set_playlist_artwork", "name": name,
      "expected_account": account, "data": NSNull()]
    if let url {
      let file = try FileHandle(forReadingFrom: url)
      defer { try? file.close() }
      guard let data = try file.read(upToCount: 512 * 1024 + 1), data.count <= 512 * 1024 else {
        throw AuralisError(code: "artwork_too_large")
      }
      request["data"] = data.base64EncodedString()
    }
    _ = try command(request)
  }

  func channelPreferences(account: String, video: Bool) throws -> (hidden: [Int64], preferred: [Int64]) {
    guard let core else { return ([], []) }
    let policy = try core.query(["op": "channel_preferences", "expected_account": account, "video": video])
    return (policy["hidden"] as? [Int64] ?? [], policy["preferred"] as? [Int64] ?? [])
  }

  func prepareSeries(chat: Int64, title: String) async throws -> [String: Any] {
    guard let version = (revision as? [Int64])?.first else { throw AuralisError(code: "stale_generation") }
    var request: [String: Any] = ["action": "prepare_series", "chat": chat, "revision": version]
    request["provider"] = await animeResponse(title: title)
    var result = try call(request)
    result["revision"] = version
    return result
  }

  private func animeResponse(title: String) async -> [String: Any]? {
    if let plan = try? core?.query(["op": "channel_series_provider", "title": title]),
       let (code, body) = try? await NativeWorker.send(plan), code == 200 {
      var response = body
      var related: [[String: Any]] = []
      for _ in 0..<5 {
        response["auralisRelated"] = related
        guard let policy = try? core?.query(["op": "channel_series_provider", "title": title, "response": response]),
              let next = policy["next"] as? [String: Any],
              let (status, result) = try? await NativeWorker.send(next), status == 200,
              let data = result["data"] as? [String: Any], let page = data["Page"] as? [String: Any],
              let rows = page["media"] as? [[String: Any]], !rows.isEmpty else { break }
        related.append(contentsOf: rows)
      }
      response["auralisRelated"] = related
      return response
    }
    return nil
  }

  func catalogueAnime(title: String) async throws -> [String: Any]? {
    guard let core, let response = await animeResponse(title: title) else { return nil }
    try Task.checkCancellation()
    return try core.query(["op": "channel_series_provider", "title": title, "response": response])
  }

  func catalogueEvidence(tmdb: [String: Any]?, anime: [String: Any]?) throws -> [String: Any]? {
    guard let core else { return nil }
    return try core.query(["op": "mixed_provider_evidence", "tmdb": tmdb as Any? ?? NSNull(),
      "anime": anime as Any? ?? NSNull()])["recipe"] as? [String: Any]
  }

  func fallbackVideo(_ url: URL, step: Int? = nil, ended: Bool = false) throws -> [String: Any] {
    try call(["action": "fallback_video", "source": url.absoluteString,
              "step": step as Any? ?? NSNull(), "ended": ended])
  }

  func streamHistory(_ media: DesktopActivityMedia) async throws -> URL? {
    let parts = media.id.split(separator: ":")
    guard let core, parts.count == 2, let chat = Int64(parts[0]), let post = Int64(parts[1]),
          let account = try core.query(["op":"telegram_session"])["saved_account"] as? String,
          media.account == account else { return nil }
    let token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
    _ = try call(["action":"stream","chat":chat,"message":post,"video":media.video,"token":token])
    for _ in 0..<40 {
      let result = try call(["action":"poll"])
      guard result["account"] as? String == account else { return nil }
      if let url = result["stream_url"] as? String, url.contains(token) { return URL(string: url) }
      if result["busy"] as? Bool != true { return nil }
      try await Task.sleep(nanoseconds: 250_000_000)
    }
    return nil
  }

  func catalogueRevision() -> Int64? { (revision as? [Int64])?.first }

  func musicStreamRevision() -> [Int64]? { revision as? [Int64] }

  func call(_ request: [String: Any]) throws -> [String: Any] {
    if request["action"] as? String == "poll", !transportOpen, let closedSnapshot { return closedSnapshot }
    let result = try command(["op": "desktop_telegram", "request": request])
    if result["state"] as? String == "authorizationStateClosed" {
      closedSnapshot = result
      disconnected = result["signed_out"] as? Bool == true
      defer { close() }
      if disconnected == true {
        let source = root.appendingPathComponent("credentials.aesgcm")
        if FileManager.default.fileExists(atPath: source.path) {
          try FileManager.default.moveItem(at: source,
            to: root.appendingPathComponent("telegram-signed-out-\(UUID().uuidString).aesgcm"))
        }
      }
    }
    return result
  }

  // The Rust broker keeps its captured queue while the transport is stopped.
  // Validate URL and account inside the actor, without a suspension between
  // checking and releasing the stream; never stop a newer selection.
  func isCurrentStream(_ url:URL,account:String)->Bool {
    guard let snapshot=try? call(["action":"poll"]) else{return false}
    return snapshot["account"] as? String==account && snapshot["stream_url"] as? String==url.absoluteString
  }
  func stopStreamIfCurrent(_ url:URL,account:String) {
    guard isCurrentStream(url,account:account) else{return}
    stopStream()
  }

  func stopStream() {
    _ = try? command(["op": "desktop_telegram", "request": ["action": "stop_stream"]])
  }

  func close() {
    _ = try? command(["op": "desktop_telegram", "request": ["action": "close"]])
    transportOpen = false
  }

  private func command(_ value: [String: Any]) throws -> [String: Any] {
    guard let core, let generation = try core.query(["op": "state"])["generation"] as? UInt64
    else { throw AuralisError(code: "closed") }
    return try core.command(generation: generation, value)
  }
}

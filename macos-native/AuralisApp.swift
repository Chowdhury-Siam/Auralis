import AVKit
import AppKit
import SwiftUI

@main
struct AuralisApp: App {
  @StateObject private var library = LibraryModel()

  var body: some Scene {
    Window("Auralis", id: "library") {
      LibraryView(library: library)
        .frame(minWidth: 660, minHeight: 500)
        .task { await library.start() }
        .task(id: library.shouldPollRoom) {
          while library.shouldPollRoom && !Task.isCancelled {
            await library.updateRoom(["action": "poll"])
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
          }
        }
        .task {
          while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            await library.cleanupRoomChannel()
            if library.syncUser != nil { await library.sync() }
          }
        }
    }
    .commands {
      CommandGroup(after: .appInfo) {
        Button("Check for Updates…") { Task { await library.checkUpdates() } }
          .disabled(library.busy)
      }
      CommandGroup(replacing: .newItem) {
        Button("Choose Media Folder…") { Task { await library.chooseFolder() } }
          .keyboardShortcut("o")
          .disabled(library.busy || library.source.saved)
        Button("Refresh Library") { Task { await library.browse(offset: 0, refresh: true) } }
          .keyboardShortcut("r")
          .disabled(library.busy)
      }
    }
    Settings {
      Form {
        Slider(value: $library.volume, in: 0...100, onEditingChanged: { editing in
          if !editing { Task { await library.saveVolume() } }
        }) { Text("Playback volume") }
        Picker("Repeat", selection: Binding(get: { library.repeatMode }, set: { mode in
          Task { await library.setRepeat(mode) }
        })) {
          Text("Off").tag("off")
          Text("All").tag("all")
          Text("One").tag("one")
        }
        Toggle("Auto Mix crossfade", isOn: Binding(get: { library.autoMix }, set: { enabled in
          Task { await library.setAutoMix(enabled) }
        }))
        Stepper("Video seek step · \(library.videoSeekSeconds) s", value: Binding(
          get: { library.videoSeekSeconds },
          set: { value in Task { await library.setVideoBehavior(seek: value) } }), in: 1...60)
        Stepper("Default video speed · ×\(library.defaultVideoSpeed.formatted())", value: Binding(
          get: { library.defaultVideoSpeed },
          set: { value in Task { await library.setVideoBehavior(speed: value) } }), in: 0.25...4, step: 0.25)
        Toggle("Start in Video mode", isOn: Binding(get: { library.startInVideo }, set: { enabled in
          Task { await library.setVideoBehavior(startInVideo: enabled) }
        }))
        Toggle("Play opened videos automatically", isOn: Binding(get: { library.videoAutoplay }, set: { value in
          Task { await library.setVideoBehavior(autoplay: value) }
        }))
        Toggle("Automatically skip saved video segments", isOn: Binding(get: { library.videoAutoSkip }, set: { enabled in
          Task { await library.setVideoBehavior(skip: enabled) }
        }))
        Toggle("Advance after a video ends", isOn: Binding(get: { library.videoAutoAdvance }, set: { value in
          Task { await library.setVideoBehavior(advance: value) }
        }))
        Toggle("Preserve pitch when changing speed", isOn: Binding(get: { library.videoPitchCorrection }, set: { value in
          Task { await library.setVideoBehavior(pitch: value) }
        }))
        Picker("Ambient frame effect", selection: Binding(get: { library.videoAppearance["ambientMode", default: "off"] },
          set: { value in Task { await library.setVideoAppearance("ambientMode", value) } })) {
          Text("Off").tag("off")
          Text("Glow").tag("glow")
          Text("Frame extension").tag("frame")
        }
        Picker("HDR processing", selection: Binding(get: { library.videoAppearance["hdrProfile", default: "off"] },
          set: { value in Task { await library.setVideoAppearance("hdrProfile", value) } })) {
          ForEach(["off", "pq", "hlg", "gamut", "linear"], id: \.self) { value in
            Text(value == "off" ? "Automatic" : value.uppercased()).tag(value)
          }
        }
        Button("Advanced Video Settings…") { library.editVideoTools() }
        AudioProcessingSettings(library: library)
        OnlineSyncSettings(library: library)
        ListenTogetherSettings(library: library)
        Button("Export Encrypted Account…") { Task { await library.transferAccount(exporting: true) } }
          .disabled(library.busy)
        Button("Restore Encrypted Account…") { Task { await library.transferAccount(exporting: false) } }
          .disabled(library.busy)
        Button("Recover Installed Flutter Account…") { Task { await library.handoverInstalledAccount() } }
          .disabled(library.busy)
        Button("Import Flutter Backup or Settings…") { Task { await library.restorePreferences(migrate: true) } }
          .disabled(library.busy)
        Button("Undo Account Media Import") { Task { await library.undoAccountArtifacts() } }
          .disabled(library.busy)
        Button("Export Preferences…") { Task { await library.exportBackup() } }
          .disabled(library.busy)
        Button("Restore Preferences…") { Task { await library.restorePreferences() } }
          .disabled(library.busy)
        Button("Undo Last Preference Restore") { Task { await library.undoPreferenceRestore() } }
          .disabled(library.busy)
        Button("Export Telegram Video History…") { Task { await library.exportBackup(video: true) } }
          .disabled(library.busy)
        Button("Import Telegram Video History into This Account…") { Task { await library.changeVideoHistory(importing: true) } }
          .disabled(library.busy)
        Button("Undo Last Video History Import") { Task { await library.changeVideoHistory(importing: false) } }
          .disabled(library.busy)
        Button("Export Playlists and Favorites…") { Task { await library.changeMusicCollections("export") } }
          .disabled(library.busy)
        Button("Merge Playlists and Favorites…") { Task { await library.changeMusicCollections("import") } }
          .disabled(library.busy)
        Button("Undo Last Playlists and Favorites Import") { Task { await library.changeMusicCollections("undo") } }
          .disabled(library.busy)
        if let message = library.error { Text(message).foregroundStyle(.secondary) }
      }
      .padding(24)
      .frame(width: 360)
    }
  }
}

struct LibraryView: View {
  @ObservedObject var library: LibraryModel
  @Environment(\.scenePhase) private var phase
  @State private var telegram = false
  @State private var editingMetadata = false
  @State private var visualizer = false
  @State private var videoZoom = 0.0
  @State private var pinchOrigin: Double?
  @State private var videoPan = CGSize.zero
  @State private var panOrigin: CGSize?
  @State private var fullscreenVideo = false

  @MainActor private func transformVideo() {
    library.mpvAction(["action": "video_transform", "zoom": videoZoom,
      "x": Double(videoPan.width), "y": Double(videoPan.height)])
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Picker("Library", selection: $library.source) {
          ForEach(LibraryModel.Source.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .onChange(of: library.source) { _ in Task { await library.browse(offset: 0, refresh: false) } }
        Button("Choose Folder…") { Task { await library.chooseFolder() } }
          .disabled(library.source.saved)
        Button("Refresh") { Task { await library.browse(offset: 0, refresh: true) } }
        Button("Telegram") { telegram = true }
        Button("Activity") { Task { await library.showActivity() } }
        Button("Visualizer") { visualizer = true }
      }
      .disabled(library.busy)
      if library.source.saved {
        Picker("Saved library order", selection: Binding(get: { library.savedOrder }, set: { order in
          Task { await library.setSavedOrder(order) }
        })) {
          ForEach(["title", "artist", "newest", "oldest", "duration", "mostPlayed"], id: \.self) { order in
            if order != "mostPlayed" || !library.source.video {
              Text(order == "mostPlayed" ? "Most Played" : order.capitalized).tag(order)
            }
          }
        }
        .disabled(library.busy)
      }
      TextField("Search library", text: $library.search)
        .onSubmit { Task { await library.browse(offset: 0, refresh: false) } }
        .disabled(library.busy)
      if let path = library.page?.location, !library.source.saved {
        Text(path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
      }
      if library.busy { ProgressView().controlSize(.small) }
      if let error = library.error { Text(error).foregroundStyle(.secondary) }
      List(library.page?.rows ?? []) { row in
        Button { Task { await library.open(row) } } label: {
          HStack {
            VStack(alignment: .leading) {
              Text(row.title)
              if !row.artist.isEmpty { Text(row.artist).foregroundStyle(.secondary) }
            }
            Spacer()
            Image(systemName: "play.circle").accessibilityHidden(true)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
      .disabled(library.busy)
      HStack {
        Button("Previous Page") { Task { await library.browse(offset: library.offset - 64, refresh: false) } }
          .disabled(library.busy || library.offset == 0)
        Text(library.pageLabel).monospacedDigit()
        Button("Next Page") { Task { await library.browse(offset: library.offset + 64, refresh: false) } }
          .disabled(library.busy || !library.hasNextPage)
        Spacer()
      }
      Divider()
      HStack {
        if let artwork = library.artwork {
          Image(nsImage: artwork).resizable().scaledToFit().frame(width: 48, height: 48)
        }
        if let title = library.currentMediaTitle { Text(title).font(.headline).lineLimit(1) }
      }
      ZStack {
        MpvSurface(library: library)
          .opacity(library.mpvSource == nil ? 0 : 1)
          .accessibilityHidden(library.mpvSource == nil)
        if library.mpvSource == nil { VideoView(player: library.player) }
      }
      .frame(minHeight: 180, maxHeight: fullscreenVideo ? .infinity : 240)
      .contentShape(Rectangle())
      .gesture(MagnificationGesture().onChanged { value in
        guard library.playingVideo, library.mpvSource != nil, library.gestureEnabled("pinchZoom"),
              value.isFinite, value > 0 else { return }
        let base = pinchOrigin ?? videoZoom
        pinchOrigin = base
        let sensitivity = min(2, max(0.5, library.videoTimeline?.gestureOptions?.zoomSensitivity ?? 1))
        videoZoom = min(2, max(-1, base + log2(Double(value)) * sensitivity))
        transformVideo()
      }.onEnded { _ in pinchOrigin = nil })
      .simultaneousGesture(DragGesture().onChanged { value in
        guard library.mpvSource != nil, videoZoom > 0, library.gestureEnabled("panZoom") else { return }
        let origin = panOrigin ?? videoPan
        panOrigin = origin
        videoPan.width = min(1, max(-1, origin.width + value.translation.width / 240))
        videoPan.height = min(1, max(-1, origin.height + value.translation.height / 180))
        transformVideo()
      }.onEnded { _ in panOrigin = nil })
      .onChange(of: library.playbackIdentity) { _ in videoZoom = 0; videoPan = .zero; pinchOrigin = nil }
      if let state = library.mpvState, library.mpvSource != nil {
        MpvControls(library: library, state: state)
        if library.playingVideo {
          HStack {
            Button("Save Frame…") { library.saveVideoFrame() }
            Menu("Video Size") {
              ForEach(["fit", "crop", "stretch"], id: \.self) { mode in
                Button(mode.capitalized) { library.mpvAction(["action": "video_fit", "mode": mode]) }
              }
              Button("Reset Zoom") { videoZoom = 0; videoPan = .zero; transformVideo() }
            }
            Button(fullscreenVideo ? "Compact Player" : "Expand Player") { fullscreenVideo.toggle() }
            Button("Full Screen") { library.toggleVideoFullscreen(in: NSApp.keyWindow) }
          }
        }
      }
      if !library.lyricText.characters.isEmpty {
        ScrollView { Text(library.lyricText).frame(maxWidth: .infinity, alignment: .center) }
          .frame(maxHeight: 110)
      }
      HStack {
        Toggle("Shuffle", isOn: Binding(get: { library.queue?.ticket.shuffled ?? false }, set: { _ in
          Task { await library.changeShuffle() }
        }))
        .disabled(library.busy || library.queue?.source.video != false)
        if let timeline = library.videoTimeline {
          Button(timeline.watched ? "Mark Unwatched" : "Mark Watched") {
            Task { await library.changeWatched(!timeline.watched) }
          }
        }
        if let timeline = library.videoTimeline, !timeline.bookmarks.isEmpty {
          Menu("Video Bookmarks") {
            ForEach(Array(timeline.bookmarks.enumerated()), id: \.offset) { entry in
              Button(entry.element.label.isEmpty ? "Bookmark" : entry.element.label) {
                library.seekPlayback(to: entry.element.at)
              }
            }
          }
        }
        if let mark = library.currentSkipSegment {
          Button(mark.label.isEmpty ? "Skip segment" : "Skip \(mark.label)") {
            library.seekPlayback(to: mark.at)
          }
        }
        Button("Back \(library.videoSeekSeconds) s") { library.seekPlayback(by: -1) }
          .disabled(library.currentMediaTitle == nil)
        Button("Forward \(library.videoSeekSeconds) s") { library.seekPlayback(by: 1) }
          .disabled(library.currentMediaTitle == nil)
        Button("Previous Track") { Task { await library.advance(-1) } }
          .disabled(library.busy || !library.canAdvance(-1))
        Button("Next Track") { Task { await library.advance(1) } }
          .disabled(library.busy || !library.canAdvance(1))
        Button("Media Details…") { editingMetadata = true }
          .disabled(library.busy || !library.canChangeArtwork)
        Menu("Artwork") {
          Button("Set Current Artwork…") { Task { await library.changeArtwork(remove: false) } }
          Button("Remove Custom Artwork") { Task { await library.changeArtwork(remove: true) } }
        }.disabled(library.busy || !library.canChangeArtwork)
        Menu("Lyrics") {
          Button("Import Lyrics…") { Task { await library.changeLyrics(importing: true) } }
          Button("Find and Save Lyrics") { Task { await library.findLyrics() } }
          Button("Translate Saved Lyrics") { Task { await library.translateLyrics() } }
          Button("Translate with DeepL API…") { Task { await library.promptDeepL() } }
          Button("Remove Saved Lyrics") { Task { await library.changeLyrics(importing: false) } }
        }.disabled(library.busy || !library.lyricsEnabled)
      }
    }
    .padding(16)
    .background(PlaybackKeyboard(library: library).frame(width: 0, height: 0))
    .sheet(isPresented: $telegram) { TelegramView(play: { await library.playTelegram($0, media: $1) }, stopped: library.stopTelegram, worker: library.telegram, tmdbMatch: library.automaticCatalogueMatch) }
    .sheet(isPresented: $editingMetadata) { MediaDetailsEditor(library: library) }
    .sheet(isPresented: $visualizer) { StandaloneVisualizerView(library: library) }
    .onChange(of: phase) { next in
      if next != .active { Task { await library.saveBookmark() } }
    }
  }
}

struct VideoView: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.player = player
    view.controlsStyle = .inline
    return view
  }
  func updateNSView(_ view: AVPlayerView, context: Context) {
    if view.player !== player { view.player = player }
  }
}

private struct OnlineSyncSettings: View {
  @ObservedObject var library: LibraryModel
  @State private var origin = ""
  @State private var username = ""
  @State private var password = ""

  var body: some View {
    Section("Online Sync") {
      if let user = library.syncUser {
        Text(user)
        Menu("Sync Provider Credential") {
          Button("DeepL API Key…") { Task { await library.publishProviderCredential(provider: "deep_l") } }
          Button("TMDB Read Token…") { Task { await library.publishProviderCredential(provider: "tmdb") } }
        }
        Button("Merge Settings Now") { Task { await library.sync() } }
        Button("Sign Out of Sync") { Task { await library.sync(logout: true) } }
      } else {
        TextField("Worker HTTPS URL", text: $origin)
        TextField("Username", text: $username)
        SecureField("Password", text: $password)
        Button("Connect Online Sync") {
          let secret = password
          password = ""
          Task { await library.sync(origin: origin, username: username, password: secret) }
        }
        .disabled(origin.isEmpty || username.isEmpty || password.isEmpty)
      }
    }
    .disabled(library.syncBusy)
  }
}

private struct ListenTogetherSettings: View {
  @ObservedObject var library: LibraryModel
  @State private var name = ""
  @State private var invitation = ""
  @State private var channelHandle = ""
  @State private var shareChannel = false
  @State private var participant: RoomParticipant?
  @State private var selectedPermissions = Set<String>()
  @State private var confirmingRemoval = false
  private let abilities = ["play", "pause", "seek", "skip", "queue"]

  var body: some View {
    Section("Listen Together") {
      if library.recoveringRoom {
        Text("Reconnecting to Listen Together…")
      } else if library.inRoom {
        if (library.room["playback"] as? [String: Any])?["connected"] as? Bool == false {
          Text("Reconnecting…")
        }
        if let track = library.room["track"] as? [String: Any],
           let title = track["title"] as? String { Text(title) }
        if library.room["private_channel"] as? Bool == true {
          Button("Join Telegram Channel Temporarily") { Task { await library.joinRoomChannel() } }
            .disabled(library.busy)
        }
        if let address = library.room["channel_link"] as? String, let url = URL(string: address) {
          Link("Open Telegram Channel", destination: url)
        }
        if library.room["bot_requested"] as? Bool == true {
          Text("Telegram bot delivery requested")
        } else if library.room["bot_available"] as? Bool == true {
          Button("Request Telegram Bot Delivery") { Task { await library.requestRoomBot() } }
        }
        Button("Copy Invitation") {
          if let link = library.room["invite"] as? String {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link, forType: .string)
          }
        }
        let member = library.room["member"] as? [String: Any]
        let permissions = member?["permissions"] as? [String] ?? []
        HStack {
          ForEach(["play", "pause", "skip"].filter { permissions.contains($0) }, id: \.self) { control in
            Button(control.capitalized) { Task { await library.updateRoom(["action": "control", "control": control]) } }
          }
        }
        if permissions.contains("seek"), library.room["track"] is [String: Any] {
          HStack {
            Button("Back 10 s") { Task { await library.seekRoom(by: -10_000) } }
            Button("Forward 10 s") { Task { await library.seekRoom(by: 10_000) } }
          }
        }
        if member?["host"] as? Bool == true {
          let members = (library.room["members"] as? [[String: Any]] ?? []).compactMap { RoomParticipant($0) }
          ForEach(members) { target in
            Button("Manage \(target.name)") {
              selectedPermissions = Set(target.permissions)
              participant = target
            }
          }
        }
        if permissions.contains("queue") {
          if let name = library.room["delivery_bot"] as? String {
            Button("Disconnect @\(name)") {
              Task { await library.updateRoom(["action": "configure_bot", "token": NSNull()]) }
            }
          } else {
            Button("Connect Room Delivery Bot") { Task { await library.configureRoomBot() } }
          }
        }
        if permissions.contains("queue") && library.canQueueRoomSong {
          Button("Queue Current Song") { shareChannel = true }
            .alert("Queue Current Song", isPresented: $shareChannel) {
              TextField("Telegram username or private invite (optional)", text: $channelHandle)
              Button("Queue") {
                let handle = channelHandle
                channelHandle = ""
                Task { await library.queueRoomSong(username: handle) }
              }
              Button("Cancel", role: .cancel) { channelHandle = "" }
            }
        }
        Button("Leave Room") { Task { await library.updateRoom(["action": "leave"]) } }
      } else if library.syncUser != nil {
        TextField("Display name", text: $name)
        TextField("Room invitation", text: $invitation)
        HStack {
          Button("Create Room") { Task { await library.updateRoom(["action": "create", "name": name]) } }
          Button("Join Room") { Task {
            await library.updateRoom(["action": "join", "name": name, "invite": invitation])
          } }.disabled(invitation.isEmpty)
        }.disabled(name.isEmpty)
      } else {
        Text("Connect Online Sync and Telegram to join a room.")
      }
    }
    .sheet(item: $participant) { target in
      VStack(alignment: .leading, spacing: 10) {
        Text(target.name).font(.headline)
        ForEach(abilities, id: \.self) { ability in
          Toggle(ability.capitalized, isOn: Binding(
            get: { selectedPermissions.contains(ability) },
            set: { enabled in
              if enabled { selectedPermissions.insert(ability) }
              else { selectedPermissions.remove(ability) }
            }))
        }
        HStack {
          Button("Remove Participant", role: .destructive) { confirmingRemoval = true }
          Spacer()
          Button("Cancel") { participant = nil }
          Button("Apply") {
            let permissions = abilities.filter { selectedPermissions.contains($0) }
            participant = nil
            Task { await library.updateRoom(["action": "permissions", "member_id": target.id, "permissions": permissions]) }
          }
        }
      }
      .padding(20)
      .frame(width: 350)
      .alert("Remove \(target.name)?", isPresented: $confirmingRemoval) {
        Button("Remove", role: .destructive) {
          participant = nil
          Task { await library.updateRoom(["action": "remove", "member_id": target.id]) }
        }
        Button("Cancel", role: .cancel) {}
      } message: { Text("The invitation link will change.") }
    }
    .disabled(library.roomBusy)
  }

  private struct RoomParticipant: Identifiable {
    let id: String
    let name: String
    let permissions: [String]
    init?(_ member: [String: Any]) {
      guard member["host"] as? Bool == false, let id = member["id"] as? String,
            let name = member["name"] as? String else { return nil }
      self.id = id
      self.name = name
      permissions = member["permissions"] as? [String] ?? []
    }
  }
}

private struct AudioProcessingSettings: View {
  @ObservedObject var library: LibraryModel
  @State private var editing = false
  @State private var gains = [Double](repeating: 0, count: 5)
  @State private var preamp = 0.0
  @State private var normalization = "off"
  @State private var limiter = false

  var body: some View {
    Button("Audio Processing…") {
      let profile = library.audioProfile
      if let saved = profile["gains_db"] as? [Double], saved.count == 5 { gains = saved }
      preamp = profile["preamp_db"] as? Double ?? 0
      normalization = profile["normalize"] as? String ?? "off"
      limiter = profile["limit_peaks"] as? Bool ?? false
      editing = true
    }
    .sheet(isPresented: $editing) {
      Form {
        let labels = ["60 Hz", "250 Hz", "1 kHz", "4 kHz", "12 kHz"]
        ForEach(labels.indices, id: \.self) { index in
          Slider(value: $gains[index], in: -12...12, step: 1) { Text("\(labels[index]) · \(Int(gains[index])) dB") }
        }
        Slider(value: $preamp, in: -18...6, step: 1) { Text("Preamp · \(Int(preamp)) dB") }
        Picker("ReplayGain", selection: $normalization) {
          Text("Off").tag("off")
          Text("Track").tag("track")
          Text("Album").tag("album")
        }
        Toggle("Peak limiter", isOn: $limiter)
        HStack {
          Button("Cancel") { editing = false }
          Button("Apply") {
            let profile: [String: Any] = ["gains_db": gains.map { Int($0) }, "preamp_db": Int(preamp),
                                          "normalize": normalization, "limit_peaks": limiter]
            editing = false
            Task { await library.applyAudioProfile(profile) }
          }
        }
      }
      .frame(width: 360)
      .padding(20)
    }
  }
}

private struct MediaDetailsEditor: View {
  @ObservedObject var library: LibraryModel
  @Environment(\.dismiss) private var dismiss
  @State private var title = ""
  @State private var year = ""
  @State private var season = ""
  @State private var token = ""
  @State private var rememberToken = false

  var body: some View {
    Form {
      TextField("Title", text: $title)
      TextField("Release year", text: $year)
      if library.currentMediaIsVideo {
        SecureField("TMDB read token", text: $token)
        Toggle("Remember token for automatic artwork", isOn: $rememberToken)
        if library.syncUser != nil {
          Button("Use Synced TMDB Token") { Task { await library.unlockTmdb() } }
            .disabled(library.busy)
        }
        Button("Forget Saved TMDB Token") { Task { await library.forgetTmdbToken() } }
          .disabled(library.busy)
        Button("Search TMDB") {
          let credential = token
          token = ""
          Task { await library.findMetadata(title: title, year: Int(year), token: credential, remember: rememberToken) }
        }.disabled(library.busy || title.isEmpty)
        ForEach(library.metadataMatches.indices, id: \.self) { index in
          let result = library.metadataMatches[index]
          Button(result["title"] as? String ?? "Use Catalogue Entry") {
            Task { await library.setMetadata(result); dismiss() }
          }.disabled(library.busy)
        }
      }
      if library.canPinSeason {
        TextField("Pinned season", text: $season)
        HStack {
          Button("Pin Season") { Task { await library.pinSeason(Int(season)) } }
            .disabled(!(Int(season).map { (1...999).contains($0) } ?? false))
          Button("Clear Season Override") { Task { await library.pinSeason(nil); season = "" } }
        }
        .task {
          let pinned = await library.pinnedSeason()
          if season.isEmpty, let pinned { season = String(pinned) }
        }
      }
      HStack {
        Button("Cancel") { dismiss() }
        Button("Clear Override") { Task { await library.setMetadata(nil); dismiss() } }
          .disabled(library.busy || library.mediaMetadata == nil)
        Button("Save Title") {
          let record: [String: Any] = ["title": title.trimmingCharacters(in: .whitespacesAndNewlines),
                                       "year": Int(year) as Any? ?? NSNull()]
          Task { await library.setMetadata(record); dismiss() }
        }.disabled(library.busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      if let error = library.error { Text(error) }
    }
    .padding(20)
    .frame(width: 420)
    .onAppear {
      title = library.currentMediaTitle ?? ""
      if let value = library.mediaMetadata?["year"] as? Int { year = String(value) }
    }
  }
}

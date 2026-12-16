import AVKit
import AppKit
import SwiftUI

@main
struct AuralisApp: App {
  @StateObject private var library = LibraryModel()
  @Environment(\.openWindow) private var openWindow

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
      NativeSettingsView(library: library, close: { NSApp.keyWindow?.close() }, switchMode: {
        library.source = library.source.video ? .music : .video
      }, account: {
        NSApp.keyWindow?.close()
        openWindow(id:"library")
        NotificationCenter.default.post(name:Notification.Name("AuralisOpenTelegramSettings"),object:nil)
      })
      .frame(minWidth:560, minHeight:620)
      .preferredColorScheme(.dark)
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
  @State private var destination: Destination = .home
  @State private var playerOrigin: Destination = .home
  @State private var settingsOrigin: Destination = .home
  @State private var dailyMix: DesktopHomeMix?
  @State private var mixExpanded = false
  @State private var mixBusy = false
  @State private var mixError = false

  private enum Destination: String, CaseIterable {
    case home = "Home", browse = "Browse", library = "Library", player = "Now Playing", settings = "Settings"
    var icon: String {
      switch self {
      case .home: return "house.fill"
      case .browse: return "safari"
      case .library: return "music.note.list"
      case .player: return "play.circle"
      case .settings: return "slider.horizontal.3"
      }
    }
  }

  private var surface: Color { library.palette.surface }
  private var container: Color { library.palette.high }
  private var accent: Color { library.palette.primary }

  private func switchMode() {
    library.search = ""
    library.source = library.source.video ? .music : .video
    destination = .home
  }

  private var primaryDestination: Destination { destination == .player ? playerOrigin : destination }
  private func openSettings() {
    if destination != .settings { settingsOrigin = destination; destination = .settings }
  }
  private func nav(_ item: Destination, compact: Bool, short: Bool) -> some View {
    let active = primaryDestination == item
    let color = active ? accent : library.palette.variant
    return Button { destination = item } label: {
      HStack(spacing: 12) {
        NativeMaterialIcon(name: item == .library && library.source.video ? "Video" : item.rawValue, size: 23, color: color)
        if !compact { Text(item.rawValue).font(.system(size: 14, weight: .semibold)); Spacer(minLength: 0) }
      }
      .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
      .padding(.horizontal,14).padding(.vertical,short ? 10 : 16)
      .background(active ? library.palette.primaryContainer : Color.clear, in: RoundedRectangle(cornerRadius:18))
      .foregroundStyle(color)
    }
    .buttonStyle(.plain).help(item.rawValue)
    .simultaneousGesture(LongPressGesture(minimumDuration: 0.9).onEnded { _ in if item == .home { switchMode() } })
  }
  private var bottomNavigation: some View {
    let full = library.navigationStyle == "fullWidth"
    let expressive = library.navigationStyle == "expressive"
    return HStack(spacing: 0) {
      ForEach([Destination.home, .browse, .library], id: \.self) { item in
        let active = primaryDestination == item
        Button { destination = item } label: {
          VStack(spacing: full ? 4 : 0) {
            NativeMaterialIcon(name: item == .library && library.source.video ? "Video" : item.rawValue,
              size: full ? 24 : 21, color: active ? library.palette.onPrimaryContainer : library.palette.variant)
              .frame(width: active || full ? 56 : 42, height: full ? 32 : expressive ? 28 : 40)
              .background(active ? library.palette.primaryContainer : .clear, in: RoundedRectangle(cornerRadius:20))
            if full || expressive {
              Text(item.rawValue).font(.system(size: full ? 12 : 11, weight: active && full ? .bold : .medium))
                .foregroundStyle(active ? accent : library.palette.variant)
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.9).onEnded { _ in if item == .home { switchMode() } })
      }
    }
    .frame(height: full ? 80 : 64)
    .background(full ? library.palette.lowest : library.palette.high, in: RoundedRectangle(cornerRadius: full ? 0 : library.navigationRadius))
    .padding(.horizontal, full ? 0 : 12).padding(.vertical, full ? 0 : 8)
    .animation(library.reducedMotion ? nil : .easeInOut(duration:0.2), value: primaryDestination)
  }

  private func shortcut(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: icon).font(.system(size: 22, weight: .medium))
          .foregroundStyle(accent).frame(width: 46, height: 46)
          .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
        Text(title).font(.headline)
        Spacer()
        Image(systemName: "chevron.right").foregroundStyle(.secondary)
      }
      .padding(14).frame(maxWidth: .infinity)
      .background(container, in: RoundedRectangle(cornerRadius: 24))
    }.buttonStyle(.plain)
  }

  private func mediaRow(_ row: LibraryModel.Media) -> some View {
    Button {
      destination = .player
      Task { await library.open(row) }
    } label: {
      HStack(spacing: 12) {
        Image(systemName: library.source.video ? "film.fill" : "music.note")
          .font(.system(size: 23)).foregroundStyle(accent)
          .frame(width: 48, height: 48).background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
        VStack(alignment: .leading, spacing: 4) {
          Text(row.title).fontWeight(.semibold).lineLimit(1)
          if !row.artist.isEmpty { Text(row.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        Spacer()
        Image(systemName: "play.fill").foregroundStyle(accent)
      }
      .padding(10).frame(maxWidth: .infinity, alignment: .leading)
      .background(container, in: RoundedRectangle(cornerRadius: 16))
    }.buttonStyle(.plain).disabled(library.busy)
  }

  private func openMix(_ index: Int, shuffled: Bool = false) {
    guard let mix = dailyMix, !mixBusy else { return }
    mixBusy = true
    Task {
      defer { mixBusy = false }
      do {
        guard let (url, media) = try await library.telegram.playDailyMix(mix, selected: index, shuffle: shuffled) else {
          mixError = true; return
        }
        await library.playTelegram(url, media: media)
        destination = .player
      } catch { mixError = true }
    }
  }

  private var mixCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text("Daily Mix").font(.title2.bold())
          Text(dailyMix?.familiar == true ? "Familiar artists and fresh picks" : "From your library")
            .font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        if dailyMix?.tracks.isEmpty == false {
          Button { openMix(0) } label: { Label("Play", systemImage: "play.fill") }
            .disabled(mixBusy)
        }
      }
      if let mix = dailyMix, !mix.tracks.isEmpty {
        ForEach(Array(mix.tracks.prefix(mixExpanded ? mix.tracks.count : 4).enumerated()), id: \.element.id) { entry in
          Button { openMix(entry.offset) } label: {
            HStack(spacing: 10) {
              Image(systemName: "music.note").frame(width: 42, height: 42)
                .background(accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
              VStack(alignment: .leading, spacing: 3) {
                Text(entry.element.title).fontWeight(.semibold).lineLimit(1)
                Text(entry.element.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
              }
              Spacer()
              Image(systemName: "play.fill").foregroundStyle(accent)
            }.padding(6)
          }.buttonStyle(.plain).disabled(mixBusy)
        }
        if mix.tracks.count > 4 {
          Button(mixExpanded ? "Show fewer tracks" : "Show full mix") { mixExpanded.toggle() }.buttonStyle(.plain)
        }
      } else { Text("Tracks from your Telegram library will appear here.").foregroundStyle(.secondary) }
      if mixError { Text("Daily Mix could not open.").foregroundStyle(.secondary) }
    }
    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
    .background(container, in: RoundedRectangle(cornerRadius: 24))
  }

  private var homePage: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        VStack(alignment: .leading, spacing: 12) {
          Text(library.source.video ? "Watch something" : "Your Mix")
            .font(.system(size: 48, weight: .heavy)).tracking(-2)
          Text("Browse your Telegram library or open your saved media.").foregroundStyle(.secondary)
          if !library.source.video && dailyMix?.tracks.isEmpty == false {
            Button { openMix(0, shuffled: true) } label: { Label("Shuffle Daily Mix", systemImage: "shuffle") }
              .buttonStyle(.borderedProminent).disabled(mixBusy)
          } else {
            Button { destination = .browse } label: { Label("Browse channels", systemImage: "safari") }
              .buttonStyle(.borderedProminent)
          }
        }
        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        .background(container, in: RoundedRectangle(cornerRadius: 30))
        HStack(spacing: 12) {
          shortcut("On Device", icon: "folder") {
            library.source = library.source.video ? .video : .music
            destination = .library
          }
          shortcut("Downloads", icon: "arrow.down.circle") {
            library.source = library.source.video ? .savedVideo : .savedMusic
            destination = .library
          }
        }
        if !library.source.video { mixCard }
        Text("In your library").font(.title2.bold())
        if let page = library.page, page.source == library.source {
          ForEach(Array(page.rows.prefix(6))) { row in mediaRow(row) }
        }
        shortcut(library.source.video ? "Watching activity" : "Listening activity", icon: "chart.bar.xaxis") {
          Task { await library.showActivity() }
        }
      }
      .padding(.bottom, 12)
    }
    .task(id: library.source.video) {
      dailyMix = nil
      mixError = false
      if !library.source.video {
        do { dailyMix = try await library.telegram.dailyMix() }
        catch { if !Task.isCancelled { mixError = true } }
      }
    }
  }

  private var miniPlayer: some View {
    NativeDesktopDock(library: library) { playerOrigin = destination; destination = .player }
      .frame(maxWidth:820).padding(.horizontal,12).padding(.vertical,6)
      .frame(maxWidth:.infinity)
  }

  @MainActor private func transformVideo() {
    library.mpvAction(["action": "video_transform", "zoom": videoZoom,
      "x": Double(videoPan.width), "y": Double(videoPan.height)])
  }

  var body: some View {
    GeometryReader { geometry in
    let mobile = geometry.size.width < 900
    let compact = geometry.size.width < 1180
    let short = geometry.size.height < 560
    HStack(spacing:0) {
      if !mobile {
        VStack(spacing:8) {
          if !short {
            HStack(spacing:10) {
              Image(systemName:"waveform").font(.system(size:30)).foregroundStyle(accent)
              if !compact { Text("Auralis").font(.system(size:27,weight:.bold)).tracking(-1.3) }
            }.padding(.bottom, compact ? 28 : 40)
          }
          ForEach([Destination.home,.browse,.library], id:\.self) { item in nav(item,compact:compact,short:short) }
          Spacer()
          Button { openSettings() } label: { NativeMaterialIcon(name:"Settings",color:library.palette.variant).frame(width:40,height:40) }
            .buttonStyle(.plain).help("Settings")
        }
        .padding(.horizontal,compact ? 8 : 14).padding(.vertical,short ? 8 : 16)
        .frame(width:compact ? 72 : 202).frame(maxHeight:.infinity)
        .background(library.palette.lowest)
        .overlay(alignment:.trailing) { Rectangle().fill(library.palette.high).frame(width:1) }
      }
      VStack(spacing:0) {
      VStack(alignment:.leading,spacing:10) {
        if destination != .settings { HStack(spacing:10) {
          if destination == .player {
            Button { destination = playerOrigin } label: {
              NativeMaterialIcon(name:"Down",color:library.palette.onPrimaryContainer)
                .frame(width:40,height:40).background(library.palette.primaryContainer,in:Circle())
            }.buttonStyle(.plain).help("Close now playing")
          }
          Text(destination == .home ? "AURALIS" : destination == .player ? "Now playing" : destination.rawValue)
            .font(.system(size:destination == .home ? 14 : 22,weight:destination == .home ? .heavy : .bold))
            .tracking(destination == .home ? 2 : -0.35)
            .foregroundStyle(destination == .home ? accent : Color.primary)
          Spacer()
          if mobile && destination != .player {
            Button { openSettings() } label: { NativeMaterialIcon(name:"Settings",color:library.palette.variant).frame(width:40,height:40) }
              .buttonStyle(.plain).help("Settings")
          }
        } }
        ZStack {
          playerPage(wide: geometry.size.width >= 1020, preview: geometry.size.width - (mobile ? 0 : compact ? 72 : 202) - 32 >= 680 && geometry.size.height >= 440)
            .opacity(destination == .player ? 1 : 0)
            .allowsHitTesting(destination == .player)
            .accessibilityHidden(destination != .player)
          if destination == .home { homePage }
          if destination == .browse {
            TelegramView(play: { url, media in
              await library.playTelegram(url, media: media); destination = .player
            }, stopped: library.stopTelegram, worker: library.telegram, tmdbMatch: library.automaticCatalogueMatch,
              embedded: true, initialVideo: library.source.video, onClose: {
                if destination == .browse { destination = .home }
              })
              .id(library.source.video)
          }
          if destination == .library { libraryPage }
          if destination == .settings {
            NativeSettingsView(library: library, close: { destination = settingsOrigin }, switchMode: { switchMode() }, account: { destination = .browse })
          }
        }.frame(maxHeight: .infinity)
        if destination != .player && library.currentMediaTitle != nil { miniPlayer }
      }.padding(.horizontal, compact ? 16 : 30).padding(.top,short ? 12 : 26)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
      if mobile && destination != .player { bottomNavigation }
      }
    }
    }
    .background(surface)
    .animation(library.reducedMotion ? nil : .easeInOut(duration:0.35), value:library.palette.roles)
    .onChange(of: destination) { newValue in if newValue != .player && newValue != .settings { playerOrigin = newValue } }
    .preferredColorScheme(.dark)
    .tint(accent)
    .onReceive(NotificationCenter.default.publisher(for:Notification.Name("AuralisOpenTelegramSettings"))) { _ in destination = .browse }
    .onChange(of: library.source) { _ in Task { await library.browse(offset: 0, refresh: false) } }
    .background(PlaybackKeyboard(library: library).frame(width: 0, height: 0))
    .sheet(isPresented: $telegram) { TelegramView(play: { url, media in
      await library.playTelegram(url, media: media); destination = .player
    }, stopped: library.stopTelegram, worker: library.telegram, tmdbMatch: library.automaticCatalogueMatch, initialVideo: library.source.video) }
    .sheet(isPresented: $editingMetadata) { MediaDetailsEditor(library: library) }
    .sheet(isPresented: $visualizer) { StandaloneVisualizerView(library: library) }
    .onChange(of: phase) { next in
      if next != .active { Task { await library.saveBookmark() } }
    }
  }

  private var libraryPage: some View {
    VStack(alignment: .leading, spacing: 10) {
      ScrollView(.horizontal, showsIndicators: false) { HStack {
        Picker("Library", selection: $library.source) {
          ForEach(LibraryModel.Source.allCases.filter { $0.video == library.source.video }) { Text($0.saved ? "Downloads" : "On Device").tag($0) }
        }
        .pickerStyle(.segmented)
        Button("Choose Folder…") { Task { await library.chooseFolder() } }
          .disabled(library.source.saved)
        Button("Refresh") { Task { await library.browse(offset: 0, refresh: true) } }
        Button("Telegram") { telegram = true }
        Button("Activity") { Task { await library.showActivity() } }
        Button("Visualizer") { visualizer = true }
      } }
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
      ScrollView {
        LazyVStack(spacing: 4) {
          if let page = library.page, page.source == library.source {
            ForEach(page.rows) { row in mediaRow(row) }
          }
        }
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
    }
  }

  private func playerPage(wide: Bool, preview: Bool) -> some View {
    let music = !library.playingVideo
    let artworkSize: CGFloat = wide ? 330 : 246
    let layout = wide && music
      ? AnyLayout(HStackLayout(alignment: .top, spacing: 24))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
    return VStack(spacing:12) {
    layout {
      ZStack {
        MpvSurface(library: library)
          .opacity(library.mpvSource == nil ? 0 : 1)
          .accessibilityHidden(library.mpvSource == nil)
        if library.mpvSource == nil && library.playingVideo { VideoView(player: library.player) }
        if !library.playingVideo {
          if let artwork = library.artwork {
            Image(nsImage: artwork).resizable().scaledToFill().frame(width: artworkSize, height: artworkSize)
              .clipShape(RoundedRectangle(cornerRadius: 24))
          } else {
            Image(systemName: "music.note").font(.system(size: 60)).foregroundStyle(accent)
              .frame(width: artworkSize, height: artworkSize).background(container, in: RoundedRectangle(cornerRadius: 24))
          }
        }
      }
      .frame(minHeight: music ? artworkSize : 250, maxHeight: fullscreenVideo && !music ? .infinity : music ? artworkSize + 12 : 300)
      .overlay {
        if music {
          RoundedRectangle(cornerRadius: 28).strokeBorder(Color.white.opacity(0.13), lineWidth: 1)
            .frame(width: artworkSize + 10, height: artworkSize + 10).allowsHitTesting(false)
        }
      }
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
      }.onEnded { value in
        panOrigin = nil
        if music, abs(value.translation.width) >= 48, abs(value.translation.width) > abs(value.translation.height), !library.busy {
          let direction = value.translation.width < 0 ? 1 : -1
          if library.canAdvance(direction) { Task { await library.advance(direction) } }
        }
      })
      .onChange(of: library.playbackIdentity) { _ in videoZoom = 0; videoPan = .zero; pinchOrigin = nil }
      ScrollView {
      VStack(alignment: .leading, spacing: 14) {
      if let title = library.currentMediaTitle {
        Text(title).font(.system(size: 28, weight: .heavy)).tracking(-0.7).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
      }
      if music, library.currentMediaTitle != nil {
        if let artist = library.currentMediaArtist, !artist.isEmpty {
          Text(artist).font(.system(size:14)).foregroundStyle(library.palette.variant).lineLimit(1)
        }
        DesktopMusicTransport(library: library)
      }
      if !library.playingVideo && library.mpvSource == nil && library.currentMediaTitle != nil {
        VideoView(player: library.player).frame(height: 72)
      }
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
      ScrollView(.horizontal, showsIndicators: false) { HStack {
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
        Button { library.toggleVideoPlayback() } label: { Image(systemName: "playpause.fill") }
          .help("Play or pause").disabled(library.currentMediaTitle == nil)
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
      } }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    if music && preview && destination == .player { NativeNextMusicCard(library:library) }
    }
  }

}

private struct NativeNextMusicCard: View {
  @ObservedObject var library: LibraryModel
  @State private var item: LibraryModel.Media?
  @State private var remaining = 0
  @State private var artwork: NSImage?
  private var key: String {
    let ticket=library.queue?.ticket
    return "\(library.playbackIdentity)-\(ticket?.queue ?? 0)-\(ticket?.selected ?? 0)-\(ticket?.shuffled ?? false)"
  }
  var body: some View {
    Group {
      if let item {
        Button { Task { await library.advance(1) } } label: {
          HStack(spacing:14) {
            Group {
              if let artwork { Image(nsImage:artwork).resizable().scaledToFill() }
              else { Image(systemName:"music.note").foregroundStyle(library.palette.primary).frame(maxWidth:.infinity,maxHeight:.infinity).background(library.palette.high) }
            }.frame(width:48,height:48).clipShape(RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:4) {
              Text("UP NEXT · \(remaining) tracks").font(.system(size:10,weight:.semibold)).tracking(1).foregroundStyle(library.palette.primary)
              Text(item.title).font(.system(size:14,weight:.bold)).lineLimit(1)
              Text(item.artist).font(.system(size:11)).foregroundStyle(library.palette.variant).lineLimit(1)
            }.frame(maxWidth:.infinity,alignment:.leading)
            NativeMaterialIcon(name:"Next",size:20,color:library.palette.primary)
          }.padding(.horizontal,16).padding(.vertical,10).frame(height:92)
            .background(library.palette.low.opacity(0.72),in:RoundedRectangle(cornerRadius:22))
            .contentShape(RoundedRectangle(cornerRadius:22))
        }.buttonStyle(.plain).disabled(library.busy)
      }
    }.task(id:key) {
      item=nil; artwork=nil
      if let result=await library.nextMusicPreview(), !Task.isCancelled {
        item=result.0; remaining=result.1; artwork=result.2.flatMap(NSImage.init(data:))
      }
    }
  }
}

private struct NativeDesktopDock: View {
  @ObservedObject var library: LibraryModel
  var open: () -> Void
  @State private var position = 0.0
  @State private var duration = 0.0
  @State private var playing = false

  private func clock(_ ms: Double) -> String {
    let seconds = Int(max(0,ms)/1000)
    return String(format:"%d:%02d",seconds/60,seconds%60)
  }
  private var preview: some View {
    Button(action:open) {
      HStack(spacing:10) {
        Group {
          if let art = library.artwork { Image(nsImage:art).resizable().scaledToFill() }
          else { Image(systemName:library.playingVideo ? "film" : "music.note").frame(maxWidth:.infinity,maxHeight:.infinity).background(library.palette.skip) }
        }.frame(width:44,height:44).clipShape(Circle())
        VStack(alignment:.leading,spacing:0) {
          Text(library.currentMediaTitle ?? "").font(.system(size:14,weight:.bold)).lineLimit(1)
          Text(library.currentMediaArtist ?? "").font(.system(size:12)).opacity(0.8).lineLimit(1)
        }
        Spacer(minLength:0)
      }.foregroundStyle(library.palette.onPrimaryContainer).contentShape(Rectangle())
    }.buttonStyle(.plain)
    .simultaneousGesture(DragGesture(minimumDistance: 12).onEnded { value in
      if value.translation.height < -48 && abs(value.translation.height) > abs(value.translation.width) { open() }
    })
  }
  private func transport(_ icon: String, _ label: String, filled: Bool = false, action: @escaping () -> Void) -> some View {
    Button(action:action) {
      NativeMaterialIcon(name:icon,color:filled ? library.palette.onPrimary : library.palette.onPrimaryContainer)
        .frame(width:40,height:40).background(filled ? library.palette.primary : library.palette.skip,in:Circle())
    }.buttonStyle(.plain).help(label).accessibilityLabel(label)
  }
  private func timeline(inline: Bool) -> some View {
    HStack(spacing:0) {
      if inline { Text(clock(position)).font(.system(size:11)).foregroundStyle(library.palette.onPrimaryContainer.opacity(0.8)) }
      NativeWaveSeek(value:duration>0 ? position/duration : 0,enabled:duration>0,playing:playing,
        reducedMotion:library.reducedMotion,active:library.palette.onPrimaryContainer,
        inactive:library.palette.onPrimaryContainer.opacity(0.24)) { fraction in
          let target = fraction*duration
          library.seekPlayback(to:Int64(target)); position = target
        }.frame(height:inline ? 44 : 22)
      if inline { Text(clock(duration)).font(.system(size:11)).foregroundStyle(library.palette.onPrimaryContainer.opacity(0.8)) }
    }
  }
  var body: some View {
    ViewThatFits(in:.horizontal) {
      HStack(spacing:8) {
        preview.frame(width:220)
        timeline(inline:true).frame(minWidth:190)
        controls
      }
      VStack(spacing:0) {
        HStack(spacing:8) { preview; controls }
        timeline(inline:false)
      }
    }
    .padding(.horizontal,12).padding(.top,7).padding(.bottom,3)
    .background(library.palette.primaryContainer,in:RoundedRectangle(cornerRadius:28))
    .overlay { RoundedRectangle(cornerRadius:28).strokeBorder(library.palette.outline.opacity(0.45),lineWidth:1) }
    .shadow(color:.black.opacity(0.46),radius:8,y:3)
    .task(id:library.playbackIdentity) {
      while !Task.isCancelled {
        let snapshot = library.musicPlaybackSnapshot
        position = Double(snapshot.position); duration = Double(snapshot.duration); playing = snapshot.playing
        do { try await Task.sleep(for:.milliseconds(250)) } catch { break }
      }
    }
  }
  private var controls: some View {
    HStack(spacing:3) {
      transport("Previous","Previous track") { Task { await library.advance(-1) } }.disabled(library.busy || !library.canAdvance(-1))
      transport(playing ? "Pause" : "Play",playing ? "Pause" : "Play",filled:true) { library.toggleVideoPlayback() }
      transport("Next","Next track") { Task { await library.advance(1) } }.disabled(library.busy || !library.canAdvance(1))
    }
  }
}

private struct DesktopMusicTransport: View {
  @ObservedObject var library: LibraryModel
  @State private var scrub: Double?
  @State private var position = 0.0
  @State private var duration = 0.0
  @State private var playing = false

  private func time(_ ms: Double) -> String {
    let seconds = Int(max(0, ms) / 1000)
    return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
      : String(format: "%d:%02d", seconds / 60, seconds % 60)
  }

  var body: some View {
    VStack(spacing: 10) {
      NativeWaveSeek(value: duration > 0 ? position/duration : 0, enabled: duration > 0,
        playing: playing, reducedMotion: library.reducedMotion, active: library.palette.primary,
        inactive: library.palette.variant.opacity(0.24)) { fraction in
        let target = fraction * duration
        library.seekPlayback(to: Int64(target)); position = target
      }.frame(height:44)
      HStack {
        Text(time(scrub ?? position))
        Spacer()
        Text(time(duration))
      }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      HStack(spacing: 26) {
        Button { Task { await library.advance(-1) } } label: {
          NativeMaterialIcon(name:"Previous",size:30,color:library.palette.primary).frame(width:48,height:48)
        }.buttonStyle(.plain).disabled(library.busy || !library.canAdvance(-1)).accessibilityLabel("Previous track")
        Button { library.toggleVideoPlayback() } label: {
          NativeMaterialIcon(name:playing ? "Pause" : "Play",size:32,color:library.palette.onPrimary)
            .frame(width:64,height:64)
            .background(library.palette.primary, in: RoundedRectangle(cornerRadius:playing ? 22 : 32))
            .animation(library.reducedMotion ? nil : .easeInOut(duration:0.2),value:playing)
        }.buttonStyle(.plain).accessibilityLabel(playing ? "Pause" : "Play")
        Button { Task { await library.advance(1) } } label: {
          NativeMaterialIcon(name:"Next",size:30,color:library.palette.primary).frame(width:48,height:48)
        }.buttonStyle(.plain).disabled(library.busy || !library.canAdvance(1)).accessibilityLabel("Next track")
      }.frame(maxWidth: .infinity)
      HStack {
        Button { Task { await library.changeShuffle() } } label: {
          Label("Shuffle", systemImage: "shuffle")
            .foregroundStyle(library.queue?.ticket.shuffled == true ? Color.accentColor : Color.secondary)
        }.disabled(library.busy || library.queue?.source.video != false)
        Spacer()
        Button {
          let mode = library.repeatMode == "off" ? "all" : library.repeatMode == "all" ? "one" : "off"
          Task { await library.setRepeat(mode) }
        } label: {
          Label(library.repeatMode == "one" ? "Repeat 1" : "Repeat", systemImage: library.repeatMode == "one" ? "repeat.1" : "repeat")
            .foregroundStyle(library.repeatMode == "off" ? Color.secondary : Color.accentColor)
        }
      }
    }
    .padding(14).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 24))
    .task(id: library.playbackIdentity) {
      scrub = nil
      while !Task.isCancelled {
        let snapshot = library.musicPlaybackSnapshot
        position = Double(snapshot.position)
        duration = Double(snapshot.duration)
        playing = snapshot.playing
        do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
      }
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


// The directory and subpage measure follow settings_view.dart / preference_widgets.dart.
private struct NativeSettingsView: View {
  @ObservedObject var library: LibraryModel
  var close: () -> Void
  var switchMode: () -> Void
  var account: () -> Void
  @State private var section: String?
  @State private var search = ""
  @State private var editMetadata = false
  private let sections: [(title:String, description:String, keywords:String, group:String, icon:String)] = [
    ("Music playback","Crossfade and repeat","automix audio queue song","Playback & library","waveform"),
    ("Video player","Autoplay, gestures and controls","picture in picture pip preload next episode seek speed subtitles volume brightness snapshot gpu renderer refresh rate double tap touch shortcuts sensitivity zones swipe zoom space hold hide boost keyboard bindings command mpv decoder diagnostics","Playback & library","film"),
    ("Library","Scrolling, sort orders and title metadata","horizontal vertical scroll alphabetical newest episodes most played sorting tmdb movie tv api token","Playback & library","line.3.horizontal.decrease"),
    ("Lyrics & translation","Sources, languages and DeepL","lyrics management fallback translator usage google mymemory lrclib api key","Playback & library","captions.bubble"),
    ("Appearance & startup","Navigation, animations and startup view","theme interface corners radius reduced motion access accessibility switch music video","App & accounts","paintpalette"),
    ("Accounts & sync","Telegram, cloud sync and sign-in","privacy security logout worker cloudflare turso password device protection deploy proxy mtproto","App & accounts","person.crop.circle"),
    ("Listen Together","Telegram bot and track delivery","rooms music invite bot token","App & accounts","person.3.fill"),
    ("Storage & backup","Caches, backups and activity","data space cache management clear delete export restore stats watch history listening watching","Storage & support","internaldrive"),
    ("About & updates","App version, releases and licenses","download install version changelog what’s new setup wizard automatic","Storage & support","info.circle"),
  ]
  private var palette: NativeArtworkPalette { library.palette }
  private func heading(_ title: String) -> some View {
    Text(title).font(.system(size:14,weight:.bold)).foregroundStyle(palette.primary)
      .padding(.top,10).padding(.bottom,7).padding(.horizontal,4)
      .frame(maxWidth:.infinity,alignment:.leading).accessibilityAddTraits(.isHeader)
  }
  private func tile(_ title:String, _ description:String? = nil, _ symbol:String, action:@escaping () -> Void) -> some View {
    Button(action:action) {
      HStack(spacing:10) {
        Image(systemName:symbol).font(.system(size:20)).foregroundStyle(palette.primary)
          .frame(width:34,height:34).background(palette.primaryContainer.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
        VStack(alignment:.leading,spacing:2) {
          Text(title).font(.system(size:14,weight:.semibold)).foregroundStyle(palette.onSurface)
          if let description { Text(description).font(.system(size:12)).foregroundStyle(palette.variant) }
        }.frame(maxWidth:.infinity,alignment:.leading)
        Image(systemName:"chevron.right").font(.system(size:14,weight:.medium)).foregroundStyle(palette.primary).frame(width:18)
      }.padding(.horizontal,12).padding(.vertical,2).frame(minHeight:52)
        .background(palette.low,in:RoundedRectangle(cornerRadius:16))
        .overlay { RoundedRectangle(cornerRadius:16).strokeBorder(palette.outline.opacity(0.55),lineWidth:1) }
        .contentShape(RoundedRectangle(cornerRadius:16))
    }.buttonStyle(.plain)
  }
  private func card<Content:View>(@ViewBuilder _ content: () -> Content) -> some View {
    content().padding(.horizontal,12).padding(.vertical,8).frame(maxWidth:.infinity,minHeight:52,alignment:.leading)
      .background(palette.low,in:RoundedRectangle(cornerRadius:16))
      .overlay { RoundedRectangle(cornerRadius:16).strokeBorder(palette.outline.opacity(0.55),lineWidth:1) }
  }
  private func directory(width:CGFloat) -> some View {
    VStack(alignment:.leading,spacing:5) {
      HStack(spacing:12) {
        Image(systemName:"magnifyingglass").font(.system(size:21)).foregroundStyle(palette.primary)
        TextField("Search settings",text:$search).textFieldStyle(.plain)
        if !search.isEmpty { Button { search="" } label: { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("Clear search") }
      }.padding(.horizontal,16).frame(height:48).background(palette.high,in:Capsule()).padding(.bottom,3)
      let terms=search.lowercased().split(whereSeparator:{$0.isWhitespace})
      let matches=sections.filter { item in terms.allSatisfy { (item.title+" "+item.description+" "+item.keywords).lowercased().contains($0) } }
      ForEach(["Playback & library","App & accounts","Storage & support"],id:\.self) { group in
        let items=matches.filter{$0.group==group}
        if !items.isEmpty {
          heading(group)
          LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:width>=720 ? 2 : 1),spacing:5) {
            ForEach(items.indices,id:\.self) { i in
              let item=items[i]
              tile(item.title,item.description,item.icon) { section=item.title }
            }
          }
        }
      }
      if matches.isEmpty { heading("No matching settings"); Text("Try a term like autoplay, lyrics or backups.").font(.system(size:12)).foregroundStyle(palette.variant) }
    }
  }
  var body: some View {
    GeometryReader { geometry in
      let width=min(geometry.size.width, section == nil ? 1000 : 760)
      VStack(alignment:.leading,spacing:9) {
        HStack(spacing:10) {
          Button { if section != nil { section=nil } else { close() } } label: {
            Image(systemName:"arrow.left").font(.system(size:20,weight:.medium)).foregroundStyle(palette.onPrimaryContainer)
              .frame(width:40,height:40).background(palette.primaryContainer,in:Circle())
          }.buttonStyle(.plain).accessibilityLabel(section == nil ? "Back" : "Back to Settings")
          VStack(alignment:.leading,spacing:1) {
            if section != nil { Text("Settings").font(.system(size:12)).foregroundStyle(palette.primary) }
            Text(section ?? "Settings").font(.system(size:24,weight:.bold)).tracking(-0.35)
          }
          Spacer()
        }
        ScrollView {
          VStack(alignment:.leading,spacing:5) {
            if let section { details(section) } else { directory(width:width) }
            if let message=library.error { Text(message).foregroundStyle(palette.variant) }
          }.id(section).frame(maxWidth:.infinity,alignment:.leading)
              .transition(.offset(y:8).combined(with:.opacity))
        }
      }.frame(width:width,alignment:.leading).frame(maxWidth:.infinity,alignment:.leading)
        .animation(library.reducedMotion ? nil : .easeOut(duration:0.15),value:section)
    }.padding(.horizontal,16).padding(.top,8).background(palette.surface).tint(palette.primary)
      .sheet(isPresented:$editMetadata) { MediaDetailsEditor(library:library) }
  }
  private func lyricChoice(_ title:String,_ key:String,_ options:[(String,String)],fallback:String) -> some View {
    card {
      Picker(title,selection:Binding(get:{library.lyricPreferences[key] ?? fallback},set:{value in Task { await library.setLyricPreference(key,value) }})) {
        ForEach(options.indices,id:\.self) { i in Text(options[i].1).tag(options[i].0) }
      }
    }
  }
  @ViewBuilder private func details(_ section:String) -> some View {
    switch section {
    case "Music playback":
      heading("Queue behavior")
      card {
        Toggle("AutoMix crossfade", isOn: Binding(get: { library.autoMix }, set: { enabled in Task { await library.setAutoMix(enabled) } }))
      }
      card {
        Picker("Music repeat", selection: Binding(get: { library.repeatMode }, set: { mode in Task { await library.setRepeat(mode) } })) {
          Text("Off").tag("off"); Text("Repeat queue").tag("all"); Text("Repeat one track").tag("one")
        }
      }
      heading("Audio processing")
      card {
        Slider(value:$library.volume,in:0...100,onEditingChanged:{ editing in if !editing { Task { await library.saveVolume() } } }) { Text("Playback volume") }
      }
      AudioProcessingSettings(library:library)
    case "Video player":
      heading("Playback")
      card {
        Stepper("Video seek step · \(library.videoSeekSeconds) s", value: Binding(
          get: { library.videoSeekSeconds },
          set: { value in Task { await library.setVideoBehavior(seek: value) } }), in: 1...60)
      }
      card {
        Stepper("Default video speed · ×\(library.defaultVideoSpeed.formatted())", value: Binding(
          get: { library.defaultVideoSpeed },
          set: { value in Task { await library.setVideoBehavior(speed: value) } }), in: 0.25...4, step: 0.25)
      }
      card {
        Toggle("Play opened videos automatically", isOn: Binding(get: { library.videoAutoplay }, set: { value in
          Task { await library.setVideoBehavior(autoplay: value) }
        }))
      }
      card {
        Toggle("Automatically skip saved video segments", isOn: Binding(get: { library.videoAutoSkip }, set: { enabled in
          Task { await library.setVideoBehavior(skip: enabled) }
        }))
      }
      card {
        Toggle("Advance after a video ends", isOn: Binding(get: { library.videoAutoAdvance }, set: { value in
          Task { await library.setVideoBehavior(advance: value) }
        }))
      }
      card {
        Toggle("Preserve pitch when changing speed", isOn: Binding(get: { library.videoPitchCorrection }, set: { value in
          Task { await library.setVideoBehavior(pitch: value) }
        }))
      }
      card {
        Picker("Ambient frame effect", selection: Binding(get: { library.videoAppearance["ambientMode", default: "off"] },
          set: { value in Task { await library.setVideoAppearance("ambientMode", value) } })) {
          Text("Off").tag("off")
          Text("Glow").tag("glow")
          Text("Frame extension").tag("frame")
        }
      }
      card {
        Picker("HDR processing", selection: Binding(get: { library.videoAppearance["hdrProfile", default: "off"] },
          set: { value in Task { await library.setVideoAppearance("hdrProfile", value) } })) {
          ForEach(["off", "pq", "hlg", "gamut", "linear"], id: \.self) { value in
            Text(value == "off" ? "Automatic" : value.uppercased()).tag(value)
          }
        }
      }
      card {
        Button("Advanced Video Settings…") { library.editVideoTools() }
      }
    case "Library":
      heading("Sorting")
      ForEach([false,true],id:\.self) { video in
        card {
          Picker(video ? "Video library order":"Music library order",selection:Binding(get:{video ? library.savedVideoOrder : library.savedMusicOrder},set:{order in Task { await library.setSavedOrder(order,video:video) }})) {
            ForEach(video ? ["title","artist","newest","oldest","duration"] : ["title","artist","newest","oldest","duration","mostPlayed"],id:\.self) { sort in
              Text(sort=="mostPlayed" ? "Most played" : sort.capitalized).tag(sort)
            }
          }
        }
      }
      heading("Movie and TV metadata")
      tile("Media details",nil,"film") { editMetadata=true }
      tile("Set artwork for current media",nil,"photo") { Task { await library.changeArtwork(remove:false) } }
      tile("Remove custom artwork",nil,"photo") { Task { await library.changeArtwork(remove:true) } }
    case "Appearance & startup":
      heading("Startup & interface")
      card {
        Picker("Default interface",selection:Binding(get:{library.startInVideo},set:{value in Task { await library.setVideoBehavior(startInVideo:value) }})) {
          Text("Music").tag(false); Text("Video").tag(true)
        }
      }
      tile(library.source.video ? "Switch to Music now":"Switch to Video now",nil,"arrow.left.arrow.right",action:switchMode)
      heading("Navigation")
      card {
        Picker("Navigation style",selection:Binding(get:{library.navigationStyle},set:{value in Task { await library.setChrome(style:value) }})) {
          Text("Classic").tag("classic"); Text("Expressive").tag("expressive"); Text("Full width").tag("fullWidth")
        }
      }
      if library.navigationStyle != "fullWidth" {
        card {
          Stepper("Navigation corner radius · \(Int(library.navigationRadius))",value:Binding(get:{library.navigationRadius},set:{value in Task { await library.setChrome(radius:value) }}),in:0...40,step:5)
        }
      }
      heading("Accessibility")
      card {
        Toggle("Reduce animations",isOn:Binding(get:{library.reducedMotion},set:{value in Task { await library.setChrome(reduced:value) }}))
      }
    case "Lyrics & translation":
      heading("Lyrics management")
      let sources=[("lrclib","LRCLIB"),("lyricsOvh","lyrics.ovh"),("japaneseCatalogs","Japanese catalogues")]
      let translators=[("google","Google Translate"),("myMemory","MyMemory")]
      lyricChoice("Preferred lyrics source","lyrics_first",sources,fallback:"lrclib")
      lyricChoice("Fallback lyrics source","lyrics_fallback",[("none","None")]+sources.filter{$0.0 != library.lyricPreferences["lyrics_first"]},fallback:"none")
      heading("Translation")
      lyricChoice("Preferred translation provider","translation_first",translators,fallback:"google")
      lyricChoice("Fallback translation provider","translation_fallback",[("none","None")]+translators.filter{$0.0 != library.lyricPreferences["translation_first"]},fallback:"none")
      tile("DeepL API keys","Use an API key or synced credential","key") { Task { await library.promptDeepL() } }
      tile("Find and save lyrics",nil,"magnifyingglass") { Task { await library.findLyrics() } }
      tile("Import lyrics",nil,"doc.badge.plus") { Task { await library.changeLyrics(importing:true) } }
      tile("Remove saved lyrics",nil,"trash") { Task { await library.changeLyrics(importing:false) } }
      tile("Translate lyrics",nil,"character.bubble") { Task { await library.translateLyrics() } }
    case "Accounts & sync":
      heading("Telegram account")
      tile("Manage Telegram",nil,"paperplane",action:account)
      heading("Online Sync")
      OnlineSyncSettings(library:library)
    case "Listen Together":
      ListenTogetherSettings(library:library)
    case "Storage & backup":
      heading("Backups")
      tile("Export Encrypted Account…",nil,"externaldrive") { Task { await library.transferAccount(exporting: true) } }.disabled(library.busy)
      tile("Restore Encrypted Account…",nil,"externaldrive") { Task { await library.transferAccount(exporting: false) } }.disabled(library.busy)
      tile("Recover Installed Flutter Account…",nil,"externaldrive") { Task { await library.handoverInstalledAccount() } }.disabled(library.busy)
      tile("Import Flutter Backup or Settings…",nil,"externaldrive") { Task { await library.restorePreferences(migrate: true) } }.disabled(library.busy)
      tile("Undo Account Media Import",nil,"externaldrive") { Task { await library.undoAccountArtifacts() } }.disabled(library.busy)
      tile("Export Preferences…",nil,"externaldrive") { Task { await library.exportBackup() } }.disabled(library.busy)
      tile("Restore Preferences…",nil,"externaldrive") { Task { await library.restorePreferences() } }.disabled(library.busy)
      tile("Undo Last Preference Restore",nil,"externaldrive") { Task { await library.undoPreferenceRestore() } }.disabled(library.busy)
      tile("Export Telegram Video History…",nil,"externaldrive") { Task { await library.exportBackup(video: true) } }.disabled(library.busy)
      tile("Import Telegram Video History into This Account…",nil,"externaldrive") { Task { await library.changeVideoHistory(importing: true) } }.disabled(library.busy)
      tile("Undo Last Video History Import",nil,"externaldrive") { Task { await library.changeVideoHistory(importing: false) } }.disabled(library.busy)
      tile("Export Playlists and Favorites…",nil,"externaldrive") { Task { await library.changeMusicCollections("export") } }.disabled(library.busy)
      tile("Merge Playlists and Favorites…",nil,"externaldrive") { Task { await library.changeMusicCollections("import") } }.disabled(library.busy)
      tile("Undo Last Playlists and Favorites Import",nil,"externaldrive") { Task { await library.changeMusicCollections("undo") } }.disabled(library.busy)
      heading("Activity")
      tile("Playback activity","Listening time and video plays","chart.bar") { Task { await library.showActivity() } }
    case "About & updates":
      heading("Updates")
      tile("Check for updates",nil,"arrow.clockwise") { Task { await library.checkUpdates() } }
    default: EmptyView()
    }
  }
}

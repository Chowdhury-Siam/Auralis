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
  @State private var artworkDrag:CGFloat=0
  @State private var artworkLast:CGFloat=0
  @State private var artworkLastTime:Date?
  @State private var artworkVelocity:CGFloat=0
  @State private var panOrigin: CGSize?
  @State private var fullscreenVideo = false
  @State private var destination: Destination = .home
  @State private var initialSetup = !FileManager.default.fileExists(atPath:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Auralis Standalone/application-v1.sqlite3").path)
    && !UserDefaults.standard.bool(forKey:"nativeSetupCompleted")
  @State private var playerOrigin: Destination = .home
  @State private var dockFrame: CGRect = .zero
  @State private var playerDismissal: CGFloat = 0
  @State private var dockOpening: CGFloat?
  @State private var playerDragging = false
  @State private var playerDragTime: Date?
  @State private var playerDragLast: CGFloat = 0
  @State private var playerDragVelocity: CGFloat = 0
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
        if !compact { Text(item.rawValue).font(NativeTypography.font(size: 14, weight: .semibold)); Spacer(minLength: 0) }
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
              Text(item.rawValue).font(NativeTypography.font(size: full ? 12 : 11, weight: active && full ? .bold : .medium))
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
        Image(systemName: icon).font(NativeTypography.font(size: 22, weight: .medium))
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
          .font(NativeTypography.font(size: 23)).foregroundStyle(accent)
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
            .font(NativeTypography.font(size: 48, weight: .heavy)).tracking(-2)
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

  private func miniPlayer(travel: CGFloat) -> some View {
    NativeDesktopDock(library:library,travel:dockFrame.isEmpty ? travel:max(1,dockFrame.minY),expandDrag:{dockOpening=$0}) { playerOrigin=destination;destination = .player }
      .frame(maxWidth:820)
      .background(GeometryReader { dock in Color.clear.preference(key:NativeDockBounds.self,value:dock.frame(in:.named("musicPlayerHost"))) })
      .padding(.horizontal,12).padding(.vertical,6)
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
    let hasMusic = library.currentMediaTitle != nil && !library.playingVideo
    let expandedMusic = hasMusic && destination == .player
    let shown = expandedMusic ? playerOrigin : destination
    HStack(spacing:0) {
      if !mobile {
        VStack(spacing:8) {
          if !short {
            HStack(spacing:10) {
              Image(systemName:"waveform").font(NativeTypography.font(size:30)).foregroundStyle(accent)
              if !compact { Text("Auralis").font(NativeTypography.font(size:27,weight:.bold)).tracking(-1.3) }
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
        if shown != .settings { HStack(spacing:10) {
          if shown == .player {
            Button { destination = playerOrigin } label: {
              NativeMaterialIcon(name:"Down",color:library.palette.onPrimaryContainer)
                .frame(width:40,height:40).background(library.palette.primaryContainer,in:Circle())
            }.buttonStyle(.plain).help("Close now playing")
          }
          Text(shown == .home ? "AURALIS" : shown == .player ? "Now playing" : shown.rawValue)
            .font(NativeTypography.font(size:shown == .home ? 14 : 22,weight:shown == .home ? .heavy : .bold))
            .tracking(shown == .home ? 2 : -0.35)
            .foregroundStyle(shown == .home ? accent : Color.primary)
          Spacer()
          if mobile && shown != .player {
            Button { openSettings() } label: { NativeMaterialIcon(name:"Settings",color:library.palette.variant).frame(width:40,height:40) }
              .buttonStyle(.plain).help("Settings")
          }
        } }
        ZStack {
          if !hasMusic { playerPage(wide: geometry.size.width >= 1020, preview: geometry.size.width - (mobile ? 0 : compact ? 72 : 202) - 32 >= 680 && geometry.size.height >= 440)
            .opacity(shown == .player ? 1 : 0)
            .allowsHitTesting(shown == .player)
            .accessibilityHidden(shown != .player) }
          if shown == .home { homePage }
          if shown == .browse {
            TelegramView(play: { url, media in
              await library.playTelegram(url, media: media); destination = .player
            }, stopped: library.stopTelegram, worker: library.telegram, tmdbMatch: library.automaticCatalogueMatch,
              embedded: true, initialVideo: library.source.video, onClose: {
                if destination == .browse { destination = .home }
              })
              .id(library.source.video)
          }
          if shown == .library { libraryPage }
          if shown == .settings {
            NativeSettingsView(library: library, close: { initialSetup=false;destination = settingsOrigin }, switchMode: { switchMode() }, account: { telegram = true }, initialSetup:initialSetup, setupFinished:{initialSetup=false;destination = .home})
          }
        }.frame(maxHeight: .infinity)
        if shown != .player && library.currentMediaTitle != nil && !library.roomPlayerHidden { miniPlayer(travel: geometry.size.height) }
        if library.roomPlayerHidden && !library.queueDismissed {
          Button("Show player") { library.revealRoomPlayer(); playerOrigin=destination; destination = .player }
            .buttonStyle(NativeDialogActionStyle(palette:library.palette))
        }
        if library.queueDismissed {
          HStack {
            Text("Queue dismissed").font(NativeTypography.font(size:14));Spacer()
            Button("Undo"){Task { await library.undoDismissMusicQueue() }}
              .buttonStyle(NativeDialogActionStyle(palette:library.palette))
          }.padding(.horizontal,16).padding(.vertical,4)
            .background(library.palette.high,in:RoundedRectangle(cornerRadius:16))
        }
      }.padding(.horizontal, compact ? 16 : 30).padding(.top,short ? 12 : 26)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
      if mobile && shown != .player { bottomNavigation }
      }
      .coordinateSpace(name:"musicPlayerHost")
      .onPreferenceChange(NativeDockBounds.self) { if !$0.isEmpty {dockFrame=$0} }
      .overlay(alignment:.topLeading) {
        if hasMusic {
          GeometryReader { host in
            let full=host.size
            let mini=dockFrame.isEmpty ? CGRect(x:12,y:max(0,full.height-150),width:max(1,full.width-24),height:76):dockFrame
            let progress=expandedMusic ? 1-playerDismissal:(dockOpening ?? 0)
            NativeMusicMorph(progress:progress,mini:mini,full:full,palette:library.palette) {
              VStack(alignment:.leading,spacing:10) {
                HStack(spacing:10) {
                  Button { destination=playerOrigin } label:{
                    NativeMaterialIcon(name:"Down",color:library.palette.onPrimaryContainer)
                      .frame(width:40,height:40).background(library.palette.primaryContainer,in:Circle())
                  }.buttonStyle(.plain).help("Close now playing")
                  Text("Now playing").font(NativeTypography.font(size:22,weight:.bold)).tracking(-0.35)
                  Spacer()
                }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:5).onChanged { value in
                  guard !library.reducedMotion else{return}
                  playerDragging=true
                  if let last=playerDragTime {
                    let dt=value.time.timeIntervalSince(last)
                    if dt>0 {playerDragVelocity=(value.translation.height-playerDragLast)/CGFloat(dt)}
                  }
                  playerDragTime=value.time;playerDragLast=value.translation.height
                  playerDismissal=min(1,max(0,value.translation.height/max(1,mini.minY)))
                }.onEnded { _ in
                  let speed=playerDragVelocity
                  let closing=abs(speed)>500 ? speed>0:playerDismissal>0.18
                  playerDragging=false;playerDragTime=nil;playerDragVelocity=0;playerDragLast=0
                  if closing && !library.reducedMotion {destination=playerOrigin}
                  playerDismissal=0
                })
                playerPage(wide:geometry.size.width>=1020,preview:full.width>=680 && full.height>=440)
              }.padding(.horizontal,compact ? 16:30).padding(.top,short ? 12:26)
            } preview: {
              NativeDesktopDock(library:library,travel:full.height) {}.frame(width:mini.width)
            }
            .animation(library.reducedMotion || playerDragging || dockOpening != nil ? nil:.spring(response:0.44,dampingFraction:0.82),value:progress)
            .allowsHitTesting(expandedMusic).accessibilityHidden(!expandedMusic)
          }
        }
      }

    }
    }
    .background(surface)
    .animation(library.reducedMotion ? nil : .easeInOut(duration:0.35), value:library.palette.roles)
    .onChange(of: destination) { newValue in if newValue != .player && newValue != .settings { playerOrigin = newValue } }
    .preferredColorScheme(.dark)
    .tint(accent)
     .onAppear {if initialSetup {settingsOrigin = .home;destination = .settings}}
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
      ScrollView(library.libraryScrollDirection=="horizontal" ? .horizontal:.vertical) {
        if library.libraryScrollDirection=="horizontal" {
          LazyHGrid(rows:[GridItem(.adaptive(minimum:72),spacing:4)],spacing:4) {
            if let page=library.page,page.source==library.source {ForEach(page.rows){row in mediaRow(row).frame(width:280)}}
          }
        } else {
          LazyVStack(spacing:4) {
            if let page=library.page,page.source==library.source {ForEach(page.rows){row in mediaRow(row)}}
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
            Image(systemName: "music.note").font(NativeTypography.font(size: 60)).foregroundStyle(accent)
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
      .offset(x:music && !library.reducedMotion ? artworkDrag:0)
      .animation(library.reducedMotion ? nil:.easeInOut(duration:0.24),value:library.playbackIdentity)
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
        if music {
          guard abs(value.translation.width)>abs(value.translation.height), !library.busy else{return}
          if let last=artworkLastTime {
            let dt=value.time.timeIntervalSince(last)
            if dt>0 {artworkVelocity=(value.translation.width-artworkLast)/CGFloat(dt)}
          }
          artworkLast=value.translation.width;artworkLastTime=value.time
          artworkDrag=max(-artworkSize*0.35,min(artworkSize*0.35,value.translation.width))
          return
        }
        guard library.mpvSource != nil, videoZoom > 0, library.gestureEnabled("panZoom") else { return }
        let origin = panOrigin ?? videoPan
        panOrigin = origin
        videoPan.width = min(1, max(-1, origin.width + value.translation.width / 240))
        videoPan.height = min(1, max(-1, origin.height + value.translation.height / 180))
        transformVideo()
      }.onEnded { value in
        panOrigin = nil
        if music {
          let committed=abs(artworkDrag)>=min(80,artworkSize*0.18) || (abs(artworkDrag)>=12 && abs(artworkVelocity)>=600)
          let direction=(abs(artworkVelocity)>=600 ? artworkVelocity:artworkDrag)<0 ? 1:-1
          withAnimation(library.reducedMotion ? nil:.easeOut(duration:0.22)){artworkDrag=0}
          artworkLastTime=nil;artworkLast=0;artworkVelocity=0
          if committed && !library.busy && library.canAdvance(direction) { Task { await library.advance(direction) } }
        }
      })
      .onChange(of: library.playbackIdentity) { _ in videoZoom = 0; videoPan = .zero; pinchOrigin = nil; artworkDrag=0;artworkLastTime=nil;artworkVelocity=0 }
      ScrollView {
      VStack(alignment: .leading, spacing: 14) {
      if let title = library.currentMediaTitle {
        Text(title).font(NativeTypography.font(size: 28, weight: .heavy)).tracking(-0.7).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
      }
      if music, library.currentMediaTitle != nil {
        if let artist = library.currentMediaArtist, !artist.isEmpty {
          Text(artist).font(NativeTypography.font(size:14)).foregroundStyle(library.palette.variant).lineLimit(1)
        }
        DesktopMusicTransport(library: library)
      }
      if !library.playingVideo && library.mpvSource == nil && library.currentMediaTitle != nil {
        VideoView(player: library.player).frame(height: 72)
      }
      if let state = library.mpvState, library.mpvSource != nil {
        MpvControls(library: library, state: state)
        if library.playingVideo && !library.videoControlsLocked {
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
              Text("UP NEXT · \(remaining) tracks").font(NativeTypography.font(size:10,weight:.semibold)).tracking(1).foregroundStyle(library.palette.primary)
              Text(item.title).font(NativeTypography.font(size:14,weight:.bold)).lineLimit(1)
              Text(item.artist).font(NativeTypography.font(size:11)).foregroundStyle(library.palette.variant).lineLimit(1)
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

private struct NativeDockBounds: PreferenceKey {
  static var defaultValue: CGRect = .zero
  static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
    let next=nextValue();if !next.isEmpty {value=next}
  }
}

private struct NativeMusicMorph<Content:View, Preview:View>: View, Animatable {
  var progress: CGFloat
  let mini: CGRect
  let full: CGSize
  let palette: NativeArtworkPalette
  @ViewBuilder var content: () -> Content
  @ViewBuilder var preview: () -> Preview
  var animatableData: CGFloat {
    get {progress}
    set {progress=newValue}
  }
  var body: some View {
    let p=min(1,max(0,progress))
    let width=mini.width+(full.width-mini.width)*p
    let height=mini.height+(full.height-mini.height)*p
    let bodyOpacity=min(1,max(0,(p-0.28)/0.62))
    let dockOpacity=1-min(1,max(0,(p-0.12)/0.36))
    ZStack(alignment:.top) {
      palette.primaryContainer
      content().frame(width:full.width,height:full.height,alignment:.top)
        .background(palette.low).opacity(bodyOpacity)
      preview().opacity(dockOpacity).allowsHitTesting(false).accessibilityHidden(true)
    }.frame(width:max(1,width),height:max(1,height),alignment:.top)
      .clipShape(RoundedRectangle(cornerRadius:28*(1-p)))
      .offset(x:mini.minX*(1-p),y:mini.minY*(1-p))
      .opacity(p>0.001 ? 1:0)
  }
}

private struct NativeDesktopDock: View {
  @ObservedObject var library: LibraryModel
  let travel: CGFloat
  var expandDrag: ((CGFloat?) -> Void)? = nil
  @State private var dragLast: CGFloat = 0
  @State private var dragTime: Date?
  @State private var dragVelocity: CGFloat = 0
  @State private var horizontalVelocity: CGFloat = 0
  @State private var horizontalLast: CGFloat = 0
  @State private var dismissalOffset: CGFloat = 0
  @State private var measuredWidth: CGFloat = 1
  @State private var dismissing = false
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
          Text(library.currentMediaTitle ?? "").font(NativeTypography.font(size:14,weight:.bold)).lineLimit(1)
          Text(library.currentMediaArtist ?? "").font(NativeTypography.font(size:12)).opacity(0.8).lineLimit(1)
        }
        Spacer(minLength:0)
      }.foregroundStyle(library.palette.onPrimaryContainer).contentShape(Rectangle())
    }.buttonStyle(.plain)
    .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { value in
      if let last=dragTime {
        let dt=value.time.timeIntervalSince(last)
        if dt>0 {
          dragVelocity=(value.translation.height-dragLast)/CGFloat(dt)
          horizontalVelocity=(value.translation.width-horizontalLast)/CGFloat(dt)
        }
      }
      dragTime=value.time;dragLast=value.translation.height;horizontalLast=value.translation.width
      if !library.playingVideo && !library.reducedMotion && abs(value.translation.height)>abs(value.translation.width) && !dismissing {
        expandDrag?(min(1,max(0,-value.translation.height/max(1,travel))))
      }
      if library.canDismissMusicQueue && !dismissing && abs(value.translation.width)>abs(value.translation.height) {
        dismissalOffset=min(measuredWidth*0.92,max(-measuredWidth*0.92,value.translation.width))
      }
    }.onEnded { value in
      let speed=dragVelocity
      let vx=horizontalVelocity
      dragTime=nil;dragVelocity=0;dragLast=0;horizontalVelocity=0;horizontalLast=0
      let dx=value.translation.width
      if library.canDismissMusicQueue && !dismissing && abs(dx)>abs(value.translation.height) &&
          (abs(dx)>=measuredWidth*0.52 || abs(dx)>=min(48,measuredWidth*0.14) && abs(vx)>=900 && dx*vx>0) {
        let identity=library.playbackIdentity
        dismissing=true
        let target=(dx<0 ? -1.0:1.0)*CGFloat(((NSApp.keyWindow?.contentView?.bounds.width ?? measuredWidth)+measuredWidth)/2+12)
        withAnimation(library.reducedMotion ? nil:.easeOut(duration:0.22)){dismissalOffset=target}
        Task {
          if !library.reducedMotion {try? await Task.sleep(for:.milliseconds(220))}
          await library.dismissMusicQueue(expected:identity)
          dismissalOffset=0;dismissing=false
        }
      } else {
        withAnimation(library.reducedMotion ? nil:.spring(response:0.33,dampingFraction:0.84)){dismissalOffset=0}
      }
      if !library.reducedMotion && abs(value.translation.height)>abs(value.translation.width) &&
          (abs(speed)>500 ? speed<0 : value.translation.height < -travel*0.18) { open() }
      expandDrag?(nil)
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
      if inline { Text(clock(position)).font(NativeTypography.font(size:11)).foregroundStyle(library.palette.onPrimaryContainer.opacity(0.8)) }
      NativeWaveSeek(value:duration>0 ? position/duration : 0,enabled:duration>0,playing:playing,
        reducedMotion:library.reducedMotion,active:library.palette.onPrimaryContainer,
        inactive:library.palette.onPrimaryContainer.opacity(0.24)) { fraction in
          let target = fraction*duration
          library.seekPlayback(to:Int64(target)); position = target
        }.frame(height:inline ? 44 : 22)
      if inline { Text(clock(duration)).font(NativeTypography.font(size:11)).foregroundStyle(library.palette.onPrimaryContainer.opacity(0.8)) }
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
    .background(GeometryReader {bounds in Color.clear.onAppear{measuredWidth=bounds.size.width}.onChange(of:bounds.size.width){measuredWidth=$0}})
    .offset(x:dismissalOffset).allowsHitTesting(!dismissing)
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
  private var palette:NativeArtworkPalette {library.palette}
  private func row(_ title:String,_ icon:String,action:@escaping ()->Void)->some View {
    Button(action:action) {
      NativeSettingsCard(palette:palette) {
        HStack(spacing:10) {
          NativeMaterialIcon(name:icon,size:20,color:palette.primary)
            .frame(width:34,height:34).background(palette.primaryContainer.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
          Text(title).font(NativeTypography.font(size:14,weight:.semibold))
          Spacer()
          NativeMaterialIcon(name:"Chevron",size:18,color:palette.primary)
        }
      }
    }.buttonStyle(.plain)
  }
  var body: some View {
    VStack(alignment:.leading,spacing:5) {
      if let user = library.syncUser {
        NativeSettingsCard(palette:palette) {
          HStack(spacing:10) {
            NativeMaterialIcon(name:"account_circle_outlined",size:24,color:palette.primary)
            VStack(alignment:.leading,spacing:2) {
              Text(user).font(NativeTypography.font(size:14,weight:.semibold))
              Text("Signed in to Online Sync").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
            }
          }
        }
        row("Merge Settings Now","sync_rounded") { Task { await library.sync() } }
        row("Sync DeepL API key","key_rounded") { Task { await library.publishProviderCredential(provider:"deep_l") } }
        row("Sync TMDB read token","movie_filter_outlined") { Task { await library.publishProviderCredential(provider:"tmdb") } }
        row("Sign Out of Sync","logout_rounded") { Task { await library.sync(logout:true) } }
      } else {
        NativeSettingsCard(palette:palette) {
          VStack(alignment:.leading,spacing:10) {
            Text("Sign in to Online Sync").font(NativeTypography.font(size:14,weight:.semibold))
            TextField("Worker HTTPS URL",text:$origin).textFieldStyle(.plain).padding(12).background(palette.high,in:RoundedRectangle(cornerRadius:14))
            TextField("Username",text:$username).textFieldStyle(.plain).padding(12).background(palette.high,in:RoundedRectangle(cornerRadius:14))
            SecureField("Password",text:$password).textFieldStyle(.plain).padding(12).background(palette.high,in:RoundedRectangle(cornerRadius:14))
            Button("Connect Online Sync") {
              let secret=password
              password=""
              Task { await library.sync(origin:origin,username:username,password:secret) }
            }.buttonStyle(NativeDialogActionStyle(palette:palette,primary:true))
              .disabled(origin.isEmpty || username.isEmpty || password.isEmpty)
          }
        }
      }
    }.disabled(library.syncBusy)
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
            .sheet(isPresented:$shareChannel) {
              NativeDialogCard(title:"Queue Current Song",palette:library.palette,width:440) {
                TextField("Telegram username or private invite (optional)",text:$channelHandle)
              } actions:{
                HStack(spacing:8) {
                  Button("Cancel"){channelHandle="";shareChannel=false}.buttonStyle(NativeDialogActionStyle(palette:library.palette))
                  Button("Queue"){
                    let handle=channelHandle;channelHandle="";shareChannel=false
                    Task {await library.queueRoomSong(username:handle)}
                  }.buttonStyle(NativeDialogActionStyle(palette:library.palette,primary:true))
                }
              }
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
      NativeDialogCard(title:target.name,palette:library.palette,width:440) {
        VStack(alignment:.leading,spacing:8) {
          ForEach(abilities,id:\.self) { ability in
            Toggle(ability.capitalized,isOn:Binding(get:{selectedPermissions.contains(ability)},set:{enabled in
              if enabled {selectedPermissions.insert(ability)} else {selectedPermissions.remove(ability)}
            }))
          }
        }.toggleStyle(NativePreferenceToggleStyle(palette:library.palette,reduced:library.reducedMotion))
      } actions:{
        HStack(spacing:8) {
          Button("Remove Participant"){confirmingRemoval=true}.buttonStyle(NativeDialogActionStyle(palette:library.palette))
          Button("Cancel"){participant=nil}.buttonStyle(NativeDialogActionStyle(palette:library.palette))
          Button("Apply"){
            let permissions=abilities.filter{selectedPermissions.contains($0)}
            participant=nil
            Task {await library.updateRoom(["action":"permissions","member_id":target.id,"permissions":permissions])}
          }.buttonStyle(NativeDialogActionStyle(palette:library.palette,primary:true))
        }
      }
      .sheet(isPresented:$confirmingRemoval) {
        NativeDialogCard(title:"Remove \(target.name)?",palette:library.palette,width:440) {
          Text("The invitation link will change.").frame(maxWidth:.infinity,alignment:.leading)
        } actions:{
          HStack(spacing:8) {
            Button("Cancel"){confirmingRemoval=false}.buttonStyle(NativeDialogActionStyle(palette:library.palette))
            Button("Remove"){
              confirmingRemoval=false;participant=nil
              Task {await library.updateRoom(["action":"remove","member_id":target.id])}
            }.buttonStyle(NativeDialogActionStyle(palette:library.palette,primary:true))
          }
        }
      }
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
      NativeDialogCard(title:"Audio processing",palette:library.palette,width:440) {
        VStack(alignment:.leading,spacing:10) {
          let labels=["60 Hz","250 Hz","1 kHz","4 kHz","12 kHz"]
          ForEach(labels.indices,id:\.self) { index in
            Slider(value:$gains[index],in:-12...12,step:1){Text("\(labels[index]) · \(Int(gains[index])) dB")}
          }
          Slider(value:$preamp,in:-18...6,step:1){Text("Preamp · \(Int(preamp)) dB")}
          NativeChoiceControl(title:"ReplayGain",value:$normalization,options:[("off","Off"),("track","Track"),("album","Album")],palette:library.palette)
          Toggle("Peak limiter",isOn:$limiter).toggleStyle(NativePreferenceToggleStyle(palette:library.palette,reduced:library.reducedMotion))
        }
      } actions:{
        HStack(spacing:8){
          Button("Cancel"){editing=false}.buttonStyle(NativeDialogActionStyle(palette:library.palette))
          Button("Apply"){
            let profile:[String:Any]=["gains_db":gains.map{Int($0)},"preamp_db":Int(preamp),"normalize":normalization,"limit_peaks":limiter]
            editing=false;Task {await library.applyAudioProfile(profile)}
          }.buttonStyle(NativeDialogActionStyle(palette:library.palette,primary:true)).keyboardShortcut(.defaultAction)
        }
      }
    }
  }
}

private struct NativeTmdbSettingsDialog:View {
  @ObservedObject var library:LibraryModel
  @Binding var presented:Bool
  @State private var token=""
  @State private var saving=false
  @State private var error:String?
  private var palette:NativeArtworkPalette {library.palette}
  var body:some View {
    NativeDialogCard(title:"TMDB movie and TV metadata",palette:palette,width:500) {
      VStack(alignment:.leading,spacing:10) {
        Text("Paste the API Read Access Token from your TMDB account.").font(NativeTypography.font(size:14)).foregroundStyle(palette.variant)
        SecureField("API Read Access Token",text:$token).textFieldStyle(.plain).padding(12)
          .background(palette.high,in:RoundedRectangle(cornerRadius:14)).disabled(saving)
        Link("Open TMDB API settings",destination:URL(string:"https://www.themoviedb.org/settings/api")!)
        if library.syncUser != nil {
          Button("Use Synced Token…") {presented=false;Task {await library.unlockTmdb()}}
            .buttonStyle(NativeDialogActionStyle(palette:palette))
        }
        if let error {Text(error).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)}
      }
    } actions:{
      HStack(spacing:8) {
        Button("Cancel"){presented=false}.buttonStyle(NativeDialogActionStyle(palette:palette))
        Button("Remove token"){saving=true;Task{await library.forgetTmdbToken();presented=false}}
          .buttonStyle(NativeDialogActionStyle(palette:palette)).disabled(saving)
        Button(saving ? "Saving…" : "Save token"){
          let value=token.trimmingCharacters(in:.whitespacesAndNewlines)
          token="";saving=true
          Task {
            if await library.configureTmdbToken(value) {presented=false}
            else {saving=false;error="Could not save the TMDB token. Check the API Read Access Token."}
          }
        }.buttonStyle(NativeDialogActionStyle(palette:palette,primary:true)).disabled(saving || token.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
      }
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
    NativeDialogCard(title:"Media details",palette:library.palette,width:440) {
      ScrollView {
        VStack(alignment:.leading,spacing:10) {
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
      if let error=library.error {Text(error)}
        }.padding(.vertical,2)
      }.frame(maxHeight:440).toggleStyle(NativePreferenceToggleStyle(palette:library.palette,reduced:library.reducedMotion))
    } actions:{
      HStack {
        Button("Cancel") { dismiss() }.buttonStyle(NativeDialogActionStyle(palette:library.palette))
        Button("Clear Override") { Task { await library.setMetadata(nil); dismiss() } }
          .disabled(library.busy || library.mediaMetadata == nil).buttonStyle(NativeDialogActionStyle(palette:library.palette))
        Button("Save Title") {
          let record: [String: Any] = ["title": title.trimmingCharacters(in: .whitespacesAndNewlines),
                                       "year": Int(year) as Any? ?? NSNull()]
          Task { await library.setMetadata(record); dismiss() }
        }.disabled(library.busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).buttonStyle(NativeDialogActionStyle(palette:library.palette,primary:true))
      }
    }
    .onAppear {
      title = library.currentMediaTitle ?? ""
      if let value = library.mediaMetadata?["year"] as? Int { year = String(value) }
    }
  }
}


// The directory and subpage measure follow settings_view.dart / preference_widgets.dart.
private struct NativeDesktopGestureSettings: View {
  @ObservedObject var library:LibraryModel
  @Binding var presented:Bool
  @State private var config:[String:Any]=[:]
  @State private var loaded=false
  private var disabled:Set<String>{Set(config["disabled"] as? [String] ?? [])}
  private var palette:NativeArtworkPalette{library.palette}
  var body:some View {
    NativeDialogCard(title:"Gesture shortcuts & sensitivity",palette:palette,width:500) {
      ScrollView {
        VStack(alignment:.leading,spacing:8) {
          Text("Individual gestures").font(NativeTypography.font(size:14,weight:.bold)).foregroundStyle(palette.primary)
          let gestures=[("pinchZoom","Pinch to zoom"),("panZoom","Drag to pan a zoomed video"),("keyboard","Keyboard playback shortcuts"),("spaceHold","Hold Space for temporary speed")]
          ForEach(gestures.indices,id:\.self) { index in
            let item=gestures[index]
            Toggle(item.1,isOn:Binding(get:{!disabled.contains(item.0)},set:{enabled in
              var values=disabled;if enabled {values.remove(item.0)} else {values.insert(item.0)}
              config["disabled"]=Array(values).sorted()
            })).toggleStyle(NativePreferenceToggleStyle(palette:palette,reduced:library.reducedMotion))
              .padding(12).background(palette.low,in:RoundedRectangle(cornerRadius:16))
          }
          Text("Sensitivity & timing").font(NativeTypography.font(size:14,weight:.bold)).foregroundStyle(palette.primary)
          NativeChoiceControl(title:"Pinch zoom sensitivity",value:Binding(get:{config["zoomSensitivity"] as? Double ?? 1},set:{config["zoomSensitivity"]=$0}),options:[0.5,1,1.5,2].map{($0,"\($0)×")},palette:palette)
          NativeChoiceControl(title:"Temporary speed",value:Binding(get:{config["boostRate"] as? Double ?? 2},set:{config["boostRate"]=$0}),options:[1.25,1.5,1.75,2,2.5,3].map{($0,"\($0)×")},palette:palette)
          NativeChoiceControl(title:"Space-hold delay",value:Binding(get:{config["spaceHoldMs"] as? Int ?? 400},set:{config["spaceHoldMs"]=$0}),options:[250,400,600,800].map{($0,"\($0) ms")},palette:palette)
        }.disabled(!loaded)
      }.frame(maxHeight:440)
    } actions:{
      HStack(spacing:8) {
        Button("Cancel"){presented=false}.buttonStyle(NativeDialogActionStyle(palette:palette))
        Button("Apply"){let saved=config;presented=false;Task {await library.saveGestureOptions(saved)}}.disabled(!loaded).buttonStyle(NativeDialogActionStyle(palette:palette,primary:true))
      }
    }.task {config=await library.loadGestureOptions();loaded=true}
  }
}

private struct NativeSettingsView: View {
  @ObservedObject var library: LibraryModel
  var close: () -> Void
  var switchMode: () -> Void
  var account: () -> Void
  var initialSetup=false
  var setupFinished:()->Void = {}
  @State private var section: String?
  @State private var nestedSection: String?
  @State private var setupIndex=0
  @State private var backupFromSetup=false
  @State private var search = ""
  @State private var editMetadata = false
  @State private var directionPicker = false
  @State private var backupSelector=false
  @State private var controlEditor=false
  @State private var gestureSettings = false
  @State private var tmdbSettings = false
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
    Text(title).font(NativeTypography.font(size:14,weight:.bold)).foregroundStyle(palette.primary)
      .padding(.top,10).padding(.bottom,7).padding(.horizontal,4)
      .frame(maxWidth:.infinity,alignment:.leading).accessibilityAddTraits(.isHeader)
  }
  private func settingIcon(_ symbol:String) -> some View {
    NativeMaterialIcon(name:symbol,size:20,color:palette.primary)
      .frame(width:34,height:34).background(palette.primaryContainer.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
  }
  private func tile(_ title:String, _ description:String? = nil, _ symbol:String, action:@escaping () -> Void) -> some View {
    Button(action:action) {
      HStack(spacing:10) {
        Group {
          NativeMaterialIcon(name:symbol,size:20,color:palette.primary)
        }
          .frame(width:34,height:34).background(palette.primaryContainer.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
        VStack(alignment:.leading,spacing:2) {
          Text(title).font(NativeTypography.font(size:14,weight:.semibold)).foregroundStyle(palette.onSurface)
          if let description { Text(description).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant) }
        }.frame(maxWidth:.infinity,alignment:.leading)
        NativeMaterialIcon(name:"Chevron",size:18,color:palette.primary)
      }.padding(.horizontal,12).padding(.vertical,2).frame(minHeight:52)
        .background(palette.low,in:RoundedRectangle(cornerRadius:16))
        .overlay { RoundedRectangle(cornerRadius:16).strokeBorder(palette.outline.opacity(0.55),lineWidth:1) }
        .contentShape(RoundedRectangle(cornerRadius:16))
    }.buttonStyle(.plain)
  }
  private func card<Content:View>(@ViewBuilder _ content: () -> Content) -> some View {
    let view=content()
    return NativeSettingsCard(palette:palette) {view}
  }
  private func preferenceSwitch(_ title:String,_ description:String?=nil,icon:String?=nil,value:Binding<Bool>)->some View {
    NativeSettingsCard(palette:palette,selected:value.wrappedValue) {
      Toggle(isOn:value) {
        HStack(spacing:10) {
          if let icon {settingIcon(icon)}
          VStack(alignment:.leading,spacing:2) {
            Text(title).font(NativeTypography.font(size:14))
            if let description {Text(description).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)}
          }
        }
      }
    }
  }
  private func directory(width:CGFloat) -> some View {
    VStack(alignment:.leading,spacing:5) {
      HStack(spacing:12) {
        NativeMaterialIcon(name:"Search",size:21,color:palette.primary)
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
      if matches.isEmpty { heading("No matching settings"); Text("Try a term like autoplay, lyrics or backups.").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant) }
    }
  }
  var body: some View {
    GeometryReader { geometry in
      let width=min(geometry.size.width, section == nil ? 1000 : nestedSection=="DeepL API keys" ? 928 : 728)
      VStack(alignment:.leading,spacing:9) {
        HStack(spacing:10) {
          Button {
            if backupFromSetup && nestedSection=="Backup & Restore" {backupFromSetup=false;nestedSection="Setup wizard"}
            else if nestedSection=="Setup wizard" && setupIndex>0 {setupIndex-=1}
            else if nestedSection != nil {nestedSection=nil}
            else if section != nil {section=nil} else {close()}
          } label: {
            NativeMaterialIcon(name:"Back",size:20,color:palette.onPrimaryContainer)
              .frame(width:40,height:40).background(palette.primaryContainer,in:Circle())
          }.buttonStyle(.plain).accessibilityLabel(section == nil ? "Back" : "Back to Settings")
          VStack(alignment:.leading,spacing:1) {
            if section != nil { Text(nestedSection != nil ? section ?? "Settings":"Settings").font(NativeTypography.font(size:12)).foregroundStyle(palette.primary) }
            Text(nestedSection ?? section ?? "Settings").font(NativeTypography.font(size:24,weight:.bold)).tracking(-0.35)
          }
          Spacer()
        }
        if nestedSection == "Setup wizard" {
          NativeSetupWizard(library:library,finish:{UserDefaults.standard.set(true,forKey:"nativeSetupCompleted");nestedSection=nil;if initialSetup{setupFinished()}},account:account,backup:{backupFromSetup=true;nestedSection="Backup & Restore"},index:$setupIndex)
        } else { ScrollView {
          VStack(alignment:.leading,spacing:5) {
            if let nestedSection { details(nestedSection) } else if let section { details(section) } else { directory(width:width) }
            if let message=library.error { Text(message).foregroundStyle(palette.variant) }
          }.id(nestedSection ?? section).frame(maxWidth:.infinity,alignment:.leading)
              .transition(.offset(y:8).combined(with:.opacity))
        } }
      }.frame(width:width,alignment:.leading).frame(maxWidth:.infinity,alignment:.center)
        .animation(library.reducedMotion ? nil : .easeOut(duration:0.15),value:section)
        .animation(library.reducedMotion ? nil : .easeOut(duration:0.15),value:nestedSection)
    }.onAppear {if initialSetup && nestedSection==nil {section="About & updates";nestedSection="Setup wizard"}}.padding(.horizontal,16).padding(.top,8).background(palette.surface).tint(palette.primary).toggleStyle(NativePreferenceToggleStyle(palette:palette,reduced:library.reducedMotion))
      .sheet(isPresented:$editMetadata) { MediaDetailsEditor(library:library) }
      .sheet(isPresented:$gestureSettings) { NativeDesktopGestureSettings(library:library,presented:$gestureSettings) }
      .sheet(isPresented:$backupSelector) {NativeBackupSelector(library:library,close:{backupSelector=false})}
      .sheet(isPresented:$controlEditor) {NativeVideoLayoutEditor(library:library,presented:$controlEditor)}
      .sheet(isPresented:$tmdbSettings) { NativeTmdbSettingsDialog(library:library,presented:$tmdbSettings) }
      .overlay {
        if directionPicker {
          NativeTranslationDirection(value:library.lyricPreferences["translation_direction"] ?? "japaneseEnglish",palette:palette,reduced:library.reducedMotion,
            cancel:{ directionPicker=false },apply:{ value in directionPicker=false;Task { await library.setLyricPreference("translation_direction",value) } })
        }
      }
  }
  private func lyricChoice(_ title:String,_ key:String,_ options:[(String,String)],fallback:String) -> some View {
    card {
      NativeChoiceControl(title:title,value:Binding(get:{library.lyricPreferences[key] ?? fallback},set:{value in Task { await library.setLyricPreference(key,value) }}),options:options,palette:palette)
    }
  }
  @ViewBuilder private func details(_ section:String) -> some View {
    switch section {
    case "Music playback":
      heading("Queue behavior")
      preferenceSwitch("AutoMix crossfade","Crossfade compatible downloaded tracks.",icon:"graphic_eq_rounded",value:Binding(get:{library.autoMix},set:{enabled in Task{await library.setAutoMix(enabled)}}))
      card {
        NativeChoiceControl(title:"Music repeat",value:Binding(get:{library.repeatMode},set:{mode in Task {await library.setRepeat(mode)}}),options:[("off","Off"),("all","Repeat queue"),("one","Repeat one track")],palette:palette)
      }
      heading("Audio processing")
      card {
        Slider(value:$library.volume,in:0...100,onEditingChanged:{ editing in if !editing { Task { await library.saveVolume() } } }) { Text("Playback volume") }
      }
      AudioProcessingSettings(library:library)
    case "Video player":
      heading("Playback")
      preferenceSwitch("Autoplay on open",value:Binding(get:{library.videoAutoplay},set:{value in Task{await library.setVideoBehavior(autoplay:value)}}))
      preferenceSwitch("Auto-advance to the next video",value:Binding(get:{library.videoAutoAdvance},set:{value in Task{await library.setVideoBehavior(advance:value)}}))
      preferenceSwitch("Automatically skip saved segments",value:Binding(get:{library.videoAutoSkip},set:{value in Task{await library.setVideoBehavior(skip:value)}}))
      preferenceSwitch("Preserve pitch when changing speed",value:Binding(get:{library.videoPitchCorrection},set:{value in Task{await library.setVideoBehavior(pitch:value)}}))
      card {
        NativeChoiceControl(title:"Ambient frame effect",value:Binding(get:{library.videoAppearance["ambientMode",default:"off"]},set:{value in Task {await library.setVideoAppearance("ambientMode",value)}}),options:[("off","Off"),("glow","Glow"),("frame","Frame extension")],palette:palette)
      }
      card {
        NativeChoiceControl(title:"HDR processing",value:Binding(get:{library.videoAppearance["hdrProfile",default:"off"]},set:{value in Task {await library.setVideoAppearance("hdrProfile",value)}}),options:[("off","Automatic"),("pq","BT.2100 PQ"),("hlg","BT.2100 HLG"),("gamut","BT.2020 gamut mapping"),("linear","Linear HDR")],palette:palette)
      }
      heading("Gestures & seeking")
      card {
        HStack(spacing:10) {
          settingIcon("fast_forward_rounded")
          VStack(alignment:.leading,spacing:5) {
            Text("Seek interval · \(library.videoSeekSeconds) seconds").font(NativeTypography.font(size:14,weight:.medium))
            Slider(value:Binding(get:{Double(max(5,min(60,library.videoSeekSeconds)))},set:{value in Task {await library.setVideoBehavior(seek:Int(value))}}),in:5...60,step:5)
              .accessibilityLabel("Seek interval in seconds")
          }
        }
      }
      tile("Gesture shortcuts & sensitivity",nil,"slider.horizontal.3"){gestureSettings=true}
      heading("Audio & playback speed")
      card {
        NativeChoiceControl(title:"Default video speed",value:Binding(get:{library.defaultVideoSpeed},set:{value in Task {await library.setVideoBehavior(speed:value)}}),options:(1...16).map{let speed=Double($0)/4;return (speed,"×"+speed.formatted())},palette:palette)
      }
      heading("Advanced configuration")
      tile("Playback configuration","mpv.conf · Applies when the player reopens","doc.text"){library.editVideoConfiguration(input:false)}
      tile("Keyboard bindings","input.conf · Applies when the player reopens","keyboard"){library.editVideoConfiguration(input:true)}
      heading("Player controls")
      tile("Player control layout","Arrange buttons for portrait and landscape","dashboard_customize_outlined"){controlEditor=true}
      heading("Custom playback controls")
      ForEach(Array(["customOne","customTwo","customThree"].enumerated()),id:\.offset) { index,slot in
        tile("Custom button \(index+1)",nil,"slider.horizontal.3"){library.editVideoCommand(slot:slot)}
      }
    case "Library":
      heading("Scrolling")
      card { NativeChoiceControl(title:"Library scroll direction",value:Binding(get:{library.libraryScrollDirection},set:{v in Task{await library.setSetupPreference("library_scroll_direction",v)}}),options:[("vertical","Vertical"),("horizontal","Horizontal")],palette:palette) }
      heading("Sorting")
      ForEach([false,true],id:\.self) { video in
        card {
          NativeChoiceControl(title:video ? "Video library order":"Music library order",value:Binding(get:{video ? library.savedVideoOrder:library.savedMusicOrder},set:{order in Task {await library.setSavedOrder(order,video:video)}}),options:[("newest","Newest first"),("oldest","Oldest first"),("title","Title (A–Z)"),("artist","Artist (A–Z)"),("duration","Duration (shortest first)")]+(video ? []:[("mostPlayed","Most played")]),palette:palette)
        }
      }
      heading("Movie and TV metadata")
      tile("TMDB movie and TV metadata","API Read Access Token","movie_filter_outlined") { tmdbSettings=true }
      tile("Media details",nil,"film") { editMetadata=true }
      tile("Set artwork for current media",nil,"photo") { Task { await library.changeArtwork(remove:false) } }
      tile("Remove custom artwork",nil,"photo") { Task { await library.changeArtwork(remove:true) } }
    case "Appearance & startup":
      heading("Startup & interface")
      card {
        NativeChoiceControl(title:"Open on startup",value:Binding(get:{library.startInVideo},set:{value in Task {await library.setVideoBehavior(startInVideo:value)}}),options:[(false,"Music"),(true,"Video")],palette:palette)
      }
      tile(library.source.video ? "Switch to Music now":"Switch to Video now",nil,"arrow.left.arrow.right",action:switchMode)
      heading("Navigation")
      card {
        NativeChoiceControl(title:"App navigation",value:Binding(get:{library.navigationStyle},set:{value in Task {await library.setChrome(style:value)}}),options:[("expressive","Expressive pill"),("classic","Classic pill"),("fullWidth","Full width bar")],palette:palette)
      }
      if library.navigationStyle != "fullWidth" {
        card {
          HStack(spacing:12) {
            Text("Corner radius").font(NativeTypography.font(size:14,weight:.medium))
            Spacer()
            Slider(value:Binding(get:{library.navigationRadius},set:{value in Task { await library.setChrome(radius:value) }}),in:0...40,step:5)
            Text("\(Int(library.navigationRadius))").monospacedDigit()
          }
        }
      }
      heading("Accessibility")
      card {
        Toggle(isOn:Binding(get:{library.reducedMotion},set:{value in Task { await library.setChrome(reduced:value) }})) {
          HStack(spacing:10) {
            settingIcon("animation")
            VStack(alignment:.leading,spacing:2) {
              Text("Reduce animations").font(NativeTypography.font(size:14))
              Text("Use simpler transitions and less motion on this device.").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
            }
          }
        }
      }
    case "Lyrics & translation":
      heading("Lyrics management")
      preferenceSwitch("Find lyrics automatically",icon:"lyrics_outlined",value:Binding(get:{library.automaticLyrics},set:{v in Task{await library.setSetupPreference("automatic_lyrics",v)}}))
      preferenceSwitch("Translate automatically",icon:"translate_rounded",value:Binding(get:{library.automaticTranslation},set:{v in Task{await library.setSetupPreference("automatic_translation",v)}}))
      let sources=[("lrclib","LRCLIB"),("lyricsOvh","lyrics.ovh"),("japaneseCatalogs","Japanese catalogues")]
      let translators=[("google","Google Translate"),("myMemory","MyMemory"),("deepL","DeepL")]
      lyricChoice("Preferred lyrics source","lyrics_first",sources,fallback:"lrclib")
      lyricChoice("Fallback lyrics source","lyrics_fallback",[("none","None")]+sources.filter{$0.0 != library.lyricPreferences["lyrics_first"]},fallback:"none")
      heading("Translation")
      tile("Direction",nativeDirectionLabel(library.lyricPreferences["translation_direction"] ?? "japaneseEnglish"),"arrow.left.arrow.right") { directionPicker=true }
      lyricChoice("Preferred translation provider","translation_first",translators,fallback:"google")
      lyricChoice("Fallback translation provider","translation_fallback",[("none","None")]+translators.filter{$0.0 != library.lyricPreferences["translation_first"]},fallback:"none")
      tile("DeepL API keys","Manage API Free keys and usage","vpn_key_rounded") { nestedSection="DeepL API keys" }
      tile("Find and save lyrics",nil,"magnifyingglass") { Task { await library.findLyrics() } }
      tile("Import lyrics",nil,"doc.badge.plus") { Task { await library.changeLyrics(importing:true) } }
      tile("Remove saved lyrics",nil,"trash") { Task { await library.changeLyrics(importing:false) } }
      tile("Translate lyrics",nil,"character.bubble") { Task { await library.translateLyrics() } }
    case "DeepL API keys":
      NativeDeepLSettings(library:library)
    case "Accounts & sync":
      heading("Telegram account")
      tile("Manage Telegram",nil,"paperplane",action:account)
      heading("Online Sync")
      OnlineSyncSettings(library:library)
    case "Listen Together":
      ListenTogetherSettings(library:library)
    case "Storage & backup":
      heading("Temporary storage")
      tile("Music cache","Artwork, lyrics and playback buffers","library_music_outlined"){nestedSection="Music cache"}
      tile("Video cache","Thumbnails and playback buffers","video_library_outlined"){nestedSection="Video cache"}
      heading("Backups")
      tile("Backup & Restore","Export or import your library, activity and preferences","externaldrive") { nestedSection="Backup & Restore" }
      heading("Activity")
      tile("Listening stats","Listening time and play counts","headphones") { Task { await library.showActivity(video:false) } }
      tile("Watching stats","Watch time and video plays","chart.bar") { Task { await library.showActivity(video:true) } }
    case "Music cache", "Video cache":
      NativeCachePage(library:library,video:section=="Video cache")
    case "Backup & Restore":
      tile("Export Backup","Choose activity, library, preferences and account","backup_outlined"){backupSelector=true}.disabled(library.busy)
      tile("Import Backup","Merge selected sections from a backup","restore_rounded"){Task{await library.restorePreferences(migrate:true)}}.disabled(library.busy)
      heading("Telegram account")
      tile("Export Encrypted Account…",nil,"backup_outlined") { Task { await library.transferAccount(exporting: true) } }.disabled(library.busy)
      tile("Restore Encrypted Account…",nil,"externaldrive") { Task { await library.transferAccount(exporting: false) } }.disabled(library.busy)
      tile("Recover Installed Flutter Account…",nil,"externaldrive") { Task { await library.handoverInstalledAccount() } }.disabled(library.busy)
      heading("Flutter migration")
      tile("Import Flutter Backup or Settings…",nil,"restore_rounded") { Task { await library.restorePreferences(migrate: true) } }.disabled(library.busy)
      tile("Undo Account Media Import",nil,"externaldrive") { Task { await library.undoAccountArtifacts() } }.disabled(library.busy)
      heading("Preferences")
      tile("Export Preferences…",nil,"settings_outlined") { Task { await library.exportBackup() } }.disabled(library.busy)
      tile("Restore Preferences…",nil,"externaldrive") { Task { await library.restorePreferences() } }.disabled(library.busy)
      tile("Undo Last Preference Restore",nil,"externaldrive") { Task { await library.undoPreferenceRestore() } }.disabled(library.busy)
      heading("Activity")
      tile("Export Telegram Video History…",nil,"history_rounded") { Task { await library.exportBackup(video: true) } }.disabled(library.busy)
      tile("Import Telegram Video History into This Account…",nil,"externaldrive") { Task { await library.changeVideoHistory(importing: true) } }.disabled(library.busy)
      tile("Undo Last Video History Import",nil,"externaldrive") { Task { await library.changeVideoHistory(importing: false) } }.disabled(library.busy)
      heading("Library")
      tile("Export Playlists and Favorites…",nil,"playlist_play_rounded") { Task { await library.changeMusicCollections("export") } }.disabled(library.busy)
      tile("Merge Playlists and Favorites…",nil,"externaldrive") { Task { await library.changeMusicCollections("import") } }.disabled(library.busy)
      tile("Undo Last Playlists and Favorites Import",nil,"externaldrive") { Task { await library.changeMusicCollections("undo") } }.disabled(library.busy)
    case "About & updates":
      heading("Updates")
      tile("Check for updates",nil,"arrow.clockwise") { Task { await library.checkUpdates() } }
      heading("Help & information")
      tile("Release notes",nil,"new_releases_outlined") { nestedSection="Release notes" }
      tile("Setup wizard","Review startup and device setup","auto_awesome_rounded"){setupIndex=0;nestedSection="Setup wizard"}
      tile("Open-source licenses",nil,"doc.text") { nestedSection="Open-source licenses" }
      heading("Metadata credits")
      card {
        VStack(alignment:.leading,spacing:4) {
          Text("TMDB").font(NativeTypography.font(size:14,weight:.semibold))
          Text("This product uses the TMDB API but is not endorsed or certified by TMDB.").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
          Link("The Movie Database",destination:URL(string:"https://www.themoviedb.org/")!)
        }
      }
    case "Release notes":
      if let url=Bundle.main.url(forResource:"release-notes",withExtension:"json"),
         let bytes=try? Data(contentsOf:url),
         let report=(try? JSONSerialization.jsonObject(with:bytes)) as? [String:Any],
         let releases=report["releases"] as? [[String:Any]] {
        ForEach(releases.indices,id:\.self) { index in
          let release=releases[index]
          heading("Auralis " + (release["version"] as? String ?? ""))
          ForEach(release["changes"] as? [String] ?? [],id:\.self) { change in
            card { Text(change).font(NativeTypography.font(size:14)) }
          }
        }
      }
    case "Open-source licenses":
      if let folder=Bundle.main.resourceURL?.appendingPathComponent("licenses"),
         let files=try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) {
        ForEach(files.sorted{$0.lastPathComponent<$1.lastPathComponent},id:\.self) { file in
          tile(file.deletingPathExtension().lastPathComponent,nil,"doc.text") {
            if let contents=try? String(contentsOf:file,encoding:.utf8) {
              let panel=NativePrompt(palette:palette,reduced:library.reducedMotion)
              panel.messageText=file.deletingPathExtension().lastPathComponent
              let text=NSTextView(frame:NSRect(x:0,y:0,width:420,height:300))
              text.string=contents;text.isEditable=false
              let scroll=NSScrollView(frame:text.frame);scroll.documentView=text;scroll.hasVerticalScroller=true
              panel.accessoryView=scroll;panel.addButton(withTitle:"Close");_ = panel.runModal()
            }
          }
        }
      }
    default: EmptyView()
    }
  }
}

// Flutter BackupExportPage: section ownership and labels stay in the same order.
private struct NativeBackupSelector:View {
  @ObservedObject var library:LibraryModel
  let close:()->Void
  private struct Item:Identifiable {
    let id:String
    let title:String
    let subtitle:String
    let icon:String
    init(_ id:String,_ title:String,_ subtitle:String,_ icon:String){self.id=id;self.title=title;self.subtitle=subtitle;self.icon=icon}
  }
  private static let groups:[(String,[Item])]=[
    ("Activity",[
      Item("recent","Music history","Your recently played songs.","history_rounded"),
      Item("listening","Listening stats","Listening time, play counts and rankings.","insights_rounded"),
      Item("videoHistory","Telegram video history","Recent videos, resume positions and watched markers.","video_library_outlined"),
      Item("watching","Watching stats","Watch time, play counts and daily activity.","bar_chart_rounded"),
      Item("videoBookmarks","Video bookmarks & skip segments","Saved timestamps and custom skip ranges.","bookmarks_outlined")]),
    ("Library",[
      Item("playlists","Playlists","Your custom playlists and track order.","playlist_play_rounded"),
      Item("favorites","Favorites","Tracks you marked as favorites.","favorite_border_rounded"),
      Item("channels","Telegram channels","Selected music channels and your last open video channel.","campaign_outlined"),
      Item("hiddenChannels","Hidden Telegram channels","Channels hidden from your music and video libraries.","visibility_off_outlined")]),
    ("Preferences",[
      Item("preferences","App & navigation","Startup mode, navigation, library scrolling and app updates.","settings_outlined"),
      Item("musicPlayback","Music playback & library","Volume, Auto Mix, repeat and library sorting.","music_note_rounded"),
      Item("lyrics","Lyrics & translation","Lyrics sources, translation language and provider preferences.","lyrics_outlined"),
      Item("visualizer","Visualizer & spectrum","Visualizer presets, spectrum style, palette and frame rate.","graphic_eq_rounded"),
      Item("videoPlayback","Video playback & display","Speed, autoplay, picture-in-picture, HDR and video sorting.","play_circle_outline_rounded"),
      Item("videoControls","Video controls & gestures","Control layouts, gestures, seek steps and orientation preferences.","tune_rounded"),
      Item("videoSubtitles","Video subtitles & channel settings","Subtitle styling, saved audio tracks and channel-specific adjustments.","subtitles_outlined")])]
  private static var all:Set<String>{Set(groups.flatMap{$0.1.map(\.id)})}
  @State private var selected=NativeBackupSelector.all
  @State private var includeTelegram=false
  @State private var available=false
  @State private var saving=false
  @State private var issue:String?
  private var palette:NativeArtworkPalette{library.palette}
  private var count:Int{selected.count+(includeTelegram ? 1:0)}
  private var total:Int{Self.all.count+(available ? 1:0)}
  private func row(_ title:String,_ subtitle:String,_ icon:String,value:Binding<Bool>)->some View {
    NativeSettingsCard(palette:palette,selected:value.wrappedValue) {
      Toggle(isOn:value) {
        HStack(spacing:10) {
          NativeMaterialIcon(name:icon,size:20,color:palette.primary).frame(width:34,height:34)
            .background(palette.primaryContainer.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
          VStack(alignment:.leading,spacing:2) {
            Text(title).font(NativeTypography.font(size:14,weight:.medium))
            Text(subtitle).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
          }
        }
      }.toggleStyle(NativePreferenceToggleStyle(palette:palette,reduced:library.reducedMotion))
    }
  }
  private func header(_ title:String)->some View{
    Text(title).font(NativeTypography.font(size:14,weight:.bold)).foregroundStyle(palette.primary).padding(.top,10).padding(.bottom,3)
  }
  var body:some View {
    VStack(spacing:9) {
      HStack(spacing:10) {
        Button(action:close){NativeMaterialIcon(name:"close_rounded",size:20,color:palette.onPrimaryContainer).frame(width:40,height:40).background(palette.primaryContainer,in:Circle())}
          .buttonStyle(.plain).disabled(saving).accessibilityLabel("Close export")
        VStack(alignment:.leading,spacing:1){
          Text("Backup & Restore").font(NativeTypography.font(size:12)).foregroundStyle(palette.primary)
          Text("Export Backup").font(NativeTypography.font(size:24,weight:.bold))
        }
        Spacer()
      }
      ScrollView{
        VStack(alignment:.leading,spacing:5){
          header("Choose what to include in your backup.")
          Text("\(count) of \(total) sections selected").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
          ForEach(Self.groups.indices,id:\.self){index in
            let group=Self.groups[index]
            header(group.0)
            ForEach(group.1){item in
              row(item.title,item.subtitle,item.icon,value:Binding(get:{selected.contains(item.id)},set:{value in
                if value{selected.insert(item.id)}else{selected.remove(item.id)};issue=nil
              }))
            }
          }
          header("Account")
          row("Include Telegram account",available ? "Adds your sign-in in a password-protected backup. Playback briefly pauses.":"Connect Telegram to include your sign-in.","lock_outline_rounded",value:$includeTelegram).disabled(!available)
        }.disabled(saving).padding(.bottom,12)
      }
      VStack(alignment:.leading,spacing:8){
        if saving{ProgressView().progressViewStyle(.linear)}
        if let issue{Text(issue).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)}
        HStack(spacing:8){
          Button{selected=Self.all;includeTelegram=available;issue=nil}label:{NativeMaterialIcon(name:"select_all_rounded",size:21,color:palette.onPrimaryContainer).frame(width:40,height:40).background(palette.primaryContainer,in:Circle())}
            .buttonStyle(.plain).help("Select all").disabled(saving || count==total)
          Button{selected=[];includeTelegram=false;issue=nil}label:{NativeMaterialIcon(name:"deselect_rounded",size:21,color:palette.onPrimaryContainer).frame(width:40,height:40).background(palette.primaryContainer,in:Circle())}
            .buttonStyle(.plain).help("Deselect all").disabled(saving || count==0)
          Spacer()
          Button{
            saving=true;issue=nil
            let sections=selected.sorted();let include=includeTelegram
            Task {
              defer{saving=false}
              do{if try await library.exportSelectedBackup(sections,includeTelegram:include){close()}}
              catch{issue="Could not export the selected backup. Check the account, backup password, or file access."}
            }
          }label:{HStack(spacing:8){NativeMaterialIcon(name:"save_rounded",size:20,color:palette.onPrimary);Text("Export Backup")}.frame(minHeight:36)}
            .buttonStyle(NativeDialogActionStyle(palette:palette,primary:true)).disabled(saving || count==0)
        }
      }.padding(10).background(palette.high,in:RoundedRectangle(cornerRadius:16))
    }.padding(16).frame(width:680,height:650).background(palette.surface)
      .interactiveDismissDisabled(saving)
      .task {available=await library.backupAccountAvailable();includeTelegram=available}
  }
}

// Flutter VideoControlZone defaults, limits, supported desktop buttons and wire keys.
struct NativeVideoControlLayout:Sendable {
  var layouts:[String:[String]]=[:]
  var transparent=false
  var animation="standard"
  init(_ data:[String:Any]=[:]){
    layouts=data["controlLayouts"] as? [String:[String]] ?? [:]
    transparent=data["transparentControls"] as? Bool ?? false
    animation=data["animation"] as? String ?? "standard"
  }
  static let zones=[("topStart","Top left"),("topEnd","Top right"),("bottomStart","Bottom left"),("bottomEnd","Bottom right")]
  static let controls=[("decoder","Decoder"),("audio","Audio tracks"),("subtitles","Subtitles"),("lock","Lock controls"),
    ("speed","Playback speed"),("queue","Now playing queue"),("zoom","Video size and zoom"),("screenshot","Save video frame"),
    ("fullscreen","Fullscreen"),("skipBack","Seek backward"),("skipForward","Seek forward"),("stats","Playback information"),
    ("skipSegments","Skip segments"),("customOne","Custom button 1"),("customTwo","Custom button 2"),("customThree","Custom button 3")]
  static func defaults(_ zone:String,wide:Bool)->[String]{
    switch zone{
    case "topEnd":return ["decoder","audio","subtitles"]
    case "bottomStart":return ["lock","speed"]
    case "bottomEnd":return wide ? ["queue","zoom","screenshot","fullscreen"]:["queue","zoom","fullscreen"]
    default:return []
    }
  }
  func buttons(_ zone:String,wide:Bool)->[String] {
    let values=layouts[(wide ? "landscape":"portrait")+":"+zone] ?? Self.defaults(zone,wide:wide)
    return values.filter{value in Self.controls.contains{$0.0==value}}
  }
}
private struct NativeControlChipFlow:Layout {
  var spacing:CGFloat=6
  private func positions(_ subviews:Subviews,width:CGFloat)->([CGPoint],CGSize){
    var result:[CGPoint]=[],x:CGFloat=0,y:CGFloat=0,row:CGFloat=0,used:CGFloat=0
    for view in subviews{
      let size=view.sizeThatFits(.unspecified)
      if x>0 && x+size.width>width{x=0;y+=row+spacing;row=0}
      result.append(CGPoint(x:x,y:y));used=max(used,x+size.width)
      x+=size.width+spacing;row=max(row,size.height)
    }
    return (result,CGSize(width:used,height:y+row))
  }
  func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ())->CGSize{
    positions(subviews,width:proposal.width ?? .infinity).1
  }
  func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()){
    let result=positions(subviews,width:bounds.width)
    for (index,view) in subviews.enumerated(){
      let point=result.0[index]
      view.place(at:CGPoint(x:bounds.minX+point.x,y:bounds.minY+point.y),anchor:.topLeading,proposal:.unspecified)
    }
  }
}
private struct NativeVideoLayoutEditor:View {
  @ObservedObject var library:LibraryModel
  @Binding var presented:Bool
  @State private var layout=NativeVideoControlLayout()
  @State private var wide=true
  @State private var zone="topEnd"
  @State private var busy=true
  @State private var loaded=false
  @State private var issue:String?
  private var palette:NativeArtworkPalette{library.palette}
  private var items:[String]{layout.buttons(zone,wide:wide)}
  private var limit:Int{zone.hasPrefix("top") ? 3:5}
  private func label(_ name:String)->String{library.videoButtons[name]?.label ?? NativeVideoControlLayout.controls.first{$0.0==name}?.1 ?? name}
  private func chip(_ title:String,selected:Bool,enabled:Bool=true,action:@escaping()->Void)->some View{
    Button(action:action){
      HStack(spacing:5){
        if selected{NativeMaterialIcon(name:"check_rounded",size:16,color:palette.onPrimaryContainer)}
        Text(title).font(NativeTypography.font(size:13,weight:.medium))
      }.padding(.horizontal,12).frame(minHeight:34)
       .foregroundStyle(selected ? palette.onPrimaryContainer:palette.onSurface)
       .background(selected ? palette.primaryContainer:palette.low,in:RoundedRectangle(cornerRadius:selected ? 15:9))
       .overlay{RoundedRectangle(cornerRadius:selected ? 15:9).strokeBorder(palette.outline.opacity(0.6),lineWidth:1)}
    }.buttonStyle(.plain).disabled(!enabled || busy)
  }
  private func save(_ key:String,slot:String?=nil,value:Any){
    guard !busy else{return};busy=true;issue=nil
    Task{defer{busy=false};do{layout=try await library.saveControlLayout(key:key,slot:slot,value:value)}
      catch{issue="The control layout could not be saved."}}
  }
  private func setItems(_ next:[String]){save("controlLayouts",slot:(wide ? "landscape":"portrait")+":"+zone,value:next)}
  var body:some View{
    NativeDialogCard(title:"Player control layout",palette:palette,width:560){
      ScrollView{
        VStack(alignment:.leading,spacing:10){
          Text("Design portrait and landscape layouts independently.").font(NativeTypography.font(size:14)).foregroundStyle(palette.variant)
          Text("Layout & position").font(NativeTypography.font(size:14,weight:.bold)).foregroundStyle(palette.primary)
          HStack(spacing:8){chip("Portrait",selected: !wide){wide=false};chip("Landscape",selected:wide){wide=true}}
          NativeControlChipFlow{
            ForEach(NativeVideoControlLayout.zones.indices,id:\.self){i in
              let entry=NativeVideoControlLayout.zones[i]
              chip(entry.1,selected:zone==entry.0){zone=entry.0}
            }
          }
          Text("Buttons in this area · \(items.count)/\(limit)").font(NativeTypography.font(size:14,weight:.bold)).foregroundStyle(palette.primary)
          Text("Selected buttons appear in selection order. Each area has a fixed limit.").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
          NativeControlChipFlow{
            ForEach(items+NativeVideoControlLayout.controls.map{$0.0}.filter{!items.contains($0)},id:\.self){name in
              let selected=items.contains(name)
              chip(label(name),selected:selected,enabled:selected || items.count<limit){
                setItems(selected ? items.filter{$0 != name}:items+[name])
              }
            }
          }
          Text("Appearance & motion").font(NativeTypography.font(size:14,weight:.bold)).foregroundStyle(palette.primary)
          NativeSettingsCard(palette:palette,selected:layout.transparent){
            Toggle("Transparent button backgrounds",isOn:Binding(get:{layout.transparent},set:{save("transparentControls",value:$0)}))
              .toggleStyle(NativePreferenceToggleStyle(palette:palette,reduced:library.reducedMotion))
          }
          NativeSettingsCard(palette:palette){
            NativeChoiceControl(title:"Control animation",value:Binding(get:{layout.animation},set:{save("animation",value:$0)}),
              options:[("standard","Default"),("elastic","Elastic bounce"),("scale","Cinematic scale"),("slide","Slide up"),("fade","Minimal fade")],palette:palette)
          }
          if let issue{Text(issue).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)}
          if busy{ProgressView().progressViewStyle(.linear)}
        }.disabled(!loaded || busy)
      }.frame(maxHeight:470)
    }actions:{
      HStack(spacing:8){
        Button("Reset this area"){save("controlLayouts",slot:(wide ? "landscape":"portrait")+":"+zone,value:NSNull())}
          .buttonStyle(NativeDialogActionStyle(palette:palette)).disabled(!loaded || busy)
        Button("Done"){presented=false}.buttonStyle(NativeDialogActionStyle(palette:palette,primary:true)).disabled(busy)
      }
    }.task{
      wide=(NSApp.keyWindow?.contentLayoutRect.width ?? 660)>=660
      defer{busy=false}
      do{layout=try await library.loadControlLayout();loaded=true}catch{issue="Could not load player control layouts."}
    }.interactiveDismissDisabled(busy)
  }
}

// Direct port of DeepLSettingsView: account quota, per-device usage, active key,
// verify before saving, and remove confirmation. Secrets never enter usage rows.
private struct NativeDeepLSettings:View {
  @ObservedObject var library:LibraryModel
  @State private var keys:[NativeDeepLUsage]=[]
  @State private var refreshing=false
  @State private var loaded=false
  @State private var issue:String?
  @State private var adding=false
  @State private var importing=false
  @State private var removal:NativeDeepLUsage?
  private var palette:NativeArtworkPalette{library.palette}
  private var canAdd:Bool{loaded && !refreshing && keys.count<10}
  private func refresh(){
    guard !refreshing else{return};refreshing=true;issue=nil
    Task{
      defer{refreshing=false}
      do{keys=try await library.deepLKeys(refresh:true);loaded=true}
      catch{issue="Could not load the saved DeepL keys."}
    }
  }
  private func update(_ action:@escaping() async throws->[NativeDeepLUsage]){
    guard !refreshing else{return};refreshing=true;issue=nil
    Task{defer{refreshing=false};do{keys=try await action()}catch{issue="Could not save the DeepL key change."}}
  }
  private var addButton:some View{
    Button{adding=true}label:{HStack{NativeMaterialIcon(name:"add_rounded",size:18,color:palette.onPrimary);Text("Add key")}}
      .buttonStyle(NativeDialogActionStyle(palette:palette,primary:true)).disabled(!canAdd)
  }
  private func quota(_ key:NativeDeepLUsage)->some View{
    VStack(alignment:.leading,spacing:7){
      Text("Account quota").font(NativeTypography.font(size:14,weight:.medium))
      if let used=key.used,let limit=key.limit{
        Text(max(0,limit-used).formatted()).font(NativeTypography.font(size:24,weight:.heavy))
        Text("Characters remaining this billing period").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
        ProgressView(value:limit==0 ? 1:min(1,Double(used)/Double(limit))).tint(palette.primary).accessibilityLabel("Account quota used")
        Text("\(used.formatted()) of \(limit.formatted()) account characters used").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
      }else{Text("Account quota unavailable").font(NativeTypography.font(size:14)).foregroundStyle(palette.variant)}
    }.frame(maxWidth:.infinity,alignment:.leading)
  }
  private func usage(_ key:NativeDeepLUsage)->some View{
    VStack(alignment:.leading,spacing:8){
      Text("Usage on this device").font(NativeTypography.font(size:14,weight:.medium))
      let measures=[("Characters submitted",key.submitted),("Characters billed",key.billed),("Requests",key.requests),("Translated segments",key.segments)]
      LazyVGrid(columns:[GridItem(.adaptive(minimum:115),spacing:8)],spacing:8){
        ForEach(measures.indices,id:\.self){i in
          VStack(alignment:.leading,spacing:2){
            Text(measures[i].1.formatted()).font(NativeTypography.font(size:16,weight:.bold))
            Text(measures[i].0).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
          }.padding(.horizontal,12).padding(.vertical,8).frame(maxWidth:.infinity,alignment:.leading)
            .background(palette.high,in:RoundedRectangle(cornerRadius:12))
        }
      }
    }.frame(maxWidth:.infinity,alignment:.leading)
  }
  private func keyCard(_ key:NativeDeepLUsage)->some View{
    NativeSettingsCard(palette:palette,selected:key.selected){
      VStack(alignment:.leading,spacing:12){
        HStack(spacing:10){
          NativeMaterialIcon(name:"key_rounded",size:20,color:palette.primary).frame(width:34,height:34)
            .background(palette.primaryContainer.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
          Text(key.label).font(NativeTypography.font(size:22,weight:.bold)).lineLimit(2)
          Spacer()
          Button{removal=key}label:{NativeMaterialIcon(name:"delete_outline_rounded",size:22,color:palette.variant).frame(width:38,height:38)}
            .buttonStyle(.plain).help("Remove "+key.label).disabled(refreshing)
        }
        if key.selected{Text("Active key").font(NativeTypography.font(size:13,weight:.medium)).padding(.horizontal,10).padding(.vertical,5)
          .foregroundStyle(palette.onPrimaryContainer).background(palette.primaryContainer,in:RoundedRectangle(cornerRadius:10))}
        ViewThatFits(in:.horizontal){
          HStack(alignment:.top,spacing:24){quota(key);usage(key)}.frame(minWidth:560)
          VStack(alignment:.leading,spacing:16){quota(key);usage(key)}
        }
        if let issue=key.issue{Text(issue).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)}
        if !key.selected{
          Button("Use key"){update{try await library.selectDeepLKey(key.id)}}
            .buttonStyle(NativeDialogActionStyle(palette:palette)).disabled(refreshing)
        }
      }
    }
  }
  var body:some View{
    VStack(alignment:.leading,spacing:5){
      NativeSettingsCard(palette:palette){
        HStack(spacing:10){
          NativeMaterialIcon(name:"translate_rounded",size:20,color:palette.primary).frame(width:34,height:34)
            .background(palette.primaryContainer.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
          Text("Manage the DeepL API Free keys used for lyrics translation.").font(NativeTypography.font(size:14)).foregroundStyle(palette.variant)
          Spacer()
          if !keys.isEmpty{addButton}
          Button(action:refresh){NativeMaterialIcon(name:"refresh_rounded",size:22,color:palette.onPrimaryContainer).frame(width:40,height:40).background(palette.primaryContainer,in:Circle())}
            .buttonStyle(.plain).disabled(refreshing).help("Refresh account usage")
        }
      }
      if refreshing{ProgressView().progressViewStyle(.linear).accessibilityLabel("Refreshing DeepL usage")}
      if let issue{Text(issue).font(NativeTypography.font(size:14)).foregroundStyle(palette.variant).padding(8)}
      if keys.isEmpty{
        NativeSettingsCard(palette:palette){
          VStack(spacing:12){
            NativeMaterialIcon(name:"vpn_key_rounded",size:28,color:palette.onPrimaryContainer).frame(width:58,height:58)
              .background(palette.primaryContainer,in:RoundedRectangle(cornerRadius:19))
            Text("Add your first API key").font(NativeTypography.font(size:24,weight:.bold))
            Text("Paste a key from your DeepL account. Auralis verifies it before saving.")
              .font(NativeTypography.font(size:14)).foregroundStyle(palette.variant).multilineTextAlignment(.center)
            addButton
          }.padding(.vertical,8).frame(maxWidth:400).frame(maxWidth:.infinity)
        }
      }else{
        Text("Saved keys").font(NativeTypography.font(size:14,weight:.bold)).foregroundStyle(palette.primary).padding(.top,10)
        Text("\(keys.count) of 10 keys. Keys on the same DeepL account share its quota.")
          .font(NativeTypography.font(size:12)).foregroundStyle(palette.variant).padding(.bottom,3)
        ForEach(keys){key in keyCard(key)}
      }
      // Retain the existing encrypted Online Sync credential import pathway.
      if library.syncUser != nil{
        Button("Use synced DeepL key…"){importing=true}
          .buttonStyle(NativeDialogActionStyle(palette:palette)).disabled(!canAdd)
      }
    }.task{refresh()}
      .onChange(of:library.deepLUsageRevision){_ in
        guard !refreshing else{return}
        Task{if let current=try? await library.deepLKeys(){keys=current}}
      }
      .sheet(isPresented:$adding){NativeDeepLAddDialog(library:library,synced:false,close:{adding=false},saved:{keys=$0;adding=false})}
      .sheet(isPresented:$importing){NativeDeepLAddDialog(library:library,synced:true,close:{importing=false},saved:{keys=$0;importing=false})}
      .sheet(item:$removal){key in
        NativeDialogCard(title:"Remove DeepL key?",palette:palette,width:440){
          Text("Remove the saved key and this device’s usage count for “\(key.label)”.").font(NativeTypography.font(size:14))
        }actions:{
          HStack{
            Button("Cancel"){removal=nil}.buttonStyle(NativeDialogActionStyle(palette:palette))
            Button("Remove key"){removal=nil;update{try await library.removeDeepLKey(key.id)}}
              .buttonStyle(NativeDialogActionStyle(palette:palette,primary:true))
          }
        }
      }
  }
}
private struct NativeDeepLAddDialog:View {
  @ObservedObject var library:LibraryModel
  let synced:Bool
  let close:()->Void
  let saved:([NativeDeepLUsage])->Void
  @State private var label=""
  @State private var secret=""
  @State private var saving=false
  @State private var error:String?
  private var palette:NativeArtworkPalette{library.palette}
  private func submit(){
    guard !saving else{return};saving=true;error=nil
    let value=secret
    Task{
      defer{saving=false}
      do{
        let keys: [NativeDeepLUsage]
        if synced{keys=try await library.importSyncedDeepLKey(passphrase:value,label:label)}
        else{keys=try await library.addDeepLKey(label:label,secret:value)}
        secret="";saved(keys)
      }catch{self.error=(error as? LocalizedError)?.errorDescription ?? "Could not verify or save the DeepL key."}
    }
  }
  var body:some View{
    NativeDialogCard(title:synced ? "Unlock synced DeepL key":"Add DeepL API Free key",palette:palette,width:460){
      VStack(alignment:.leading,spacing:12){
        HStack(spacing:9){
          NativeMaterialIcon(name:"badge_outlined",size:19,color:palette.variant)
          TextField("Account label (for example, Personal)",text:$label).textFieldStyle(.plain)
        }.padding(12).background(palette.low,in:RoundedRectangle(cornerRadius:14))
        HStack(spacing:9){
          NativeMaterialIcon(name:"lock_outline_rounded",size:19,color:palette.variant)
          SecureField(synced ? "Sync passphrase":"API Free key",text:$secret).textFieldStyle(.plain).onSubmit{submit()}
        }.padding(12).background(palette.low,in:RoundedRectangle(cornerRadius:14))
        if let error{Text(error).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)}
        if saving{ProgressView().progressViewStyle(.linear).accessibilityLabel("Verifying the DeepL key")}
      }.disabled(saving)
    }actions:{
      HStack(spacing:8){
        Button("Cancel",action:close).buttonStyle(NativeDialogActionStyle(palette:palette)).disabled(saving)
        Button("Save key"){submit()}.buttonStyle(NativeDialogActionStyle(palette:palette,primary:true)).disabled(saving || label.isEmpty || secret.isEmpty)
      }
    }.interactiveDismissDisabled(saving)
  }
}

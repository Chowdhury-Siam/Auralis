import SwiftUI
import AppKit

struct NativeCacheRecord: Decodable, Sendable {
  let kind:String
  let id:String
  let direction:String?
  let token:String
  let bytes:Int64
  let detail:String
  let title:String
  var video=false
  private enum CodingKeys:String,CodingKey {case kind,id,direction,token,bytes,detail,title}
  var selection:[String:Any] {
    ["kind":kind,"id":id,"direction":direction as Any? ?? NSNull(),"token":token]
  }
}

struct NativeCacheEntry: Identifiable, Sendable {
  enum Category: String, CaseIterable, Sendable {
    case artwork = "Cover artwork", lyrics = "Lyrics", translations = "Automatic translations"
    case videoThumbnails = "Video thumbnails", playback = "Telegram playback files"
    var icon: String {
      switch self {
      case .artwork: return "album_outlined"
      case .lyrics: return "lyrics_outlined"
      case .translations: return "translate_rounded"
      case .videoThumbnails: return "image_outlined"
      case .playback: return "video_file_outlined"
      }
    }
  }
  let url:URL?
  let account:String
  let category:Category
  let bytes:Int64
  let modified:Date?
  let inUse:Bool
  var record:NativeCacheRecord? = nil
  var id:String {
    if let record {
      return "record:\(account):\(record.video):\(record.kind):\(record.id.utf8.count):\(record.id):\(record.direction ?? "")"
    }
    return "file:" + (url?.path ?? "")
  }
  var title:String {record?.title ?? url?.lastPathComponent ?? ""}
  var detail:String {
    guard let record else{return ""}
    if let direction=record.direction {return record.detail+" · "+nativeDirectionLabel(direction)}
    return record.detail
  }
}

struct NativeSettingsCard<Content:View>: View {
  let palette:NativeArtworkPalette
  var selected=false
  var padding:CGFloat=12
  @ViewBuilder var content:()->Content
  var body:some View {
    content().padding(.horizontal,padding).padding(.vertical,8)
      .frame(maxWidth:.infinity,minHeight:52,alignment:.leading)
      .background(palette.low,in:RoundedRectangle(cornerRadius:16))
      .overlay {RoundedRectangle(cornerRadius:16).strokeBorder(selected ? palette.primary.opacity(0.48):palette.outline.opacity(0.55),lineWidth:1)}
  }
}

struct NativeCachePage:View {
  @ObservedObject var library:LibraryModel
  let video:Bool
  @State private var entries:[NativeCacheEntry]=[]
  @State private var selected:Set<String>=[]
  @State private var expanded:Set<NativeCacheEntry.Category>=[]
  @State private var query=""
  @State private var busy=true
  @State private var message:String?
  @State private var confirm=false
  private var palette:NativeArtworkPalette {library.palette}
  private var categories:[NativeCacheEntry.Category] {video ? [.videoThumbnails,.playback]:[.artwork,.lyrics,.translations,.playback]}
  private var visible:[NativeCacheEntry] {
    let term=query.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
    return entries.filter{term.isEmpty || ($0.title+" "+$0.detail+" "+$0.category.rawValue).lowercased().contains(term)}
  }
  private var selectable:[NativeCacheEntry] {visible.filter{!$0.inUse}}
  private var allSelected:Bool {!selectable.isEmpty && selectable.allSatisfy{selected.contains($0.id)}}
  private func size(_ items:[NativeCacheEntry])->String {
    let bytes=items.reduce(Int64(0)){$0+$1.bytes}
    if bytes<1024{return "\(bytes) B"}
    if bytes<1_048_576{return String(format:"%.1f KB",Double(bytes)/1024)}
    if bytes<1_073_741_824{return String(format:"%.1f MB",Double(bytes)/1_048_576)}
    return String(format:"%.2f GB",Double(bytes)/1_073_741_824)
  }
  private func reload(_ status:String?=nil) async {
    busy=true
    defer{busy=false}
    do { entries=try await library.cacheEntries(video:video);selected=[];message=status }
    catch {entries=[];selected=[];message="Could not read cache usage. Use Refresh to try again."}
  }
  private func choose(_ items:[NativeCacheEntry],_ check:Bool) {
    for item in items where !item.inUse {if check{selected.insert(item.id)}else{selected.remove(item.id)}}
  }
  private func check(_ checked:Bool,_ mixed:Bool=false,_ label:String,action:@escaping ()->Void)->some View {
    Button(action:action) {
      ZStack {
        RoundedRectangle(cornerRadius:3).strokeBorder(checked || mixed ? palette.primary:palette.variant,lineWidth:2).frame(width:18,height:18)
        if checked || mixed {
          RoundedRectangle(cornerRadius:3).fill(palette.primary).frame(width:18,height:18)
          NativeMaterialIcon(name:mixed ? "remove_rounded":"check_rounded",size:15,color:palette.onPrimary)
        }
      }.frame(width:40,height:40)
    }.buttonStyle(.plain).accessibilityLabel(label).accessibilityValue(checked ? "Selected":mixed ? "Partially selected":"Not selected")
  }
  var body:some View {
    LazyVStack(alignment:.leading,spacing:5) {
      NativeSettingsCard(palette:palette) {
        HStack(spacing:10) {
          NativeMaterialIcon(name:video ? "movie_outlined":"music_note_rounded",size:20,color:palette.primary)
            .frame(width:34,height:34).background(palette.primaryContainer.opacity(0.55),in:RoundedRectangle(cornerRadius:12))
          VStack(alignment:.leading,spacing:2) {
            Text("\(size(entries)) used").font(NativeTypography.font(size:14,weight:.medium))
            let hidden=selected.subtracting(Set(visible.map(\.id))).count
            if hidden>0 {Text("\(hidden) selected outside this search").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)}
          }
          Spacer()
          Button {Task{await reload()}} label:{NativeMaterialIcon(name:"refresh_rounded",size:24,color:palette.primary)}
            .buttonStyle(.plain).disabled(busy).accessibilityLabel("Refresh cache")
        }
      }
      if busy {ProgressView().progressViewStyle(.linear)}
      if let message {Text(message).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant).padding(.horizontal,12)}
      if entries.contains(where:{$0.record != nil}) {
        Text("Saved media documents and temporary files are listed separately. Removing a local copy never deletes a synced cloud record. Imported lyrics and saved covers without another copy may be lost.").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant).padding(.horizontal,12)
      }
      if entries.contains(where:{$0.inUse}) {
        Text("Playback or downloads are in use. Stop playback and finish downloads before deleting cache.").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant).padding(.horizontal,12)
      }
      if !entries.isEmpty {
        NativeSettingsCard(palette:palette,padding:6) {
          HStack {NativeMaterialIcon(name:"Search",size:21,color:palette.primary);TextField("Search cache",text:$query).textFieldStyle(.plain)}
        }
        HStack(spacing:8) {
          Button(query.isEmpty ? (allSelected ? "Deselect all":"Select all"):(allSelected ? "Deselect matches":"Select matches")) {choose(selectable,!allSelected)}
            .buttonStyle(NativeDialogActionStyle(palette:palette)).disabled(busy || selectable.isEmpty)
          Button(selected.isEmpty ? "Delete selected":"Delete selected (\(size(entries.filter{selected.contains($0.id)})))") {confirm=true}
            .buttonStyle(NativeDialogActionStyle(palette:palette,primary:true)).disabled(busy || selected.isEmpty)
        }
      }
      ForEach(categories,id:\.self) { category in
        let items=visible.filter{$0.category==category}
        if query.isEmpty || !items.isEmpty {
          let eligible=items.filter{!$0.inUse}
          let count=eligible.filter{selected.contains($0.id)}.count
          let checked=count>0 && count==eligible.count
          let opened=expanded.contains(category) || !query.isEmpty
          NativeSettingsCard(palette:palette,selected:checked,padding:6) {
            HStack(spacing:6) {
              check(checked,count>0 && !checked,"Select "+category.rawValue){choose(eligible,!checked)}.disabled(busy || eligible.isEmpty)
              Button {
                if expanded.contains(category){expanded.remove(category)}else{expanded.insert(category)}
              } label:{
                HStack {
                  VStack(alignment:.leading,spacing:2) {
                    Text(category.rawValue).font(NativeTypography.font(size:14,weight:.medium))
                    Text("\(items.count) · \(size(items))").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
                  }
                  Spacer()
                  NativeMaterialIcon(name:items.isEmpty ? category.icon:opened ? "expand_less":"expand_more",size:24,color:palette.variant)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain).disabled(items.isEmpty || !query.isEmpty)
            }
          }
          if opened {
            ForEach(items) {item in
              NativeSettingsCard(palette:palette,selected:selected.contains(item.id),padding:8) {
                HStack {
                  VStack(alignment:.leading,spacing:2) {
                    Text(item.title).font(NativeTypography.font(size:14)).lineLimit(2)
                    Text(size([item])+(item.record == nil ? "":item.account.isEmpty ? " · On device":" · Telegram")+(item.detail.isEmpty ? "":" · "+item.detail)+(item.inUse ? " · In use":"")).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
                  }.padding(.leading,12)
                  Spacer()
                  check(selected.contains(item.id),false,"Select "+item.title){choose([item],!selected.contains(item.id))}.disabled(busy || item.inUse)
                }
              }
            }
          }
        }
      }
    }.task(id:video){await reload()}
      .sheet(isPresented:$confirm) {
        NativeDialogCard(title:"Delete selected cache?",palette:palette,width:440) {
          VStack(alignment:.leading,spacing:8) {
            Text("Remove \(selected.count) selected entries from this device?").font(NativeTypography.font(size:14))
            if entries.contains(where:{selected.contains($0.id) && ($0.record?.kind=="lyrics" || $0.record?.kind=="artwork")}) {
              Text("Saved covers or imported lyrics without another copy may be permanently lost. Removing a lyric source also removes its translations. Synced copies may reappear.").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)
            }
          }
        } actions:{
          HStack {
            Button("Cancel"){confirm=false}.buttonStyle(NativeDialogActionStyle(palette:palette))
            Button("Delete"){
              confirm=false
              let items=entries.filter{selected.contains($0.id)}
              Task {
                busy=true
                do {
                  let count=try await library.removeCache(items)
                  await reload(count==items.count ? "Deleted \(count) selected entries.":"Deleted \(count) of \(items.count) entries. Refresh and try again for the rest.")
                } catch {await reload("Cache could not be removed while playback, downloads or account changes are active.")}
              }
            }.buttonStyle(NativeDialogActionStyle(palette:palette,primary:true))
          }
        }
      }
  }
}

struct NativeSetupWizard:View {
  @ObservedObject var library:LibraryModel
  let finish:()->Void
  let account:()->Void
  let backup:()->Void
  @Binding var index:Int
  @State private var preview=0
  @State private var ready=false
  @State private var direction=false
  private var palette:NativeArtworkPalette {library.palette}
  private let headings=[("Welcome to\nAuralis","Your channels. Your soundtrack.","graphic_eq_rounded"),
    ("Your music library","Connect Telegram and choose the channels you listen to.","send_rounded"),
    ("Have a backup?","Restore your Auralis settings, collections and saved account, or start fresh.","upload_file_rounded"),
    ("Every word, in sync","Choose automatic lyrics and translation. Originals and timestamps stay intact.","lyrics_rounded"),
    ("Covers stay with you","Auralis caches covers automatically. Use Library Refresh to save available artwork and lyrics ahead of time.","album_rounded"),
    ("Make it feel yours","Try a compact navigation style. Wider windows use a sidebar.","space_dashboard_rounded"),
    ("Settle in and listen","Your music keeps playing while you use other apps.","bedtime_rounded"),
    ("All set!","Open your library whenever you’re ready. You can revisit setup in Settings.","check_circle_rounded")]
  private var last:Bool {index==headings.count-1}
  private func hero()->some View {
    let item=headings[index]
    let welcome=index==0
    let foreground=welcome ? palette.onPrimaryContainer:palette.onSurface
    return VStack(alignment:.leading,spacing:welcome ? 14:10) {
      NativeMaterialIcon(name:item.2,size:welcome ? 28:22,color:welcome ? palette.onPrimary:palette.onPrimaryContainer)
        .padding(welcome ? 12:8).background(welcome ? palette.primary:palette.primaryContainer,in:RoundedRectangle(cornerRadius:welcome ? 18:14))
      Text(item.0).font(NativeTypography.font(size:welcome ? 36:24,weight:.bold)).accessibilityAddTraits(.isHeader)
      Text(item.1).font(NativeTypography.font(size:14)).foregroundStyle(welcome ? foreground:palette.variant)
    }.foregroundStyle(foreground).padding(welcome ? 24:18).frame(maxWidth:.infinity,alignment:.leading)
      .background(alignment:.bottomTrailing) {
        ZStack(alignment:.bottomTrailing) {
          (welcome ? palette.primaryContainer:palette.low)
          if welcome {NativeMaterialIcon(name:"album_outlined",size:184,color:foreground.opacity(0.12)).offset(x:28,y:44)}
        }
      }.clipShape(RoundedRectangle(cornerRadius:28))
  }
  private func set(_ key:String,_ value:Any) {Task {await library.setSetupPreference(key,value)}}
  private func choice(_ title:String,_ key:String,_ options:[(String,String)],fallback:String)->some View {
    NativeSettingsCard(palette:palette){
      NativeChoiceControl(title:title,value:Binding(get:{library.lyricPreferences[key] ?? fallback},set:{v in Task{await library.setLyricPreference(key,v)}}),options:options,palette:palette)
    }
  }
  private func toggle(_ title:String,_ subtitle:String,_ value:Bool,_ key:String)->some View {
    NativeSettingsCard(palette:palette,selected:value) {
      Toggle(isOn:Binding(get:{key=="automatic_lyrics" ? library.automaticLyrics:library.automaticTranslation},set:{set(key,$0)})){
        VStack(alignment:.leading,spacing:2){Text(title);Text(subtitle).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)}
      }
    }
  }
  @ViewBuilder private var controls:some View {
    switch index {
    case 0:
      NativeSettingsCard(palette:palette) {
        NativeChoiceControl(title:"Open on startup",value:Binding(get:{library.startInVideo},set:{value in Task{await library.setVideoBehavior(startInVideo:value)}}),options:[(false,"Music"),(true,"Video")],palette:palette)
      }
    case 1:
      Text(ready ? "Choose the channels you listen to.":"Sign in with your own Telegram account. You can also do this later.").font(NativeTypography.font(size:14)).multilineTextAlignment(.center)
      Button {account()} label:{HStack{NativeMaterialIcon(name:"send_rounded",size:20,color:palette.onPrimary);Text(ready ? "Choose channels":"Connect Telegram")}.padding(.vertical,8)}
        .buttonStyle(NativeDialogActionStyle(palette:palette,primary:true))
    case 2:
      Button {backup()} label:{HStack{NativeMaterialIcon(name:"file_open_rounded",size:20,color:palette.onPrimary);Text("Import backup")}.padding(.vertical,8)}
        .buttonStyle(NativeDialogActionStyle(palette:palette,primary:true))
    case 3:
      toggle("Find lyrics automatically","Saved and embedded lyrics come first. Online fallback includes Japanese catalogs.",library.automaticLyrics,"automatic_lyrics")
      toggle("Translate automatically","Lyric text is sent to your selected translators.",library.automaticTranslation,"automatic_translation")
      NativeSettingsCard(palette:palette){
        Button {direction=true} label:{HStack{Text("Direction");Spacer();Text(nativeDirectionLabel(library.lyricPreferences["translation_direction"] ?? "japaneseEnglish"));NativeMaterialIcon(name:"Down",size:18,color:palette.primary)}}.buttonStyle(.plain)
      }
      choice("First lyric source","lyrics_first",[("lrclib","LRCLIB"),("lyricsOvh","lyrics.ovh"),("japaneseCatalogs","Japanese catalogues")],fallback:"lrclib")
      choice("First translator","translation_first",[("google","Google Translate"),("myMemory","MyMemory")],fallback:"google")
      Text("Manage DeepL API keys and fallback order in Settings → Lyrics & translation.").font(NativeTypography.font(size:14)).multilineTextAlignment(.center)
    case 4:
      Text("Streamed music stays in temporary storage.").font(NativeTypography.font(size:14)).multilineTextAlignment(.center)
    case 5:
      VStack(spacing:10) {
        Text("Preview · "+["Home","Browse","Library"][preview]).font(NativeTypography.font(size:14,weight:.medium))
        HStack {
          ForEach(0..<3) {i in
            Button {preview=i} label:{
              VStack(spacing:4) {
                NativeMaterialIcon(name:["Home","Browse","Library"][i],size:24,color:preview==i ? palette.onPrimaryContainer:palette.variant)
                  .frame(width:56,height:32).background(preview==i ? palette.primaryContainer:Color.clear,in:Capsule())
                if library.navigationStyle != "classic" {Text(["Home","Browse","Library"][i]).font(NativeTypography.font(size:12))}
              }.frame(maxWidth:.infinity)
            }.buttonStyle(.plain)
          }
        }.padding(10).background(palette.high,in:RoundedRectangle(cornerRadius:library.navigationStyle=="fullWidth" ? 0:library.navigationRadius))
      }.padding(12).background(palette.low,in:RoundedRectangle(cornerRadius:16))
      ForEach([("expressive","Expressive pill","Floating bar with labeled tabs."),("classic","Classic pill","A compact row of icons."),("fullWidth","Full width bar","Labels across the bottom of the screen.")],id:\.0){style in
        NativeSettingsCard(palette:palette,selected:library.navigationStyle==style.0){
          Button {Task{await library.setChrome(style:style.0)}} label:{
            HStack{VStack(alignment:.leading){Text(style.1);Text(style.2).font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)};Spacer()
              if library.navigationStyle==style.0{NativeMaterialIcon(name:"check_rounded",size:20,color:palette.primary)}}
          }.buttonStyle(.plain)
        }
      }
      if library.navigationStyle != "fullWidth" {
        NativeSettingsCard(palette:palette){
          HStack {Text("Corner radius");Slider(value:Binding(get:{library.navigationRadius},set:{v in Task{await library.setChrome(radius:v)}}),in:0...40,step:5)}
        }
      }
    case 6:
      NativeSettingsCard(palette:palette){ HStack {NativeMaterialIcon(name:"bedtime_rounded",size:20,color:palette.primary);VStack(alignment:.leading){Text("Sleep timer");Text("Open the clock control in Now Playing to stop after a duration or at the end of a song.").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)}}}
      NativeSettingsCard(palette:palette){ HStack {NativeMaterialIcon(name:"volume_up_rounded",size:20,color:palette.primary);VStack(alignment:.leading){Text("Volume");Text("Use your phone’s volume buttons, or ↑ / ↓ on desktop.").font(NativeTypography.font(size:12)).foregroundStyle(palette.variant)}}}
    default: EmptyView()
    }
  }
  var body:some View {
    VStack(spacing:4) {
      HStack {
        if index>0{Button{index-=1}label:{NativeMaterialIcon(name:"Back",size:24,color:palette.onSurface)}.buttonStyle(.plain).frame(width:48,height:48)}
        else{Color.clear.frame(width:0,height:48)}
        Text(index==0 ? "AURALIS":"Step \(index) of \(headings.count-1)").font(NativeTypography.font(size:12,weight:.bold)).tracking(index==0 ? 3:0)
        Spacer()
        Text(index==0 ? "v"+(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""):"Optional setup").font(NativeTypography.font(size:11))
      }.foregroundStyle(palette.variant).padding(.horizontal,16)
      if index>0 {ProgressView(value:Double(index),total:Double(headings.count-1)).progressViewStyle(.linear).padding(.horizontal,16)}
      GeometryReader {geometry in
        ScrollView {
          VStack(spacing:14){hero();if !last{VStack(spacing:5){controls}}}
            .padding(.horizontal,16).padding(.vertical,12)
            .frame(minHeight:max(0,geometry.size.height-24))
            .id(index).transition(.opacity)
        }
      }
      HStack(spacing:8) {
        Spacer()
        if !last{Button(index==0 ? "Skip setup":"Skip remaining steps",action:finish).buttonStyle(NativeDialogActionStyle(palette:palette))}
        Button {
          if last{finish()}else{index+=1}
        } label:{
          HStack{NativeMaterialIcon(name:last ? "check_rounded":"arrow_forward_rounded",size:18,color:palette.onPrimary)
            Text(index==0 ? "Customize setup":last ? "Finish setup":(index==1 && !ready || index==2) ? "Skip step":"Continue")}
        }.buttonStyle(NativeDialogActionStyle(palette:palette,primary:true))
      }.padding(.horizontal,16).padding(.vertical,10).background(palette.low,in:RoundedRectangle(cornerRadius:24))
    }.frame(maxWidth:600,maxHeight:.infinity).frame(maxWidth:.infinity)
      .background(palette.surface).foregroundStyle(palette.onSurface)
      .toggleStyle(NativePreferenceToggleStyle(palette:palette,reduced:library.reducedMotion))
      .animation(library.reducedMotion ? nil:.easeOut(duration:0.18),value:index)
      .task(id:index){while index==1 && !Task.isCancelled {ready=await library.setupTelegramReady();try? await Task.sleep(for:.seconds(2))}}
      .overlay {
        if direction {
          NativeTranslationDirection(value:library.lyricPreferences["translation_direction"] ?? "japaneseEnglish",palette:palette,reduced:library.reducedMotion,cancel:{direction=false},apply:{v in direction=false;Task{await library.setLyricPreference("translation_direction",v)}})
        }
      }
  }
}

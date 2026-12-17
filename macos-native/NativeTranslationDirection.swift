import SwiftUI

private struct NativeLanguage: Identifiable {
  let code:String
  let name:String
  let source:String
  var id:String { code }
}
private let nativeLanguages:[NativeLanguage] = [
  .init(code:"auto",name:"Any language",source:"AUTO"),
  .init(code:"en",name:"English",source:"EN"),
  .init(code:"ace",name:"Acehnese",source:"ACE"),
  .init(code:"af",name:"Afrikaans",source:"AF"),
  .init(code:"sq",name:"Albanian",source:"SQ"),
  .init(code:"ar",name:"Arabic",source:"AR"),
  .init(code:"an",name:"Aragonese",source:"AN"),
  .init(code:"hy",name:"Armenian",source:"HY"),
  .init(code:"as",name:"Assamese",source:"AS"),
  .init(code:"ay",name:"Aymara",source:"AY"),
  .init(code:"az",name:"Azerbaijani",source:"AZ"),
  .init(code:"ba",name:"Bashkir",source:"BA"),
  .init(code:"eu",name:"Basque",source:"EU"),
  .init(code:"be",name:"Belarusian",source:"BE"),
  .init(code:"bn",name:"Bengali",source:"BN"),
  .init(code:"bho",name:"Bhojpuri",source:"BHO"),
  .init(code:"bs",name:"Bosnian",source:"BS"),
  .init(code:"br",name:"Breton",source:"BR"),
  .init(code:"bg",name:"Bulgarian",source:"BG"),
  .init(code:"my",name:"Burmese",source:"MY"),
  .init(code:"yue",name:"Cantonese",source:"YUE"),
  .init(code:"ca",name:"Catalan",source:"CA"),
  .init(code:"ceb",name:"Cebuano",source:"CEB"),
  .init(code:"zh-hans",name:"Chinese (simplified)",source:"ZH"),
  .init(code:"zh-hant",name:"Chinese (traditional)",source:"ZH"),
  .init(code:"hr",name:"Croatian",source:"HR"),
  .init(code:"cs",name:"Czech",source:"CS"),
  .init(code:"da",name:"Danish",source:"DA"),
  .init(code:"prs",name:"Dari",source:"PRS"),
  .init(code:"nl",name:"Dutch",source:"NL"),
  .init(code:"en-us",name:"English (American)",source:"EN"),
  .init(code:"en-gb",name:"English (British)",source:"EN"),
  .init(code:"eo",name:"Esperanto",source:"EO"),
  .init(code:"et",name:"Estonian",source:"ET"),
  .init(code:"fi",name:"Finnish",source:"FI"),
  .init(code:"fr",name:"French",source:"FR"),
  .init(code:"fr-ca",name:"French (Canadian)",source:"FR"),
  .init(code:"gl",name:"Galician",source:"GL"),
  .init(code:"ka",name:"Georgian",source:"KA"),
  .init(code:"de",name:"German",source:"DE"),
  .init(code:"de-ch",name:"German (Switzerland)",source:"DE"),
  .init(code:"el",name:"Greek",source:"EL"),
  .init(code:"gn",name:"Guarani",source:"GN"),
  .init(code:"gu",name:"Gujarati",source:"GU"),
  .init(code:"ht",name:"Haitian Creole",source:"HT"),
  .init(code:"ha",name:"Hausa",source:"HA"),
  .init(code:"he",name:"Hebrew",source:"HE"),
  .init(code:"hi",name:"Hindi",source:"HI"),
  .init(code:"hu",name:"Hungarian",source:"HU"),
  .init(code:"is",name:"Icelandic",source:"IS"),
  .init(code:"ig",name:"Igbo",source:"IG"),
  .init(code:"id",name:"Indonesian",source:"ID"),
  .init(code:"ga",name:"Irish",source:"GA"),
  .init(code:"it",name:"Italian",source:"IT"),
  .init(code:"ja",name:"Japanese",source:"JA"),
  .init(code:"jv",name:"Javanese",source:"JV"),
  .init(code:"pam",name:"Kapampangan",source:"PAM"),
  .init(code:"kk",name:"Kazakh",source:"KK"),
  .init(code:"gom",name:"Konkani",source:"GOM"),
  .init(code:"ko",name:"Korean",source:"KO"),
  .init(code:"kmr",name:"Kurdish (Kurmanji)",source:"KMR"),
  .init(code:"ckb",name:"Kurdish (Sorani)",source:"CKB"),
  .init(code:"ky",name:"Kyrgyz",source:"KY"),
  .init(code:"la",name:"Latin",source:"LA"),
  .init(code:"lv",name:"Latvian",source:"LV"),
  .init(code:"ln",name:"Lingala",source:"LN"),
  .init(code:"lt",name:"Lithuanian",source:"LT"),
  .init(code:"lmo",name:"Lombard",source:"LMO"),
  .init(code:"lb",name:"Luxembourgish",source:"LB"),
  .init(code:"mk",name:"Macedonian",source:"MK"),
  .init(code:"mai",name:"Maithili",source:"MAI"),
  .init(code:"mg",name:"Malagasy",source:"MG"),
  .init(code:"ms",name:"Malay",source:"MS"),
  .init(code:"ml",name:"Malayalam",source:"ML"),
  .init(code:"mt",name:"Maltese",source:"MT"),
  .init(code:"mi",name:"Maori",source:"MI"),
  .init(code:"mr",name:"Marathi",source:"MR"),
  .init(code:"mn",name:"Mongolian",source:"MN"),
  .init(code:"ne",name:"Nepali",source:"NE"),
  .init(code:"nb",name:"Norwegian (bokmål)",source:"NB"),
  .init(code:"oc",name:"Occitan",source:"OC"),
  .init(code:"om",name:"Oromo",source:"OM"),
  .init(code:"pag",name:"Pangasinan",source:"PAG"),
  .init(code:"ps",name:"Pashto",source:"PS"),
  .init(code:"fa",name:"Persian",source:"FA"),
  .init(code:"pl",name:"Polish",source:"PL"),
  .init(code:"pt-pt",name:"Portuguese",source:"PT"),
  .init(code:"pt-br",name:"Portuguese (Brazilian)",source:"PT"),
  .init(code:"pa",name:"Punjabi",source:"PA"),
  .init(code:"qu",name:"Quechua",source:"QU"),
  .init(code:"ro",name:"Romanian",source:"RO"),
  .init(code:"ru",name:"Russian",source:"RU"),
  .init(code:"sa",name:"Sanskrit",source:"SA"),
  .init(code:"sr",name:"Serbian",source:"SR"),
  .init(code:"st",name:"Sesotho",source:"ST"),
  .init(code:"scn",name:"Sicilian",source:"SCN"),
  .init(code:"sk",name:"Slovak",source:"SK"),
  .init(code:"sl",name:"Slovenian",source:"SL"),
  .init(code:"es",name:"Spanish",source:"ES"),
  .init(code:"es-419",name:"Spanish (Latin American)",source:"ES"),
  .init(code:"su",name:"Sundanese",source:"SU"),
  .init(code:"sw",name:"Swahili",source:"SW"),
  .init(code:"sv",name:"Swedish",source:"SV"),
  .init(code:"tl",name:"Tagalog",source:"TL"),
  .init(code:"tg",name:"Tajik",source:"TG"),
  .init(code:"ta",name:"Tamil",source:"TA"),
  .init(code:"tt",name:"Tatar",source:"TT"),
  .init(code:"te",name:"Telugu",source:"TE"),
  .init(code:"ts",name:"Tsonga",source:"TS"),
  .init(code:"tn",name:"Tswana",source:"TN"),
  .init(code:"tr",name:"Turkish",source:"TR"),
  .init(code:"tk",name:"Turkmen",source:"TK"),
  .init(code:"uk",name:"Ukrainian",source:"UK"),
  .init(code:"ur",name:"Urdu",source:"UR"),
  .init(code:"uz",name:"Uzbek",source:"UZ"),
  .init(code:"vi",name:"Vietnamese",source:"VI"),
  .init(code:"cy",name:"Welsh",source:"CY"),
  .init(code:"wo",name:"Wolof",source:"WO"),
  .init(code:"xh",name:"Xhosa",source:"XH"),
  .init(code:"yi",name:"Yiddish",source:"YI"),
  .init(code:"zu",name:"Zulu",source:"ZU"),
]
private func directionCodes(_ value:String)->(String,String) {
  if value=="japaneseEnglish" { return ("auto","en-us") }
  if value=="englishJapanese" { return ("en","ja") }
  let parts=value.split(separator:":").map(String.init)
  return parts.count==2 ? (parts[0],parts[1]):("auto","en-us")
}
func nativeDirectionLabel(_ value:String)->String {
  if value=="japaneseEnglish" { return "Any language → English" }
  let (from,to)=directionCodes(value)
  return (nativeLanguages.first{$0.code==from}?.name ?? from)+" → "+(nativeLanguages.first{$0.code==to}?.name ?? to)
}

struct NativeTranslationDirection: View {
  let palette:NativeArtworkPalette
  let reduced:Bool
  let cancel:()->Void
  let apply:(String)->Void
  @State private var from:String
  @State private var to:String
  @State private var choosingSource=false
  @State private var query=""
  @State private var visible=false
  init(value:String,palette:NativeArtworkPalette,reduced:Bool,cancel:@escaping ()->Void,apply:@escaping (String)->Void) {
    self.palette=palette;self.reduced=reduced;self.cancel=cancel;self.apply=apply
    let (from,to)=directionCodes(value)
    _from=State(initialValue:from);_to=State(initialValue:to)
  }
  private var source:NativeLanguage? { nativeLanguages.first{$0.code==from} }
  private var target:NativeLanguage? { nativeLanguages.first{$0.code==to} }
  private var valid:Bool {
    guard let source,let target else{return false}
    return to != "auto" && to != "en" && source.source != target.source &&
      (from+":"+to).range(of:"^[A-Za-z-]+:[A-Za-z-]+$",options:.regularExpression) != nil
  }
  private var options:[NativeLanguage] {
    let q=query.trimmingCharacters(in:.whitespacesAndNewlines)
    let items=nativeLanguages.filter { (choosingSource || ($0.code != "auto" && $0.code != "en")) &&
      (q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || $0.code.lowercased()==q.lowercased() || $0.code=="auto" && "auto detect".localizedCaseInsensitiveContains(q)) }
    return items.filter{$0.code.lowercased()==q.lowercased()}+items.filter{$0.code.lowercased() != q.lowercased()}
  }
  private func tile(_ title:String,_ subtitle:String?=nil,selected:Bool,action:@escaping ()->Void)->some View {
    Button(action:action) {
      HStack(spacing:8) {
        VStack(alignment:.leading,spacing:2) {
          Text(title).font(.system(size:14,weight:selected ? .bold:.medium))
          if let subtitle { Text(subtitle).font(.system(size:12)) }
        }
        Spacer(minLength:4)
        if selected { Image(systemName:"checkmark").font(.system(size:16,weight:.semibold)) }
      }.padding(.horizontal,10).padding(.vertical,5).frame(minHeight:48)
       .foregroundStyle(selected ? palette.onPrimaryContainer:palette.onSurface)
       .background(selected ? palette.primaryContainer:palette.low,in:RoundedRectangle(cornerRadius:14))
       .overlay{RoundedRectangle(cornerRadius:14).strokeBorder((selected ? palette.primary:palette.outline).opacity(selected ? 0.65:0.55),lineWidth:1)}
       .contentShape(RoundedRectangle(cornerRadius:14))
    }.buttonStyle(.plain).padding(.vertical,2)
  }
  var body:some View {
    GeometryReader { geometry in
      let compact=geometry.size.height<420
      let width=min(620,max(0,geometry.size.width-(compact ? 24:40)))
      let height=min(600,max(0,geometry.size.height-(compact ? 16:40)))
      let gutter:CGFloat=width<360 ? 14:22
      ZStack {
        Color.black.opacity(0.68).ignoresSafeArea().onTapGesture(perform:cancel)
        VStack(spacing:0) {
          Text("Translation direction").font(.system(size:compact ? 16:22,weight:.bold)).tracking(-0.35)
            .frame(maxWidth:.infinity,alignment:.leading)
            .padding(.horizontal,gutter).padding(.top,compact ? 11:18).padding(.bottom,compact ? 9:14)
            .background(LinearGradient(colors:[palette.primary.opacity(0.115),.clear],startPoint:.top,endPoint:.bottom))
          VStack(spacing:6) {
            HStack(spacing:8) {
              tile("From",source?.name ?? from,selected:choosingSource){choosingSource=true;query=""}
              tile("To",target?.name ?? to,selected: !choosingSource){choosingSource=false;query=""}
            }
            if !valid { Text(source?.source==target?.source ? "Choose two different languages.":"This language code is not supported by the shared core.").foregroundStyle(.red) }
            HStack {
              Image(systemName:"magnifyingglass")
              TextField("Search languages",text:$query).textFieldStyle(.plain)
              if !query.isEmpty { Button("×"){query=""}.buttonStyle(.plain) }
            }.padding(13).background(palette.low,in:RoundedRectangle(cornerRadius:13))
            ScrollView {
              if options.isEmpty { Text("No languages found").padding(12) }
              LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:width-2*gutter>=430 ? 2:1),spacing:0) {
                ForEach(options){item in tile(item.name,selected:item.code==(choosingSource ? from:to)){
                  if choosingSource {from=item.code} else {to=item.code}
                }.frame(minHeight:52)}
              }
            }.id(query+"/"+String(choosingSource))
          }.padding(.horizontal,gutter).padding(.bottom,compact ? 8:14)
          Divider().overlay(palette.outline.opacity(0.8))
          HStack(spacing:8) {
            Spacer()
            Button("Cancel",action:cancel).buttonStyle(.plain).padding(.horizontal,17).frame(minWidth:64,minHeight:40)
            Button {
              apply(from=="auto" && to=="en-us" ? "japaneseEnglish":from=="en" && to=="ja" ? "englishJapanese":from+":"+to)
            } label: {
              Text("Apply").font(.system(size:14,weight:.bold)).padding(.horizontal,17).frame(minWidth:64,minHeight:40)
                .foregroundStyle(palette.onPrimary).background(palette.primary,in:RoundedRectangle(cornerRadius:20))
            }.buttonStyle(.plain).disabled(!valid).opacity(valid ? 1:0.5).keyboardShortcut(.defaultAction)
          }.padding(.horizontal,gutter).padding(.top,compact ? 4:8).padding(.bottom,compact ? 4:9).background(palette.low)
        }.frame(width:width,height:height).background(palette.high,in:RoundedRectangle(cornerRadius:28))
          .clipShape(RoundedRectangle(cornerRadius:28))
          .overlay{RoundedRectangle(cornerRadius:28).strokeBorder(palette.outline,lineWidth:1)}
          .shadow(color:.black.opacity(0.64),radius:16)
          .scaleEffect(visible ? 1:0.97).offset(y:visible ? 0:-height*0.055).opacity(visible ? 1:0)
          .onAppear{withAnimation(reduced ? nil:.easeOut(duration:0.2)){visible=true}}
      }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
  }
}

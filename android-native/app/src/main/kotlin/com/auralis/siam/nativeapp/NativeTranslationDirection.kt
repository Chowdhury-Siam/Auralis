package com.auralis.siam.nativeapp
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.grid.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

private data class NativeLanguage(val code:String,val label:String,val source:String)
private val languages=listOf(
    NativeLanguage("auto","Any language","AUTO"),
    NativeLanguage("en","English","EN"),
    NativeLanguage("ace","Acehnese","ACE"),
    NativeLanguage("af","Afrikaans","AF"),
    NativeLanguage("sq","Albanian","SQ"),
    NativeLanguage("ar","Arabic","AR"),
    NativeLanguage("an","Aragonese","AN"),
    NativeLanguage("hy","Armenian","HY"),
    NativeLanguage("as","Assamese","AS"),
    NativeLanguage("ay","Aymara","AY"),
    NativeLanguage("az","Azerbaijani","AZ"),
    NativeLanguage("ba","Bashkir","BA"),
    NativeLanguage("eu","Basque","EU"),
    NativeLanguage("be","Belarusian","BE"),
    NativeLanguage("bn","Bengali","BN"),
    NativeLanguage("bho","Bhojpuri","BHO"),
    NativeLanguage("bs","Bosnian","BS"),
    NativeLanguage("br","Breton","BR"),
    NativeLanguage("bg","Bulgarian","BG"),
    NativeLanguage("my","Burmese","MY"),
    NativeLanguage("yue","Cantonese","YUE"),
    NativeLanguage("ca","Catalan","CA"),
    NativeLanguage("ceb","Cebuano","CEB"),
    NativeLanguage("zh-hans","Chinese (simplified)","ZH"),
    NativeLanguage("zh-hant","Chinese (traditional)","ZH"),
    NativeLanguage("hr","Croatian","HR"),
    NativeLanguage("cs","Czech","CS"),
    NativeLanguage("da","Danish","DA"),
    NativeLanguage("prs","Dari","PRS"),
    NativeLanguage("nl","Dutch","NL"),
    NativeLanguage("en-us","English (American)","EN"),
    NativeLanguage("en-gb","English (British)","EN"),
    NativeLanguage("eo","Esperanto","EO"),
    NativeLanguage("et","Estonian","ET"),
    NativeLanguage("fi","Finnish","FI"),
    NativeLanguage("fr","French","FR"),
    NativeLanguage("fr-ca","French (Canadian)","FR"),
    NativeLanguage("gl","Galician","GL"),
    NativeLanguage("ka","Georgian","KA"),
    NativeLanguage("de","German","DE"),
    NativeLanguage("de-ch","German (Switzerland)","DE"),
    NativeLanguage("el","Greek","EL"),
    NativeLanguage("gn","Guarani","GN"),
    NativeLanguage("gu","Gujarati","GU"),
    NativeLanguage("ht","Haitian Creole","HT"),
    NativeLanguage("ha","Hausa","HA"),
    NativeLanguage("he","Hebrew","HE"),
    NativeLanguage("hi","Hindi","HI"),
    NativeLanguage("hu","Hungarian","HU"),
    NativeLanguage("is","Icelandic","IS"),
    NativeLanguage("ig","Igbo","IG"),
    NativeLanguage("id","Indonesian","ID"),
    NativeLanguage("ga","Irish","GA"),
    NativeLanguage("it","Italian","IT"),
    NativeLanguage("ja","Japanese","JA"),
    NativeLanguage("jv","Javanese","JV"),
    NativeLanguage("pam","Kapampangan","PAM"),
    NativeLanguage("kk","Kazakh","KK"),
    NativeLanguage("gom","Konkani","GOM"),
    NativeLanguage("ko","Korean","KO"),
    NativeLanguage("kmr","Kurdish (Kurmanji)","KMR"),
    NativeLanguage("ckb","Kurdish (Sorani)","CKB"),
    NativeLanguage("ky","Kyrgyz","KY"),
    NativeLanguage("la","Latin","LA"),
    NativeLanguage("lv","Latvian","LV"),
    NativeLanguage("ln","Lingala","LN"),
    NativeLanguage("lt","Lithuanian","LT"),
    NativeLanguage("lmo","Lombard","LMO"),
    NativeLanguage("lb","Luxembourgish","LB"),
    NativeLanguage("mk","Macedonian","MK"),
    NativeLanguage("mai","Maithili","MAI"),
    NativeLanguage("mg","Malagasy","MG"),
    NativeLanguage("ms","Malay","MS"),
    NativeLanguage("ml","Malayalam","ML"),
    NativeLanguage("mt","Maltese","MT"),
    NativeLanguage("mi","Maori","MI"),
    NativeLanguage("mr","Marathi","MR"),
    NativeLanguage("mn","Mongolian","MN"),
    NativeLanguage("ne","Nepali","NE"),
    NativeLanguage("nb","Norwegian (bokmål)","NB"),
    NativeLanguage("oc","Occitan","OC"),
    NativeLanguage("om","Oromo","OM"),
    NativeLanguage("pag","Pangasinan","PAG"),
    NativeLanguage("ps","Pashto","PS"),
    NativeLanguage("fa","Persian","FA"),
    NativeLanguage("pl","Polish","PL"),
    NativeLanguage("pt-pt","Portuguese","PT"),
    NativeLanguage("pt-br","Portuguese (Brazilian)","PT"),
    NativeLanguage("pa","Punjabi","PA"),
    NativeLanguage("qu","Quechua","QU"),
    NativeLanguage("ro","Romanian","RO"),
    NativeLanguage("ru","Russian","RU"),
    NativeLanguage("sa","Sanskrit","SA"),
    NativeLanguage("sr","Serbian","SR"),
    NativeLanguage("st","Sesotho","ST"),
    NativeLanguage("scn","Sicilian","SCN"),
    NativeLanguage("sk","Slovak","SK"),
    NativeLanguage("sl","Slovenian","SL"),
    NativeLanguage("es","Spanish","ES"),
    NativeLanguage("es-419","Spanish (Latin American)","ES"),
    NativeLanguage("su","Sundanese","SU"),
    NativeLanguage("sw","Swahili","SW"),
    NativeLanguage("sv","Swedish","SV"),
    NativeLanguage("tl","Tagalog","TL"),
    NativeLanguage("tg","Tajik","TG"),
    NativeLanguage("ta","Tamil","TA"),
    NativeLanguage("tt","Tatar","TT"),
    NativeLanguage("te","Telugu","TE"),
    NativeLanguage("ts","Tsonga","TS"),
    NativeLanguage("tn","Tswana","TN"),
    NativeLanguage("tr","Turkish","TR"),
    NativeLanguage("tk","Turkmen","TK"),
    NativeLanguage("uk","Ukrainian","UK"),
    NativeLanguage("ur","Urdu","UR"),
    NativeLanguage("uz","Uzbek","UZ"),
    NativeLanguage("vi","Vietnamese","VI"),
    NativeLanguage("cy","Welsh","CY"),
    NativeLanguage("wo","Wolof","WO"),
    NativeLanguage("xh","Xhosa","XH"),
    NativeLanguage("yi","Yiddish","YI"),
    NativeLanguage("zu","Zulu","ZU"),
)
private fun directionCodes(value:String): Pair<String,String> = when(value) {
    "japaneseEnglish" -> "auto" to "en-us"
    "englishJapanese" -> "en" to "ja"
    else -> value.substringBefore(':') to value.substringAfter(':',"en-us")
}
internal fun nativeDirectionLabel(value:String):String {
    if(value=="japaneseEnglish") return "Any language → English"
    val (from,to)=directionCodes(value)
    return "${languages.firstOrNull{it.code==from}?.label ?: from} → ${languages.firstOrNull{it.code==to}?.label ?: to}"
}
@Composable
private fun LanguageTile(title:String,subtitle:String?=null, selected:Boolean, click:()->Unit) {
    val colors=MaterialTheme.colorScheme
    Surface(onClick=click, modifier=Modifier.fillMaxWidth().heightIn(min=48.dp).padding(vertical=2.dp),
        shape=NativeDesign.field, color=if(selected) colors.primaryContainer else colors.surfaceContainer,
        border=BorderStroke(1.dp,if(selected) colors.primary.copy(alpha=.65f) else colors.outlineVariant.copy(alpha=.55f))) {
        Row(Modifier.padding(horizontal=10.dp,vertical=5.dp),verticalAlignment=Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(title,style=MaterialTheme.typography.bodyMedium,fontWeight=if(selected) FontWeight.Bold else FontWeight.Medium,
                    color=if(selected) colors.onPrimaryContainer else colors.onSurface)
                if(subtitle!=null) Text(subtitle,style=MaterialTheme.typography.bodySmall)
            }
            if(selected) Text("✓",color=colors.onPrimaryContainer)
        }
    }
}

@Composable
internal fun NativeTranslationDirection(value:String,onDismiss:()->Unit,onApply:(String)->Unit) {
    val initial=remember(value){directionCodes(value)}
    var from by remember(value){mutableStateOf(initial.first)}
    var to by remember(value){mutableStateOf(initial.second)}
    var choosingSource by remember{mutableStateOf(false)}
    var search by remember{mutableStateOf("")}
    val source=languages.firstOrNull{it.code==from}
    val target=languages.firstOrNull{it.code==to}
    val valid=source!=null && target!=null && to!="auto" && to!="en" && source.source!=target.source &&
        (from+":"+to).matches(Regex("[A-Za-z-]+:[A-Za-z-]+"))
    val query=search.trim()
    val matches=languages.filter {
        (choosingSource || it.code!="auto" && it.code!="en") &&
        (it.label.contains(query,true) || it.code.equals(query,true) || it.code=="auto" && "auto detect".contains(query,true))
    }.sortedByDescending{it.code.equals(query,true)}
    val listState=rememberLazyGridState()
    LaunchedEffect(search,choosingSource){listState.scrollToItem(0)}
    NativeDialog(onDismissRequest=onDismiss,title={Text("Translation direction")},width=620.dp,heightLimit=600.dp,scrollable=false,
        text={
            Column(Modifier.fillMaxWidth()) {
                Row(horizontalArrangement=Arrangement.spacedBy(8.dp)) {
                    Box(Modifier.weight(1f)){LanguageTile("From",source?.label ?: from,choosingSource){ choosingSource=true;search="" }}
                    Box(Modifier.weight(1f)){LanguageTile("To",target?.label ?: to,!choosingSource){ choosingSource=false;search="" }}
                }
                if(!valid) Text(if(from==to || source?.source==target?.source) "Choose two different languages." else "This language code is not supported by the shared core.",color=MaterialTheme.colorScheme.error)
                Spacer(Modifier.height(6.dp))
                OutlinedTextField(search,{search=it},Modifier.fillMaxWidth(),singleLine=true,placeholder={Text("Search languages")},
                    trailingIcon=if(search.isNotEmpty()) { { TextButton(onClick={search=""}){Text("×")} } } else null)
                Spacer(Modifier.height(6.dp))
                if(matches.isEmpty()) Text("No languages found")
                else BoxWithConstraints(Modifier.fillMaxWidth().heightIn(max=360.dp)){
                    val columns=if(maxWidth>=430.dp)2 else 1
                    LazyVerticalGrid(columns=GridCells.Fixed(columns),state=listState, horizontalArrangement=Arrangement.spacedBy(8.dp)){
                        items(matches,key={it.code}){lang->
                            LanguageTile(lang.label,selected=lang.code==(if(choosingSource)from else to)){
                                if(choosingSource)from=lang.code else to=lang.code
                            }
                        }
                    }
                }
            }
        },dismissButton={TextButton(onClick=onDismiss){Text("Cancel")}},
        confirmButton={Button(enabled=valid,onClick={
            onApply(when{from=="auto" && to=="en-us"->"japaneseEnglish";from=="en" && to=="ja"->"englishJapanese";else->"$from:$to"})
        }){Text("Apply")}})
}

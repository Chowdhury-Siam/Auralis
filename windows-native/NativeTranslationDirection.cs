using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Text;

namespace Auralis.Standalone;

internal static class NativeTranslationDirection
{
    private sealed record Language(string Code,string Name,string Source);
    private static readonly Language[] Languages=[
        new("auto","Any language","AUTO"),
        new("en","English","EN"),
        new("ace","Acehnese","ACE"),
        new("af","Afrikaans","AF"),
        new("sq","Albanian","SQ"),
        new("ar","Arabic","AR"),
        new("an","Aragonese","AN"),
        new("hy","Armenian","HY"),
        new("as","Assamese","AS"),
        new("ay","Aymara","AY"),
        new("az","Azerbaijani","AZ"),
        new("ba","Bashkir","BA"),
        new("eu","Basque","EU"),
        new("be","Belarusian","BE"),
        new("bn","Bengali","BN"),
        new("bho","Bhojpuri","BHO"),
        new("bs","Bosnian","BS"),
        new("br","Breton","BR"),
        new("bg","Bulgarian","BG"),
        new("my","Burmese","MY"),
        new("yue","Cantonese","YUE"),
        new("ca","Catalan","CA"),
        new("ceb","Cebuano","CEB"),
        new("zh-hans","Chinese (simplified)","ZH"),
        new("zh-hant","Chinese (traditional)","ZH"),
        new("hr","Croatian","HR"),
        new("cs","Czech","CS"),
        new("da","Danish","DA"),
        new("prs","Dari","PRS"),
        new("nl","Dutch","NL"),
        new("en-us","English (American)","EN"),
        new("en-gb","English (British)","EN"),
        new("eo","Esperanto","EO"),
        new("et","Estonian","ET"),
        new("fi","Finnish","FI"),
        new("fr","French","FR"),
        new("fr-ca","French (Canadian)","FR"),
        new("gl","Galician","GL"),
        new("ka","Georgian","KA"),
        new("de","German","DE"),
        new("de-ch","German (Switzerland)","DE"),
        new("el","Greek","EL"),
        new("gn","Guarani","GN"),
        new("gu","Gujarati","GU"),
        new("ht","Haitian Creole","HT"),
        new("ha","Hausa","HA"),
        new("he","Hebrew","HE"),
        new("hi","Hindi","HI"),
        new("hu","Hungarian","HU"),
        new("is","Icelandic","IS"),
        new("ig","Igbo","IG"),
        new("id","Indonesian","ID"),
        new("ga","Irish","GA"),
        new("it","Italian","IT"),
        new("ja","Japanese","JA"),
        new("jv","Javanese","JV"),
        new("pam","Kapampangan","PAM"),
        new("kk","Kazakh","KK"),
        new("gom","Konkani","GOM"),
        new("ko","Korean","KO"),
        new("kmr","Kurdish (Kurmanji)","KMR"),
        new("ckb","Kurdish (Sorani)","CKB"),
        new("ky","Kyrgyz","KY"),
        new("la","Latin","LA"),
        new("lv","Latvian","LV"),
        new("ln","Lingala","LN"),
        new("lt","Lithuanian","LT"),
        new("lmo","Lombard","LMO"),
        new("lb","Luxembourgish","LB"),
        new("mk","Macedonian","MK"),
        new("mai","Maithili","MAI"),
        new("mg","Malagasy","MG"),
        new("ms","Malay","MS"),
        new("ml","Malayalam","ML"),
        new("mt","Maltese","MT"),
        new("mi","Maori","MI"),
        new("mr","Marathi","MR"),
        new("mn","Mongolian","MN"),
        new("ne","Nepali","NE"),
        new("nb","Norwegian (bokmål)","NB"),
        new("oc","Occitan","OC"),
        new("om","Oromo","OM"),
        new("pag","Pangasinan","PAG"),
        new("ps","Pashto","PS"),
        new("fa","Persian","FA"),
        new("pl","Polish","PL"),
        new("pt-pt","Portuguese","PT"),
        new("pt-br","Portuguese (Brazilian)","PT"),
        new("pa","Punjabi","PA"),
        new("qu","Quechua","QU"),
        new("ro","Romanian","RO"),
        new("ru","Russian","RU"),
        new("sa","Sanskrit","SA"),
        new("sr","Serbian","SR"),
        new("st","Sesotho","ST"),
        new("scn","Sicilian","SCN"),
        new("sk","Slovak","SK"),
        new("sl","Slovenian","SL"),
        new("es","Spanish","ES"),
        new("es-419","Spanish (Latin American)","ES"),
        new("su","Sundanese","SU"),
        new("sw","Swahili","SW"),
        new("sv","Swedish","SV"),
        new("tl","Tagalog","TL"),
        new("tg","Tajik","TG"),
        new("ta","Tamil","TA"),
        new("tt","Tatar","TT"),
        new("te","Telugu","TE"),
        new("ts","Tsonga","TS"),
        new("tn","Tswana","TN"),
        new("tr","Turkish","TR"),
        new("tk","Turkmen","TK"),
        new("uk","Ukrainian","UK"),
        new("ur","Urdu","UR"),
        new("uz","Uzbek","UZ"),
        new("vi","Vietnamese","VI"),
        new("cy","Welsh","CY"),
        new("wo","Wolof","WO"),
        new("xh","Xhosa","XH"),
        new("yi","Yiddish","YI"),
        new("zu","Zulu","ZU"),
];
    private static (string From,string To) Codes(string value) => value switch {
        "japaneseEnglish" => ("auto","en-us"), "englishJapanese" => ("en","ja"),
        _ => value.Split(':') is { Length:2 } parts ? (parts[0],parts[1]) : ("auto","en-us")
    };
    internal static string Label(string value) {
        if(value=="japaneseEnglish") return "Any language → English";
        var (from,to)=Codes(value);
        return (Languages.FirstOrDefault(x=>x.Code==from)?.Name??from)+" → "+(Languages.FirstOrDefault(x=>x.Code==to)?.Name??to);
    }
    internal static async Task<string?> Pick(XamlRoot root,string value) {
        var (from,to)=Codes(value);bool choosingSource=false;
        var panel=new StackPanel { Spacing=6 };
        var top=new Grid { ColumnSpacing=8 };top.ColumnDefinitions.Add(new ColumnDefinition());top.ColumnDefinitions.Add(new ColumnDefinition());
        var fromButton=NativeChrome.PreferenceTile("Lyrics & translation","From");
        var toButton=NativeChrome.PreferenceTile("Lyrics & translation","To");
        top.Children.Add(fromButton);Grid.SetColumn(toButton,1);top.Children.Add(toButton);panel.Children.Add(top);
        var error=new TextBlock { TextWrapping=TextWrapping.Wrap };
        panel.Children.Add(error);
        var search=new TextBox { PlaceholderText="Search languages",MinHeight=48,CornerRadius=new CornerRadius(13),Background=NativeChrome.Low };
        panel.Children.Add(search);
        var grid=new Grid { ColumnSpacing=8,RowSpacing=4 };
        var results=new ScrollViewer { Content=grid,Height=Math.Clamp(root.Size.Height-240,100,360) };
        panel.Children.Add(results);
        var dialog=new ContentDialog { XamlRoot=root,Title="Translation direction",Content=panel,PrimaryButtonText="Apply",CloseButtonText="Cancel" };
        void Refresh() {
            var source=Languages.FirstOrDefault(x=>x.Code==from);var target=Languages.FirstOrDefault(x=>x.Code==to);
            bool valid=source!=null && target!=null && to!="auto" && to!="en" && source.Source!=target.Source &&
                System.Text.RegularExpressions.Regex.IsMatch(from+":"+to,"^[A-Za-z-]+:[A-Za-z-]+$");
            dialog.IsPrimaryButtonEnabled=valid;
            error.Visibility=valid?Visibility.Collapsed:Visibility.Visible;
            error.Text=source?.Source==target?.Source?"Choose two different languages.":"This language code is not supported by the shared core.";
            fromButton.Content="From · "+(source?.Name??from);toButton.Content="To · "+(target?.Name??to);
            fromButton.Background=choosingSource?NativeChrome.PrimaryContainer:NativeChrome.Container;
            toButton.Background=!choosingSource?NativeChrome.PrimaryContainer:NativeChrome.Container;
            var q=search.Text.Trim();var options=Languages.Where(x=>(choosingSource || x.Code!="auto" && x.Code!="en") &&
                (x.Name.Contains(q,StringComparison.OrdinalIgnoreCase)||x.Code.Equals(q,StringComparison.OrdinalIgnoreCase)||x.Code=="auto"&&"auto detect".Contains(q,StringComparison.OrdinalIgnoreCase)))
                .OrderByDescending(x=>x.Code.Equals(q,StringComparison.OrdinalIgnoreCase)).ToArray();
            grid.Children.Clear();grid.RowDefinitions.Clear();grid.ColumnDefinitions.Clear();
            int columns=root.Size.Width>=480?2:1;
            for(int c=0;c<columns;c++)grid.ColumnDefinitions.Add(new ColumnDefinition());
            if(options.Length==0){grid.RowDefinitions.Add(new RowDefinition());grid.Children.Add(new TextBlock{Text="No languages found"});}
            for(int i=0;i<options.Length;i++) {
                var item=options[i];bool selected=item.Code==(choosingSource?from:to);
                if(i%columns==0)grid.RowDefinitions.Add(new RowDefinition{Height=GridLength.Auto});
                var tile=new Button { Content=(selected?"✓  ":"")+item.Name,CornerRadius=new CornerRadius(14),MinHeight=48,
                    HorizontalAlignment=HorizontalAlignment.Stretch,HorizontalContentAlignment=HorizontalAlignment.Left,
                    Background=selected?NativeChrome.PrimaryContainer:NativeChrome.Container,
                    BorderBrush=selected?NativeChrome.Primary:NativeChrome.Outline,BorderThickness=new Thickness(1),Padding=new Thickness(10,5,10,5) };
                AutomationProperties.SetName(tile,item.Name);
                tile.Click += (_,_)=>{if(choosingSource)from=item.Code;else to=item.Code;Refresh();};
                Grid.SetRow(tile,i/columns);Grid.SetColumn(tile,i%columns);grid.Children.Add(tile);
            }
        }
        fromButton.Click+=(_,_)=>{choosingSource=true;search.Text="";Refresh();results.ChangeView(null,0,null,true);};
        toButton.Click+=(_,_)=>{choosingSource=false;search.Text="";Refresh();results.ChangeView(null,0,null,true);};
        search.TextChanged+=(_,_)=>{Refresh();results.ChangeView(null,0,null,true);};
        Refresh();
        if(await dialog.ShowAuralisAsync(620,600)!=ContentDialogResult.Primary)return null;
        return from=="auto"&&to=="en-us"?"japaneseEnglish":from=="en"&&to=="ja"?"englishJapanese":from+":"+to;
    }
}

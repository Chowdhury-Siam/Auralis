using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Markup;
using Windows.Foundation;

namespace Auralis.Standalone;

// Flutter app_navigation.dart, app_theme.dart and wave_seek_bar.dart measurements.
internal static class NativeChrome
{
    internal static SolidColorBrush Color(byte r, byte g, byte b, byte a = 255) =>
        new(Windows.UI.Color.FromArgb(a, r, g, b));
    internal static SolidColorBrush Surface { get; } = Color(0x19,0x17,0x1e);
    internal static SolidColorBrush Lowest { get; } = Color(0x12,0x10,0x17);
    internal static SolidColorBrush High { get; } = Color(0x30,0x2c,0x38);
    internal static SolidColorBrush Low { get; } = Color(0x21,0x1f,0x27);
    internal static SolidColorBrush Container { get; } = Color(0x25,0x22,0x2b);
    internal static SolidColorBrush Highest { get; } = Color(0x3b,0x36,0x42);
    internal static SolidColorBrush Primary { get; } = Color(0xc7,0xb5,0xff);
    internal static SolidColorBrush PrimaryContainer { get; } = Color(0x4c,0x39,0x7b);
    internal static SolidColorBrush OnPrimaryContainer { get; } = Color(0xea,0xdd,0xff);
    internal static SolidColorBrush OnSurfaceVariant { get; } = Color(0xca,0xc3,0xd1);
    internal static SolidColorBrush OnSurface { get; } = Color(0xe7,0xe0,0xea);
    internal static SolidColorBrush Outline { get; } = Color(0x4b,0x45,0x54);
    internal static SolidColorBrush Skip { get; } = Color(0x39,0x2b,0x5c);
    internal static SolidColorBrush OnPrimary { get; } = Color(0x34,0x23,0x59);
    internal static SolidColorBrush DockTrack { get; } = Color(0xea,0xdd,0xff,61);
    internal static SolidColorBrush PlayerTrack { get; } = Color(0xca,0xc3,0xd1,61);
    internal static SolidColorBrush DockOutline { get; } = Color(0x4b,0x45,0x54,115);

    private static Dictionary<string,uint>? fallback;
    internal static void SetFallback(Dictionary<string,uint>? palette, bool apply)
    {
        fallback = palette;
        if (apply) ApplyPalette(palette);
    }
    internal static void ApplyPalette(Dictionary<string,uint>? palette)
    {
        palette ??= fallback;
        if (palette == null) return;
        void Set(SolidColorBrush brush,string role,byte alpha=255)
        {
            if (palette.TryGetValue(role,out uint rgb))
                brush.Color = Windows.UI.Color.FromArgb(alpha,(byte)(rgb>>16),(byte)(rgb>>8),(byte)rgb);
        }
        Set(Surface,"surface"); Set(Lowest,"surfaceContainerLowest"); Set(Low,"surfaceContainerLow");
        Set(Container,"surfaceContainer"); Set(High,"surfaceContainerHigh"); Set(Highest,"surfaceContainerHighest");
        Set(Primary,"primary"); Set(OnPrimary,"onPrimary"); Set(PrimaryContainer,"primaryContainer");
        Set(OnPrimaryContainer,"onPrimaryContainer"); Set(OnSurface,"onSurface"); Set(OnSurfaceVariant,"onSurfaceVariant");
        Set(Outline,"outlineVariant"); Set(DockTrack,"onPrimaryContainer",61); Set(PlayerTrack,"onSurfaceVariant",61);
        Set(DockOutline,"outlineVariant",115);
        var c = PrimaryContainer.Color;
        Skip.Color = Windows.UI.Color.FromArgb(255,(byte)(c.R*.75),(byte)(c.G*.75),(byte)(c.B*.75));
    }

    // AuralisDialog's shared surface and viewport bounds; retain WinUI's modal focus and button result contract.
    internal static async Task<ContentDialogResult> ShowAuralisAsync(this ContentDialog dialog, double width=440, double height=680)
    {
        var size=dialog.XamlRoot?.Size;
        bool compact=(size?.Height ?? 680)<420;
        double inset=compact?12:20;
        width=Math.Min(width,Math.Max(0,(size?.Width ?? width+inset*2)-inset*2));
        height=Math.Min(height,Math.Max(0,(size?.Height ?? height+40)-(compact?16:40)));
        var gutter=width<360?14:22;
        var outline=Outline.Color;var primary=Primary.Color;
        var border=Color((byte)(outline.R*.85+primary.R*.15),(byte)(outline.G*.85+primary.G*.15),(byte)(outline.B*.85+primary.B*.15));
        dialog.Resources["ContentDialogMaxWidth"]=width;
        dialog.Resources["ContentDialogMinWidth"]=width;
        dialog.Resources["ContentDialogMaxHeight"]=height;
        dialog.Resources["ContentDialogPadding"]=new Thickness(gutter,compact?11:18,gutter,compact?4:9);
        dialog.Resources["ContentDialogBackground"]=High;
        dialog.Resources["ContentDialogBorderBrush"]=border;
        dialog.Resources["ContentDialogCornerRadius"]=new CornerRadius(28);
        dialog.Resources["ContentDialogBorderThickness"]=new Thickness(1);
        dialog.Resources["ContentDialogTitleFontSize"]=compact?16d:22d;
        dialog.Resources["ContentDialogTitleFontWeight"]=Microsoft.UI.Text.FontWeights.Bold;
        dialog.Resources["ContentDialogContentForeground"]=OnSurface;
        dialog.Background=High;dialog.Foreground=OnSurface;dialog.BorderBrush=border;
        dialog.BorderThickness=new Thickness(1);dialog.CornerRadius=new CornerRadius(28);
        dialog.MaxWidth=width;dialog.MaxHeight=height;
        return await dialog.ShowAsync();
    }

    private static readonly Lazy<Dictionary<string,int>> FlutterGlyphs = new(() =>
    {
        var file=System.IO.Path.Combine(AppContext.BaseDirectory,"material-icons","glyphs.json");
        try { return System.Text.Json.JsonSerializer.Deserialize<Dictionary<string,int>>(System.IO.File.ReadAllText(file)) ?? new(); }
        catch (System.IO.IOException) { return new(); }
        catch (System.Text.Json.JsonException) { return new(); }
    });
    internal static FrameworkElement Icon(string name, double size, Brush tint)
    {
        if(FlutterGlyphs.Value.TryGetValue(name,out int codepoint)){
            return new FontIcon { FontFamily=new Microsoft.UI.Xaml.Media.FontFamily("ms-appx:///material-icons/MaterialIcons-Regular.otf#Material Icons"),
                Glyph=char.ConvertFromUtf32(codepoint),FontSize=size,Width=size,Height=size,Foreground=tint };
        }
        string data = name switch
        {
            "Back" or "arrow.left" => "F0 M20,11H7.83l5.59,-5.59L12,4l-8,8 8,8 1.42,-1.41L7.83,13H20z",
            "Browse" => "F0 M12,2a10,10 0,1 0,0 20a10,10 0,0 0,0 -20zM12,4a8,8 0,1 1,0 16a8,8 0,0 1,0 -16zM16.5,7.5l-6,2.5 -3,6.5 6.5,-3zM12,10.8a1.2,1.2 0,1 0,0 2.4a1.2,1.2 0,0 0,0 -2.4z",
            "Chevron" or "chevron.right" => "F0 M9,6l6,6 -6,6 -1.4,-1.4 4.6,-4.6 -4.6,-4.6z",
            "Down" or "chevron.down" => "F0 M7.4,8.6 12,13.2 16.6,8.6 18,10 12,16 6,10z",
            "Home" => "F0 M10,20v-6h4v6h5v-9h3L12,2 2,11h3v9z",
            "Library" => "F0 M20,2H8c-1.1,0 -2,0.9 -2,2v12c0,1.1 0.9,2 2,2h12c1.1,0 2,-0.9 2,-2V4c0,-1.1 -0.9,-2 -2,-2zM18,7h-4v5.5a2.5,2.5 0,1 1,-2 -2.45V5h6zM2,6v14c0,1.1 0.9,2 2,2h14v-2H4V6z",
            "Video" => "F0 M20,2H8c-1.1,0 -2,0.9 -2,2v12c0,1.1 0.9,2 2,2h12c1.1,0 2,-0.9 2,-2V4c0,-1.1 -0.9,-2 -2,-2zM12,6l6,4 -6,4zM2,6v14c0,1.1 0.9,2 2,2h14v-2H4V6z",
            "More" => "F0 M12,4a2,2 0,1 0,0 4a2,2 0,1 0,0 -4M12,10a2,2 0,1 0,0 4a2,2 0,1 0,0 -4M12,16a2,2 0,1 0,0 4a2,2 0,1 0,0 -4",
            "Next" => "F0 M6,5v14l9,-7zM17,5h2v14h-2z",
            "Pause" => "F0 M6,4h4v16H6zM14,4h4v16h-4z",
            "Play" => "F0 M8,5v14l11,-7z",
            "Previous" => "F0 M18,5v14l-9,-7zM5,5h2v14H5z",
            "Settings" => "F0 M3,6h18v2H3zM3,11h18v2H3zM3,16h18v2H3zM7,4h4v6H7zM14,9h4v6h-4zM7,14h4v6H7z",
            "Shuffle" => "F0 M3,5h3c3,0 5,3 7,6 2,3 3,5 6,5v-3l4,4 -4,4v-3c-4,0 -6,-3 -8,-6 -2,-3 -3,-5 -5,-5H3zM3,17h3c1.5,0 3,-1.5 4,-3l1.4,1.5C9.6,18 8,19 6,19H3zM14,9.5C15.4,7 17,6 19,6V3l4,4 -4,4V8c-1.6,0 -2.4,1 -3.6,3z",
            "Wave" => "F0 M3,9h2v6h-2zM7,5h2v14h-2zM11,2h2v20h-2zM15,7h2v10h-2zM19,10h2v4h-2z",
            "About & updates" or "info.circle" => "F0 M12,2 A10,10 0 1 0 12,22 A10,10 0 1 0 12,2 Z M12,4 A8,8 0 1 1 12,20 A8,8 0 1 1 12,4 Z M11,10 L13,10 13,17 11,17 Z M11,7 L13,7 13,9 11,9 Z",
            "Accounts & sync" or "person.crop.circle" => "F0 M10,3 A4,4 0 1 0 10,11 A4,4 0 1 0 10,3 Z M2,19 L2,17 Q2,13 10,13 Q18,13 18,17 L18,19 Z M17,7 L23,7 23,9 17,9 Z M19,5 L21,5 21,11 19,11 Z",
            "Appearance & startup" or "paintpalette" => "F0 M12,2 A10,10 0 1 0 12,22 L14,22 Q16,22 15,18 Q14,16 17,16 L20,16 Q22,16 22,12 A10,10 0 0 0 12,2 Z M7,7 A1.5,1.5 0 1 0 7,10 A1.5,1.5 0 1 0 7,7 Z M12,4 A1.5,1.5 0 1 0 12,7 A1.5,1.5 0 1 0 12,4 Z M17,7 A1.5,1.5 0 1 0 17,10 A1.5,1.5 0 1 0 17,7 Z",
            "Lyrics & translation" or "captions.bubble" => "F0 M4,3 L20,3 20,17 11,17 6,22 6,17 4,17 Z M7,6 L17,6 17,8 7,8 Z M7,10 L14,10 14,12 7,12 Z",
            "Music playback" or "waveform" => "F0 M2,10 L4,10 4,14 2,14 Z M6,6 L8,6 8,18 6,18 Z M10,2 L12,2 12,22 10,22 Z M14,7 L16,7 16,17 14,17 Z M18,10 L20,10 20,14 18,14 Z",
            "Listen Together" or "person.3.fill" => "F0 M8,4 A3,3 0 1 0 8,10 A3,3 0 1 0 8,4 Z M17,4 A3,3 0 1 0 17,10 A3,3 0 1 0 17,4 Z M1,19 L1,16 Q1,12 8,12 Q15,12 15,16 L15,19 Z M16,12 Q23,12 23,16 L23,19 17,19 17,16 Q17,14 16,12 Z",
            "Search" or "magnifyingglass" => "F0 M10,2 A8,8 0 1 0 10,18 A8,8 0 1 0 10,2 Z M10,4 A6,6 0 1 1 10,16 A6,6 0 1 1 10,4 Z M16,15 L22,21 21,22 15,16 Z",
            "Library order" or "line.3.horizontal.decrease" => "F0 M3,6 L21,6 21,8 3,8 Z M3,11 L15,11 15,13 3,13 Z M3,16 L9,16 9,18 3,18 Z",
            "Storage & backup" or "internaldrive" => "F0 M3,3 L21,3 21,8 3,8 Z M3,10 L21,10 21,15 3,15 Z M3,17 L21,17 21,22 3,22 Z M5,4 L7,4 7,7 5,7 Z M5,11 L7,11 7,14 5,14 Z M5,18 L7,18 7,21 5,21 Z",
            "Video player" or "film" => "F0 M4,4 L7,4 9,8 12,8 10,4 13,4 15,8 18,8 16,4 20,4 Q22,4 22,6 L22,20 2,20 2,6 Q2,4 4,4 Z M4,10 L4,18 20,18 20,10 Z",
            _ => "M8,5 L8,19 19,12 Z"
        };
        var icon = (PathIcon)XamlReader.Load($"<PathIcon xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Data='{data}' />");
        icon.Width = icon.Height = size;
        icon.Foreground = tint;
        return icon;
    }

    internal static Button PreferenceTile(string icon, string title, string? description = null)
    {
        var grid = new Grid { ColumnSpacing = 10, MinHeight = 48 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(34) });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.Children.Add(new Border { Width = 34, Height = 34, CornerRadius = new CornerRadius(12),
            Background = PrimaryContainer, Opacity = .85, VerticalAlignment = VerticalAlignment.Center,
            Child = Icon(icon,20,Primary) });
        var label = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        label.Children.Add(new TextBlock { Text = title, FontSize = 14, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = OnSurface, TextWrapping = TextWrapping.Wrap });
        if (!string.IsNullOrEmpty(description)) label.Children.Add(new TextBlock { Text = description, FontSize = 12,
            Foreground = OnSurfaceVariant, TextWrapping = TextWrapping.Wrap });
        Grid.SetColumn(label,1); grid.Children.Add(label);
        var arrow = Icon("Chevron",18,Primary);
        Grid.SetColumn(arrow,2); grid.Children.Add(arrow);
        var button = new Button { Content = grid, HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch, Padding = new Thickness(12,2,12,2),
            MinHeight = 52, CornerRadius = new CornerRadius(16), Background = Low,
            BorderBrush = Outline, BorderThickness = new Thickness(1) };
        AutomationProperties.SetName(button,title);
        return button;
    }

    internal static Button Transport(string icon, string label, bool filled = false)
    {
        var button = new Button { Content = Icon(icon, 24, filled ? OnPrimary : OnPrimaryContainer),
            Width = 40, Height = 40, MinWidth = 0, MinHeight = 0, Padding = new Thickness(0),
            Background = filled ? Primary : Skip, BorderThickness = new Thickness(0), CornerRadius = new CornerRadius(20) };
        AutomationProperties.SetName(button, label);
        return button;
    }
}

internal sealed class NativeWaveSeek : Grid
{
    internal Slider Input { get; } = new() { Minimum = 0, Maximum = 1, StepFrequency = .001, 
        MinHeight = 0, Opacity = 0, HorizontalAlignment = HorizontalAlignment.Stretch };
    private readonly Canvas drawing = new() { IsHitTestVisible = false };
    private readonly Line track = new() { StrokeThickness = 3, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round };
    private readonly Polyline wave = new() { StrokeThickness = 3, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round };
    private readonly Ellipse thumb = new() { Width = 10, Height = 10 };
    private double phase;
    private bool reducedMotion;
    private readonly Microsoft.UI.Dispatching.DispatcherQueueTimer motionTimer;
    internal NativeWaveSeek(Brush active, Brush inactive)
    {
        motionTimer = DispatcherQueue.CreateTimer();
        motionTimer.Interval = TimeSpan.FromMilliseconds(33);
        motionTimer.Tick += (_, _) => {
            phase = (DateTime.UtcNow.TimeOfDay.TotalSeconds % 2) / 2;
            Redraw();
        };
        Unloaded += (_, _) => motionTimer.Stop();
        track.Stroke = inactive; wave.Stroke = active; thumb.Fill = active;
        drawing.Children.Add(track); drawing.Children.Add(wave); drawing.Children.Add(thumb);
        Children.Add(drawing); Children.Add(Input);
        AutomationProperties.SetName(Input, "Playback position");
        SizeChanged += (_, _) => Redraw();
        Input.ValueChanged += (_, _) => Redraw();
    }
    internal void UpdateMotion(bool playing, bool reduced)
    {
        reducedMotion = reduced;
        if (playing && !reduced && IsLoaded) {
            if (!motionTimer.IsRunning) motionTimer.Start();
        } else {
            motionTimer.Stop();
            phase = 0;
        }
        Redraw();
    }
    private void Redraw()
    {
        double start = 10, end = Math.Max(start, ActualWidth - 10), y = ActualHeight / 2;
        double length = (end - start) * Math.Clamp((Input.Value - Input.Minimum) / Math.Max(1e-9, Input.Maximum - Input.Minimum), 0, 1);
        track.X1 = start; track.X2 = end; track.Y1 = track.Y2 = y;
        var points = new PointCollection { new Point(start, y) };
        for (double distance = 2; distance < length; distance += 2)
        {
            double taper = Math.Min(1, Math.Min(distance / 12, (length - distance) / 12));
            points.Add(new Point(start + distance, y + Math.Sin((distance / 24 - phase) * Math.PI * 2) * (reducedMotion ? 0 : 3) * taper));
        }
        points.Add(new Point(start + length, y)); wave.Points = points;
        Canvas.SetLeft(thumb, start + length - 5); Canvas.SetTop(thumb, y - 5);
    }
}

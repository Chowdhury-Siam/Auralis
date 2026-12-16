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

    internal static FrameworkElement Icon(string name, double size, Brush tint)
    {
        string data = name switch
        {
            "Chevron" => "M9,6 L15,12 9,18 7.6,16.6 12.2,12 7.6,7.4 Z",
            "Music playback" => "M2,10 L4,10 4,14 2,14 Z M6,6 L8,6 8,18 6,18 Z M10,2 L12,2 12,22 10,22 Z M14,7 L16,7 16,17 14,17 Z M18,10 L20,10 20,14 18,14 Z",
            "Video player" => "M4,4 L7,4 9,8 12,8 10,4 13,4 15,8 18,8 16,4 20,4 Q22,4 22,6 L22,20 2,20 2,6 Q2,4 4,4 Z M4,10 L4,18 20,18 20,10 Z",
            "Library order" => "M3,6 L21,6 21,8 3,8 Z M3,11 L15,11 15,13 3,13 Z M3,16 L9,16 9,18 3,18 Z",
            "Lyrics & translation" => "M4,3 L20,3 20,17 11,17 6,22 6,17 4,17 Z M7,6 L17,6 17,8 7,8 Z M7,10 L14,10 14,12 7,12 Z",
            "Appearance & startup" => "M12,2 A10,10 0 1 0 12,22 L14,22 Q16,22 15,18 Q14,16 17,16 L20,16 Q22,16 22,12 A10,10 0 0 0 12,2 Z M7,7 A1.5,1.5 0 1 0 7,10 A1.5,1.5 0 1 0 7,7 Z M12,4 A1.5,1.5 0 1 0 12,7 A1.5,1.5 0 1 0 12,4 Z M17,7 A1.5,1.5 0 1 0 17,10 A1.5,1.5 0 1 0 17,7 Z",
            "Accounts & sync" => "M10,3 A4,4 0 1 0 10,11 A4,4 0 1 0 10,3 Z M2,19 L2,17 Q2,13 10,13 Q18,13 18,17 L18,19 Z M17,7 L23,7 23,9 17,9 Z M19,5 L21,5 21,11 19,11 Z",
            "Listen Together" => "M8,4 A3,3 0 1 0 8,10 A3,3 0 1 0 8,4 Z M17,4 A3,3 0 1 0 17,10 A3,3 0 1 0 17,4 Z M1,19 L1,16 Q1,12 8,12 Q15,12 15,16 L15,19 Z M16,12 Q23,12 23,16 L23,19 17,19 17,16 Q17,14 16,12 Z",
            "Storage & backup" => "M3,3 L21,3 21,8 3,8 Z M3,10 L21,10 21,15 3,15 Z M3,17 L21,17 21,22 3,22 Z M5,4 L7,4 7,7 5,7 Z M5,11 L7,11 7,14 5,14 Z M5,18 L7,18 7,21 5,21 Z",
            "About & updates" => "M12,2 A10,10 0 1 0 12,22 A10,10 0 1 0 12,2 Z M12,4 A8,8 0 1 1 12,20 A8,8 0 1 1 12,4 Z M11,10 L13,10 13,17 11,17 Z M11,7 L13,7 13,9 11,9 Z",
            "Search" => "M10,2 A8,8 0 1 0 10,18 A8,8 0 1 0 10,2 Z M10,4 A6,6 0 1 1 10,16 A6,6 0 1 1 10,4 Z M16,15 L22,21 21,22 15,16 Z",
            "Home" => "M10,20 L10,14 14,14 14,20 19,20 19,11 22,11 12,2 2,11 5,11 5,20 Z",
            "Browse" => "M12,2 A10,10 0 1 0 12,22 A10,10 0 1 0 12,2 Z M12,4 A8,8 0 1 1 12,20 A8,8 0 1 1 12,4 Z M16.5,7.5 L10.5,10 7.5,16.5 14,13.5 Z",
            "Library" => "M20,2 L8,2 Q6,2 6,4 L6,16 Q6,18 8,18 L20,18 Q22,18 22,16 L22,4 Q22,2 20,2 Z M18,7 L14,7 14,12.5 A2.5,2.5 0 1 1 12,10.05 L12,5 18,5 Z M2,6 L2,20 Q2,22 4,22 L18,22 18,20 4,20 4,6 Z",
            "Video" => "M20,2 L8,2 Q6,2 6,4 L6,16 Q6,18 8,18 L20,18 Q22,18 22,16 L22,4 Q22,2 20,2 Z M12,6 L18,10 12,14 Z M2,6 L2,20 Q2,22 4,22 L18,22 18,20 4,20 4,6 Z",
            "Previous" => "M18,5 L18,19 9,12 Z M5,5 L7,5 7,19 5,19 Z",
            "Next" => "M6,5 L6,19 15,12 Z M17,5 L19,5 19,19 17,19 Z",
            "Pause" => "M6,4 L10,4 10,20 6,20 Z M14,4 L18,4 18,20 14,20 Z",
            "Settings" => "M3,6 L18,6 18,4 21,4 21,10 18,10 18,8 3,8 Z M3,11 L9,11 9,9 13,9 13,15 9,15 9,13 3,13 Z M3,16 L18,16 18,14 21,14 21,20 18,20 18,18 3,18 Z M13,11 L21,11 21,13 13,13 Z",
            "Down" => "M6,10 L7.4,8.6 12,13.2 16.6,8.6 18,10 12,16 Z",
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

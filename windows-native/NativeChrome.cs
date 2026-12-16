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
    internal static SolidColorBrush Surface => Color(0x19, 0x17, 0x1e);
    internal static SolidColorBrush Lowest => Color(0x12, 0x10, 0x17);
    internal static SolidColorBrush High => Color(0x30, 0x2c, 0x38);
    internal static SolidColorBrush Primary => Color(0xc7, 0xb5, 0xff);
    internal static SolidColorBrush PrimaryContainer => Color(0x4c, 0x39, 0x7b);
    internal static SolidColorBrush OnPrimaryContainer => Color(0xea, 0xdd, 0xff);
    internal static SolidColorBrush OnSurfaceVariant => Color(0xca, 0xc3, 0xd1);
    internal static SolidColorBrush Skip => Color(0x39, 0x2b, 0x5c);
    internal static SolidColorBrush OnPrimary => Color(0x34, 0x23, 0x59);

    internal static FrameworkElement Icon(string name, double size, Brush tint)
    {
        string data = name switch
        {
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
    internal NativeWaveSeek(Brush active, Brush inactive)
    {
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
        phase = playing && !reduced ? (DateTime.UtcNow.TimeOfDay.TotalSeconds % 2) / 2 : 0;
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

using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Windowing;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Auralis.Standalone;

internal sealed class VisualizerWindow : Window
{
    private readonly WebView2 browser = new();
    private readonly TextBlock status = new();
    private readonly ComboBox mode = new() { ItemsSource = new[] { "Visualizer", "Spectrum" }, SelectedIndex = 0 };
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(25) };
    private readonly Func<(string Song, bool Playing)> playback;
    private readonly Func<JsonElement> settings;
    private readonly Action<string, object> save;
    private readonly string root = Path.Combine(AppContext.BaseDirectory, "visualizer");
    private readonly byte[] frame = new byte[4096 * 4];
    private string[] names = [];
    private int pageSize;
    private bool closing, ready, working, captureFailed, visible = true;
    private nint capture;
    private string configuration = "", version = "";
    private long seed, position;

    internal VisualizerWindow(Func<(string, bool)> playback, Func<JsonElement> settings, Action<string, object> save)
    {
        this.playback = playback;
        this.settings = settings;
        this.save = save;
        Title = "Auralis — Music Visualizer";
        var controls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        controls.Children.Add(mode);
        foreach (var (title, step) in new[] { ("Previous preset", -1), ("Random preset", 0), ("Next preset", 1) })
        {
            var button = new Button { Content = title };
            button.Click += async (_, _) => { if (ready) await Execute($"step({step})"); };
            controls.Children.Add(button);
        }
        var toggle = new ToggleSwitch { Header = "Rotate presets", IsOn = settings().GetProperty("cycle").GetBoolean() };
        toggle.Toggled += (_, _) => { if (!closing) save("cycle", toggle.IsOn); };
        controls.Children.Add(toggle);
        var grid = new Grid();
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.Children.Add(controls);
        Grid.SetRow(browser, 1);
        grid.Children.Add(browser);
        Grid.SetRow(status, 2);
        grid.Children.Add(status);
        Content = grid;
        AppWindow.Changed += (_, args) =>
        {
            if (args.DidVisibilityChange) visible = AppWindow.IsVisible;
        };
        browser.Loaded += async (_, _) => await Initialize();
        timer.Tick += async (_, _) => await Tick();
        Closed += (_, _) =>
        {
            closing = true;
            timer.Stop();
            StopCapture();
            browser.Close();
        };
    }

    private string Read(string file) => File.ReadAllText(Path.Combine(root, file));
    private Task<string> Execute(string script) => browser.ExecuteScriptAsync("window.auralisVisuals?." + script);

    private async Task Initialize()
    {
        if (closing || browser.CoreWebView2 != null) return;
        try
        {
            await browser.EnsureCoreWebView2Async();
            if (closing) return;
            browser.CoreWebView2.NavigationStarting += (_, args) => args.Cancel = args.Uri != "about:blank";
            var catalogue = JsonDocument.Parse(Read("projectm/catalog.json")).RootElement;
            names = catalogue.GetProperty("names").EnumerateArray().Select(value => value.GetString()!).ToArray();
            version = catalogue.GetProperty("version").GetString()!;
            pageSize = catalogue.GetProperty("pageSize").GetInt32();
            var rotation = settings().GetProperty("rotation");
            if (rotation.GetProperty("catalogue").GetString() == version)
            {
                seed = rotation.GetProperty("seed").GetInt64();
                position = rotation.GetProperty("position").GetInt64();
            }
            if (seed <= 0) seed = RandomNumberGenerator.GetInt32(1, int.MaxValue);
            browser.CoreWebView2.WebMessageReceived += async (_, args) =>
            {
                try
                {
                    var text = args.TryGetWebMessageAsString();
                    if (!closing && text.Length <= 32768) await Receive(text);
                }
                catch (Exception) { if (!closing) status.Text = "A visualizer message could not be processed."; }
            };
            string document = Read("index.html");
            foreach (var (slot, file) in new[] { ("BUTTERCHURN", "butterchurn.js"), ("PRESETS", "presets.js"),
                         ("AUDIOMOTION", "audiomotion.js"), ("BRIDGE", "bridge.js") })
                document = document.Replace($"/*__{slot}__*/", Read(file).Replace("</script", "<\\/script"));
            browser.NavigateToString(document);
        }
        catch (Exception) { if (!closing) status.Text = "The visualizer needs the Windows WebView2 runtime."; }
    }

    private async Task Receive(string text)
    {
        using var document = JsonDocument.Parse(text);
        var message = document.RootElement;
        switch (message.GetProperty("type").GetString())
        {
            case "ready":
                foreach (var chunk in names.Chunk(500))
                    await Execute($"addPresetNames({JsonSerializer.Serialize(chunk)})");
                await Execute($"usePresetRotation({seed},{position})");
                ready = true;
                timer.Start();
                break;
            case "requestPreset":
                int index = message.GetProperty("index").GetInt32();
                int ticket = message.GetProperty("ticket").GetInt32();
                if (ticket >= 0 && index >= 0 && index < names.Length)
                {
                    using var page = JsonDocument.Parse(Read($"projectm/page-{index / pageSize}.json"));
                    await Execute($"deliverPreset({ticket},{page.RootElement[index % pageSize].GetRawText()})");
                }
                break;
            case "preset":
                if (message.TryGetProperty("rotationPosition", out var step) && step.TryGetInt64(out var next)
                    && next > position && next < (1L << 48))
                {
                    position = next;
                    save("rotation", new { catalogue = version, seed, position });
                }
                status.Text = message.GetProperty("name").GetString() ?? "";
                break;
            case "error":
                status.Text = "The graphics engine could not load the visualizer.";
                break;
        }
    }

    private async Task Tick()
    {
        if (closing || !ready || working) return;
        working = true;
        try
        {
            var (song, playing) = playback();
            bool active = playing && visible && AppWindow.Presenter is OverlappedPresenter
                { State: not OverlappedPresenterState.Minimized };
            var options = JsonNode.Parse(settings().GetRawText())!.AsObject();
            options["mode"] = mode.SelectedIndex == 1 ? "spectrum" : "visualizer";
            options["song"] = song;
            options["active"] = active;
            var next = options.ToJsonString();
            if (configuration != next)
            {
                configuration = next;
                await Execute($"configure({next})");
            }
            if (!active) { StopCapture(); return; }
            if (closing || captureFailed) return;
            if (capture == 0) capture = Start();
            if (capture == 0) throw new InvalidOperationException();
            int count = ReadCapture(capture, frame, frame.Length, out int rate);
            if (count < 0) throw new InvalidOperationException();
            if (count >= 512 && rate is >= 8000 and <= 192000)
                await Execute($"feed('{Convert.ToBase64String(frame, 0, count)}',{rate},{{format:'float32le'}})");
        }
        catch (Exception)
        {
            StopCapture();
            captureFailed = true;
            if (!closing) status.Text = "Process audio capture is unavailable on this Windows installation.";
        }
        finally { working = false; }
    }

    private void StopCapture()
    {
        if (capture == 0) return;
        Stop(capture);
        capture = 0;
    }

    [DllImport("auralis_visualizer.dll", EntryPoint = "auralis_capture_start")]
    private static extern nint Start();
    [DllImport("auralis_visualizer.dll", EntryPoint = "auralis_capture_read")]
    private static extern int ReadCapture(nint capture, [Out] byte[] target, int capacity, out int rate);
    [DllImport("auralis_visualizer.dll", EntryPoint = "auralis_capture_stop")]
    private static extern void Stop(nint capture);
}

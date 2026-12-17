using Auralis.Core;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Storage.Pickers;

namespace Auralis.Standalone;

internal sealed class TelegramWindow
{
    private readonly Window owner;
    internal FrameworkElement Content { get; }
    private readonly DispatcherTimer catalogueTimer;
    private readonly AuralisSession core;
    private readonly string root;
    private readonly string vault;
    private readonly Func<string, ActivityMedia?, Task> play;
    private readonly Action stopped;
    private readonly Action<JsonElement> snapshot;
    private readonly TextBox apiId = new() { Header = "Telegram API ID" };
    private readonly PasswordBox apiHash = new() { Header = "Telegram API hash" };
    private readonly PasswordBox challenge = new() { Header = "Phone number, code, email, or password" };
    private readonly TextBlock status = new() { TextWrapping = TextWrapping.Wrap };
    private readonly ComboBox channels = new() { Header = "Channel", DisplayMemberPath = nameof(Channel.Title) };
    private readonly ComboBox musicShelf = new() { Header = "Music collection", DisplayMemberPath = nameof(MusicShelf.Label) };
    private sealed record MusicShelf(string Label, string? Membership);
    private readonly CheckBox video = new() { Content = "Video" };
    private readonly CheckBox showHiddenChannels = new() { Content = "Show hidden channels" };
    private readonly ListView rows = new() { Height = 240, DisplayMemberPath = nameof(Item.Title), SelectionMode = ListViewSelectionMode.Single };
    private readonly Button browseMore = new() { Content = "Next page" };
    private readonly Button cancelDownload = new() { Content = "Cancel download", IsEnabled = false };
    private readonly Button resume = new() { Content = "Play saved file" };
    private bool running, connected, closed, showSaved;
    private string state = "";
    private string? account;
    private string? savedPath;
    private string? streamToken;
    private ActivityMedia? streamMedia;
    private ActivityMedia? savedMedia;
    private long offset, total;
    private JsonElement? revision;
    private ulong? seriesTicket;
    private long seriesRevision;
    private int? seriesEdition;
    private long? catalogueRevision;
    private string? catalogueProjection;
    private string? catalogueGroup;
    private Channel[] known = [];

    public TelegramWindow(Window owner, AuralisSession core, string root, Func<string, ActivityMedia?, Task> play,
        Action stopped, Action<JsonElement> snapshot)
    {
        this.owner = owner;
        this.core = core;
        this.root = root;
        this.play = play;
        this.stopped = stopped;
        this.snapshot = snapshot;
        vault = Path.Combine(root, "telegram-credentials.dpapi");
        var panel = new StackPanel { Padding = new Thickness(20), Spacing = 8, RequestedTheme = ElementTheme.Dark };
        var connect = Button("Connect", Connect);
        var submit = Button("Continue sign-in", async () =>
        {
            string value = challenge.Password;
            challenge.Password = "";
            await Telegram(new { action = "submit", value });
        });
        var discover = Button("Find channels", () => Telegram(new { action = "discover" }));
        var publish = Button("Index channel", () => Telegram(new { action = "publish", chat = SelectedChannel().Id, video = Video }));
        var signOut = Button("Sign out", () => Telegram(new { action = "sign_out" }));
        var read = Button("Show indexed media", async () =>
        {
            showSaved = false;
            seriesTicket = null;
            ClearCatalogue();
            if (!Video)
            {
                musicShelf.Visibility = Visibility.Visible;
                await ReadMusicShelves();
            }
            await Browse(false);
        });
        var saved = Button("Show saved files", async () =>
        {
            showSaved = true;
            musicShelf.Visibility = Visibility.Collapsed;
            await Browse(false);
        });
        var save = Button("Save or play selection", async () =>
        {
            if (rows.SelectedItem is not Item item) throw new InvalidOperationException();
            if (item.Members is not null)
            {
                catalogueGroup = item.Id;
                await Browse(false);
                return;
            }
            if (showSaved)
            {
                bool isVideo = Video;
                var result = await Task.Run(() => Command(new { op = "desktop_telegram", request = new {
                    action = "saved_path", video = isVideo, id = item.Id } }));
                await play(result.GetProperty("path").GetString() ?? throw new FileNotFoundException(), item.Activity(isVideo, account));
                return;
            }
            if (!long.TryParse(item.Id.Split(':').Last(), out long message)) throw new InvalidOperationException();
            await Telegram(new { action = "save", chat = SelectedChannel().Id, message, video = Video });
        });
        var seasons = Button("Browse Video Seasons…", BrowseSeasons);
        var refreshMatches = Button("Refresh Collection Matches", () => RefreshCatalogueProviders());
        var catalogue = Button("Browse Video Collections", async () =>
        {
            if (!Video || showSaved || revision is not { ValueKind: JsonValueKind.Array } pinned ||
                pinned.GetArrayLength() != 1) return;
            ClearCatalogue();
            catalogueRevision = pinned[0].GetInt64();
            seriesTicket = null;
            await Browse(false);
        });
        var edit = Button("Edit music information…", EditMusic);
        var cover = Button("Playlist Cover…", PlaylistCover);
        var stream = Button("Stream selection", async () =>
        {
            if (showSaved || rows.SelectedItem is not Item { Members: null } item ||
                !long.TryParse(item.Id.Split(':').Last(), out long message)) throw new InvalidOperationException();
            var token = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
            streamToken = token;
            streamMedia = item.Activity(Video, account);
            var queue = revision is { ValueKind: JsonValueKind.Array } pinned ? new
            {
                position = offset + rows.SelectedIndex,
                revision = pinned,
                membership = Video ? null : (musicShelf.SelectedItem as MusicShelf)?.Membership,
                series_ticket = Video ? seriesTicket : null,
                edition = Video ? seriesEdition : null,
                projection = Video ? catalogueProjection : null,
                seed = Convert.ToHexString(RandomNumberGenerator.GetBytes(32)),
            } : null;
            await Telegram(new { action = "stream", chat = SelectedChannel().Id, message, video = Video, token, queue });
        });
        var resumeQueue = Button("Resume Shared Music Queue", ResumeMusicQueue);
        var stop = Button("Stop stream", async () =>
        {
            streamToken = null;
            await Telegram(new { action = "stop_stream" });
            stopped();
        });
        cancelDownload.Click += async (_, _) => await Run(() => Telegram(new { action = "cancel_download" }));
        browseMore.Click += async (_, _) => await Run(() => Browse(true));
        resume.Click += async (_, _) => await Run(() => play(savedPath ?? throw new InvalidOperationException(), savedMedia));
        foreach (var element in new UIElement[] { apiId, apiHash, connect, status, challenge, submit, discover,
                     channels, video, showHiddenChannels, musicShelf, publish, read, saved, rows, browseMore, catalogue, refreshMatches, seasons, edit, cover, save, cancelDownload, stream, resumeQueue, stop, resume, signOut })
            panel.Children.Add(element);
        Content = new ScrollViewer { Content = panel };
        browseMore.IsEnabled = resume.IsEnabled = false;
        channels.SelectionChanged += (_, _) => ResetPage();
        video.Checked += (_, _) => { musicShelf.Visibility = Visibility.Collapsed; ResetPage(); ApplyChannelVisibility(); };
        showHiddenChannels.Checked += (_, _) => ApplyChannelVisibility();
        showHiddenChannels.Unchecked += (_, _) => ApplyChannelVisibility();
        video.Unchecked += (_, _) =>
        {
            musicShelf.Visibility = showSaved ? Visibility.Collapsed : Visibility.Visible;
            ResetPage();
            ApplyChannelVisibility();
        };
        musicShelf.SelectionChanged += (_, _) => { if (!showSaved) ResetPage(); };
        catalogueTimer = new DispatcherTimer { Interval = TimeSpan.FromMinutes(1) };
        catalogueTimer.Tick += async (_, _) =>
        {
            if (connected && catalogueRevision != null && catalogueGroup == null)
                await Run(() => RefreshCatalogueProviders(scheduled: true));
        };
        catalogueTimer.Start();

    }

    internal void SetVideoMode(bool enabled) => video.IsChecked = enabled;

    internal void Close()
    {
        closed = true;
        catalogueTimer.Stop();
    }

    private bool Video => video.IsChecked == true;
    private Channel SelectedChannel() => (Channel?)channels.SelectedItem ?? throw new InvalidOperationException();

    private Button Button(string label, Func<Task> operation)
    {
        var button = new Button { Content = label };
        button.Click += async (_, _) => await Run(operation);
        return button;
    }

    private async Task Run(Func<Task> action)
    {
        if (running || closed) return;
        running = true;
        try { await action(); }
        catch (Exception)
        {
            if (!closed) status.Text = "Telegram could not complete this action. Check the connection, input, or selected channel.";
        }
        finally { running = false; }
    }

    private async Task Connect()
    {
        if (connected) return;
        string hash = apiHash.Password.Trim();
        apiHash.Password = "";
        bool existing = File.Exists(vault);
        if (!existing && (!uint.TryParse(apiId.Text, out _) || hash.Length != 32))
        {
            status.Text = "Enter a Telegram API ID and hash.";
            return;
        }
        uint id = existing ? 0 : uint.Parse(apiId.Text);
        var result = await Task.Run(() => Open(core, root, existing, id, hash));
        snapshot(result);
    }

    internal static JsonElement Open(AuralisSession core, string root, bool existing, uint id = 0, string hash = "")
    {
        var vault = Path.Combine(root, "telegram-credentials.dpapi");
        if (!existing)
        {
            var plan = Command(core, new { op = "prepare_telegram_sign_in", request = new {
                existing = new { }, api_id = id, api_hash = hash,
                database_key = Convert.ToBase64String(RandomNumberGenerator.GetBytes(32))
            } });
            Command(core, new { op = "store_windows_telegram_vault", path = vault, credentials = plan.GetProperty("credentials").GetRawText() });
        }
        Command(core, new { op = "bootstrap_telegram_account", windows_vault = vault });
        return Command(core, new { op = "desktop_telegram", request = new {
            action = "open", library = Path.Combine(AppContext.BaseDirectory, "tdjson.dll"),
            root = Path.Combine(root, "telegram"), windows_vault = vault,
            version = typeof(App).Assembly.GetName().Version?.ToString(3) ?? "0.1.472"
        } });
    }

    private async Task Telegram(object request)
    {
        if (!connected) throw new InvalidOperationException();
        var result = await Task.Run(() => Command(new { op = "desktop_telegram", request }));
        snapshot(result);
    }

    internal void Apply(JsonElement result)
    {
        if (closed) return;
        state = result.GetProperty("state").GetString() ?? "";
        connected = state != "authorizationStateClosed";
        var nextAccount = result.GetProperty("account").GetString();
        var accountChanged = nextAccount != account;
        if (accountChanged || !connected)
        {
            musicShelf.ItemsSource = null;
            ResetPage();
        }
        account = nextAccount;
        savedPath = result.GetProperty("saved_path").GetString();
        var media = result.GetProperty("saved_media");
        savedMedia = media.ValueKind == JsonValueKind.Object
            ? new ActivityMedia(media.GetProperty("id").GetString()!, media.GetProperty("title").GetString() ?? "",
                media.GetProperty("artist").GetString() ?? "", true, media.GetProperty("video").GetBoolean(), account)
            : null;
        resume.IsEnabled = savedPath != null;
        var streamUrl = result.GetProperty("stream_url").GetString();
        if (streamToken != null && streamUrl != null && streamUrl.EndsWith($"/{streamToken}/media", StringComparison.Ordinal))
        {
            streamToken = null;
            _ = play(streamUrl, streamMedia);
        }
        if (state == "authorizationStateClosed")
        {
            connected = false;
            known = [];
            channels.ItemsSource = known;
            ResetPage();
            resume.IsEnabled = false;
        }
        var current = result.GetProperty("channels").EnumerateArray()
            .Select(row => new Channel(row.GetProperty("id").GetInt64(), row.GetProperty("title").GetString() ?? "")).ToArray();
        if (accountChanged || !known.SequenceEqual(current))
        {
            known = current;
            ApplyChannelVisibility();
        }
        var download = result.GetProperty("download");
        cancelDownload.IsEnabled = connected && download.ValueKind == JsonValueKind.Object;
        var error = result.GetProperty("error").GetString();
        status.Text = error == "telegram_download_stalled" ? "Download stalled. Select the file to retry." :
            error != null ? "Telegram request failed." :
            cancelDownload.IsEnabled ? DownloadStatus(download) :
            result.GetProperty("busy").GetBoolean() ? "Working…" :
            savedPath != null ? "File saved to your Telegram account’s downloads." : state switch
            {
                "authorizationStateReady" => "Connected to Telegram",
                "authorizationStateWaitPhoneNumber" => "Enter your phone number with country code.",
                "authorizationStateWaitCode" => "Enter the code from Telegram.",
                "authorizationStateWaitPassword" => "Enter your Telegram password.",
                "authorizationStateWaitEmailAddress" => "Enter your Telegram email address.",
                "authorizationStateWaitEmailCode" => "Enter the code from your email.",
                "authorizationStateClosed" => "Disconnected",
                _ => "Connecting to Telegram…"
            };
    }

    private static string DownloadStatus(JsonElement download)
    {
        var bytes = download.GetProperty("bytes").GetUInt64();
        if (download.GetProperty("size") is { ValueKind: JsonValueKind.Number } total && total.TryGetUInt64(out ulong size) && size > 0)
            return $"Downloading… {Math.Min(99, (int)(Math.Min(bytes, size) * 100.0 / size))}%";
        return bytes == 0 ? "Preparing download…" : $"Downloading… {bytes / 1024:N0} KB";
    }

    private void ResetPage()
    {
        offset = total = 0;
        revision = null;
        seriesTicket = null;
        ClearCatalogue();
        rows.ItemsSource = null;
        browseMore.IsEnabled = false;
    }

    private void ClearCatalogue()
    {
        catalogueRevision = null;
        catalogueProjection = null;
        catalogueGroup = null;
    }

    private void ApplyChannelVisibility()
    {
        long? selected = (channels.SelectedItem as Channel)?.Id;
        var visible = known;
        if (account is { } owner && connected)
        {
            try
            {
                var policy = core.Query(new { op = "channel_preferences", expected_account = owner, video = Video });
                var hidden = policy.GetProperty("hidden").EnumerateArray().Select(id => id.GetInt64()).ToHashSet();
                var preferred = policy.GetProperty("preferred").EnumerateArray().Select(id => id.GetInt64())
                    .Distinct().Select((id, rank) => (id, rank)).ToDictionary(pair => pair.id, pair => pair.rank);
                visible = known.Where(item => showHiddenChannels.IsChecked == true || !hidden.Contains(item.Id))
                    .OrderBy(item => preferred.GetValueOrDefault(item.Id, int.MaxValue)).ToArray();
            }
            catch (AuralisException) { }
        }
        channels.ItemsSource = visible;
        channels.SelectedItem = visible.FirstOrDefault(item => item.Id == selected) ?? visible.FirstOrDefault();
    }

    private async Task ResumeMusicQueue()
    {
        if (account is not { } owner) return;
        var queue = await Task.Run(() =>
        {
            JsonElement state;
            try { state = core.Query(new { op = "queue_manifests", expected_account = owner }); }
            catch (AuralisException)
            {
                return core.Query(new { op = "portable_queue", expected_account = owner }).GetProperty("queue");
            }
            var projected = core.Query(new { op = "project_queue_manifests", expected_account = owner,
                expected_worker = state.GetProperty("owner").GetString(), records = NativeWorker.PortableManifestRecords(state) });
            var cloud = projected.GetProperty("queue");
            return cloud.ValueKind == JsonValueKind.Null && !projected.GetProperty("explicit_current").GetBoolean()
                ? core.Query(new { op = "portable_queue", expected_account = owner }).GetProperty("queue") : cloud;
        });
        if (closed || account != owner) return;
        if (queue.ValueKind != JsonValueKind.Object)
        {
            status.Text = "There is no shared music queue.";
            return;
        }
        var track = queue.GetProperty("tracks")[queue.GetProperty("selected").GetInt32()];
        streamToken = Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
        streamMedia = new ActivityMedia(track.GetProperty("id").GetString()!,
            track.GetProperty("title").GetString()!, track.GetProperty("artist").GetString()!, true, false, owner);
        await Telegram(new { action = "resume_music", queue, token = streamToken,
            seed = Convert.ToHexString(RandomNumberGenerator.GetBytes(32)) });
    }

    private async Task PlaylistCover()
    {
        if (Video || showSaved || account is not { } owner ||
            musicShelf.SelectedItem is not MusicShelf { Membership: { Length: > 0 } name }) return;
        var result = Command(new { op = "playlist_artwork", name, expected_account = owner });
        var stored = result.GetProperty("artwork");
        byte[]? data = null;
        if (result.GetProperty("compressed").GetString() is { } encoded)
        {
            try
            {
                var bytes = NativeAccountBackup.DecodePortable(encoded, 1536 * 1024);
                Command(new { op = "validate_playlist_artwork", data = Convert.ToBase64String(bytes) });
                data = bytes;
            }
            catch (Exception error) when (error is InvalidDataException or FormatException or AuralisException) { }
        }
        if (data == null && stored.ValueKind == JsonValueKind.Object)
            data = Convert.FromBase64String(stored.GetProperty("data").GetString()!);
        var image = new Image { MaxWidth = 220, MaxHeight = 220 };
        if (data != null)
        {
            using var stream = new Windows.Storage.Streams.InMemoryRandomAccessStream();
            using var writer = new Windows.Storage.Streams.DataWriter(stream);
            writer.WriteBytes(data);
            await writer.StoreAsync();
            writer.DetachStream();
            stream.Seek(0);
            var bitmap = new BitmapImage();
            await bitmap.SetSourceAsync(stream);
            image.Source = bitmap;
        }
        var dialog = new ContentDialog
        {
            XamlRoot = ((FrameworkElement)Content).XamlRoot, Title = name,
            Content = image.Source == null ? new TextBlock { Text = "No playlist cover" } : image,
            PrimaryButtonText = "Choose cover…", SecondaryButtonText = data == null ? "" : "Remove cover",
            CloseButtonText = "Close",
        };
        var action = await dialog.ShowAuralisAsync();
        if (closed || account != owner || action == ContentDialogResult.None) return;
        string? update = null;
        if (action == ContentDialogResult.Primary)
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".png");
            picker.FileTypeFilter.Add(".jpg");
            picker.FileTypeFilter.Add(".jpeg");
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(owner));
            var file = await picker.PickSingleFileAsync();
            if (file == null || closed || account != owner) return;
            using var stream = await file.OpenStreamForReadAsync();
            var bytes = new byte[512 * 1024 + 1];
            int count = await stream.ReadAtLeastAsync(bytes, bytes.Length, throwIfEndOfStream: false);
            if (count == bytes.Length) throw new InvalidDataException();
            update = Convert.ToBase64String(bytes, 0, count);
        }
        await Task.Run(() => Command(new { op = "set_playlist_artwork", name, expected_account = owner, data = update }));
    }

    private async Task EditMusic()
    {
        if (Video || showSaved || rows.SelectedItem is not Item item) return;
        var chat = SelectedChannel().Id;
        var title = new TextBox { Header = "Title", Text = item.Title, MaxLength = 512 };
        var artist = new TextBox { Header = "Artist", Text = item.Artist, MaxLength = 512 };
        var album = new TextBox { Header = "Album", Text = item.Album, MaxLength = 512 };
        var fields = new StackPanel { Spacing = 8 };
        foreach (var field in new[] { title, artist, album }) fields.Children.Add(field);
        var dialog = new ContentDialog
        {
            XamlRoot = ((FrameworkElement)Content).XamlRoot,
            Title = "Music information",
            Content = fields,
            PrimaryButtonText = "Save",
            SecondaryButtonText = "Restore original",
            CloseButtonText = "Cancel",
            IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(title.Text),
        };
        title.TextChanged += (_, _) => dialog.IsPrimaryButtonEnabled = !string.IsNullOrWhiteSpace(title.Text);
        var choice = await dialog.ShowAuralisAsync();
        if (closed || choice == ContentDialogResult.None) return;
        var restore = choice == ContentDialogResult.Secondary;
        await Telegram(new
        {
            action = "edit_music", chat, id = item.Id,
            title = restore ? null : title.Text.Trim(),
            artist = restore ? null : artist.Text.Trim(),
            album = restore ? null : album.Text.Trim(),
        });
        await Browse(false);
    }

    private async Task ReadMusicShelves()
    {
        var selected = (musicShelf.SelectedItem as MusicShelf)?.Membership;
        var previousAccount = account;
        var response = await Task.Run(() => Command(new { op = "desktop_telegram",
            request = new { action = "music_collections" } }));
        if (closed || account != previousAccount || !connected) return;
        var options = new List<MusicShelf> { new("All Music", null), new("Favorites", "") };
        if (response.TryGetProperty("names", out var names))
            foreach (var name in names.EnumerateArray())
                if (name.GetString() is { } title) options.Add(new($"Playlist · {title}", title));
        musicShelf.ItemsSource = options;
        musicShelf.SelectedItem = options.FirstOrDefault(option => option.Membership == selected) ?? options[0];
    }

    private async Task<JsonElement?> FindAnime(string title)
    {
        JsonElement? provider = null;
        try
        {
            var plan = core.Query(new { op = "channel_series_provider", title });
            var (code, response) = await NativeWorker.Send(plan);
            if (code == 200)
            {
                var root = System.Text.Json.Nodes.JsonNode.Parse(response.GetRawText())!.AsObject();
                var related = new System.Text.Json.Nodes.JsonArray();
                root["auralisRelated"] = related;
                for (int page = 0; page < 5; page++)
                {
                    provider = JsonSerializer.SerializeToElement(root);
                    var policy = core.Query(new { op = "channel_series_provider", title, response = provider });
                    if (policy.GetProperty("next") is not { ValueKind: JsonValueKind.Object } next) break;
                    var (status, result) = await NativeWorker.Send(next);
                    if (status != 200 || !result.TryGetProperty("data", out var data) || data.ValueKind != JsonValueKind.Object ||
                        !data.TryGetProperty("Page", out var pageData) || pageData.ValueKind != JsonValueKind.Object ||
                        !pageData.TryGetProperty("media", out var media) || media.ValueKind != JsonValueKind.Array ||
                        media.GetArrayLength() == 0) break;
                    foreach (var row in media.EnumerateArray())
                        related.Add(System.Text.Json.Nodes.JsonNode.Parse(row.GetRawText()));
                }
                provider = JsonSerializer.SerializeToElement(root);
            }
        }
        catch (HttpRequestException) { }
        catch (OperationCanceledException) { }
        catch (AuralisException) { }
        return provider;
    }

    private async Task RefreshCatalogueProviders(bool scheduled = false)
    {
        if (!Video || showSaved || revision is not { ValueKind: JsonValueKind.Array } pinned ||
            pinned.GetArrayLength() != 1) return;
        var chat = SelectedChannel().Id;
        var expected = pinned[0].GetInt64();
        if (account is not { } owner) return;
        var token = core.Query(new { op = "windows_tmdb_token", path = Path.Combine(root, "native-tmdb.dpapi") })
            .GetProperty("token").GetString();
        JsonElement result;
        int updated = 0;
        do
        {
            var plan = await Task.Run(() => Command(new { op = "desktop_telegram", request = new {
                action = "catalogue_refresh_plan", chat, revision = expected, expected_account = owner, scheduled } }));
            if (plan.TryGetProperty("due", out var due) && due.ValueKind == JsonValueKind.False) return;
            var results = new Dictionary<string, JsonElement>();
            foreach (var candidate in plan.GetProperty("candidates").EnumerateArray())
            {
                if (closed || !Video || showSaved || account != owner || (channels.SelectedItem as Channel)?.Id != chat) return;
                var title = candidate.GetProperty("title").GetString()!;
                int? year = candidate.GetProperty("year").ValueKind == JsonValueKind.Number
                    ? candidate.GetProperty("year").GetInt32() : null;
                var query = year is int release ? $"{title} ({release})" : title;
                var raw = await FindAnime(query);
                JsonElement? anime = raw is null ? null : core.Query(new { op = "channel_series_provider", title = query, response = raw });
                JsonElement? tmdb = null;
                bool providerWorked = anime is not null;
                if (token != null && (anime is null || anime.Value.GetProperty("base").ValueKind != JsonValueKind.Number))
                {
                    try
                    {
                        var match = (await LibraryWindow.FindTmdbMatches(core, title, year, token)).GetProperty("automatic");
                        providerWorked = true;
                        if (match.ValueKind == JsonValueKind.Object) tmdb = match.GetProperty("record");
                    }
                    catch (HttpRequestException) { }
                    catch (OperationCanceledException) { }
                    catch (AuralisException) { }
                }
                if (!providerWorked)
                {
                    status.Text = "Collection refresh paused. Refresh again to continue.";
                    return;
                }
                var recipe = core.Query(new { op = "mixed_provider_evidence", tmdb, anime }).GetProperty("recipe");
                if (recipe.ValueKind == JsonValueKind.Object) results[candidate.GetProperty("id").GetString()!] = recipe;
            }
            if (closed || !Video || showSaved || account != owner || (channels.SelectedItem as Channel)?.Id != chat) return;
            result = await Task.Run(() => Command(new { op = "desktop_telegram", request = new {
                action = "catalogue_refresh_commit", chat, revision = expected, expected_account = owner, offset = plan.GetProperty("offset").GetInt32(), results } }));
            updated += result.GetProperty("updated").GetInt32();
            int next = result.GetProperty("next").GetInt32();
            int total = result.GetProperty("total").GetInt32();
            status.Text = $"Refreshing collection matches · {next} of {total}";
            if (next >= total) break;
            await Task.Delay(2000);
            if (closed || !Video || showSaved || account != owner || (channels.SelectedItem as Channel)?.Id != chat) return;
        } while (true);
        if (closed || !Video || showSaved || account != owner || (channels.SelectedItem as Channel)?.Id != chat) return;
        ClearCatalogue();
        catalogueRevision = expected;
        catalogueProjection = result.GetProperty("projection").GetString();
        seriesTicket = null;
        await Browse(false);
        status.Text = $"Matched {updated} collections. Checked {result.GetProperty("next").GetInt32()} of {result.GetProperty("total").GetInt32()}.";
    }

    private async Task BrowseSeasons()
    {
        if (!Video || showSaved || revision is not { ValueKind: JsonValueKind.Array } pinned ||
            pinned.GetArrayLength() == 0) return;
        var channel = SelectedChannel();
        var chat = channel.Id;
        var expected = pinned[0].GetInt64();
        var provider = await FindAnime(channel.Title);
        if (closed || !Video || (channels.SelectedItem as Channel)?.Id != chat) return;
        var prepared = await Task.Run(() => Command(new { op = "desktop_telegram",
            request = new { action = "prepare_series", chat, revision = expected, provider } }));
        if (closed || !Video || SelectedChannel().Id != chat) return;
        var labels = prepared.GetProperty("editions").EnumerateArray()
            .Select(row => row.GetProperty("label").GetString() ?? "").ToArray();
        var select = new ComboBox { Header = "Season or edition", ItemsSource = new[] { "All editions" }.Concat(labels),
            SelectedIndex = 0 };
        var dialog = new ContentDialog { XamlRoot = ((FrameworkElement)Content).XamlRoot,
            Title = "Video Seasons", Content = select, PrimaryButtonText = "Browse", CloseButtonText = "Cancel" };
        if (await dialog.ShowAuralisAsync() != ContentDialogResult.Primary || closed) return;
        ClearCatalogue();
        seriesTicket = prepared.GetProperty("ticket").GetUInt64();
        seriesRevision = expected;
        seriesEdition = select.SelectedIndex <= 0 ? null : select.SelectedIndex - 1;
        await Browse(false);
    }

    private async Task Browse(bool next)
    {
        long start = next ? offset + 64 : 0;
        bool saved = showSaved;
        var chat = saved ? 0 : SelectedChannel().Id;
        bool isVideo = Video;
        var pinned = next ? revision : null;
        var membership = isVideo ? null : (musicShelf.SelectedItem as MusicShelf)?.Membership;
        object request = saved
            ? new { action = "saved", video = isVideo, offset = start, revision = pinned }
            : isVideo && catalogueRevision is { } catalogue
                ? new { action = "catalogue_page", chat, revision = catalogue, offset = start,
                    group = catalogueGroup, projection = catalogueProjection }
            : isVideo && seriesTicket is { } ticket
                ? new { action = "series_page", chat, revision = seriesRevision, ticket, edition = seriesEdition, offset = start }
                : new { action = "browse", chat, video = isVideo, offset = start, revision = pinned, search = "", membership };
        var result = await Task.Run(() => Command(new { op = "desktop_telegram", request }));
        if (closed || (!saved && (channels.SelectedItem as Channel)?.Id != chat) || Video != isVideo) return;
        if (result.TryGetProperty("stale", out var stale) && stale.GetBoolean()) { ResetPage(); throw new InvalidOperationException(); }
        offset = start;
        total = result.GetProperty("count").GetInt64();
        revision = result.GetProperty("revision");
        if (result.TryGetProperty("projection", out var projection)) catalogueProjection = projection.GetString();
        rows.ItemsSource = result.GetProperty("rows").EnumerateArray().Select(row =>
            new Item(row.GetProperty("id").GetString() ?? "", row.GetProperty("title").GetString() ?? "",
            row.TryGetProperty("artist", out var artist) ? artist.GetString() ?? "" : "",
            row.TryGetProperty("album", out var album) ? album.GetString() ?? "" : "",
            row.TryGetProperty("members", out var members) ? members.GetInt64() : null)).ToArray();
        browseMore.IsEnabled = offset + 64 < total;
    }

    private JsonElement Command(object command) => Command(core, command);

    private static JsonElement Command(AuralisSession core, object command)
    {
        ulong generation = core.Query(new { op = "state" }).GetProperty("generation").GetUInt64();
        return core.Command(generation, command);
    }

    private sealed record Channel(long Id, string Title);
    private sealed record Item(string Id, string Title, string Artist, string Album, long? Members)
    {
        public ActivityMedia Activity(bool video, string? account) => new(Id, Title, Artist, true, video, account);
    }
}

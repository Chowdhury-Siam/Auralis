using Auralis.Core;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Data;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Text;
using VirtualKey = Windows.System.VirtualKey;
using System.Text.Json;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage;
using Windows.Storage.Pickers;

namespace Auralis.Standalone;

internal sealed record ActivityMedia(string Id, string Title, string Artist, bool Telegram, bool Video, string? Account = null)
{
    public object Wire => new { id = Id, title = Title, artist = Artist, telegram = Telegram, video = Video };
}

internal sealed class LibraryWindow : Window
{
    private const int PageSize = 64;
    private readonly string root = Path.Combine(Environment.GetFolderPath(
        Environment.SpecialFolder.LocalApplicationData), "Auralis Standalone");
    private readonly ComboBox source = new() { ItemsSource = new[] { "Music", "Video", "Saved music", "Saved video" }, SelectedIndex = 0 };
    private readonly TextBox search = new() { Width = 240, PlaceholderText = "Search library", MaxLength = 256 };
    private readonly ListView rows = new() { SelectionMode = ListViewSelectionMode.Single, IsItemClickEnabled = true };
    private readonly TextBlock folder = new() { TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly TextBlock pageLabel = new();
    private readonly TextBlock message = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock lyricText = new() { TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
    private readonly Button lyricButton = new() { Content = "Lyrics", IsEnabled = false };
    private LyricDocument? lyrics;
    private long lyricRevision;
    private LyricLine? renderedLyricLine;
    private long renderedLyricProgress;
    private readonly Image coverArtwork = new() { Width = 64, Height = 64, Visibility = Visibility.Collapsed };
    private readonly TextBlock nowPlaying = new() { TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly Button previousPage = new() { Content = "Previous page" };
    private readonly Button nextPage = new() { Content = "Next page" };
    private readonly Button previous = new() { Content = "Previous track" };
    private readonly ToggleButton shuffle = new() { Content = "Shuffle", IsEnabled = false };
    private readonly Button next = new() { Content = "Next track" };
    private readonly Button chooseFolder = new() { Content = "Choose media folder" };
    private readonly Button refresh = new() { Content = "Refresh" };
    private readonly MediaPlayer player = new() { AutoPlay = false };
    private readonly MediaPlayerElement nativeOutput = new() { AreTransportControlsEnabled = true, MinHeight = 128, MaxHeight = 320 };
    private readonly StackPanel mpvControls = new() { Spacing = 4, Visibility = Visibility.Collapsed };
    private readonly Button videoMarks = new() { Content = "Video bookmarks", Visibility = Visibility.Collapsed };
    private readonly Button mpvPause = new() { Content = "Pause" };
    private readonly Slider mpvTimeline = new() { Header = "Playback position", Minimum = 0, Maximum = 1 };
    private readonly DispatcherQueueTimer mpvTimer;
    private MpvStatus? mpvStatus;
    private CancellationTokenSource? spaceHold;
    private (long Serial, double Speed, bool Boosted)? spacePlayback;
    private bool playerFullscreen;
    private double videoZoom, videoPanX, videoPanY;
    private long nativeKeysSerial = -1;
    private readonly Grid videoShortcuts = new();
    private readonly Dictionary<string, Func<Button>> playerActions = new();
    private string? playerLayoutStamp;
    private JsonElement videoTools;
    private bool mpvReady, mpvPlaying, mpvPolling;
    private bool streamPrevious, streamNext;
    private string? fallbackVideoSource;
    private static readonly string[] RepeatModes = ["off", "all", "one"];
    private readonly ComboBox repeat = new() { Header = "Repeat", ItemsSource = new[] { "Off", "All", "One" }, SelectedIndex = 0 };
    private string repeatMode = "off";
    private readonly Slider volume = new() { Minimum = 0, Maximum = 100, Value = 70, Width = 160, Header = "Playback volume" };
    private readonly DispatcherQueueTimer checkpoint;
    private readonly DispatcherQueueTimer syncTimer;
    private readonly DispatcherQueueTimer roomTimer;
    private bool roomDialogOpen;
    private readonly System.Threading.SemaphoreSlim roomRequests = new(1, 1);
    private string? artworkPath;
    private string? roomTrack;
    private string? roomEnded;
    private string? requestedRoomTrack;
    private string? roomStreamToken;
    private JsonElement room;
    private long roomCleanupAt;
    private string TmdbVault => Path.Combine(root, "native-tmdb.dpapi");
    private string SyncVault => Path.Combine(root, "native-online-sync.dpapi");
    private AuralisSession? session;
    private VisualizerWindow? visualizer;
    private TelegramWindow? telegram;
    private JsonElement? telegramSnapshot;
    private bool telegramPolling;
    private Page? page;
    private PlaybackQueue? queue;
    private MediaSource? playingSource;
    private string? activeMusicStream;
    private long? hiddenRoomPlayer;
    private Action? refreshRoomDismissal;
    private bool RoomPlayerHidden => RoomActive() && hiddenRoomPlayer == activitySerial;
    private MediaSource? resumeSource;
    private long resumeAt;
    private double defaultVideoSpeed = 1;
    private bool autoMixEnabled;
    private bool videoAutoplay = true;
    private int videoSeekSeconds = 10;
    private bool videoAutoAdvance = true;
    private bool videoAutoSkip;
    private long channelPreferencesSerial = -1;
    private JsonElement? currentVideoTimeline;
    private long lastAutoSkip = -1;
    private bool videoPitchCorrection = true;
    private long mixAttempt = -1;
    private PendingMix? pendingMix;
    private double sourceStartSpeed = 1;
    private bool sourceStartPaused;
    private double nativeResumeSpeed = 1;
    private bool nativeResumePaused;
    private ActivityMedia? activityMedia;
    private long activitySerial;
    private long telegramEpoch;
    private bool activityWaiting;
    private bool activityPaused = true;
    private readonly DispatcherQueueTimer activityTimer;
    private StackPanel? homeTracks;
    private StackPanel? mixTracks;
    private string? mixAccount;
    private int mixDay;
    private bool mixLoading;
    private JsonElement? mixData;
    private TextBlock? homeTitle;
    private Button? modeButton;
    private Border? miniDock;
    private NativeWaveSeek? dockWave, musicWave;
    private TextBlock? dockElapsed, dockDuration, dockArtist;
    private Button? dockPlay, dockPrevious, dockNext;
    private bool dockScrubbing, updatingDock, reducedMotion;
    private string navigationStyle = "fullWidth";
    private double navigationRadius = 28;
    private string currentDestination = "Home";
    private string playerOrigin = "Home";
    private Action? updateChrome;
    private Grid? videoArea;
    private Image? playerArtwork;
    private Border? musicArtworkFrame;
    private StackPanel? musicTransport;
    private Slider? musicPosition;
    private TextBlock? musicElapsed, musicDuration, musicArtist;
    private Button? musicPrevious, musicNext, musicPlay;
    private bool updatingMusicPosition, scrubbingMusic;
    private Action? arrangePlayerHeader;
    private Button? nextMusicCard;
    private TextBlock? nextMusicCaption, nextMusicTitle, nextMusicArtist;
    private Image? nextMusicArtwork;
    private (long Serial,long Queue,int Position,bool Shuffled)? nextMusicKey;
    private bool nextMusicAvailable;
    private double musicViewportWidth, musicViewportHeight;
    private bool busy;
    private bool closed;

    public LibraryWindow()
    {
        Title = "Auralis";
        _ = InitializeNativePalette();
        var controls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var control in new UIElement[] { source, chooseFolder, refresh, search }) controls.Children.Add(control);
        var telegramButton = new Button { Content = "Telegram" };
        Action? navigateBrowse = null;
        Action? navigatePlayer = null;
        telegramButton.Click += (_, _) => navigateBrowse?.Invoke();
        controls.Children.Add(telegramButton);
        var actions = new MenuFlyout();
        foreach (var (label, handler) in new (string, Func<Task>)[] {
            ("Check for Updates", () => Run(CheckUpdates)),
            ("Playback Activity", ShowActivity),
            ("Online Sync", () => Run(ShowSync)),
            ("Listen Together", () => Run(ShowRoom)),
            ("Audio Processing", () => Run(ShowAudioProfile)),
            ("Media Details", () => Run(EditMediaDetails))
        })
        {
            var item = new MenuFlyoutItem { Text = label };
            item.Click += async (_, _) => await handler();
            actions.Items.Add(item);
        }
        var savedOrder = new MenuFlyoutSubItem { Text = "Saved library order" };
        foreach (var (name, sort) in new[] { ("Title", "title"), ("Artist", "artist"), ("Newest", "newest"),
                     ("Oldest", "oldest"), ("Duration", "duration"), ("Most played", "mostPlayed") })
        {
            var item = new MenuFlyoutItem { Text = name };
            item.Click += async (_, _) => await Run(async () =>
            {
                if (source.SelectedIndex < 2 || source.SelectedIndex == 3 && sort == "mostPlayed" ||
                    session is not { } active) return;
                Write(active, new { op = "set_library_order", video = source.SelectedIndex == 3, sort });
                await Browse(0, refreshIndex: false);
            });
            savedOrder.Items.Add(item);
            if (sort == "mostPlayed") source.SelectionChanged += (_, _) => item.IsEnabled = source.SelectedIndex == 2;
        }
        savedOrder.IsEnabled = false;
        source.SelectionChanged += (_, _) => savedOrder.IsEnabled = source.SelectedIndex >= 2;
        actions.Items.Add(savedOrder);
        var artworkSettings = new MenuFlyoutSubItem { Text = "Artwork" };
        var replaceArtwork = new MenuFlyoutItem { Text = "Set Current Artwork…" };
        replaceArtwork.Click += async (_, _) => await Run(() => ChangeArtwork(remove: false));
        artworkSettings.Items.Add(replaceArtwork);
        var clearArtwork = new MenuFlyoutItem { Text = "Remove Custom Artwork" };
        clearArtwork.Click += async (_, _) => await Run(() => ChangeArtwork(remove: true));
        artworkSettings.Items.Add(clearArtwork);
        actions.Items.Add(artworkSettings);
        var mixer = new ToggleMenuFlyoutItem { Text = "Auto Mix crossfade" };
        actions.Opening += (_, _) => mixer.IsChecked = autoMixEnabled;
        mixer.Click += async (_, _) => await Run(async () =>
        {
            if (session is not { } active) return;
            var change = await Task.Run(() => Write(active, new { op = "set_auto_mix", enabled = mixer.IsChecked }));
            autoMixEnabled = change.GetProperty("auto_mix").GetBoolean();
            if (!autoMixEnabled) pendingMix = null;
        });
        actions.Items.Add(mixer);
        var videoBehavior = new MenuFlyoutItem { Text = "Video Playback Settings…" };
        videoBehavior.Click += async (_, _) => await Run(EditVideoBehavior);
        actions.Items.Add(videoBehavior);
        var advancedVideo = new MenuFlyoutItem { Text = "Advanced Video Settings…" };
        advancedVideo.Click += async (_, _) => await Run(EditVideoTools);
        actions.Items.Add(advancedVideo);
        controls.Children.Add(new Button { Content = "More", Flyout = actions });
        var backup = new MenuFlyout();
        var exportAccount = new MenuFlyoutItem { Text = "Export Encrypted Account…" };
        exportAccount.Click += async (_, _) => await Run(() => TransferAccount(exporting: true));
        backup.Items.Add(exportAccount);
        var publishProvider = new MenuFlyoutItem { Text = "Sync Provider Credential…" };
        publishProvider.Click += async (_, _) => await Run(PublishProviderCredential);
        actions.Items.Add(publishProvider);
        var restoreAccount = new MenuFlyoutItem { Text = "Restore Encrypted Account…" };
        restoreAccount.Click += async (_, _) => await Run(() => TransferAccount(exporting: false));
        backup.Items.Add(restoreAccount);
        var handover = new MenuFlyoutItem { Text = "Recover Installed Flutter Account…" };
        handover.Click += async (_, _) => await Run(HandoverInstalledAccount);
        actions.Items.Add(handover);
        var migrate = new MenuFlyoutItem { Text = "Import Flutter Backup or Settings…" };
        migrate.Click += async (_, _) => await Run(() => RestorePreferences(migrate: true));
        backup.Items.Add(migrate);
        var undoArtifacts = new MenuFlyoutItem { Text = "Undo Account Media Import" };
        undoArtifacts.Click += async (_, _) => await Run(UndoAccountArtifacts);
        backup.Items.Add(undoArtifacts);

        var export = new MenuFlyoutItem { Text = "Export Preferences…" };
        export.Click += async (_, _) => await Run(() => ExportBackup(video: false));
        var restore = new MenuFlyoutItem { Text = "Restore Preferences…" };
        restore.Click += async (_, _) => await Run(() => RestorePreferences());
        backup.Items.Add(export);
        backup.Items.Add(restore);
        var undo = new MenuFlyoutItem { Text = "Undo Last Preference Restore" };
        undo.Click += async (_, _) => await Run(UndoPreferenceRestore);
        backup.Items.Add(undo);
        var exportVideo = new MenuFlyoutItem { Text = "Export Telegram Video History…" };
        exportVideo.Click += async (_, _) => await Run(() => ExportBackup(video: true));
        backup.Items.Add(exportVideo);
        var importVideo = new MenuFlyoutItem { Text = "Import Telegram Video History into This Account…" };
        importVideo.Click += async (_, _) => await Run(() => ChangeVideoHistory(importing: true));
        var undoVideo = new MenuFlyoutItem { Text = "Undo Last Video History Import" };
        undoVideo.Click += async (_, _) => await Run(() => ChangeVideoHistory(importing: false));
        backup.Items.Add(importVideo);
        backup.Items.Add(undoVideo);
        foreach (var (label, action) in new[] {
            ("Export Playlists and Favorites…", "export"),
            ("Merge Playlists and Favorites…", "import"),
            ("Undo Last Playlists and Favorites Import", "undo"),
        })
        {
            var item = new MenuFlyoutItem { Text = label };
            item.Click += async (_, _) => await Run(() => ChangeMusicCollections(action));
            backup.Items.Add(item);
        }
        controls.Children.Add(new Button { Content = "Backup", Flyout = backup });
        AutomationProperties.SetName(source, "Library");
        AutomationProperties.SetLiveSetting(message, AutomationLiveSetting.Polite);
        var pages = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var control in new UIElement[] { previousPage, pageLabel, nextPage }) pages.Children.Add(control);
        var transport = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        shuffle.Click += async (_, _) => await Run(ChangeShuffle);
        transport.Children.Add(shuffle);
        var lyricMenu = new MenuFlyout();
        var importLyrics = new MenuFlyoutItem { Text = "Import Lyrics…" };
        importLyrics.Click += async (_, _) => await Run(() => ChangeLyrics(importing: true));
        var deepL = new MenuFlyoutItem { Text = "Translate with DeepL API…" };
        deepL.Click += async (_, _) => await Run(async () =>
        {
            var key = new PasswordBox { Header = "DeepL API Free key", MaxLength = 256 };
            var fromSync = new CheckBox { Content = "Use synced key" };
            fromSync.Checked += (_, _) => { key.Password = ""; key.Header = "Sync passphrase"; key.MaxLength = 1024; };
            fromSync.Unchecked += (_, _) => { key.Password = ""; key.Header = "DeepL API Free key"; key.MaxLength = 256; };
            var panel = new StackPanel { Spacing = 8 };
            panel.Children.Add(fromSync);
            panel.Children.Add(key);
            var dialog = new ContentDialog { XamlRoot = ((FrameworkElement)Content).XamlRoot,
                Title = "Translate with DeepL", Content = panel, PrimaryButtonText = "Translate", CloseButtonText = "Cancel" };
            if (await dialog.ShowAuralisAsync() != ContentDialogResult.Primary || session is not { } active) return;
            var credential = key.Password;
            var secret = fromSync.IsChecked == true
                ? await Task.Run(() => NativeAccountBackup.SyncedDeepL(active, credential))
                : credential.Trim();
            key.Password = "";
            if (secret.Length < 8 || secret.Any(ch => !char.IsAsciiLetterOrDigit(ch) && !"-_:".Contains(ch)))
                throw new InvalidDataException();
            await TranslateLyrics(secret);
        });
        var removeLyrics = new MenuFlyoutItem { Text = "Remove Saved Lyrics" };
        removeLyrics.Click += async (_, _) => await Run(() => ChangeLyrics(importing: false));
        var findLyrics = new MenuFlyoutItem { Text = "Find and Save Lyrics" };
        findLyrics.Click += async (_, _) => await Run(FindLyrics);
        lyricMenu.Items.Add(importLyrics);
        lyricMenu.Items.Add(findLyrics);
        var translateLyrics = new MenuFlyoutItem { Text = "Translate Saved Lyrics" };
        translateLyrics.Click += async (_, _) => await Run(() => TranslateLyrics());
        lyricMenu.Items.Add(translateLyrics);
        lyricMenu.Items.Add(deepL);
        lyricMenu.Items.Add(removeLyrics);
        lyricButton.Flyout = lyricMenu;
        var back = new Button { Content = "Seek back" };
        back.Click += (_, _) => SeekPlayback(-1);
        var forward = new Button { Content = "Seek forward" };
        forward.Click += (_, _) => SeekPlayback(1);
        var timelineMenu = new MenuFlyout();
        timelineMenu.Opening += (_, _) => PopulateVideoTimeline(timelineMenu);
        videoMarks.Flyout = timelineMenu;
        foreach (var control in new UIElement[] { previous, next, back, forward, videoMarks, repeat, volume, lyricButton }) transport.Children.Add(control);
        nativeOutput.SetMediaPlayer(player);
        var mpvButtons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        mpvPause.Click += (_, _) =>
        {
            if (mpvStatus is { Ready: true } snapshot) MpvAction(new { action = "pause", paused = !snapshot.Paused });
        };
        var replay = new Button { Content = "Seek to position" };
        replay.Click += (_, _) => MpvAction(new
        {
            action = "seek",
            position_ms = (long)mpvTimeline.Value,
        });
        var subtitleMenu = new MenuFlyout();
        subtitleMenu.Opening += (_, _) => PopulateTrackMenu(subtitleMenu, subtitles: true);
        var audioMenu = new MenuFlyout();
        audioMenu.Opening += (_, _) => PopulateTrackMenu(audioMenu, subtitles: false);
        var audioTracks = new Button { Content = "Audio track", Flyout = audioMenu };
        var subtitles = new Button { Content = "Subtitle track", Flyout = subtitleMenu };
        var secondSubtitleMenu = new MenuFlyout();
        secondSubtitleMenu.Opening += (_, _) => PopulateTrackMenu(secondSubtitleMenu, subtitles: true, secondary: true);
        var secondSubtitles = new Button { Content = "Second subtitles", Flyout = secondSubtitleMenu };
        var addSubtitle = new Button { Content = "Add subtitles…" };
        addSubtitle.Click += async (_, _) => await Run(AddMpvSubtitle);
        var speed = new ComboBox
        {
            Header = "Speed",
            ItemsSource = new[] { 0.5, 0.75, 1.0, 1.25, 1.5, 2.0 },
            SelectedIndex = 2,
        };
        speed.SelectionChanged += (_, _) =>
        {
            if (speed.SelectedItem is double value && mpvStatus is { Ready: true })
                MpvAction(new { action = "speed", speed = value });
        };
        var fullscreenButton = new Button { Content = "Full screen" };
        fullscreenButton.Click += (_, _) => TogglePlayerFullscreen();
        var zoomMenu = new MenuFlyout();
        foreach (var (name, delta) in new[] { ("Zoom in", .2), ("Zoom out", -.2), ("Reset", 0.0) })
        {
            var choice = new MenuFlyoutItem { Text = name };
            choice.Click += (_, _) => TransformVideo(delta == 0 ? 0 : videoZoom + delta, 0, 0);
            zoomMenu.Items.Add(choice);
        }
        foreach (var mode in new[] { "fit", "crop", "stretch" })
        {
            var item = new MenuFlyoutItem { Text = mode };
            item.Click += (_, _) => MpvAction(new { action = "video_fit", mode });
            zoomMenu.Items.Add(item);
        }
        var screenshot = new Button { Content = "Save Frame…" };
        screenshot.Click += async (_, _) => await Run(SaveVideoFrame);
        var zoomButton = new Button { Content = "Zoom", Flyout = zoomMenu };
        foreach (var control in new UIElement[] { mpvPause, replay, audioTracks, subtitles, secondSubtitles, addSubtitle, speed, zoomButton, fullscreenButton, screenshot })
            mpvButtons.Children.Add(control);
        playerActions["audio"] = () => new Button { Content = "Audio", Flyout = audioMenu };
        playerActions["subtitles"] = () => new Button { Content = "Subtitles", Flyout = subtitleMenu };
        playerActions["zoom"] = () => new Button { Content = "Size", Flyout = zoomMenu };
        playerActions["speed"] = () => QuickPlayerButton("Speed", () => speed.IsDropDownOpen = true);
        playerActions["screenshot"] = () => QuickPlayerButton("Save Frame…", () => _ = Run(SaveVideoFrame));
        playerActions["fullscreen"] = () => QuickPlayerButton("Full Screen", TogglePlayerFullscreen);
        playerActions["skipBack"] = () => QuickPlayerButton("Back", () => SeekPlayback(-1));
        playerActions["skipForward"] = () => QuickPlayerButton("Forward", () => SeekPlayback(1));
        videoShortcuts.ColumnDefinitions.Add(new ColumnDefinition());
        videoShortcuts.ColumnDefinitions.Add(new ColumnDefinition());
        videoShortcuts.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        videoShortcuts.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        mpvControls.Children.Add(videoShortcuts);
        mpvControls.Children.Add(mpvTimeline);
        mpvControls.Children.Add(mpvButtons);
        var layout = new Grid { RequestedTheme = ElementTheme.Dark };
        layout.Background = NativeChrome.Surface;
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(202) });
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var side = new Grid { Padding = new Thickness(14), Background = NativeChrome.Lowest, RowSpacing = 8 };
        var brand = new TextBlock { Text = "♫  Auralis", FontSize = 27, FontWeight = FontWeights.Bold,
            Foreground = Ink(0xc7, 0xb5, 0xff), Margin = new Thickness(8, 8, 0, 12) };
        Add(side, brand);
        var homeNav = NavButton("⌂", "Home");
        var browseNav = NavButton("◈", "Browse");
        var libraryNav = NavButton("♫", "Library");
        var playerNav = NavButton("▶", "Now Playing");
        foreach (var nav in new[] { homeNav, browseNav, libraryNav }) Add(side, nav);
        // Now Playing is reached from the dock, not a fourth navigation destination.
        Add(side, new Border(), new GridLength(1, GridUnitType.Star));
        modeButton = NavButton("↔", "Music");
        Add(side, modeButton);
        var settingsNav = NavButton("⚙", "Settings");
        Add(side, settingsNav);
        layout.Children.Add(side);
        var main = new Grid { Padding = new Thickness(20), RowSpacing = 12 };
        Grid.SetColumn(main, 1);
        layout.Children.Add(main);
        var title = new TextBlock { Text = "AURALIS", FontSize = 14, FontWeight = FontWeights.Bold, CharacterSpacing = 143 };
        var header = new Grid { ColumnSpacing = 10 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition());
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var backToPage = new Button { Content = NativeChrome.Icon("Down", 24, NativeChrome.OnPrimaryContainer),
            Width = 40, Height = 40, MinWidth = 0, CornerRadius = new CornerRadius(20), Background = NativeChrome.PrimaryContainer, Visibility = Visibility.Collapsed };
        header.Children.Add(backToPage); Grid.SetColumn(title, 1); header.Children.Add(title);
        var mobileSettings = new Button { Content = NativeChrome.Icon("Settings", 24, NativeChrome.OnSurfaceVariant),
            Width = 40, Height = 40, Padding = new Thickness(0), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
        Grid.SetColumn(mobileSettings, 2); header.Children.Add(mobileSettings);
        Add(main, header);
        var content = new Grid();
        Add(main, content, new GridLength(1, GridUnitType.Star));
        var home = new StackPanel { Spacing = 14 };
        var hero = new StackPanel { Spacing = 10 };
        homeTitle = new TextBlock { Text = "Your Mix", FontSize = 49, FontWeight = FontWeights.Bold,
            TextWrapping = TextWrapping.Wrap };
        hero.Children.Add(homeTitle);
        hero.Children.Add(new TextBlock { Text = "Browse your Telegram library or open your saved media.",
            TextWrapping = TextWrapping.Wrap, Foreground = Ink(0xca, 0xc3, 0xd1) });
        var connect = new Button { Content = "Browse Telegram", CornerRadius = new CornerRadius(16), Padding = new Thickness(16,10,16,10) };
        var openTelegram = new Action(() => navigateBrowse?.Invoke());
        connect.Click += (_, _) => openTelegram();
        hero.Children.Add(connect);
        home.Children.Add(Card(hero, 30));
        var shortcuts = new Grid { ColumnSpacing = 12 };
        shortcuts.ColumnDefinitions.Add(new ColumnDefinition());
        shortcuts.ColumnDefinitions.Add(new ColumnDefinition());
        var device = NavButton("♫", "On Device");
        var downloads = NavButton("↓", "Downloads");
        Grid.SetColumn(downloads, 1);
        shortcuts.Children.Add(device); shortcuts.Children.Add(downloads);
        home.Children.Add(shortcuts);
        mixTracks = new StackPanel { Spacing = 6 };
        home.Children.Add(Card(mixTracks, 24));
        home.Children.Add(new TextBlock { Text = "In your library", FontSize = 20, FontWeight = FontWeights.SemiBold });
        homeTracks = new StackPanel { Spacing = 6 };
        home.Children.Add(homeTracks);
        var homePage = new ScrollViewer { Content = home };
        content.Children.Add(homePage);
        var browsePanel = new Grid();
        var browseHint = Card(new TextBlock { Text = "Open Telegram channels", TextWrapping = TextWrapping.Wrap }, 24);
        browsePanel.Children.Add(browseHint);
        content.Children.Add(browsePanel);
        void EnsureTelegram()
        {
            if (session == null) return;
            if (telegram == null)
            {
                telegram = new TelegramWindow(this, session, root, (path, media) => Run(async () => { await PlayTelegram(path, media); navigatePlayer?.Invoke(); }),
                    () => StopTelegram(false), ApplyTelegramSnapshot);
                browsePanel.Children.Clear();
                browsePanel.Children.Add(telegram.Content);
                if (telegramSnapshot is { } snapshot) telegram.Apply(snapshot);
            }
            telegram.SetVideoMode(source.SelectedIndex % 2 == 1);
        }
        var libraryPane = new Grid { RowSpacing = 10 };
        Add(libraryPane, new ScrollViewer { HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollMode = ScrollMode.Enabled, VerticalScrollMode = ScrollMode.Disabled, Content = controls });
        Add(libraryPane, folder);
        rows.ItemTemplate = (DataTemplate)XamlReader.Load("""
            <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                          xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
              <Border CornerRadius="16" Padding="12" Margin="0,3" Background="#25222C">
                <Grid ColumnSpacing="12">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="48"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <Border Width="48" Height="48" CornerRadius="12" Background="#4C397B">
                    <TextBlock Text="♫" FontSize="24" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                  </Border>
                  <StackPanel Grid.Column="1" VerticalAlignment="Center" Spacing="3">
                    <TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="{Binding Artist}" Foreground="#CAC3D1" TextTrimming="CharacterEllipsis" FontSize="12"/>
                  </StackPanel>
                  <TextBlock Grid.Column="2" Text="▶" Foreground="#C7B5FF" VerticalAlignment="Center"/>
                </Grid>
              </Border>
            </DataTemplate>
            """);
        Add(libraryPane, rows, new GridLength(1, GridUnitType.Star));
        Add(libraryPane, pages);
        content.Children.Add(libraryPane);
        var settingsHost = new StackPanel { Spacing = 5, HorizontalAlignment = HorizontalAlignment.Left, MaxWidth = 1000 };
        var settingsSearch = new TextBox { PlaceholderText = "Search settings", MinHeight = 48, CornerRadius = new CornerRadius(24),
            Background = NativeChrome.High, BorderThickness = new Thickness(0) };
        var settingsList = new StackPanel { Spacing = 5 };
        var settingsPage = new ScrollViewer { Content = settingsHost };
        content.Children.Add(settingsPage);
        string? settingsSection = null;
        string settingsOrigin = "Home";
        var sections = new (string Title, string Description, string Keywords, string Group, string Icon)[] {
            ("Music playback", "Crossfade and repeat", "automix audio queue song", "Playback & library", "Music playback"),
            ("Video player", "Autoplay, gestures and controls", "picture in picture pip preload next episode seek speed subtitles volume brightness snapshot gpu renderer refresh rate double tap touch shortcuts sensitivity zones swipe zoom space hold hide boost keyboard bindings command mpv decoder diagnostics", "Playback & library", "Video player"),
            ("Library", "Scrolling, sort orders and title metadata", "horizontal vertical scroll alphabetical newest episodes most played sorting tmdb movie tv api token", "Playback & library", "Library order"),
            ("Lyrics & translation", "Sources, languages and DeepL", "lyrics management fallback translator usage google mymemory lrclib api key", "Playback & library", "Lyrics & translation"),
            ("Appearance & startup", "Navigation, animations and startup view", "theme interface corners radius reduced motion access accessibility switch music video", "App & accounts", "Appearance & startup"),
            ("Accounts & sync", "Telegram, cloud sync and sign-in", "privacy security logout worker cloudflare turso password device protection deploy proxy mtproto", "App & accounts", "Accounts & sync"),
            ("Listen Together", "Telegram bot and track delivery", "rooms music invite bot token", "App & accounts", "Listen Together"),
            ("Storage & backup", "Caches, backups and activity", "data space cache management clear delete export restore stats watch history listening watching", "Storage & support", "Storage & backup"),
            ("About & updates", "App version, releases and licenses", "download install version changelog what’s new setup wizard automatic", "Storage & support", "About & updates"),
        };
        void SettingsHeading(StackPanel panel, string label)
        {
            panel.Children.Add(new TextBlock { Text = label, Foreground = NativeChrome.Primary, FontSize = 14,
                FontWeight = FontWeights.Bold, Margin = new Thickness(4,10,4,7) });
        }
        void SettingsAction(StackPanel panel, string icon, string label, Func<Task> handler, string? description = null)
        {
            var button = NativeChrome.PreferenceTile(icon,label,description);
            button.Click += async (_,_) => await handler();
            panel.Children.Add(button);
        }
        void PreferenceToggle(StackPanel panel, string label, bool enabled, Func<bool,Task> change)
        {
            var row=new Grid{ColumnSpacing=12,MinHeight=52};
            row.ColumnDefinitions.Add(new ColumnDefinition());
            row.ColumnDefinitions.Add(new ColumnDefinition{Width=GridLength.Auto});
            row.Children.Add(new TextBlock{Text=label,FontSize=14,TextWrapping=TextWrapping.Wrap,
                VerticalAlignment=VerticalAlignment.Center,Foreground=NativeChrome.OnSurface});
            var thumb=new Border{CornerRadius=new CornerRadius(12),VerticalAlignment=VerticalAlignment.Center};
            var track=new Border{Width=52,Height=32,CornerRadius=new CornerRadius(16),BorderThickness=new Thickness(2),Child=thumb};
            Grid.SetColumn(track,1);row.Children.Add(track);
            var toggle=new ToggleButton{Content=row,IsChecked=enabled,Background=NativeChrome.Low,
                CornerRadius=new CornerRadius(16),BorderThickness=new Thickness(1),Padding=new Thickness(12,1,12,1),
                HorizontalAlignment=HorizontalAlignment.Stretch,HorizontalContentAlignment=HorizontalAlignment.Stretch};
            AutomationProperties.SetName(toggle,label);
            void Refresh(){
                bool on=toggle.IsChecked==true;
                toggle.BorderBrush=on?NativeChrome.Primary:NativeChrome.Outline;
                track.Background=on?NativeChrome.Primary:NativeChrome.High;track.BorderBrush=on?NativeChrome.Primary:NativeChrome.Outline;
                thumb.Width=thumb.Height=on?24:16;thumb.CornerRadius=new CornerRadius(on?12:8);
                thumb.HorizontalAlignment=on?HorizontalAlignment.Right:HorizontalAlignment.Left;
                thumb.Margin=new Thickness(on?2:6);thumb.Background=on?NativeChrome.OnPrimary:NativeChrome.OnSurfaceVariant;
                thumb.Child=on?new TextBlock{Text="✓",FontSize=13,Foreground=NativeChrome.Primary,HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center}:null;
            }
            Refresh();
            toggle.Checked+=async (_,_)=>{Refresh();await change(true);};
            toggle.Unchecked+=async (_,_)=>{Refresh();await change(false);};
            panel.Children.Add(toggle);
        }
        void PreferenceChoice(StackPanel panel, string label, string[] labels, int selected, Func<int,Task> change)
        {
            var row = new Grid { ColumnSpacing = 12, RowSpacing=6, MinHeight = 48 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(5,GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(6,GridUnitType.Star) });
            row.RowDefinitions.Add(new RowDefinition{Height=GridLength.Auto});row.RowDefinitions.Add(new RowDefinition{Height=GridLength.Auto});
            var title=new TextBlock { Text = label, FontSize = 14, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center, Foreground = NativeChrome.OnSurface };
            row.Children.Add(title);
            int current=Math.Clamp(selected,0,labels.Length-1);
            var display=new Grid{ColumnSpacing=8};
            display.ColumnDefinitions.Add(new ColumnDefinition());display.ColumnDefinitions.Add(new ColumnDefinition{Width=GridLength.Auto});
            var value=new TextBlock{Text=labels[current],FontSize=13,FontWeight=FontWeights.Medium,TextWrapping=TextWrapping.Wrap,VerticalAlignment=VerticalAlignment.Center};
            display.Children.Add(value);var arrow=NativeChrome.Icon("Down",18,NativeChrome.Primary);Grid.SetColumn(arrow,1);display.Children.Add(arrow);
            var choice=new Button{Content=display,HorizontalAlignment=HorizontalAlignment.Stretch,HorizontalContentAlignment=HorizontalAlignment.Stretch,
                MinHeight=48,CornerRadius=new CornerRadius(14),Background=NativeChrome.High,BorderThickness=new Thickness(0),Padding=new Thickness(12,8,12,8)};
            AutomationProperties.SetName(choice,label);
            var choices=new StackPanel{Spacing=3};
            var flyout=new Flyout{Content=new ScrollViewer{Content=choices,MaxHeight=360,MinWidth=160,MaxWidth=280},Placement=FlyoutPlacementMode.Bottom};
            var presenterStyle=new Style(typeof(FlyoutPresenter));
            presenterStyle.Setters.Add(new Setter(Control.BackgroundProperty,NativeChrome.High));
            presenterStyle.Setters.Add(new Setter(Control.CornerRadiusProperty,new CornerRadius(20)));
            presenterStyle.Setters.Add(new Setter(Control.PaddingProperty,new Thickness(7)));
            flyout.FlyoutPresenterStyle=presenterStyle;
            flyout.Opening+=(_,_)=>{
                choices.Children.Clear();
                for(int i=0;i<labels.Length;i++){
                    int index=i;bool active=index==current;
                    var option=new Button{Content=(active?"✓  ":"")+labels[index],MinHeight=44,CornerRadius=new CornerRadius(13),
                        HorizontalAlignment=HorizontalAlignment.Stretch,HorizontalContentAlignment=HorizontalAlignment.Left,
                        Background=active?NativeChrome.PrimaryContainer:new SolidColorBrush(Microsoft.UI.Colors.Transparent),BorderThickness=new Thickness(0)};
                    option.Click+=async (_,_)=>{current=index;value.Text=labels[index];flyout.Hide();await change(index);};
                    choices.Children.Add(option);
                }
            };
            choice.Flyout=flyout;
            Grid.SetColumn(choice,1); row.Children.Add(choice);
            row.SizeChanged+=(_,e)=>{
                bool stacked=e.NewSize.Width<310;
                Grid.SetColumn(choice,stacked?0:1);Grid.SetRow(choice,stacked?1:0);
                Grid.SetColumnSpan(choice,stacked?2:1);Grid.SetColumnSpan(title,stacked?2:1);
            };
            panel.Children.Add(new Border { Child=row, CornerRadius=new CornerRadius(16), Background=NativeChrome.Low,
                BorderBrush=NativeChrome.Outline, BorderThickness=new Thickness(1), Padding=new Thickness(12,8,12,8) });
        }
        async Task SetBehavior(string key, object value)
        {
            await Run(async () => {
                if (session is not { } active) return;
                var request = new Dictionary<string,object> { ["op"] = "set_video_behavior", [key] = value };
                ApplyRepeat(await Task.Run(() => Write(active,request)));
            });
        }
        async Task SaveChrome(string key, object value)
        {
            await Run(async () => {
                if (session is not { } active) return;
                var prefs = await Task.Run(() => active.Query(new { op = "preferences" }).EnumerateObject()
                    .ToDictionary(item => item.Name,item => (object)item.Value.Clone()));
                prefs[key] = value;
                await Task.Run(() => Write(active,new { op = "set_preferences", preferences = prefs }));
                ApplyRepeat(await Task.Run(() => active.Query(new { op = "preferences" })));
            });
        }
        async Task SaveLyricPreference(string key,string value)
        {
            await Run(async () => {
                if (session is not { } active) return;
                var prefs=await Task.Run(() => active.Query(new { op="preferences" }).EnumerateObject()
                    .ToDictionary(item=>item.Name,item=>(object?)item.Value.Clone()));
                if(key is "lyrics_first" or "translation_first") {
                    string fallbackKey=key=="lyrics_first"?"lyrics_fallback":"translation_fallback";
                    if(prefs.TryGetValue(fallbackKey,out var previous) && previous is JsonElement element && element.ValueKind==JsonValueKind.String && element.GetString()==value)
                        prefs[fallbackKey]=prefs[key];
                }
                prefs[key]=value=="none"?null:value;
                await Task.Run(() => Write(active,new {op="set_preferences",preferences=prefs}));
            });
        }
        void RenderSettings()
        {
            settingsList.Children.Clear();
            if (settingsSection != null) return;
            bool found = false;
            var terms = settingsSearch.Text.Split((char[]?)null,StringSplitOptions.RemoveEmptyEntries);
            foreach (var group in sections.GroupBy(s => s.Group))
            {
                var matches = group.Where(item => terms.All(term => (item.Title+" "+item.Description+" "+item.Keywords).Contains(term,StringComparison.OrdinalIgnoreCase))).ToArray();
                if (matches.Length == 0) continue;
                found = true;
                SettingsHeading(settingsList,group.Key);
                var grid = new Grid { ColumnSpacing=8, RowSpacing=5 };
                int columns = settingsPage.ActualWidth >= 720 ? 2 : 1;
                for (int col=0;col<columns;col++) grid.ColumnDefinitions.Add(new ColumnDefinition());
                for (int i=0;i<matches.Length;i++) {
                    if (i%columns==0) grid.RowDefinitions.Add(new RowDefinition { Height=GridLength.Auto });
                    var item = matches[i];
                    var tile = NativeChrome.PreferenceTile(item.Icon,item.Title,item.Description);
                    tile.Click += (_,_) => OpenSection(item.Title);
                    Grid.SetRow(tile,i/columns); Grid.SetColumn(tile,i%columns); grid.Children.Add(tile);
                }
                settingsList.Children.Add(grid);
            }
            if (!found) {
                SettingsHeading(settingsList,"No matching settings");
                settingsList.Children.Add(new TextBlock { Text="Try a term like autoplay, lyrics or backups.", Foreground=NativeChrome.OnSurfaceVariant });
            }
        }
        void OpenSection(string? section)
        {
            settingsSection = section;
            settingsHost.Children.Clear();
            settingsHost.MaxWidth = section == null ? 1000 : 760;
            // The content host is left aligned; its width follows the Flutter directory measure.
            settingsHost.Width = Math.Min(settingsHost.MaxWidth,Math.Max(0,settingsPage.ActualWidth));
            title.Text = section ?? "Settings";
            if (section == null) {
                settingsHost.Children.Add(settingsSearch); settingsHost.Children.Add(settingsList);
                RenderSettings(); return;
            }
            var panel = new StackPanel { Spacing=5 };
            settingsHost.Children.Add(panel);
            switch(section) {
                case "Music playback":
                    SettingsHeading(panel,"Queue behavior");
                    PreferenceToggle(panel,"AutoMix crossfade",autoMixEnabled, async enabled => await Run(async () => {
                        if (session is not { } active) return;
                        autoMixEnabled=(await Task.Run(() => Write(active,new { op="set_auto_mix", enabled }))).GetProperty("auto_mix").GetBoolean();
                        if (!autoMixEnabled) pendingMix=null;
                    }));
                    PreferenceChoice(panel,"Music repeat",new[]{"Off","Repeat queue","Repeat one track"},Array.IndexOf(RepeatModes,repeatMode),
                        index => { repeat.SelectedIndex=index; return Task.CompletedTask; });
                    SettingsHeading(panel,"Audio processing");
                    SettingsAction(panel,"Music playback","Audio processing",() => Run(ShowAudioProfile));
                    break;
                case "Video player":
                    SettingsHeading(panel,"Playback");
                    PreferenceToggle(panel,"Play opened videos automatically",videoAutoplay,value => SetBehavior("autoplay",value));
                    PreferenceToggle(panel,"Advance after a video ends",videoAutoAdvance,value => SetBehavior("auto_advance",value));
                    PreferenceToggle(panel,"Preserve pitch when changing speed",videoPitchCorrection,value => SetBehavior("pitch_correction",value));
                    PreferenceToggle(panel,"Automatically skip saved video segments",videoAutoSkip,value => SetBehavior("auto_skip",value));
                    PreferenceChoice(panel,"Video seek step",new[]{"5 s","10 s","15 s","30 s"},Array.IndexOf(new[]{5,10,15,30},videoSeekSeconds),
                        index => SetBehavior("seek_seconds",new[]{5,10,15,30}[index]));
                    SettingsAction(panel,"Video player","Player layout and presentation",() => Run(EditVideoBehavior));
                    SettingsHeading(panel,"Gestures & seeking");
                    SettingsAction(panel,"Settings","Gesture shortcuts & sensitivity",()=>Run(EditVideoGestures));
                    SettingsHeading(panel,"Advanced configuration");
                    SettingsAction(panel,"Settings","Playback configuration",()=>Run(()=>EditVideoConfiguration(false)),"mpv.conf · Applies when the player reopens");
                    SettingsAction(panel,"Settings","Keyboard bindings",()=>Run(()=>EditVideoConfiguration(true)),"input.conf · Applies when the player reopens");
                    SettingsHeading(panel,"Custom playback controls");
                    var slots=new[]{"customOne","customTwo","customThree"};
                    for(int i=0;i<slots.Length;i++){var slot=slots[i];SettingsAction(panel,"Settings",$"Custom button {i+1}",()=>Run(()=>EditVideoCommand(slot)));}
                    break;
                case "Library":
                    SettingsHeading(panel,"Sorting");
                    var orders = new[]{"title","artist","newest","oldest","duration","mostPlayed"};
                    var names = new[]{"Title","Artist","Newest","Oldest","Duration","Most played"};
                    foreach (bool video in new[]{false,true}) {
                        var sortKey=video ? "video_library_sort" : "library_sort";
                        var sort = session?.Query(new { op="preferences" }).GetProperty(sortKey).GetString() ?? "title";
                        PreferenceChoice(panel,video?"Video library order":"Music library order",video?names[..5]:names,Array.IndexOf(orders,sort),
                            index => Run(async () => {
                                if (session is not { } active) return;
                                await Task.Run(() => Write(active,new { op="set_library_order",video,sort=orders[index] }));
                                if ((source.SelectedIndex%2==1)==video) await Browse(0,refreshIndex:false);
                            }));
                    }
                    SettingsHeading(panel,"Movie and TV metadata");
                    SettingsAction(panel,"Video","Media details",() => Run(EditMediaDetails));
                    SettingsAction(panel,"Library","Set artwork for current media",() => Run(() => ChangeArtwork(false)));
                    SettingsAction(panel,"Library","Remove custom artwork",() => Run(() => ChangeArtwork(true)));
                    break;
                case "Appearance & startup":
                    SettingsHeading(panel,"Startup & interface");
                    bool startupVideo=session?.Query(new { op="preferences" }).GetProperty("default_interface").GetString()=="video";
                    PreferenceChoice(panel,"Default interface",new[]{"Music","Video"},startupVideo?1:0,index => SetBehavior("start_in_video",index==1));
                    SettingsAction(panel,"Video",source.SelectedIndex%2==1?"Switch to Music now":"Switch to Video now",() => { SwitchMode(); return Task.CompletedTask; });
                    SettingsHeading(panel,"Navigation");
                    PreferenceChoice(panel,"Navigation style",new[]{"Classic","Expressive","Full width"},navigationStyle=="classic"?0:navigationStyle=="expressive"?1:2,
                        async index => { await SaveChrome("navigation_style",new[]{"classic","expressive","fullWidth"}[index]); OpenSection(section); });
                    if(navigationStyle!="fullWidth") {
                        var radius = new Slider { Header="Navigation corner radius", Minimum=0,Maximum=40,StepFrequency=5,Value=navigationRadius };
                        radius.AddHandler(UIElement.PointerReleasedEvent,new PointerEventHandler(async (_,_) => await SaveChrome("navigation_radius",radius.Value)),true);
                        panel.Children.Add(radius);
                    }
                    SettingsHeading(panel,"Accessibility");
                    PreferenceToggle(panel,"Reduce animations",reducedMotion,value => SaveChrome("reduced_motion",value));
                    break;
                case "Lyrics & translation":
                    SettingsHeading(panel,"Lyrics management");
                    var lyricPrefs=session?.Query(new {op="preferences"});
                    string selected(string key,string fallback) => lyricPrefs is { } prefs && prefs.TryGetProperty(key,out var found) && found.ValueKind==JsonValueKind.String ? found.GetString()??fallback : fallback;
                    var lyricKeys=new[]{"lrclib","lyricsOvh","japaneseCatalogs"};
                    var lyricNames=new[]{"LRCLIB","lyrics.ovh","Japanese catalogues"};
                    var translateKeys=new[]{"google","myMemory"};
                    var translateNames=new[]{"Google Translate","MyMemory"};
                    void LyricChoice(string label,string key,string[] keys,string[] labels,string fallback) {
                        PreferenceChoice(panel,label,labels,Array.IndexOf(keys,selected(key,fallback)),async i => { await SaveLyricPreference(key,keys[i]); OpenSection(section); });
                    }
                    LyricChoice("Preferred lyrics source","lyrics_first",lyricKeys,lyricNames,"lrclib");
                    LyricChoice("Fallback lyrics source","lyrics_fallback",new[]{"none"}.Concat(lyricKeys).ToArray(),new[]{"None"}.Concat(lyricNames).ToArray(),"none");
                    SettingsHeading(panel,"Translation");
                    var direction=selected("translation_direction","japaneseEnglish");
                    SettingsAction(panel,"Lyrics & translation","Direction",async () => {
                        var choice=await NativeTranslationDirection.Pick(((FrameworkElement)Content).XamlRoot,direction);
                        if(choice!=null) { await SaveLyricPreference("translation_direction",choice);OpenSection(section); }
                    },NativeTranslationDirection.Label(direction));
                    LyricChoice("Preferred translation provider","translation_first",translateKeys,translateNames,"google");
                    LyricChoice("Fallback translation provider","translation_fallback",new[]{"none"}.Concat(translateKeys).ToArray(),new[]{"None"}.Concat(translateNames).ToArray(),"none");
                    SettingsAction(panel,"Lyrics & translation","Find and save lyrics",() => Run(FindLyrics));
                    SettingsAction(panel,"Lyrics & translation","Import lyrics",() => Run(() => ChangeLyrics(true)));
                    SettingsAction(panel,"Lyrics & translation","Remove saved lyrics",() => Run(() => ChangeLyrics(false)));
                    SettingsAction(panel,"Lyrics & translation","Sync provider credential",() => Run(PublishProviderCredential));
                    break;
                case "Accounts & sync":
                    SettingsHeading(panel,"Telegram account");
                    SettingsAction(panel,"Accounts & sync","Manage Telegram",() => { Navigate("Browse"); return Task.CompletedTask; });
                    SettingsHeading(panel,"Online Sync");
                    SettingsAction(panel,"Accounts & sync","Online Sync",() => Run(ShowSync));
                    SettingsAction(panel,"Accounts & sync","Sync provider credential",() => Run(PublishProviderCredential));
                    break;
                case "Listen Together":
                    SettingsAction(panel,"Listen Together","Listen Together",() => Run(ShowRoom));
                    break;
                case "Storage & backup":
                    SettingsHeading(panel,"Backups");
                    SettingsAction(panel,"Storage & backup","Export encrypted account",() => Run(() => TransferAccount(true)));
                    SettingsAction(panel,"Storage & backup","Restore encrypted account",() => Run(() => TransferAccount(false)));
                    SettingsAction(panel,"Storage & backup","Recover installed Flutter account",() => Run(HandoverInstalledAccount));
                    SettingsAction(panel,"Storage & backup","Import Flutter backup or settings",() => Run(() => RestorePreferences(migrate:true)));
                    SettingsAction(panel,"Storage & backup","Undo account media import",() => Run(UndoAccountArtifacts));
                    SettingsAction(panel,"Storage & backup","Export preferences",() => Run(() => ExportBackup(false)));
                    SettingsAction(panel,"Storage & backup","Restore preferences",() => Run(() => RestorePreferences()));
                    SettingsAction(panel,"Storage & backup","Undo last preference restore",() => Run(UndoPreferenceRestore));
                    SettingsAction(panel,"Storage & backup","Export Telegram video history",() => Run(() => ExportBackup(true)));
                    SettingsAction(panel,"Storage & backup","Import Telegram video history",() => Run(() => ChangeVideoHistory(true)));
                    SettingsAction(panel,"Storage & backup","Undo last video history import",() => Run(() => ChangeVideoHistory(false)));
                    SettingsAction(panel,"Storage & backup","Export playlists and favorites",() => Run(() => ChangeMusicCollections("export")));
                    SettingsAction(panel,"Storage & backup","Merge playlists and favorites",() => Run(() => ChangeMusicCollections("import")));
                    SettingsAction(panel,"Storage & backup","Undo last playlists and favorites import",() => Run(() => ChangeMusicCollections("undo")));
                    SettingsHeading(panel,"Activity");
                    SettingsAction(panel,"Music playback","Playback activity",ShowActivity,"Listening time and video plays");
                    break;
                case "About & updates":
                    SettingsHeading(panel,"Updates");
                    SettingsAction(panel,"About & updates","Check for updates",() => Run(CheckUpdates));
                    break;
            }
            settingsPage.ChangeView(null,0,null,true);
        }
        settingsSearch.TextChanged += (_,_) => RenderSettings();
        settingsPage.SizeChanged += (_,_) => {
            settingsHost.Width=Math.Min(settingsHost.MaxWidth,Math.Max(0,settingsPage.ActualWidth));
            if(settingsSection==null) RenderSettings();
        };
        var playbackPanel = new StackPanel { Spacing = 18 };
        var playerHeader = new Grid { ColumnSpacing = 24, RowSpacing = 18 };
        playerHeader.ColumnDefinitions.Add(new ColumnDefinition());
        playerHeader.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        playerHeader.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        playerArtwork = new Image { Stretch = Stretch.UniformToFill };
        playerArtwork.SetBinding(Image.SourceProperty, new Binding { Source = coverArtwork, Path = new PropertyPath("Source") });
        musicArtworkFrame = Card(playerArtwork, 30);
        var artworkShift=new TranslateTransform();
        musicArtworkFrame.RenderTransform=artworkShift;
        musicArtworkFrame.ManipulationMode=ManipulationModes.TranslateX;
        double artworkDistance=0;
        DateTime wheelLast=DateTime.MinValue;double wheelDistance=0;bool wheelHandled=false;
        Microsoft.UI.Xaml.Media.Animation.Storyboard? artworkReturn=null;
        void ResetArtwork()
        {
            artworkReturn?.Stop();
            if(reducedMotion) {artworkShift.X=0;return;}
            var easing=new Microsoft.UI.Xaml.Media.Animation.CubicEase { EasingMode=Microsoft.UI.Xaml.Media.Animation.EasingMode.EaseOut };
            var animation=new Microsoft.UI.Xaml.Media.Animation.DoubleAnimation { From=artworkShift.X,To=0,
                Duration=new Duration(TimeSpan.FromMilliseconds(220)),EasingFunction=easing,EnableDependentAnimation=true };
            Microsoft.UI.Xaml.Media.Animation.Storyboard.SetTarget(animation,artworkShift);
            Microsoft.UI.Xaml.Media.Animation.Storyboard.SetTargetProperty(animation,"X");
            var storyboard=new Microsoft.UI.Xaml.Media.Animation.Storyboard();
            storyboard.Children.Add(animation);storyboard.Completed+=(_,_)=>{artworkShift.X=0;storyboard.Stop();};
            artworkReturn=storyboard;storyboard.Begin();
        }
        musicArtworkFrame.ManipulationStarted+=(_,_)=>{artworkReturn?.Stop();artworkShift.X=0;artworkDistance=0;};
        musicArtworkFrame.ManipulationDelta+=(_,e)=>{
            if(activityMedia is not { Video:false } || busy)return;
            var width=Math.Max(1,musicArtworkFrame.ActualWidth);
            artworkDistance=Math.Clamp(artworkDistance+e.Delta.Translation.X,-width*.35,width*.35);
            if(!reducedMotion)artworkShift.X=artworkDistance;
            e.Handled=true;
        };
        musicArtworkFrame.ManipulationCompleted+=async (_,e)=>{
            var width=Math.Max(1,musicArtworkFrame.ActualWidth);
            var velocity=e.Velocities.Linear.X*1000;
            bool commit=Math.Abs(artworkDistance)>=Math.Min(80,width*.18) || Math.Abs(artworkDistance)>=12 && Math.Abs(velocity)>=600;
            int direction=(Math.Abs(velocity)>=600?velocity:artworkDistance)<0?1:-1;
            ResetArtwork();artworkDistance=0;
            if(commit && !busy && activityMedia is { Video:false })await Run(()=>Advance(direction));
        };
        musicArtworkFrame.PointerWheelChanged+=async (_,e)=>{
            if(activityMedia is not { Video:false } || busy)return;
            double delta=-e.GetCurrentPoint(musicArtworkFrame).Properties.MouseWheelDelta;
            var now=DateTime.UtcNow;
            if((now-wheelLast).TotalMilliseconds>220 || Math.Sign(wheelDistance)!=Math.Sign(delta)){wheelDistance=0;wheelHandled=false;}
            wheelLast=now;e.Handled=true;
            if(wheelHandled)return;
            wheelDistance+=delta;
            if(Math.Abs(wheelDistance)>=48){wheelHandled=true;await Run(()=>Advance(wheelDistance>0?1:-1));}
        };
        musicArtworkFrame.Width = musicArtworkFrame.Height = 300;
        musicArtworkFrame.HorizontalAlignment = HorizontalAlignment.Center;
        playerHeader.Children.Add(musicArtworkFrame);
        var playerDetails = new StackPanel { Spacing = 15, VerticalAlignment = VerticalAlignment.Center };
        var playerTitle = new TextBlock { FontSize = 30, FontWeight = FontWeights.Bold,
            TextWrapping = TextWrapping.Wrap };
        playerTitle.SetBinding(TextBlock.TextProperty, new Binding { Source = nowPlaying, Path = new PropertyPath("Text") });
        playerDetails.Children.Add(playerTitle);
        musicArtist = new TextBlock { FontSize = 17, TextWrapping = TextWrapping.Wrap, Opacity = .75 };
        playerDetails.Children.Add(musicArtist);
        musicTransport = new StackPanel { Spacing = 12 };
        musicWave = new NativeWaveSeek(NativeChrome.Primary, NativeChrome.PlayerTrack) { Height = 44 };
        musicPosition = musicWave.Input;
        musicPosition.StepFrequency = musicPosition.SmallChange = 1000; musicPosition.LargeChange = 10000;
        AutomationProperties.SetName(musicPosition, "Playback position");
        musicPosition.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => scrubbingMusic = true), true);
        musicPosition.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) =>
        {
            if (scrubbingMusic) SeekPlaybackTo((long)musicPosition.Value);
            scrubbingMusic = false;
        }), true);
        musicPosition.AddHandler(UIElement.PointerCaptureLostEvent, new PointerEventHandler((_, _) =>
        {
            if (scrubbingMusic) SeekPlaybackTo((long)musicPosition.Value);
            scrubbingMusic = false;
        }), true);
        musicPosition.ValueChanged += (_, _) =>
        {
            if (!updatingMusicPosition && !scrubbingMusic) SeekPlaybackTo((long)musicPosition.Value);
        };
        musicTransport.Children.Add(musicWave);
        var times = new Grid();
        musicElapsed = new TextBlock { Text = "0:00", Opacity = .75 };
        musicDuration = new TextBlock { Text = "0:00", Opacity = .75, HorizontalAlignment = HorizontalAlignment.Right };
        times.Children.Add(musicElapsed); times.Children.Add(musicDuration);
        musicTransport.Children.Add(times);
        var musicButtons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 18, HorizontalAlignment = HorizontalAlignment.Center };
        Button MediaButton(Symbol symbol, string label, double size)
        {
            var button = new Button { Content = NativeChrome.Icon(symbol == Symbol.Previous ? "Previous" : symbol == Symbol.Next ? "Next" : "Play", 30, symbol == Symbol.Play ? NativeChrome.OnPrimary : NativeChrome.Primary), Width = size, Height = size,
                Background = symbol == Symbol.Play ? NativeChrome.Primary : new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0), MinWidth=0, MinHeight=0,
                CornerRadius = new CornerRadius(size / 2), Padding = new Thickness(0) };
            AutomationProperties.SetName(button, label);
            return button;
        }
        musicPrevious = MediaButton(Symbol.Previous, "Previous track", 48);
        musicPrevious.Click += async (_, _) => await Run(() => Advance(-1));
        musicPlay = MediaButton(Symbol.Play, "Play or pause", 64);
        musicPlay.Click += (_, _) =>
        {
            if (mpvPlaying && mpvStatus is { Ready: true } status) MpvAction(new { action = "pause", paused = !status.Paused });
            else if (player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing) player.Pause();
            else if (activityMedia != null) player.Play();
            RefreshMusicTransport();
        };
        musicNext = MediaButton(Symbol.Next, "Next track", 48);
        musicNext.Click += async (_, _) => await Run(() => Advance(1));
        musicButtons.Children.Add(musicPrevious); musicButtons.Children.Add(musicPlay); musicButtons.Children.Add(musicNext);
        musicTransport.Children.Add(musicButtons);
        playerDetails.Children.Add(musicTransport);
        Grid.SetRow(playerDetails, 1);
        playerHeader.Children.Add(playerDetails);
        arrangePlayerHeader = () =>
        {
            bool wide = playerHeader.ActualWidth >= 680 && activityMedia?.Video != true;
            if (!wide && playerHeader.ColumnDefinitions.Count > 1) playerHeader.ColumnDefinitions.RemoveAt(1);
            if (wide && playerHeader.ColumnDefinitions.Count == 1) playerHeader.ColumnDefinitions.Add(new ColumnDefinition());
            Grid.SetColumn(playerDetails, wide ? 1 : 0);
            Grid.SetRow(playerDetails, wide || activityMedia?.Video == true ? 0 : 1);
            double size = Math.Clamp(wide ? playerHeader.ActualWidth / 2 - 36 : playerHeader.ActualWidth - 24, 180, 350);
            if (Math.Abs(musicArtworkFrame.Width - size) > 1) musicArtworkFrame.Width = musicArtworkFrame.Height = size;
        };
        playerHeader.SizeChanged += (_, _) => arrangePlayerHeader?.Invoke();
        playbackPanel.Children.Add(playerHeader);
        var nextCardGrid = new Grid { ColumnSpacing=14 };
        nextCardGrid.ColumnDefinitions.Add(new ColumnDefinition { Width=new GridLength(48) });
        nextCardGrid.ColumnDefinitions.Add(new ColumnDefinition());
        nextCardGrid.ColumnDefinitions.Add(new ColumnDefinition { Width=GridLength.Auto });
        nextMusicArtwork = new Image { Width=48,Height=48,Stretch=Stretch.UniformToFill };
        var nextCover = new Grid { Width=48,Height=48,Background=NativeChrome.High };
        var nextGlyph=NativeChrome.Icon("Library",24,NativeChrome.Primary);
        nextCover.Children.Add(nextGlyph); nextCover.Children.Add(nextMusicArtwork);
        nextCardGrid.Children.Add(new Border { Child=nextCover,CornerRadius=new CornerRadius(12),VerticalAlignment=VerticalAlignment.Center });
        var previewText=new StackPanel { VerticalAlignment=VerticalAlignment.Center,Spacing=4 };
        nextMusicCaption=new TextBlock { FontSize=10,CharacterSpacing=100,FontWeight=FontWeights.SemiBold,Foreground=NativeChrome.Primary };
        nextMusicTitle=new TextBlock { FontSize=14,FontWeight=FontWeights.Bold,TextTrimming=TextTrimming.CharacterEllipsis,Foreground=NativeChrome.OnSurface };
        nextMusicArtist=new TextBlock { FontSize=11,TextTrimming=TextTrimming.CharacterEllipsis,Foreground=NativeChrome.OnSurfaceVariant };
        previewText.Children.Add(nextMusicCaption);previewText.Children.Add(nextMusicTitle);previewText.Children.Add(nextMusicArtist);
        Grid.SetColumn(previewText,1);nextCardGrid.Children.Add(previewText);
        var nextIcon=NativeChrome.Icon("Next",20,NativeChrome.Primary);Grid.SetColumn(nextIcon,2);nextCardGrid.Children.Add(nextIcon);
        nextMusicCard=new Button { Content=nextCardGrid,Height=92,HorizontalAlignment=HorizontalAlignment.Stretch,
            HorizontalContentAlignment=HorizontalAlignment.Stretch,Padding=new Thickness(16,10,16,10),CornerRadius=new CornerRadius(22),
            Background=NativeChrome.Low,BorderThickness=new Thickness(0),Visibility=Visibility.Collapsed };
        nextMusicCard.Click += async (_,_) => await Run(() => Advance(1));
        playbackPanel.Children.Add(nextMusicCard);

        videoArea = new Grid();
        videoArea.Children.Add(nativeOutput);
        playbackPanel.Children.Add(videoArea);
        playbackPanel.Children.Add(mpvControls);
        playbackPanel.Children.Add(new ScrollViewer { MaxHeight = 160, Content = lyricText });
        playbackPanel.Children.Add(new ScrollViewer { HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollMode = ScrollMode.Enabled, VerticalScrollMode = ScrollMode.Disabled, Content = transport });
        var playbackPage = new ScrollViewer { Content = Card(playbackPanel, 24) };
        content.Children.Add(playbackPage);
        playbackPage.SizeChanged += (_,_) => {
            musicViewportWidth=playbackPage.ActualWidth;musicViewportHeight=playbackPage.ActualHeight;
            UpdateNextMusicCard();
        };
        Add(main, message);
        var dock = new StackPanel { Spacing = 0 };
        var mini = new Grid { ColumnSpacing = 8 };
        mini.ColumnDefinitions.Add(new ColumnDefinition());
        mini.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        mini.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var preview = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        coverArtwork.Width = coverArtwork.Height = 44;
        var art = new Border { Child = coverArtwork, Width = 44, Height = 44, CornerRadius = new CornerRadius(22),
            Background = NativeChrome.Skip };
        coverArtwork.Stretch = Stretch.UniformToFill;
        preview.Children.Add(art);
        var dockInfo = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 1 };
        nowPlaying.FontSize = 14; nowPlaying.FontWeight = FontWeights.Bold; nowPlaying.Foreground = NativeChrome.OnPrimaryContainer;
        dockArtist = new TextBlock { FontSize = 12, Foreground = NativeChrome.OnPrimaryContainer, Opacity = .8, TextTrimming = TextTrimming.CharacterEllipsis };
        dockInfo.Children.Add(nowPlaying); dockInfo.Children.Add(dockArtist);
        var previewLayout = new Grid { ColumnSpacing = 10 };
        previewLayout.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        previewLayout.ColumnDefinitions.Add(new ColumnDefinition());
        preview.Children.Remove(art); previewLayout.Children.Add(art);
        Grid.SetColumn(dockInfo, 1); previewLayout.Children.Add(dockInfo);
        var openPlayer = new Button { HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), BorderThickness = new Thickness(0), Padding = new Thickness(0),
            CornerRadius = new CornerRadius(22), Content = previewLayout };
        mini.Children.Add(openPlayer);
        var dockTimes = new Grid { ColumnSpacing = 4, VerticalAlignment = VerticalAlignment.Center };
        dockTimes.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        dockTimes.ColumnDefinitions.Add(new ColumnDefinition());
        dockTimes.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        dockElapsed = new TextBlock { FontSize = 11, Foreground = NativeChrome.OnPrimaryContainer, VerticalAlignment = VerticalAlignment.Center };
        dockDuration = new TextBlock { FontSize = 11, Foreground = NativeChrome.OnPrimaryContainer, VerticalAlignment = VerticalAlignment.Center };
        dockWave = new NativeWaveSeek(NativeChrome.OnPrimaryContainer, NativeChrome.DockTrack) { Height = 44 };
        dockWave.Input.AddHandler(UIElement.PointerPressedEvent, new PointerEventHandler((_, _) => dockScrubbing = true), true);
        dockWave.Input.AddHandler(UIElement.PointerReleasedEvent, new PointerEventHandler((_, _) => {
            if (dockScrubbing) SeekPlaybackTo((long)dockWave.Input.Value); dockScrubbing = false;
        }), true);
        dockWave.Input.AddHandler(UIElement.PointerCaptureLostEvent, new PointerEventHandler((_, _) => {
            if (dockScrubbing) SeekPlaybackTo((long)dockWave.Input.Value); dockScrubbing = false;
        }), true);
        dockWave.Input.ValueChanged += (_, _) => { if (!updatingDock && !dockScrubbing) SeekPlaybackTo((long)dockWave.Input.Value); };
        dockTimes.Children.Add(dockElapsed); Grid.SetColumn(dockWave, 1); dockTimes.Children.Add(dockWave);
        Grid.SetColumn(dockDuration, 2); dockTimes.Children.Add(dockDuration);
        var dockButtons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center };
        dockPrevious = NativeChrome.Transport("Previous", "Previous track");
        dockPrevious.Click += async (_, _) => await Run(() => Advance(-1));
        dockPlay = NativeChrome.Transport("Play", "Play or pause", true);
        dockPlay.Click += (_, _) =>
        {
            if (mpvPlaying && mpvStatus is { Ready: true } status) MpvAction(new { action = "pause", paused = !status.Paused });
            else if (player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing) player.Pause();
            else if (activityMedia != null) player.Play();
        };
        dockNext = NativeChrome.Transport("Next", "Next track");
        dockNext.Click += async (_, _) => await Run(() => Advance(1));
        dockButtons.Children.Add(dockPrevious); dockButtons.Children.Add(dockPlay); dockButtons.Children.Add(dockNext);
        Grid.SetColumn(dockButtons, 2); mini.Children.Add(dockButtons);
        dock.Children.Add(mini); dock.Children.Add(dockTimes);
        miniDock = new Border { Child = dock, Padding = new Thickness(12,7,12,3), CornerRadius = new CornerRadius(28),
            Background = NativeChrome.PrimaryContainer, BorderBrush = NativeChrome.DockOutline, BorderThickness = new Thickness(1),
            MaxWidth = 820, HorizontalAlignment = HorizontalAlignment.Stretch, Margin = new Thickness(12,6,12,6) };
        Add(main, miniDock);
        var dockShift=new TranslateTransform();
        miniDock.RenderTransform=dockShift;
        var dismissNotice=new Grid{ColumnSpacing=12,Visibility=Visibility.Collapsed};
        dismissNotice.ColumnDefinitions.Add(new ColumnDefinition());
        dismissNotice.ColumnDefinitions.Add(new ColumnDefinition{Width=GridLength.Auto});
        dismissNotice.Children.Add(new TextBlock{Text="Queue dismissed",VerticalAlignment=VerticalAlignment.Center,FontSize=14});
        var undoDismiss=new Button{Content="Undo",Foreground=NativeChrome.Primary,Background=new SolidColorBrush(Microsoft.UI.Colors.Transparent),BorderThickness=new Thickness(0)};
        Grid.SetColumn(undoDismiss,1);dismissNotice.Children.Add(undoDismiss);
        var dismissNoticeCard=new Border{Child=dismissNotice,Background=NativeChrome.High,CornerRadius=new CornerRadius(16),
            Padding=new Thickness(12,4,12,4),Visibility=Visibility.Collapsed};
        Add(main,dismissNoticeCard);
        (PlaybackQueue? Queue,string? Stream,ActivityMedia Media,long Position,bool Paused,long Serial,long Epoch,DateTime Expiry)? dismissedQueue=null;
        var dismissTimer=new DispatcherTimer{Interval=TimeSpan.FromSeconds(6)};
        dismissTimer.Tick+=(_,_)=>{
            dismissTimer.Stop();var expired=dismissedQueue;dismissedQueue=null;
            if(RoomPlayerHidden){dismissNoticeCard.Visibility=Visibility.Visible;undoDismiss.Content="Show player";return;}
            dismissNoticeCard.Visibility=Visibility.Collapsed;
            if(expired is { } saved && saved.Stream is { } stream && saved.Media.Account is { } account && session is { } active &&
                activityMedia==null && activitySerial==saved.Serial && telegramEpoch==saved.Epoch)
            {
                try {
                    if(IsCurrentMusicStream(active,stream,account))
                        Write(active,new{op="desktop_telegram",request=new{action="stop_stream"}});
                } catch(AuralisException) { } catch(ObjectDisposedException) { }
            }
        };
        refreshRoomDismissal=()=>{
            if(hiddenRoomPlayer!=null && !RoomPlayerHidden){
                hiddenRoomPlayer=null;dismissNoticeCard.Visibility=Visibility.Collapsed;dismissTimer.Stop();undoDismiss.Content="Undo";
            }
        };
        bool CanDismissDock()=>!busy && activityMedia is {Video:false} &&
            (RoomActive() || queue is {Video:false} || activeMusicStream!=null);
        async Task DismissDock(long expected)
        {
            if(!CanDismissDock() || activitySerial!=expected || activityMedia is not { } media)return;
            if(RoomActive()){
                undoDismiss.Content="Undo";hiddenRoomPlayer=activitySerial;
                dismissNotice.Visibility=Visibility.Visible;dismissNoticeCard.Visibility=Visibility.Visible;
                dismissTimer.Stop();dismissTimer.Start();UpdateControls();return;
            }
            var current=queue;var stream=activeMusicStream;
            await Run(async ()=>{
                if(current==null && (stream==null || media.Account==null || session is not { } active || !IsCurrentMusicStream(active,stream,media.Account)))return;
                long position=PlaybackPosition,epoch=telegramEpoch;
                bool paused=mpvPlaying ? mpvStatus?.Playing!=true:player.PlaybackSession.PlaybackState!=MediaPlaybackState.Playing;
                await SaveBookmark(position);
                if(closed || activitySerial!=expected || epoch!=telegramEpoch)return;
                queue=null;pendingMix=null;StopMpv();player.Pause();player.Source=null;
                playingSource?.Dispose();playingSource=null;resumeSource=null;fallbackVideoSource=null;
                activityMedia=null;activitySerial++;ResetLyrics();nowPlaying.Text="";
                coverArtwork.Source=null;NativeChrome.ApplyPalette(null);
                dismissedQueue=(current,stream,media,position,paused,activitySerial,epoch,DateTime.UtcNow.AddSeconds(6));
                activeMusicStream=null;
                dismissNotice.Visibility=Visibility.Visible;dismissNoticeCard.Visibility=Visibility.Visible;
                dismissTimer.Stop();dismissTimer.Start();UpdateControls();
            });
        }
        undoDismiss.Click+=async (_,_)=>{
            if(RoomPlayerHidden){
                hiddenRoomPlayer=null;undoDismiss.Content="Undo";dismissTimer.Stop();dismissNoticeCard.Visibility=Visibility.Collapsed;UpdateControls();return;
            }
            var saved=dismissedQueue;dismissedQueue=null;dismissTimer.Stop();dismissNoticeCard.Visibility=Visibility.Collapsed;
            if(saved is not { } value || activityMedia!=null || activitySerial!=value.Serial || telegramEpoch!=value.Epoch || DateTime.UtcNow>value.Expiry)return;
            await Run(async ()=>{
                if(value.Queue is { } local) await Play(local,resume:false,savePrevious:false,restoredPosition:value.Position,paused:value.Paused);
                else if(value.Stream is { } stream && value.Media.Account is { } account && session is { } active && IsCurrentMusicStream(active,stream,account))
                    await PlayTelegram(stream,value.Media,roomPosition:value.Position,paused:value.Paused,savePrevious:false);
                else message.Text="The Telegram stream changed. Choose the song again.";
            });
        };
        bool dockDismissing=false;
        bool dockExpanding=false;
        Action<double>? updateDockExpansion=null;
        Action? cancelDockExpansion=null;
        Func<double>? dockTravel=null;
        Action<double>? setDockExpansionVelocity=null;
        Microsoft.UI.Xaml.Media.Animation.Storyboard? dockAnimation=null;
        void AnimateDock(double target,int millis,Action? completed=null)
        {
            dockAnimation?.Stop();
            if(reducedMotion){dockShift.X=target;completed?.Invoke();return;}
            var anim=new Microsoft.UI.Xaml.Media.Animation.DoubleAnimation{From=dockShift.X,To=target,
                Duration=new Duration(TimeSpan.FromMilliseconds(millis)),EnableDependentAnimation=true,
                EasingFunction=new Microsoft.UI.Xaml.Media.Animation.CubicEase{EasingMode=Microsoft.UI.Xaml.Media.Animation.EasingMode.EaseOut}};
            Microsoft.UI.Xaml.Media.Animation.Storyboard.SetTarget(anim,dockShift);
            Microsoft.UI.Xaml.Media.Animation.Storyboard.SetTargetProperty(anim,"X");
            var story=new Microsoft.UI.Xaml.Media.Animation.Storyboard();story.Children.Add(anim);
            story.Completed+=(_,_)=>{dockShift.X=target;story.Stop();completed?.Invoke();};
            dockAnimation=story;story.Begin();
        }
        openPlayer.ManipulationMode=ManipulationModes.TranslateX|ManipulationModes.TranslateY;
        openPlayer.ManipulationStarted+=(_,_)=>{if(!dockDismissing){dockAnimation?.Stop();dockShift.X=0;}};
        openPlayer.ManipulationDelta+=(_,e)=>{
            var delta=e.Cumulative.Translation;
            if(!dockDismissing && !dockExpanding && CanDismissDock() && Math.Abs(delta.X)>Math.Abs(delta.Y))
                dockShift.X=Math.Clamp(delta.X,-miniDock.ActualWidth*.92,miniDock.ActualWidth*.92);
            if(!dockDismissing && !reducedMotion && activityMedia is {Video:false} &&
                (dockExpanding || delta.Y<0 && Math.Abs(delta.Y)>Math.Abs(delta.X)))
            {
                dockExpanding=true;dockShift.X=0;
                updateDockExpansion?.Invoke(Math.Clamp(-delta.Y/Math.Max(1,dockTravel?.Invoke()??600),0,1));
            }
        };
        openPlayer.ManipulationCompleted+=(_,e)=>{
            if(dockDismissing)return;
            var delta=e.Cumulative.Translation;double vx=e.Velocities.Linear.X*1000,vy=e.Velocities.Linear.Y*1000;
            double width=Math.Max(1,miniDock.ActualWidth);
            if(dockExpanding){
                dockExpanding=false;
                setDockExpansionVelocity?.Invoke(-vy/Math.Max(1,dockTravel?.Invoke()??600));
                if(Math.Abs(vy)>500 ? vy<0 : delta.Y<-(dockTravel?.Invoke()??600)*.18)navigatePlayer?.Invoke();
                else cancelDockExpansion?.Invoke();
                return;
            }
            if(CanDismissDock() && Math.Abs(delta.X)>Math.Abs(delta.Y) &&
                (Math.Abs(delta.X)>=width*.52 || Math.Abs(delta.X)>=Math.Min(48,width*.14) && Math.Abs(vx)>=900 && delta.X*vx>0))
            {
                long identity=activitySerial;dockDismissing=true;
                double target=Math.Sign(delta.X)*((layout.ActualWidth+width)/2+12);
                AnimateDock(target,220,()=>{_ = CompleteDockDismiss(identity);});
                return;
            }
            AnimateDock(0,220);
            if(!reducedMotion && Math.Abs(delta.Y)>Math.Abs(delta.X) &&
                (Math.Abs(vy)>500 ? vy<0 : delta.Y<-(openPlayer.XamlRoot?.Size.Height??600)*.18))navigatePlayer?.Invoke();
        };
        async Task CompleteDockDismiss(long identity)
        {
            try{await DismissDock(identity);}finally{dockShift.X=0;dockDismissing=false;}
        }

        miniDock.SizeChanged += (_, args) => {
            bool inline = args.NewSize.Width >= 576;
            if (inline && dock.Children.Contains(dockTimes)) {
                dock.Children.Remove(dockTimes); Grid.SetColumn(dockTimes, 1); mini.Children.Add(dockTimes);
            } else if (!inline && mini.Children.Contains(dockTimes)) {
                mini.Children.Remove(dockTimes); dock.Children.Add(dockTimes);
            }
            openPlayer.MaxWidth = inline ? Math.Min(252, args.NewSize.Width * .30) : double.PositiveInfinity;
            mini.ColumnDefinitions[0].Width = inline ? GridLength.Auto : new GridLength(1, GridUnitType.Star);
            mini.ColumnDefinitions[1].Width = inline ? new GridLength(1, GridUnitType.Star) : GridLength.Auto;
            dockElapsed.Visibility = dockDuration.Visibility = inline ? Visibility.Visible : Visibility.Collapsed;
            dockWave.Height = inline ? 44 : 22;
        };
        var bottomRow = new Grid();
        for (int i = 0; i < 3; i++) bottomRow.ColumnDefinitions.Add(new ColumnDefinition());
        var bottomButtons = new List<Button>();
        for (int i = 0; i < 3; i++) {
            var button = new Button { BorderThickness = new Thickness(0), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Center, Padding = new Thickness(0) };
            Grid.SetColumn(button, i); bottomRow.Children.Add(button); bottomButtons.Add(button);
        }
        var bottom = new Border { Child = bottomRow, Height = 80, Visibility = Visibility.Collapsed };
        Add(main, bottom);
        var navNames = new[] { "Home", "Browse", "Library" };
        // Music player shares the measured dock bounds, rather than scaling controls.
        var musicCardContent=new Grid { RowSpacing=8, Padding=new Thickness(20) };
        musicCardContent.RowDefinitions.Add(new RowDefinition{Height=GridLength.Auto});
        musicCardContent.RowDefinitions.Add(new RowDefinition());
        var morphHeader=new StackPanel {Orientation=Orientation.Horizontal,Spacing=10};
        var morphClose=new Button {Content=NativeChrome.Icon("Down",24,NativeChrome.OnPrimaryContainer),
            Width=40,Height=40,CornerRadius=new CornerRadius(20),Background=NativeChrome.PrimaryContainer};
        AutomationProperties.SetName(morphClose,"Close now playing");
        morphHeader.Children.Add(morphClose);
        morphHeader.Children.Add(new TextBlock {Text="Now playing",FontSize=22,FontWeight=FontWeights.Bold,VerticalAlignment=VerticalAlignment.Center});
        musicCardContent.Children.Add(morphHeader);
        var morphPreview=new Image {Stretch=Stretch.Fill,VerticalAlignment=VerticalAlignment.Top,IsHitTestVisible=false};
        var morphLayer=new Grid {Visibility=Visibility.Collapsed,HorizontalAlignment=HorizontalAlignment.Stretch,VerticalAlignment=VerticalAlignment.Stretch};
        Grid.SetColumn(morphLayer,1);
        var morphShift=new TranslateTransform();
        var morphGrid=new Grid {HorizontalAlignment=HorizontalAlignment.Left,VerticalAlignment=VerticalAlignment.Top,RenderTransform=morphShift};
        var morphVisual=Microsoft.UI.Xaml.Hosting.ElementCompositionPreview.GetElementVisual(morphGrid);
        var morphGeometry=morphVisual.Compositor.CreateRoundedRectangleGeometry();
        morphVisual.Clip=morphVisual.Compositor.CreateGeometricClip(morphGeometry);
        var morphFill=new Border {Background=NativeChrome.PrimaryContainer};
        morphGrid.Children.Add(morphFill);
        musicCardContent.HorizontalAlignment=HorizontalAlignment.Center;
        musicCardContent.VerticalAlignment=VerticalAlignment.Top;
        morphGrid.Children.Add(musicCardContent);
        morphGrid.Children.Add(morphPreview);
        morphLayer.Children.Add(morphGrid);
        layout.Children.Add(morphLayer);
        var morphTimer=new DispatcherTimer {Interval=TimeSpan.FromMilliseconds(16)};
        double morphProgress=0,morphFrom=0,morphTarget=0;
        var morphClock=new System.Diagnostics.Stopwatch();
        double morphVelocity=0,morphInitialVelocity=0,morphDragOrigin=1;
        double? releaseVelocity=null;
        setDockExpansionVelocity=v=>releaseVelocity=v;
        bool morphHosted=false;
        Windows.Foundation.Rect morphDock=new(12,0,1,1);
        string VisibleDestination() => currentDestination=="Now Playing" && activityMedia is {Video:false} ? playerOrigin:currentDestination;
        void MeasureMorphDock()
        {
            if(miniDock.ActualWidth<=0 || miniDock.ActualHeight<=0)return;
            var point=miniDock.TransformToVisual(layout).TransformPoint(new Windows.Foundation.Point(0,0));
            var origin=main.TransformToVisual(layout).TransformPoint(new Windows.Foundation.Point(0,0));
            morphDock=new Windows.Foundation.Rect(point.X-origin.X,point.Y-origin.Y,miniDock.ActualWidth,miniDock.ActualHeight);
        }
        void DrawMorph()
        {
            double p=Math.Clamp(morphProgress,0,1);
            double w=Math.Max(1,main.ActualWidth),h=Math.Max(1,layout.ActualHeight);
            if(morphDock.Width<=1) morphDock=new Windows.Foundation.Rect(12,Math.Max(0,h-150),Math.Max(1,w-24),76);
            double cw=Math.Max(1,morphDock.Width+(w-morphDock.Width)*p),ch=Math.Max(1,morphDock.Height+(h-morphDock.Height)*p);
            morphShift.X=morphDock.X*(1-p);morphShift.Y=morphDock.Y*(1-p);
            morphGrid.Width=cw;morphGrid.Height=ch;
            morphGeometry.Size=new System.Numerics.Vector2((float)cw,(float)ch);
            morphGeometry.CornerRadius=new System.Numerics.Vector2((float)(28*(1-p)));
            morphFill.CornerRadius=new CornerRadius(28*(1-p));
            musicCardContent.Width=w;musicCardContent.Height=h;
            musicCardContent.Opacity=Math.Clamp((p-.28)/.62,0,1);
            morphPreview.Width=morphDock.Width;morphPreview.Height=morphDock.Height;
            morphPreview.Opacity=1-Math.Clamp((p-.12)/.36,0,1);
            miniDock.Opacity=1-Math.Clamp(p/.12,0,1);
        }
        void FinishMorph()
        {
            if(morphTarget!=0)return;
            morphLayer.Visibility=Visibility.Collapsed;
            if(morphHosted) {
                musicCardContent.Children.Remove(playbackPage);
                Grid.SetRow(playbackPage,0);content.Children.Add(playbackPage);morphHosted=false;
            }
            playbackPage.Visibility=currentDestination=="Now Playing"?Visibility.Visible:Visibility.Collapsed;
            miniDock.Opacity=1;miniDock.IsHitTestVisible=true;
        }
        morphTimer.Tick+=(_,_)=>{
            double t=morphClock.Elapsed.TotalSeconds, omega=2*Math.PI/.44;
            double x0=morphFrom-morphTarget,c=morphInitialVelocity+omega*x0,e=Math.Exp(-omega*t);
            double x=(x0+c*t)*e;
            morphVelocity=(c-omega*(x0+c*t))*e;
            double travel=Math.Max(1,morphDock.Y);
            if(Math.Abs(x)<1/travel && Math.Abs(morphVelocity)<10/travel) {
                morphTimer.Stop();morphProgress=morphTarget;morphVelocity=0;DrawMorph();FinishMorph();
            } else {morphProgress=morphTarget+x;DrawMorph();}
        };
        async Task CaptureMorphPreview()
        {
            try {
                var bitmap=new Microsoft.UI.Xaml.Media.Imaging.RenderTargetBitmap();
                await bitmap.RenderAsync(miniDock);
                morphPreview.Source=bitmap;
            } catch { /* measured card animation still works without preview */ }
        }
        void AnimateMorph(double target)
        {
            morphTimer.Stop();morphFrom=morphProgress;morphTarget=target;morphInitialVelocity=Math.Clamp(releaseVelocity??morphVelocity,-6,6);releaseVelocity=null;morphClock.Restart();
            if(reducedMotion){morphVelocity=0;morphProgress=target;DrawMorph();FinishMorph();}
            else morphTimer.Start();
        }
        void OpenMorph(bool animate=true)
        {
            MeasureMorphDock();
            if(!morphHosted){
                content.Children.Remove(playbackPage);
                Grid.SetRow(playbackPage,1);musicCardContent.Children.Add(playbackPage);morphHosted=true;
                _=CaptureMorphPreview();
            }
            playbackPage.Visibility=Visibility.Visible;
            morphLayer.Visibility=Visibility.Visible;
            if(animate) {miniDock.IsHitTestVisible=false;morphLayer.IsHitTestVisible=true;DrawMorph();AnimateMorph(1);}
            else {morphTimer.Stop();morphLayer.IsHitTestVisible=false;DrawMorph();}

        }
        void CloseMorph()
        {
            if(!morphHosted)return;
            AnimateMorph(0);
        }
        dockTravel=()=>morphDock.Y>0?morphDock.Y:Math.Max(1,layout.ActualHeight-150);
        updateDockExpansion=p=>{
            if(!morphHosted)OpenMorph(false);
            morphVelocity=0;morphProgress=p;DrawMorph();
        };
        cancelDockExpansion=()=>{morphLayer.IsHitTestVisible=false;CloseMorph();};
        miniDock.LayoutUpdated+=(_,_)=>{if(!morphHosted)MeasureMorphDock();};
        morphLayer.SizeChanged+=(_,_)=>{if(morphHosted)DrawMorph();};

        void SetChrome()
        {
            if(hiddenRoomPlayer!=null && !RoomPlayerHidden){hiddenRoomPlayer=null;dismissNoticeCard.Visibility=Visibility.Collapsed;dismissTimer.Stop();undoDismiss.Content="Undo";}
            string shown=VisibleDestination();
            bool mobile = layout.ActualWidth < 900;
            bool narrow = layout.ActualWidth < 1180;
            bool shortWindow = layout.ActualHeight < 560;
            side.Visibility = mobile ? Visibility.Collapsed : Visibility.Visible;
            layout.ColumnDefinitions[0].Width = new GridLength(mobile ? 0 : narrow ? 72 : 202);
            side.Padding = new Thickness(narrow ? 8 : 14, shortWindow ? 8 : 16, narrow ? 8 : 14, shortWindow ? 8 : 16);
            brand.Visibility = shortWindow ? Visibility.Collapsed : Visibility.Visible;
            brand.Text = narrow ? "♫" : "♫  Auralis";
            modeButton!.Content = narrow ? "↔" : (source.SelectedIndex % 2 == 1 ? "Video" : "Music");
            settingsNav.Content = NativeChrome.Icon("Settings", 24, NativeChrome.OnSurfaceVariant);
            settingsNav.HorizontalContentAlignment = HorizontalAlignment.Center;
            var primary = currentDestination == "Now Playing" ? playerOrigin : currentDestination;
            var navs = new[]{homeNav,browseNav,libraryNav};
            for (int i = 0; i < 3; i++) {
                string name = navNames[i], icon = i == 2 && source.SelectedIndex % 2 == 1 ? "Video" : name;
                bool active = primary == name;
                var tint = active ? NativeChrome.Primary : NativeChrome.OnSurfaceVariant;
                var sideContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12,
                    HorizontalAlignment = narrow ? HorizontalAlignment.Center : HorizontalAlignment.Left };
                sideContent.Children.Add(NativeChrome.Icon(icon,23,tint));
                if (!narrow) sideContent.Children.Add(new TextBlock { Text = name, FontWeight = FontWeights.SemiBold, Foreground = tint, VerticalAlignment = VerticalAlignment.Center });
                navs[i].Content = sideContent; navs[i].Background = active ? NativeChrome.PrimaryContainer : new SolidColorBrush(Microsoft.UI.Colors.Transparent);
                navs[i].HorizontalContentAlignment = narrow ? HorizontalAlignment.Center : HorizontalAlignment.Left;
                navs[i].Padding = new Thickness(14,shortWindow?10:16,14,shortWindow?10:16);
                var navContent = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
                bool full = navigationStyle == "fullWidth", expressive = navigationStyle == "expressive";
                navContent.Children.Add(new Border { Width = active || full ? 56 : 42, Height = full ? 32 : expressive ? 28 : 40,
                    CornerRadius = new CornerRadius(20), Background = active ? NativeChrome.PrimaryContainer : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                    Child = NativeChrome.Icon(icon, full ? 24 : 21, active ? NativeChrome.OnPrimaryContainer : NativeChrome.OnSurfaceVariant) });
                if (full || expressive) navContent.Children.Add(new TextBlock { Text = name, FontSize = full ? 12 : 11,
                    FontWeight = active && full ? FontWeights.Bold : FontWeights.Medium, Foreground = tint, HorizontalAlignment = HorizontalAlignment.Center });
                bottomButtons[i].Content = navContent; AutomationProperties.SetName(bottomButtons[i], name);
            }
            bottom.Margin = navigationStyle == "fullWidth" ? new Thickness(0) : new Thickness(12,8,12,8);
            bottom.Height = navigationStyle == "fullWidth" ? 80 : 64;
            bottom.Background = navigationStyle == "fullWidth" ? NativeChrome.Lowest : NativeChrome.High;
            bottom.CornerRadius = new CornerRadius(navigationStyle == "fullWidth" ? 0 : navigationRadius);
            bottom.Visibility = mobile && shown != "Now Playing" ? Visibility.Visible : Visibility.Collapsed;
            mobileSettings.Visibility = mobile && shown != "Now Playing" && shown != "Settings" ? Visibility.Visible : Visibility.Collapsed;
            backToPage.Visibility = shown is "Now Playing" or "Settings" ? Visibility.Visible : Visibility.Collapsed;
            header.Visibility = shown == "Home" && !mobile && !narrow ? Visibility.Collapsed : Visibility.Visible;
            miniDock.Visibility = !RoomPlayerHidden && activityMedia != null && shown != "Now Playing" ? Visibility.Visible : Visibility.Collapsed;
        }
        updateChrome = SetChrome;
        void Navigate(string destination)
        {
            if(destination=="Now Playing" && RoomPlayerHidden){hiddenRoomPlayer=null;dismissNoticeCard.Visibility=Visibility.Collapsed;dismissTimer.Stop();undoDismiss.Content="Undo";}
            if (destination == "Now Playing" && currentDestination != "Now Playing") playerOrigin = currentDestination;
            if (destination == "Settings" && currentDestination != "Settings") settingsOrigin = currentDestination;
            currentDestination = destination;
            string shown=VisibleDestination();
            title.Text = shown == "Home" ? "AURALIS" : shown == "Now Playing" ? "Now playing" : shown;
            title.FontSize = shown == "Home" ? 14 : 22;
            title.CharacterSpacing = shown == "Home" ? 143 : -16;
            title.Foreground = shown == "Home" ? NativeChrome.Primary : NativeChrome.OnPrimaryContainer;
            if (shown == "Browse") EnsureTelegram();
            homePage.Visibility = shown == "Home" ? Visibility.Visible : Visibility.Collapsed;
            browsePanel.Visibility = shown == "Browse" ? Visibility.Visible : Visibility.Collapsed;
            libraryPane.Visibility = shown == "Library" ? Visibility.Visible : Visibility.Collapsed;
            if(!morphHosted) playbackPage.Visibility = shown == "Now Playing" ? Visibility.Visible : Visibility.Collapsed;
            settingsPage.Visibility = shown == "Settings" ? Visibility.Visible : Visibility.Collapsed;
            if (destination == "Settings") OpenSection(null);
            foreach (var pair in new[] { (homeNav, "Home"), (browseNav, "Browse"), (libraryNav, "Library"), (playerNav, "Now Playing"), (settingsNav, "Settings") })
                pair.Item1.Background = destination == pair.Item2 ? Ink(0x4c, 0x39, 0x7b) :
                    new SolidColorBrush(Microsoft.UI.Colors.Transparent);
            SetChrome();
            if(destination=="Now Playing" && activityMedia is {Video:false}) OpenMorph();
            else if(morphHosted) {
                if(destination=="Now Playing"){morphTimer.Stop();morphTarget=0;morphProgress=0;FinishMorph();}
                else CloseMorph();
            }
            RefreshHome();
        }
        morphClose.Click+=(_,_)=>Navigate(playerOrigin);
        morphHeader.ManipulationMode=ManipulationModes.TranslateY;
        morphHeader.ManipulationStarted+=(_,_)=>{if(!reducedMotion){morphTimer.Stop();morphDragOrigin=Math.Clamp(morphProgress,0,1);morphVelocity=0;}};
        morphHeader.ManipulationDelta+=(_,e)=>{
            if(reducedMotion)return;
            morphProgress=Math.Clamp(morphDragOrigin-e.Cumulative.Translation.Y/Math.Max(1,morphDock.Y),0,1);
            DrawMorph();e.Handled=true;
        };
        morphHeader.ManipulationCompleted+=(_,e)=>{
            if(reducedMotion)return;
            double speed=e.Velocities.Linear.Y*1000;
            releaseVelocity=-speed/Math.Max(1,morphDock.Y);
            if(Math.Abs(speed)>500 ? speed>0 : morphProgress<.82) Navigate(playerOrigin);
            else AnimateMorph(1);
        };
        backToPage.Click += (_, _) => {
            if (currentDestination == "Settings" && settingsSection != null) OpenSection(null);
            else Navigate(currentDestination == "Now Playing" ? playerOrigin : currentDestination == "Settings" ? settingsOrigin : "Home");
        };
        mobileSettings.Click += (_, _) => Navigate("Settings");
        for (int i = 0; i < bottomButtons.Count; i++) { int index = i; bottomButtons[i].Click += (_, _) => Navigate(navNames[index]); }
        navigateBrowse = () => Navigate("Browse");
        navigatePlayer = () => Navigate("Now Playing");
        homeNav.Click += (_, _) => { Navigate("Home"); _ = LoadDailyMix(force: true); };
        browseNav.Click += (_, _) => Navigate("Browse");
        libraryNav.Click += (_, _) => Navigate("Library");
        playerNav.Click += (_, _) => Navigate("Now Playing");
        settingsNav.Click += (_, _) => Navigate("Settings");
        openPlayer.Click += (_, _) => Navigate("Now Playing");
        void SwitchMode()
        {
            source.SelectedIndex = source.SelectedIndex % 2 == 0 ? 1 : 0;
            Navigate("Home");
        }
        modeButton.Click += (_, _) => { SwitchMode(); _ = LoadDailyMix(); };
        homeNav.RightTapped += (_, _) => SwitchMode();
        homeNav.Holding += (_, args) => { if (args.HoldingState == Microsoft.UI.Input.HoldingState.Started) SwitchMode(); };
        bottomButtons[0].Holding += (_, args) => { if (args.HoldingState == Microsoft.UI.Input.HoldingState.Started) SwitchMode(); };
        bottomButtons[0].RightTapped += (_, _) => SwitchMode();
        device.Click += (_, _) => { source.SelectedIndex %= 2; Navigate("Library"); };
        downloads.Click += (_, _) => { source.SelectedIndex = 2 + source.SelectedIndex % 2; Navigate("Library"); };
        Navigate("Home");
        Content = layout;
        layout.SizeChanged += (_, _) =>
        {
            SetChrome();
            ApplyPlayerLayout();
        };
        browsePanel.Loaded += (_, _) => { if (browsePanel.Visibility == Visibility.Visible) EnsureTelegram(); };
        browseHint.Tapped += (_, _) => EnsureTelegram();
        layout.KeyDown += PlaybackKeyDown;
        layout.KeyUp += PlaybackKeyUp;
        Activated += (_, args) =>
        {
            if (args.WindowActivationState == WindowActivationState.Deactivated) FinishSpace(tap: false);
        };
        layout.ManipulationMode = ManipulationModes.Scale | ManipulationModes.TranslateX | ManipulationModes.TranslateY;
        layout.ManipulationDelta += (_, args) =>
        {
            if (activityMedia?.Video != true || !mpvPlaying || !GestureEnabled("pinchZoom")) return;
            var delta = args.Delta;
            if (delta.Scale <= 0 || !double.IsFinite(delta.Scale)) return;
            var scale = GestureOptions is { } options && options.TryGetProperty("zoomSensitivity", out var value)
                && value.TryGetDouble(out var configured) ? Math.Clamp(configured, .5, 2) : 1;
            var zoom = videoZoom + Math.Log2(delta.Scale) * scale;
            bool pan = zoom > 0 && GestureEnabled("panZoom");
            TransformVideo(zoom, videoPanX + (pan ? delta.Translation.X / Math.Max(1, layout.ActualWidth) * 2 : 0),
                videoPanY + (pan ? delta.Translation.Y / Math.Max(1, layout.ActualHeight) * 2 : 0));
        };

        AutomationProperties.SetName(search, "Search library");
        source.SelectionChanged += async (_, _) =>
        {
            page = null;
            rows.ItemsSource = null;
            await Run(() => Browse(0, refreshIndex: false));
        };
        search.KeyDown += async (_, args) =>
        {
            if (args.Key == Windows.System.VirtualKey.Enter)
            {
                args.Handled = true;
                await Run(() => Browse(0, refreshIndex: false));
            }
        };
        chooseFolder.Click += async (_, _) => await Run(PickFolder);
        refresh.Click += async (_, _) => await Run(() => Browse(0, refreshIndex: true));
        previousPage.Click += async (_, _) => await Run(() => Browse(Math.Max(0, (page?.Offset ?? 0) - PageSize), false));
        nextPage.Click += async (_, _) => await Run(() => Browse((page?.Offset ?? 0) + PageSize, false));
        rows.ItemClick += async (_, eventArgs) =>
        {
            if (eventArgs.ClickedItem is Media row) await Run(() => Open(row));
        };
        previous.Click += async (_, _) => await Run(() => Advance(-1));
        next.Click += async (_, _) => await Run(() => Advance(1));
        player.MediaOpened += (_, _) => DispatcherQueue.TryEnqueue(() =>
        {
            if (closed || resumeSource == null || player.Source != resumeSource) return;
            if (resumeAt > 0) player.PlaybackSession.Position = TimeSpan.FromMilliseconds(resumeAt);
            player.PlaybackSession.PlaybackRate = nativeResumeSpeed;
            resumeSource = null;
            if (!nativeResumePaused) player.Play();
        });
        player.MediaEnded += (_, _) => DispatcherQueue.TryEnqueue(async () =>
        {
            if (!mpvPlaying) await Run(() => Advance(1, ended: true));
        });
        player.MediaFailed += (_, _) => DispatcherQueue.TryEnqueue(() =>
        {
            if (!mpvPlaying) message.Text = "Windows could not decode this file.";
        });
        volume.ValueChanged += (_, _) =>
        {
            player.Volume = volume.Value / 100;
            if (mpvPlaying) MpvAction(new { action = "volume", volume = volume.Value });
        };
        volume.LostFocus += async (_, _) => await SaveVolume();
        repeat.SelectionChanged += async (_, _) =>
        {
            if (repeat.SelectedIndex < 0 || session is not { } active) return;
            string mode = RepeatModes[repeat.SelectedIndex];
            if (mode == repeatMode) return;
            try
            {
                await Task.Run(() => Write(active, new { op = "set_repeat", repeat = mode }));
                repeatMode = mode;
                UpdateControls();
            }
            catch (Exception)
            {
                repeat.SelectedIndex = Array.IndexOf(RepeatModes, repeatMode);
                if (!closed) message.Text = "Repeat could not be saved.";
            }
        };
        var visualizerAction = new MenuFlyoutItem { Text = "Music Visualizer…" };
        visualizerAction.Click += (_, _) =>
        {
            if (session is not { } active) return;
            if (visualizer == null)
            {
                visualizer = new VisualizerWindow(
                    () => (activityMedia?.Id ?? "", activityMedia?.Video == false &&
                        (mpvPlaying ? mpvStatus?.Playing == true : player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing)),
                    () => active.Query(new { op = "visualizer_settings" }),
                    (key, value) => Write(active, new { op = "set_visualizer_preference", key, value }));
                visualizer.Closed += (_, _) => visualizer = null;
            }
            visualizer.Activate();
        };
        actions.Items.Add(visualizerAction);
        Closed += (_, _) =>
        {
            closed = true;
            telegram?.Close();
            visualizer?.Close();
            dismissTimer.Stop();
            morphTimer.Stop();
            checkpoint.Stop();
            syncTimer.Stop();
            roomTimer.Stop();
            activityTimer.Stop();
            mpvTimer.Stop();
            var request = BookmarkRequest();
            var active = session;
            session = null;
            if (request != null && active != null)
            {
                try { Write(active, request); }
                catch (Exception) { System.Diagnostics.Debug.WriteLine("Auralis could not persist the last position."); }
            }
            active?.Dispose();
            player.Dispose();
            playingSource?.Dispose();
        };
        checkpoint = DispatcherQueue.CreateTimer();
        checkpoint.Interval = TimeSpan.FromSeconds(10);
        checkpoint.Tick += async (_, _) =>
        {
            if (!busy && (mpvPlaying ? mpvStatus?.Playing == true : player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing))
                await SaveBookmark();
        };
        syncTimer = DispatcherQueue.CreateTimer();
        syncTimer.Interval = TimeSpan.FromMinutes(1);
        syncTimer.Tick += async (_, _) =>
        {
            if (closed || busy || session is not { } active) return;
            if (!active.Query(new { op = "worker_state" }).GetProperty("signed_in").GetBoolean()) return;
            await Run(async () =>
            {
                await Task.Run(() => NativeWorker.Exchange(active, SyncVault));
                ApplySyncPreferences(active);
            });
        };
        syncTimer.Start();
        roomTimer = DispatcherQueue.CreateTimer();
        roomTimer.Interval = TimeSpan.FromMilliseconds(1500);
        roomTimer.Tick += async (_, _) =>
        {
            if (closed || (busy && !roomDialogOpen)) return;
            if (RoomActive() || RoomRecovering())
            {
                try { await UpdateRoom(new { action = "poll" }, poll: true); }
                catch (Exception) { if (!closed) message.Text = "Listen Together is reconnecting."; }
            }
            else if (Environment.TickCount64 >= roomCleanupAt)
            {
                roomCleanupAt = Environment.TickCount64 + 60000;
                try { await ChangeRoomChannel(null); }
                catch (Exception) { }
            }
        };
        roomTimer.Start();
        checkpoint.Start();
        activityTimer = DispatcherQueue.CreateTimer();
        activityTimer.Interval = TimeSpan.FromSeconds(1);
        activityTimer.Tick += async (_, _) =>
        {
            await PollTelegram();
            if (!mpvPlaying && player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing)
                ApplyVideoAutoSkip(PlaybackPosition);
            await RecordActivity();
        };
        activityTimer.Start();
        mpvTimer = DispatcherQueue.CreateTimer();
        mpvTimer.Interval = TimeSpan.FromMilliseconds(250);
        mpvTimer.Tick += async (_, _) =>
        {
            await PollMpv();
            if (!closed) { UpdateLyricText(); RefreshMusicTransport(); }
        };
        mpvTimer.Start();
        previous.IsEnabled = next.IsEnabled = false;
        _ = Run(Initialize);
    }

    private async Task PollTelegram()
    {
        if (closed || telegramPolling || telegramSnapshot == null || session is not { } active) return;
        telegramPolling = true;
        try
        {
            var snapshot = await Task.Run(() => Write(active, new { op = "desktop_telegram", request = new { action = "poll" } }));
            if (!closed) ApplyTelegramSnapshot(snapshot);
        }
        catch (Exception) { System.Diagnostics.Debug.WriteLine("Auralis could not poll Telegram."); }
        finally { telegramPolling = false; }
    }

    private void ApplyTelegramSnapshot(JsonElement snapshot)
    {
        if (closed) return;
        bool disconnected = snapshot.GetProperty("state").GetString() == "authorizationStateClosed";
        telegramSnapshot = disconnected ? null : snapshot;
        telegram?.Apply(snapshot);
        if (disconnected)
        {
            mixAccount = null;
            mixData = null;
            RenderDailyMix();
        }
        else if (snapshot.GetProperty("state").GetString() == "authorizationStateReady")
            _ = LoadDailyMix();
        if (!disconnected || session is not { } active) return;
        if (snapshot.GetProperty("signed_out").GetBoolean())
        {
            StopTelegram(true);
            var vault = Path.Combine(root, "telegram-credentials.dpapi");
            if (File.Exists(vault))
                File.Move(vault, Path.Combine(root, $"telegram-signed-out-{Guid.NewGuid():N}.dpapi"));
        }
        else
        {
            StopTelegram(false);
            Write(active, new { op = "desktop_telegram", request = new { action = "close" } });
        }
    }

    private async Task RecordActivity()
    {
        if (closed || busy || activityWaiting || session is not { } active || activityMedia is not { } media)
            return;
        var playback = player.PlaybackSession;
        var mpv = mpvPlaying ? mpvStatus : null;
        bool playing = mpvPlaying ? mpv?.Playing == true
            : playback.PlaybackState == MediaPlaybackState.Playing && playback.PlaybackRate > 0;
        if (!playing && activityPaused) return;
        long serial = activitySerial;
        var frame = playing ? new {
            clock_ms = Environment.TickCount64,
            position_ms = mpv?.Position ?? Math.Max(0, (long)playback.Position.TotalMilliseconds),
            duration_ms = mpv?.Duration ?? Math.Max(0, (long)playback.NaturalDuration.TotalMilliseconds),
            speed = mpv?.Speed ?? playback.PlaybackRate
        } : null;
        long at = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        activityWaiting = true;
        try
        {
            await Task.Run(() => Write(active, new { op = "record_playback_activity",
                input = new { serial, media = media.Wire, frame, at_ms = at, expected_account = media.Account } }));
            if (activitySerial == serial) activityPaused = !playing;
        }
        catch (Exception) { System.Diagnostics.Debug.WriteLine("Auralis could not record playback activity."); }
        finally { activityWaiting = false; }
    }

    private async Task ShowActivity()
    {
        if (session is not { } active) return;
        await Run(async () =>
        {
            var reports = await Task.Run(() =>
            {
                var result = new List<(string Label, JsonElement Data, bool Video, bool Telegram, string? Account, bool CanOpen)>();
                string? account = active.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString();
                foreach (var telegram in new[] { false, true })
                {
                    if (telegram && account == null) continue;
                    foreach (var video in new[] { false, true })
                    {
                        var report = active.Query(new { op = "playback_activity_history", telegram, video, limit = 20, expected_account = telegram ? account : null });
                        result.Add(($"{(telegram ? "Telegram" : "Local")} {(video ? "video" : "music")}", report, video, telegram, telegram ? account : null, true));
                    }
                }
                var synced = active.Query(new { op = "worker_activity" });
                if (synced.GetProperty("available").GetBoolean())
                {
                    result.Add(("Synced listening", synced.GetProperty("listening"), false, false, null, false));
                    result.Add(("Synced watching", synced.GetProperty("watching"), false, false, null, false));
                }
                var imported = active.Query(new { op = "imported_flutter_activity" });
                if (imported.GetProperty("available").GetBoolean())
                {
                    result.Add(("Imported Flutter listening", imported.GetProperty("listening"), false, false, null, false));
                    result.Add(("Imported Flutter watching", imported.GetProperty("watching"), false, false, null, false));
                }
                return result;
            });
            if (closed) return;
            var panel = new StackPanel { Spacing = 12 };
            ActivityMedia? picked = null;
            ContentDialog? dialog = null;
            foreach (var (label, report, video, telegram, account, canOpen) in reports)
            {
                panel.Children.Add(new TextBlock { Text = $"{label} · {report.GetProperty("plays").GetInt64()} plays · {report.GetProperty("milliseconds").GetInt64() / 60000} min" });
                long imported = report.GetProperty("imported_watched").GetInt64();
                if (imported > 0) panel.Children.Add(new TextBlock { Text = $"{imported} imported watched markers" });
                foreach (var day in report.GetProperty("days").EnumerateArray())
                {
                    var date = day.GetProperty("date").GetString();
                    if (date != null)
                        panel.Children.Add(new TextBlock { Text = $"{date} · {day.GetProperty("plays").GetInt64()} plays · {day.GetProperty("milliseconds").GetInt64() / 60000} min" });
                }
                foreach (var item in report.GetProperty("recent").EnumerateArray())
                {
                    string title = item.GetProperty("title").GetString() ?? "";
                    string artist = item.GetProperty("artist").GetString() ?? "";
                    var detail = artist.Length == 0 ? title : $"{title} — {artist}";
                    if (item.GetProperty("watched").GetBoolean()) detail += " · Watched";
                    if (item.TryGetProperty("plays", out var trackPlays) && trackPlays.TryGetInt64(out var times)
                        && item.TryGetProperty("milliseconds", out var trackTime) && trackTime.TryGetInt64(out var duration))
                        detail += $" · {times} plays · {duration / 60000} min";
                    if (!canOpen || item.GetProperty("id").GetString() is not { } id)
                    {
                        panel.Children.Add(new TextBlock { Text = detail, TextWrapping = TextWrapping.Wrap });
                        continue;
                    }
                    var media = new ActivityMedia(id, title, artist, telegram, video, account);
                    var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                    var open = new Button { Content = detail };
                    open.Click += (_, _) => { picked = media; dialog?.Hide(); };
                    row.Children.Add(open);
                    if (video)
                    {
                        bool watched = item.GetProperty("watched").GetBoolean();
                        var mark = new Button { Content = watched ? "Mark Unwatched" : "Mark Watched" };
                        mark.Click += async (_, _) =>
                        {
                            try
                            {
                                bool next = !watched;
                                await Task.Run(() => Write(active, new { op = "set_watched", id,
                                    telegram, expected_account = account, watched = next }));
                                watched = next;
                                mark.Content = watched ? "Mark Unwatched" : "Mark Watched";
                            }
                            catch (AuralisException) { message.Text = "The watched marker could not be saved."; }
                        };
                        row.Children.Add(mark);
                    }
                    panel.Children.Add(row);
                }
            }
            dialog = new ContentDialog { XamlRoot = ((FrameworkElement)Content).XamlRoot, Title = "Playback Activity", CloseButtonText = "Close",
                Content = new ScrollViewer { MaxHeight = 360, Content = panel } };
            await dialog.ShowAuralisAsync();
            if (picked is { } selected && !closed)
            {
                string? path = null;
                try
                {
                    path = Index(selected.Telegram, new { op = selected.Telegram ? "locate" : "find",
                        id = selected.Id, video = selected.Video }, selected.Account).GetProperty("path").GetString();
                }
                catch (AuralisException) { }
                if (path is null && selected.Telegram) path = await OpenRecentTelegram(active, selected);
                if (path is not null) await PlayTelegram(path, selected);
                else message.Text = "This history item is unavailable.";
            }
        });
    }

    private async Task<string?> OpenRecentTelegram(AuralisSession active, ActivityMedia media)
    {
        var parts = media.Id.Split(':');
        if (parts.Length != 2 || !long.TryParse(parts[0], out var chat) || !long.TryParse(parts[1], out var post))
            return null;
        var account = active.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString();
        if (account == null || account != media.Account) return null;
        var token = Convert.ToHexString(RandomNumberGenerator.GetBytes(32)).ToLowerInvariant();
        await Task.Run(() => Write(active, new { op = "desktop_telegram",
            request = new { action = "stream", chat, message = post, video = media.Video, token } }));
        for (int attempt = 0; attempt < 40 && !closed; attempt++)
        {
            var snapshot = await Task.Run(() => Write(active, new { op = "desktop_telegram", request = new { action = "poll" } }));
            if (snapshot.GetProperty("account").GetString() != account) return null;
            if (snapshot.GetProperty("stream_url").GetString() is { } url && url.Contains(token, StringComparison.Ordinal))
                return url;
            if (!snapshot.GetProperty("busy").GetBoolean()) return null;
            await Task.Delay(250);
        }
        return null;
    }

    private async Task UndoAccountArtifacts()
    {
        if (session is not { } active) return;
        var account = active.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString();
        var result = await Task.Run(() => Write(active, new { op = "undo_account_artifacts", expected_account = account }));
        if (activityMedia is { } media)
        {
            await ReadArtwork(media, activitySerial);
            await ReadMediaDetails(media, activitySerial);
        }
        if (!closed) message.Text = $"{result.GetProperty("removed").GetInt32()} unchanged imported items removed.";
    }

    private async Task TransferAccount(bool exporting)
    {
        var active = session ?? throw new InvalidOperationException();
        var input = new PasswordBox { Header = "Backup password", MaxLength = 1024 };
        var dialog = new ContentDialog { XamlRoot = ((FrameworkElement)Content).XamlRoot,
            Title = exporting ? "Export Encrypted Account" : "Restore Encrypted Account",
            Content = input, PrimaryButtonText = exporting ? "Export" : "Restore", CloseButtonText = "Cancel" };
        if (await dialog.ShowAuralisAsync() != ContentDialogResult.Primary || closed) return;
        var password = input.Password;
        input.Password = "";
        if (password.Length < (exporting ? 10 : 1))
        {
            message.Text = exporting ? "Use a backup password of at least 10 characters." : "Enter the backup password.";
            return;
        }
        var handle = WinRT.Interop.WindowNative.GetWindowHandle(this);
        var telegramRoot = Path.Combine(root, "telegram");
        var vault = Path.Combine(root, "telegram-credentials.dpapi");
        var cipher = new NativeAccountBackup(active);
        if (exporting)
        {
            var account = active.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString();
            if (account == null || !File.Exists(vault))
            {
                message.Text = "Connect the Telegram account to export.";
                return;
            }
            var picker = new FileSavePicker { SuggestedFileName = "Auralis-encrypted-account" };
            picker.FileTypeChoices.Add("Auralis account backup", new List<string> { ".json" });
            WinRT.Interop.InitializeWithWindow.Initialize(picker, handle);
            var destination = await picker.PickSaveFileAsync();
            if (destination == null || closed) return;
            StopTelegram(false);
            string payload;
            try
            {
                payload = await Task.Run(() =>
                {
                    Write(active, new { op = "desktop_telegram", request = new { action = "suspend_for_backup" } });
                    var data = active.Query(new { op = "export_account_data", expected_account = account,
                        root = telegramRoot, device_seed = Convert.ToBase64String(System.Security.Cryptography.RandomNumberGenerator.GetBytes(24))
                            .Replace('+', '-').Replace('/', '_'),
                        created_at = DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'",
                            System.Globalization.CultureInfo.InvariantCulture) }).GetProperty("text").GetString();
                    return active.Query(new { op = "capture_account_backup", backup = data, windows_vault = vault,
                        database = Path.Combine(telegramRoot, "accounts", account, "database") }).GetProperty("payload").GetString()!;
                });
            }
            finally
            {
                if (!closed) ApplyTelegramSnapshot(await Task.Run(() => TelegramWindow.Open(active, root, existing: true)));
            }
            var encrypted = await Task.Run(() => cipher.Seal(payload, password));
            await FileIO.WriteTextAsync(destination, encrypted);
            if (!closed) message.Text = "Encrypted account backup exported.";
            return;
        }

        var open = new FileOpenPicker();
        open.FileTypeFilter.Add(".json");
        WinRT.Interop.InitializeWithWindow.Initialize(open, handle);
        var sourceFile = await open.PickSingleFileAsync();
        if (sourceFile == null || closed) return;
        var properties = await sourceFile.GetBasicPropertiesAsync();
        if (properties.Size > (ulong)cipher.Limit) throw new InvalidDataException();
        var text = await FileIO.ReadTextAsync(sourceFile);
        var decoded = await Task.Run(() =>
        {
            var payload = cipher.Open(text, password);
            var inspected = active.Query(new { op = "inspect_account_backup", payload });
            var account = inspected.GetProperty("account").GetString();
            var selected = active.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString();
            if (account != null && selected != account)
                Write(active, new { op = "install_account_backup", payload, account, windows_vault = vault,
                    database = Path.Combine(telegramRoot, "accounts", account, "database") });
            return (Account: account, Reconnect: account != null && selected != account,
                Backup: inspected.GetProperty("backup").GetString(), Artifacts: inspected.GetProperty("native"));
        });
        if (decoded.Reconnect) ApplyTelegramSnapshot(await Task.Run(() => TelegramWindow.Open(active, root, existing: true)));
        var scopedAccount = decoded.Account ?? active.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString();
        await Task.Run(() => Write(active, new { op = "restore_account_data", text = decoded.Backup,
            expected_account = scopedAccount, root = telegramRoot, artifacts = decoded.Artifacts }));
        ApplySyncPreferences(active);
        if (!closed) message.Text = "Encrypted backup restored.";
    }

    private async Task ExportBackup(bool video)
    {
        var active = session ?? throw new InvalidOperationException();
        var account = video ? active.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString() : null;
        if (video && account == null)
        {
            message.Text = "Connect the Telegram account that owns the video history.";
            return;
        }
        var name = video ? "video-history" : "preferences";
        var picker = new FileSavePicker { SuggestedFileName = $"Auralis-{name}" };
        picker.FileTypeChoices.Add("Auralis backup", new List<string> { ".json" });
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        var file = await picker.PickSaveFileAsync();
        if (file == null || closed) return;
        var stamp = DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", System.Globalization.CultureInfo.InvariantCulture);
        var snapshot = await Task.Run(() => video
            ? active.Query(new { op = "export_video_history", created_at = stamp, expected_account = account })
            : active.Query(new { op = "export_preference_backup", created_at = stamp }));
        await FileIO.WriteTextAsync(file, snapshot.GetProperty("text").GetString()!);
        if (!closed) message.Text = video ? "Video history exported." : "Preference backup exported.";
    }

    private async Task HandoverInstalledAccount()
    {
        if (session is not { } active) return;
        var picker = new FolderPicker();
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        var chosen = await picker.PickSingleFolderAsync();
        if (chosen == null || closed) return;
        var source = chosen.Path;
        var imported = await Task.Run(() =>
        {
            using var lease = new FileStream(Path.Combine(source, "session.lock"), FileMode.Open,
                FileAccess.ReadWrite, FileShare.ReadWrite);
            lease.Lock(0, 1);
            var result = Write(active, new { op = "handover_installed_account", source, target = root,
                source_vault = Path.Combine(source, "credentials.dpapi"),
                target_vault = Path.Combine(root, "telegram-credentials.dpapi") });
            var snapshot = TelegramWindow.Open(active, root, existing: true);
            var merge = Write(active, new { op = "migrate_flutter_data_file",
                source = result.GetProperty("settings").GetString(),
                root = Path.Combine(root, "telegram"), expected_account = result.GetProperty("account").GetString() });
            return (snapshot, count: merge.GetProperty("library_entries").GetInt64());
        });
        if (closed) return;
        ApplyTelegramSnapshot(imported.snapshot);
        ApplySyncPreferences(active);
        message.Text = $"Flutter account recovered. {imported.count} library entries added.";
    }

    private async Task RestorePreferences(bool migrate = false)
    {
        var active = session ?? throw new InvalidOperationException();
        var picker = new FileOpenPicker();
        picker.FileTypeFilter.Add(".json");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        var file = await picker.PickSingleFileAsync();
        if (file == null || closed) return;
        var sourcePath = migrate && Path.IsPathFullyQualified(file.Path) ? file.Path : null;
        var backup = sourcePath == null ? await ReadBackup(file, 8 * 1024 * 1024) : null;
        var current = await Task.Run(() =>
        {
            var generation = active.Query(new { op = "state" }).GetProperty("generation").GetUInt64();
            var libraryRoot = Path.Combine(root, "telegram");
            var expectedAccount = migrate
                ? active.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString() : null;
            JsonElement result;
            if (sourcePath != null)
                result = active.Command(generation, new { op = "migrate_flutter_data_file", source = sourcePath,
                    root = libraryRoot, expected_account = expectedAccount });
            else if (migrate)
                result = active.Command(generation, new { op = "migrate_flutter_data", text = backup,
                    root = libraryRoot, expected_account = expectedAccount });
            else
                result = active.Command(generation, new { op = "restore_preference_backup", text = backup });
            return (Imported: result.GetProperty("imported").GetInt32(),
                Library: migrate ? result.GetProperty("library_entries").GetInt64() : 0,
                Preferences: active.Query(new { op = "preferences" }));
        });
        if (closed) return;
        volume.Value = current.Preferences.GetProperty("volume").GetDouble();
        ApplyRepeat(current.Preferences);
        message.Text = migrate ? $"Flutter data imported. {current.Library} library entries added."
            : $"{current.Imported} preferences restored.";
    }

    private async Task UndoPreferenceRestore()
    {
        var active = session ?? throw new InvalidOperationException();
        var result = await Task.Run(() =>
        {
            var change = Write(active, new { op = "undo_preference_restore" });
            return (Undone: change.GetProperty("undone").GetInt32(),
                Preferences: active.Query(new { op = "preferences" }));
        });
        if (closed) return;
        volume.Value = result.Preferences.GetProperty("volume").GetDouble();
        ApplyRepeat(result.Preferences);
        message.Text = result.Undone == 0 ? "No restored preferences to undo." : $"{result.Undone} restored preferences reverted.";
    }

    private async Task ChangeVideoHistory(bool importing)
    {
        var active = session ?? throw new InvalidOperationException();
        string? account = active.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString();
        if (account == null)
        {
            message.Text = "Connect the Telegram account that owns the video history.";
            return;
        }
        string? text = null;
        if (importing)
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".json");
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
            var file = await picker.PickSingleFileAsync();
            if (file == null || closed) return;
            text = await ReadBackup(file);
        }
        var result = await Task.Run(() => importing
            ? Write(active, new { op = "import_video_history", text, expected_account = account })
            : Write(active, new { op = "undo_video_history_import", expected_account = account }));
        if (closed) return;
        var verb = importing ? "imported" : "removed";
        message.Text = $"{result.GetProperty("recent").GetInt32()} history entries and {result.GetProperty("watched").GetInt32()} watched markers {verb}.";
    }

    private async Task ChangeMusicCollections(string action)
    {
        var active = session ?? throw new InvalidOperationException();
        var account = active.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString();
        if (account == null)
        {
            message.Text = "Connect the Telegram account that owns the music collections.";
            return;
        }
        string telegramRoot = Path.Combine(root, "telegram");
        var handle = WinRT.Interop.WindowNative.GetWindowHandle(this);
        if (action == "export")
        {
            var picker = new FileSavePicker { SuggestedFileName = "Auralis-music-collections" };
            picker.FileTypeChoices.Add("Auralis backup", new List<string> { ".json" });
            WinRT.Interop.InitializeWithWindow.Initialize(picker, handle);
            var target = await picker.PickSaveFileAsync();
            if (target == null || closed) return;
            var stamp = DateTime.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", System.Globalization.CultureInfo.InvariantCulture);
            var result = await Task.Run(() => active.Query(new { op = "export_music_collections",
                root = telegramRoot, expected_account = account, created_at = stamp }));
            await FileIO.WriteTextAsync(target, result.GetProperty("text").GetString()!);
            if (!closed) message.Text = "Playlists and favorites exported.";
            return;
        }
        string? text = null;
        if (action == "import")
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".json");
            WinRT.Interop.InitializeWithWindow.Initialize(picker, handle);
            var source = await picker.PickSingleFileAsync();
            if (source == null || closed) return;
            text = await ReadBackup(source);
        }
        var change = await Task.Run(() => text == null
            ? Write(active, new { op = "undo_music_collections_import", root = telegramRoot, expected_account = account })
            : Write(active, new { op = "import_music_collections", root = telegramRoot, expected_account = account, text }));
        if (closed) return;
        if (change.TryGetProperty("changed_since_import", out var edited) && edited.GetBoolean())
        {
            message.Text = "The music collections were edited after the import. Undo would remove those edits.";
            return;
        }
        string verb = action == "undo" ? "removed" : "added";
        message.Text = $"{change.GetProperty("playlists").GetInt32()} playlists, {change.GetProperty("favorites").GetInt32()} favorites, and {change.GetProperty("items").GetInt32()} playlist entries {verb}.";
    }

    private static async Task<string> ReadBackup(StorageFile file, int limit = 8 * 1024 * 1024)
    {
        using var input = await file.OpenStreamForReadAsync();
        using var content = new MemoryStream();
        var buffer = new byte[8192];
        for (int count; (count = await input.ReadAsync(buffer.AsMemory())) != 0;)
        {
            if (content.Length + count > limit) throw new InvalidDataException();
            content.Write(buffer, 0, count);
        }
        return new System.Text.UTF8Encoding(false, true).GetString(content.ToArray()).TrimStart('\uFEFF');
    }

    private async Task CheckUpdates()
    {
        var active = session ?? throw new InvalidOperationException();
        using var client = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false })
        {
            Timeout = TimeSpan.FromSeconds(15)
        };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Auralis-Standalone");
        using var response = await client.GetAsync("https://api.github.com/repos/Chowdhury-Siam/Auralis/releases/latest",
            HttpCompletionOption.ResponseHeadersRead);
        response.EnsureSuccessStatusCode();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        using var input = await response.Content.ReadAsStreamAsync(timeout.Token);
        using var content = new MemoryStream();
        byte[] buffer = new byte[8192];
        int size;
        while ((size = await input.ReadAsync(buffer.AsMemory(), timeout.Token)) != 0)
        {
            if (content.Length + size > 2 * 1024 * 1024) throw new InvalidDataException();
            content.Write(buffer, 0, size);
        }
        using var document = JsonDocument.Parse(content.ToArray());
        var selection = await Task.Run(() => active.Query(new { op = "standalone_update", platform = "windows_x64",
            release = document.RootElement }).GetProperty("update"));
        if (closed) return;
        if (selection.ValueKind == JsonValueKind.Null)
        {
            message.Text = "No standalone Windows update is available.";
            return;
        }
        var dialog = new ContentDialog { XamlRoot = ((FrameworkElement)Content).XamlRoot,
            Title = $"Auralis {selection.GetProperty("version").GetString()}",
            Content = "A standalone installer is available.", PrimaryButtonText = "Download",
            CloseButtonText = "Close" };
        if (await dialog.ShowAuralisAsync() != ContentDialogResult.Primary || closed) return;
        message.Text = "Downloading and verifying the installer…";
        var location = await DownloadUpdate(active, client, selection);
        if (closed) return;
        message.Text = "Installer downloaded and verified.";
        var ready = new ContentDialog
        {
            XamlRoot = ((FrameworkElement)Content).XamlRoot,
            Title = "Auralis update downloaded",
            Content = "The installer passed verification. Auralis will close to install the update.",
            PrimaryButtonText = "Install update",
            SecondaryButtonText = "Show in folder",
            CloseButtonText = "Later",
        };
        var choice = await ready.ShowAuralisAsync();
        if (closed) return;
        if (choice == ContentDialogResult.Primary)
        {
            var installer = new System.Diagnostics.ProcessStartInfo(location) { UseShellExecute = true };
            installer.ArgumentList.Add("/AURALISUPDATE=1");
            installer.ArgumentList.Add($"/AURALISPID={Environment.ProcessId}");
            using var process = System.Diagnostics.Process.Start(installer);
            if (process != null) { Close(); return; }
        }
        if (choice != ContentDialogResult.None)
            await Windows.System.Launcher.LaunchFolderAsync(await StorageFolder.GetFolderFromPathAsync(Path.GetDirectoryName(location)!));
    }

    private async Task<string> DownloadUpdate(AuralisSession active, HttpClient client, JsonElement selection)
    {
        var url = new Uri(selection.GetProperty("url").GetString()!);
        var fileName = Path.GetFileName(url.AbsolutePath);
        var size = selection.GetProperty("size").GetInt64();
        var sha256 = selection.GetProperty("sha256").GetString();
        string folder = Path.Combine(root, "updates", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(folder);
        var path = Path.Combine(folder, fileName);
        bool verified = false;
        using var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(10));
        try
        {
            for (int redirect = 0; redirect < 6; redirect++)
            {
                if (url.Scheme != Uri.UriSchemeHttps || !url.IsDefaultPort || url.UserInfo.Length != 0 ||
                    url.Host is not ("github.com" or "release-assets.githubusercontent.com" or "objects.githubusercontent.com"))
                    throw new InvalidDataException();
                using var response = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, timeout.Token);
                if ((int)response.StatusCode is 301 or 302 or 303 or 307 or 308)
                {
                    url = new Uri(url, response.Headers.Location ?? throw new InvalidDataException());
                    continue;
                }
                response.EnsureSuccessStatusCode();
                if (response.Content.Headers.ContentLength is long length && length != size)
                    throw new InvalidDataException();
                await using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536, true))
                await using (var input = await response.Content.ReadAsStreamAsync(timeout.Token))
                {
                    var buffer = new byte[65536];
                    long total = 0;
                    int read;
                    while ((read = await input.ReadAsync(buffer.AsMemory(), timeout.Token)) != 0)
                    {
                        total += read;
                        if (total > size) throw new InvalidDataException();
                        await output.WriteAsync(buffer.AsMemory(0, read), timeout.Token);
                    }
                }
                await Task.Run(() => active.Query(new { op = "verify_update_artifact", path, size, sha256 }));
                verified = true;
                return path;
            }
            throw new InvalidDataException();
        }
        finally
        {
            if (!verified)
            {
                File.Delete(path);
                Directory.Delete(folder);
            }
        }
    }

    private async Task EditMediaDetails()
    {
        if (session is not { } active || activityMedia is not { } media) return;
        var serial = activitySerial;
        var xamlRoot = ((FrameworkElement)Content).XamlRoot;
        var existing = active.Query(new { op = "media_metadata", id = media.Id, telegram = media.Telegram,
            video = media.Video, expected_account = media.Account }).GetProperty("record");
        var title = new TextBox { Header = "Title", MaxLength = 256,
            Text = existing.ValueKind == JsonValueKind.Object ? existing.GetProperty("title").GetString() : media.Title };
        var year = new TextBox { Header = "Release year", MaxLength = 4 };
        var token = new PasswordBox { Header = "TMDB read token", MaxLength = 4096 };
        var form = new StackPanel { Spacing = 8 };
        form.Children.Add(title);
        form.Children.Add(year);
        var remember = new CheckBox { Content = "Remember token for automatic artwork" };
        if (media.Video)
        {
            form.Children.Add(token);
            form.Children.Add(remember);
            var useSynced = new CheckBox { Content = "Use synced TMDB token" };
            useSynced.Checked += (_, _) => { token.Password = ""; token.Header = "Sync passphrase"; token.MaxLength = 1024; };
            useSynced.Unchecked += (_, _) => { token.Password = ""; token.Header = "TMDB read token"; token.MaxLength = 4096; };
            form.Children.Add(useSynced);
            token.Tag = useSynced;
            var forget = new Button { Content = "Forget saved TMDB token" };
            forget.Click += async (_, _) =>
            {
                try
                {
                    await Task.Run(() => Write(active, new { op = "set_windows_tmdb_token", path = TmdbVault, token = (string?)null }));
                    forget.IsEnabled = false;
                }
                catch (AuralisException) { message.Text = "Could not remove the saved TMDB token."; }
            };
            form.Children.Add(forget);
        }
        if (media is { Telegram: true, Video: true, Account: { } account } &&
            long.TryParse(media.Id.Split(':')[0], out long chat))
        {
            var pins = active.Query(new { op = "video_season_pins", chat, expected_account = account });
            var season = new NumberBox { Header = "Pinned season", Minimum = 1, Maximum = 999,
                Value = pins.TryGetProperty(media.Id, out var pinnedSeason) ? pinnedSeason.GetInt32() : double.NaN };
            var pin = new Button { Content = "Pin Season" };
            var clear = new Button { Content = "Clear Season Override" };
            async Task SavePin(int? number)
            {
                if (activitySerial != serial || closed) return;
                try
                {
                    await Task.Run(() => Write(active, new { op = "set_video_season_pin", id = media.Id,
                        expected_account = account, season = number }));
                    message.Text = number.HasValue ? $"Episode pinned to season {number}." : "Season override cleared.";
                }
                catch (AuralisException) { message.Text = "The season override could not be saved."; }
            }
            pin.Click += async (_, _) =>
            {
                if (double.IsFinite(season.Value) && season.Value == Math.Truncate(season.Value))
                    await SavePin((int)season.Value);
            };
            clear.Click += async (_, _) => { await SavePin(null); season.Value = double.NaN; };
            form.Children.Add(season);
            form.Children.Add(pin);
            form.Children.Add(clear);
        }
        var dialog = new ContentDialog { XamlRoot = xamlRoot, Title = "Media Details", Content = form,
            PrimaryButtonText = "Save Title", SecondaryButtonText = media.Video ? "Search TMDB" : "Clear Override",
            CloseButtonText = "Cancel" };
        var choice = await dialog.ShowAuralisAsync();
        if (choice == ContentDialogResult.None || closed || activitySerial != serial) return;
        int? releaseYear = int.TryParse(year.Text, out int parsed) ? parsed : null;
        object? record = new { title = title.Text.Trim(), year = releaseYear };
        if (choice == ContentDialogResult.Secondary)
        {
            record = null;
            if (media.Video)
            {
                var entered = token.Password;
                token.Password = "";
                var fromSync = (token.Tag as CheckBox)?.IsChecked == true;
                var owner = fromSync ? active.Query(new { op = "worker_state" }).GetProperty("owner").GetString() : null;
                if (fromSync && owner == null) { message.Text = "Connect Online Sync first."; return; }
                var credential = fromSync ? await Task.Run(() => NativeAccountBackup.SyncedTmdb(active, entered))
                    : entered.Length > 0 ? entered : ReadTmdbToken(active);
                if (fromSync)
                    await Task.Run(() => Write(active, new { op = "set_windows_tmdb_token", path = TmdbVault,
                        token = credential, expected_worker = owner }));
                if (credential is null) { message.Text = "Enter a TMDB read token."; return; }
                var matches = await FindTmdbMatches(active, title.Text, releaseYear, credential);
                if (closed || activitySerial != serial) return;
                if (!fromSync && remember.IsChecked == true && entered.Length > 0)
                    await Task.Run(() => Write(active, new { op = "set_windows_tmdb_token", path = TmdbVault, token = credential }));
                var candidates = matches.GetProperty("matches").EnumerateArray()
                    .Select(match => match.GetProperty("record")).ToArray();
                if (candidates.Length == 0) { message.Text = "No matching catalogue entries."; return; }
                var options = new ListView { ItemsSource = candidates.Select(match => match.GetProperty("title").GetString() +
                    (match.GetProperty("year").ValueKind == JsonValueKind.Number && match.GetProperty("year").TryGetInt32(out var value) ? $" · {value}" : "")).ToArray(),
                    SelectedIndex = 0 };
                var select = new ContentDialog { XamlRoot = xamlRoot, Title = "Select Catalogue Entry", Content = options,
                    PrimaryButtonText = "Use Selection", CloseButtonText = "Cancel" };
                if (await select.ShowAuralisAsync() != ContentDialogResult.Primary || options.SelectedIndex < 0
                    || closed || activitySerial != serial) return;
                record = candidates[options.SelectedIndex];
            }
        }
        await Task.Run(() => Write(active, new { op = "set_media_metadata", id = media.Id,
            telegram = media.Telegram, video = media.Video, expected_account = media.Account, record }));
        if (record is JsonElement provider && provider.GetProperty("tmdb_id").TryGetUInt64(out var tmdbId))
        {
            try
            {
                var state = active.Query(new { op = "media_metadata", id = media.Id, telegram = media.Telegram,
                    video = media.Video, expected_account = media.Account });
                if (state.GetProperty("poster_url").GetString() is { } address)
                {
                    var data = await NativeWorker.Poster(address);
                    await Task.Run(() => Write(active, new { op = "set_provider_artwork", id = media.Id,
                        telegram = media.Telegram, video = media.Video, expected_account = media.Account,
                        tmdb_id = tmdbId, data }));
                }
            }
            catch (Exception) { }
        }
        await ReadArtwork(media, serial);
        await ReadMediaDetails(media, serial);
    }

    private string? ReadTmdbToken(AuralisSession active) =>
        active.Query(new { op = "windows_tmdb_token", path = TmdbVault }).GetProperty("token").GetString();

    internal static async Task<JsonElement> FindTmdbMatches(AuralisSession active, string title, int? year, string token)
    {
        if (token.Length is < 1 or > 4096 || token.Any(ch => !char.IsAsciiLetterOrDigit(ch) && !"-_.".Contains(ch)))
            throw new InvalidDataException();
        var plan = active.Query(new { op = "metadata_lookup", title });
        var (status, response) = await NativeWorker.Send(JsonSerializer.SerializeToElement(new { method = "GET",
            url = plan.GetProperty("url").GetString(), body = (object?)null, token }));
        if (status != 200) throw new HttpRequestException("TMDB rejected the request.");
        var matches = active.Query(new { op = "metadata_matches", title, year, response });
        var automatic = matches.GetProperty("automatic");
        if (automatic.ValueKind != JsonValueKind.Object)
        {
            try
            {
                var (animeStatus, anime) = await NativeWorker.Send(plan.GetProperty("anime"));
                if (animeStatus == 200)
                {
                    matches = active.Query(new { op = "metadata_matches", title, year, response, anime });
                    automatic = matches.GetProperty("automatic");
                    if (matches.GetProperty("alternate_url").GetString() is { } alias)
                    {
                        var (aliasStatus, alternate) = await NativeWorker.Send(JsonSerializer.SerializeToElement(new {
                            method = "GET", url = alias, body = (object?)null, token }));
                        if (aliasStatus == 200)
                        {
                            matches = active.Query(new { op = "metadata_matches", title, year, response, anime, alternate });
                            automatic = matches.GetProperty("automatic");
                        }
                    }
                }
            }
            catch (HttpRequestException) { }
            catch (OperationCanceledException) { }
            if (automatic.ValueKind != JsonValueKind.Object) return matches;
        }
        var record = automatic.GetProperty("record");
        var seasonUrl = active.Query(new { op = "metadata_season", record }).GetProperty("url").GetString();
        if (seasonUrl is null) return matches;
        var (seasonStatus, season) = await NativeWorker.Send(JsonSerializer.SerializeToElement(new {
            method = "GET", url = seasonUrl, body = (object?)null, token }));
        if (seasonStatus != 200) return matches;
        var resolved = active.Query(new { op = "metadata_season", record, response = season });
        var id = record.GetProperty("tmdb_id").GetUInt64();
        return JsonSerializer.SerializeToElement(new { automatic = resolved,
            matches = matches.GetProperty("matches").EnumerateArray().Select(entry =>
                entry.GetProperty("record").GetProperty("tmdb_id").GetUInt64() == id ? resolved : entry).ToArray() });
    }

    private async Task ReconcileVideoArtwork(AuralisSession active, ActivityMedia media, long serial)
    {
        var generation = active.Query(new { op = "state" }).GetProperty("generation").GetUInt64();
        var query = new { op = "media_metadata", id = media.Id, telegram = media.Telegram,
            video = true, expected_account = media.Account };
        var metadata = active.Query(query);
        if (metadata.GetProperty("record").ValueKind != JsonValueKind.Object)
        {
            var token = ReadTmdbToken(active);
            if (token is null) return;
            var claim = active.Command(generation, new { op = "claim_automatic_metadata", id = media.Id,
                telegram = media.Telegram, expected_account = media.Account, now_ms = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() });
            if (!claim.GetProperty("claimed").GetBoolean()) return;
            var candidate = (await FindTmdbMatches(active, media.Title, null, token)).GetProperty("automatic");
            if (closed || serial != activitySerial || candidate.ValueKind != JsonValueKind.Object) return;
            active.Command(generation, new { op = "set_media_metadata", id = media.Id, telegram = media.Telegram,
                video = true, expected_account = media.Account, record = candidate.GetProperty("record"), only_missing = true });
            metadata = active.Query(query);
            await ReadMediaDetails(media, serial);
        }
        if (metadata.GetProperty("poster_url").GetString() is not { } address) return;
        var data = await NativeWorker.Poster(address);
        if (closed || serial != activitySerial) return;
        active.Command(generation, new { op = "set_provider_artwork", id = media.Id, telegram = media.Telegram,
            video = true, expected_account = media.Account, tmdb_id = metadata.GetProperty("record").GetProperty("tmdb_id").GetUInt64(),
            poster_url = address, data });
    }

    private async Task ReadMediaDetails(ActivityMedia media, long serial)
    {
        if (session is not { } active) return;
        try
        {
            var state = await Task.Run(() => active.Query(new { op = "media_metadata", id = media.Id,
                telegram = media.Telegram, video = media.Video, expected_account = media.Account }));
            if (closed || serial != activitySerial) return;
            var record = state.GetProperty("record");
            nowPlaying.Text = record.ValueKind == JsonValueKind.Object ? record.GetProperty("title").GetString() : media.Title;
        }
        catch (AuralisException) { }
    }

    private async Task ShowAudioProfile()
    {
        if (session is not { } active) return;
        var plan = active.Query(new { op = "audio_profile" });
        var profile = plan.GetProperty("profile");
        var bands = plan.GetProperty("bands_hz").EnumerateArray().Select(item => item.GetInt32()).ToArray();
        var gains = profile.GetProperty("gains_db").EnumerateArray().Select(item => item.GetInt32()).ToArray();
        var settings = new StackPanel { Spacing = 6 };
        var sliders = bands.Select((frequency, index) => new Slider { Header = $"{frequency} Hz",
            Minimum = -12, Maximum = 12, StepFrequency = 1, Value = gains[index] }).ToArray();
        foreach (var slider in sliders) settings.Children.Add(slider);
        var preamp = new Slider { Header = "Preamp (dB)", Minimum = -18, Maximum = 6,
            StepFrequency = 1, Value = profile.GetProperty("preamp_db").GetInt32() };
        settings.Children.Add(preamp);
        var mode = new ComboBox { Header = "ReplayGain", ItemsSource = new[] { "off", "track", "album" },
            SelectedItem = profile.GetProperty("normalize").GetString() };
        settings.Children.Add(mode);
        var limiter = new CheckBox { Content = "Peak limiter", IsChecked = profile.GetProperty("limit_peaks").GetBoolean() };
        settings.Children.Add(limiter);
        var dialog = new ContentDialog { XamlRoot = ((FrameworkElement)Content).XamlRoot, Title = "Audio Processing",
            Content = new ScrollViewer { Content = settings, MaxHeight = 500 }, PrimaryButtonText = "Apply", CloseButtonText = "Cancel" };
        if (await dialog.ShowAuralisAsync() != ContentDialogResult.Primary) return;
        var updated = new { gains_db = sliders.Select(slider => (int)Math.Round(slider.Value)).ToArray(),
            preamp_db = (int)Math.Round(preamp.Value), normalize = mode.SelectedItem as string ?? "off",
            limit_peaks = limiter.IsChecked == true };
        await Task.Run(() => Write(active, new { op = "set_audio_profile", profile = updated }));
    }

    private async Task ChangeArtwork(bool remove)
    {
        if (session is not { } active || activityMedia is not { } media) return;
        var serial = activitySerial;
        string? data = null;
        if (!remove)
        {
            var picker = new FileOpenPicker();
            foreach (var ext in new[] { ".png", ".jpg", ".jpeg" }) picker.FileTypeFilter.Add(ext);
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
            var file = await picker.PickSingleFileAsync();
            if (file == null || closed || serial != activitySerial) return;
            using var input = await file.OpenStreamForReadAsync();
            var bytes = new byte[512 * 1024 + 1];
            int length = await input.ReadAtLeastAsync(bytes, bytes.Length, throwIfEndOfStream: false);
            if (length == bytes.Length) throw new InvalidDataException();
            data = Convert.ToBase64String(bytes, 0, length);
        }
        await Task.Run(() => Write(active, new { op = "set_artwork", id = media.Id, telegram = media.Telegram,
            video = media.Video, expected_account = media.Account, data }));
        await ReadArtwork(media, serial);
    }

    private async Task ReadArtwork(ActivityMedia media, long serial)
    {
        if (session is not { } active) return;
        try
        {
            var request = new { op = "artwork", id = media.Id, telegram = media.Telegram,
                video = media.Video, expected_account = media.Account };
            var result = await Task.Run(() => active.Query(request));
            if (closed || serial != activitySerial) return;
            var artwork = result.GetProperty("artwork");
            if (result.TryGetProperty("compressed", out var compressed) && compressed.GetString() is { } encoded)
            {
                try
                {
                    var bytes = NativeAccountBackup.DecodePortable(encoded, 512 * 1024);
                    artwork = active.Query(new { op = "validate_artwork", data = Convert.ToBase64String(bytes) });
                }
                catch (Exception error) when (error is InvalidDataException or AuralisException or FormatException) { }
            }
            if (media.Video && artwork.ValueKind != JsonValueKind.Object)
            {
                await ReconcileVideoArtwork(active, media, serial);
                if (closed || serial != activitySerial) return;
                artwork = active.Query(request).GetProperty("artwork");
            }
            if (!media.Video && artwork.ValueKind != JsonValueKind.Object && artworkPath is { } path)
            {
                var file = await StorageFile.GetFileFromPathAsync(path);
                using var thumbnail = await file.GetThumbnailAsync(Windows.Storage.FileProperties.ThumbnailMode.MusicView, 256,
                    Windows.Storage.FileProperties.ThumbnailOptions.UseCurrentScale);
                if (thumbnail?.Type == Windows.Storage.FileProperties.ThumbnailType.Image && thumbnail.Size <= 512 * 1024)
                {
                    using var input = thumbnail.GetInputStreamAt(0);
                    using var reader = new Windows.Storage.Streams.DataReader(input);
                    var count = await reader.LoadAsync((uint)thumbnail.Size);
                    var embeddedBytes = new byte[count];
                    reader.ReadBytes(embeddedBytes);
                    if (!closed && serial == activitySerial)
                        artwork = active.Query(new { op = "validate_artwork", data = Convert.ToBase64String(embeddedBytes) });
                }
            }
            if (closed || serial != activitySerial) return;
            if (artwork.ValueKind != JsonValueKind.Object)
            {
                coverArtwork.Source = null;
                coverArtwork.Visibility = Visibility.Collapsed;
                NativeChrome.ApplyPalette(null);
                return;
            }
            var artworkBytes = Convert.FromBase64String(artwork.GetProperty("data").GetString()!);
            using var bytes = new MemoryStream(artworkBytes);
            using var input = bytes.AsRandomAccessStream();
            var image = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage { DecodePixelWidth = 256 };
            await image.SetSourceAsync(input);
            if (closed || serial != activitySerial) return;
            coverArtwork.Source = image;
            coverArtwork.Visibility = Visibility.Visible;
            var palette = await NativeArtworkPalette.FromArtwork(artworkBytes);
            if (!closed && serial == activitySerial) NativeChrome.ApplyPalette(palette);
        }
        catch (Exception) { if (!closed && serial == activitySerial) {
            coverArtwork.Visibility = Visibility.Collapsed; NativeChrome.ApplyPalette(null);
        } }
    }

    private bool RoomRecovering() => room.ValueKind == JsonValueKind.Object
        && room.TryGetProperty("recovering", out var recovery) && recovery.GetBoolean();

    private bool RoomActive() => room.ValueKind == JsonValueKind.Object && room.GetProperty("active").GetBoolean();

    private async Task ShowRoom()
    {
        roomDialogOpen = true;
        try { await ShowRoomDialog(); }
        finally { roomDialogOpen = false; }
    }

    private async Task ShowRoomDialog()
    {
        var xamlRoot = ((FrameworkElement)Content).XamlRoot;
        if (session is not { } active) return;
        var panel = new StackPanel { Spacing = 8 };
        if (RoomRecovering())
        {
            message.Text = "Reconnecting to Listen Together…";
            return;
        }
        if (!RoomActive())
        {
            if (!active.Query(new { op = "worker_state" }).GetProperty("signed_in").GetBoolean())
            {
                message.Text = "Connect Online Sync and Telegram to join a room.";
                return;
            }
            var name = new TextBox { Header = "Display name", MaxLength = 40 };
            var link = new TextBox { Header = "Room invitation" };
            panel.Children.Add(name);
            panel.Children.Add(link);
            var join = new ContentDialog { XamlRoot = xamlRoot, Title = "Listen Together", Content = panel,
                PrimaryButtonText = "Join Room", SecondaryButtonText = "Create Room", CloseButtonText = "Cancel" };
            var result = await join.ShowAuralisAsync();
            if (result == ContentDialogResult.Primary)
                await UpdateRoom(new { action = "join", name = name.Text, invite = link.Text });
            else if (result == ContentDialogResult.Secondary)
                await UpdateRoom(new { action = "create", name = name.Text });
            return;
        }

        panel.Children.Add(new TextBox { Header = "Room invitation", Text = room.GetProperty("invite").GetString(),
            IsReadOnly = true });
        if (room.GetProperty("channel_link").GetString() is { } channelLink)
            panel.Children.Add(new HyperlinkButton { Content = "Open Telegram Channel", NavigateUri = new Uri(channelLink) });
        if (room.TryGetProperty("private_channel", out var privateChannel) && privateChannel.GetBoolean()
            && room.GetProperty("track").GetProperty("id").GetString() is { } privateTrack)
        {
            var enroll = new Button { Content = "Join Telegram Channel Temporarily" };
            enroll.Click += async (_, _) =>
            {
                enroll.IsEnabled = false;
                try
                {
                    await ChangeRoomChannel(privateTrack);
                    enroll.Content = "Telegram channel access ready";
                }
                catch (Exception)
                {
                    message.Text = "Temporary enrollment failed. You can open the invitation in Telegram.";
                    enroll.IsEnabled = true;
                }
            };
            panel.Children.Add(enroll);
        }
        var dialog = new ContentDialog { XamlRoot = xamlRoot, Title = "Listen Together",
            Content = panel, CloseButtonText = "Close", SecondaryButtonText = "Leave Room" };
        if (room.TryGetProperty("bot_available", out var botAvailable) && botAvailable.GetBoolean())
        {
            var requested = room.GetProperty("bot_requested").GetBoolean();
            var delivery = new Button { Content = requested ? "Telegram bot delivery requested" : "Request Telegram bot delivery",
                IsEnabled = !requested };
            delivery.Click += async (_, _) =>
            {
                try
                {
                    var proof = Convert.ToBase64String(System.Security.Cryptography.RandomNumberGenerator.GetBytes(24))
                        .Replace('+', '-').Replace('/', '_');
                    await UpdateRoom(new { action = "request_bot", proof });
                    delivery.Content = "Telegram bot delivery requested";
                    delivery.IsEnabled = false;
                }
                catch (Exception) { message.Text = "The bot delivery request could not be sent."; }
            };
            panel.Children.Add(delivery);
        }
        var member = room.GetProperty("member");
        if (member.ValueKind == JsonValueKind.Object)
        {
            var permissions = member.GetProperty("permissions").EnumerateArray().Select(item => item.GetString()).ToHashSet();
            if (member.GetProperty("host").GetBoolean()) dialog.PrimaryButtonText = "Manage Participants";
            foreach (var (control, label) in new[] { ("play", "Play"), ("pause", "Pause"), ("skip", "Skip") })
            {
                if (!permissions.Contains(control)) continue;
                var button = new Button { Content = label };
                button.Click += async (_, _) =>
                {
                    try { await UpdateRoom(new { action = "control", control }); }
                    catch (Exception) { message.Text = "The room command could not be sent."; }
                };
                panel.Children.Add(button);
            }
            if (permissions.Contains("seek") && room.GetProperty("track").ValueKind == JsonValueKind.Object)
            {
                foreach (var (label, offset) in new[] { ("Back 10 s", -10000L), ("Forward 10 s", 10000L) })
                {
                    var seek = new Button { Content = label };
                    seek.Click += async (_, _) =>
                    {
                        try
                        {
                            if (!RoomActive()) return;
                            var playback = room.GetProperty("playback");
                            var duration = playback.GetProperty("snapshot").GetProperty("duration_ms").GetInt64();
                            var position = Math.Clamp(playback.GetProperty("position_ms").GetInt64() + offset,
                                0, duration > 0 ? duration : 86_400_000);
                            await UpdateRoom(new { action = "control", control = "seek", position_ms = position });
                        }
                        catch (Exception) { message.Text = "The room seek could not be sent."; }
                    };
                    panel.Children.Add(seek);
                }
            }
            if (permissions.Contains("queue"))
            {
                var bot = room.GetProperty("delivery_bot").GetString();
                if (bot == null)
                {
                    var input = new PasswordBox { Header = "Bot token", MaxLength = 150 };
                    var connect = new Button { Content = "Connect Room Delivery Bot" };
                    connect.Click += async (_, _) =>
                    {
                        try
                        {
                            var token = input.Password.Trim();
                            input.Password = "";
                            await UpdateRoom(new { action = "configure_bot", token });
                            var name = room.GetProperty("delivery_bot").GetString();
                            if (name != null)
                            {
                                connect.Content = $"Connected @{name}";
                                connect.IsEnabled = false;
                                input.IsEnabled = false;
                            }
                        }
                        catch (Exception) { message.Text = "The delivery bot could not be connected."; }
                    };
                    panel.Children.Add(new TextBlock { Text = "Add the bot to the source channel before queuing a song.",
                        TextWrapping = TextWrapping.Wrap });
                    panel.Children.Add(input);
                    panel.Children.Add(connect);
                }
                else
                {
                    var disconnect = new Button { Content = $"Disconnect @{bot}" };
                    disconnect.Click += async (_, _) =>
                    {
                        try
                        {
                            await UpdateRoom(new { action = "configure_bot", token = (string?)null });
                            disconnect.IsEnabled = false;
                        }
                        catch (Exception) { message.Text = "The delivery bot could not be disconnected."; }
                    };
                    panel.Children.Add(disconnect);
                }
            }
            if (permissions.Contains("queue") && activityMedia is { Telegram: true, Video: false } media)
            {
                var channel = new TextBox { Header = "Telegram username or private invite (optional)", MaxLength = 128 };
                panel.Children.Add(channel);
                var queueSong = new Button { Content = "Queue Current Song" };
                queueSong.Click += async (_, _) =>
                {
                    try
                    {
                        var link = channel.Text.Trim();
                        var privateLink = link.StartsWith("https://", StringComparison.Ordinal);
                        await UpdateRoom(new { action = "queue", id = media.Id, title = media.Title,
                            artist = media.Artist, duration_ms = mpvStatus?.Duration ?? 0, play = false,
                            username = privateLink || link.Length == 0 ? null : link,
                            invite = privateLink ? link : null });
                    }
                    catch (Exception) { message.Text = "The song could not be queued in the room."; }
                };
                panel.Children.Add(queueSong);
            }
        }
        switch (await dialog.ShowAuralisAsync())
        {
            case ContentDialogResult.Secondary:
                await UpdateRoom(new { action = "leave" });
                break;
            case ContentDialogResult.Primary:
                await ManageRoomParticipants();
                break;
        }
    }

    private async Task ManageRoomParticipants()
    {
        if (!RoomActive()) return;
        var members = room.GetProperty("members").EnumerateArray()
            .Where(member => !member.GetProperty("host").GetBoolean()).ToArray();
        if (members.Length == 0)
        {
            message.Text = "No participants to manage.";
            return;
        }
        var picker = new ComboBox { Header = "Participant",
            ItemsSource = members.Select(member => member.GetProperty("name").GetString()).ToArray() };
        var flags = new[] { "play", "pause", "seek", "skip", "queue" }.Select(permission =>
            new CheckBox { Content = char.ToUpperInvariant(permission[0]) + permission[1..], Tag = permission }).ToArray();
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(picker);
        foreach (var flag in flags) panel.Children.Add(flag);
        picker.SelectionChanged += (_, _) =>
        {
            if (picker.SelectedIndex < 0) return;
            var permissions = members[picker.SelectedIndex].GetProperty("permissions").EnumerateArray()
                .Select(permission => permission.GetString()).ToHashSet();
            foreach (var flag in flags) flag.IsChecked = permissions.Contains((string)flag.Tag);
        };
        picker.SelectedIndex = 0;
        var xamlRoot = ((FrameworkElement)Content).XamlRoot;
        var dialog = new ContentDialog { XamlRoot = xamlRoot, Title = "Manage Listen Together Participants",
            Content = panel, PrimaryButtonText = "Apply Permissions", SecondaryButtonText = "Remove Participant",
            CloseButtonText = "Cancel" };
        var result = await dialog.ShowAuralisAsync();
        if (picker.SelectedIndex < 0 || !RoomActive()) return;
        var target = members[picker.SelectedIndex];
        var member_id = target.GetProperty("id").GetString();
        if (result == ContentDialogResult.Primary)
        {
            var permissions = flags.Where(flag => flag.IsChecked == true).Select(flag => (string)flag.Tag).ToArray();
            await UpdateRoom(new { action = "permissions", member_id, permissions });
        }
        else if (result == ContentDialogResult.Secondary)
        {
            var confirm = new ContentDialog { XamlRoot = xamlRoot,
                Title = $"Remove {target.GetProperty("name").GetString()}?",
                Content = "The invitation link will change.",
                PrimaryButtonText = "Remove", CloseButtonText = "Cancel" };
            if (await confirm.ShowAuralisAsync() == ContentDialogResult.Primary)
                await UpdateRoom(new { action = "remove", member_id });
        }
    }

    private async Task ChangeRoomChannel(string? id)
    {
        if (closed || session is not { } active) return;
        var generation = active.Query(new { op = "state" }).GetProperty("generation").GetUInt64();
        var plan = await Task.Run(() => active.Command(generation, new { op = "desktop_room_channel", id }));
        if (!plan.TryGetProperty("lease", out var value)) return;
        var lease = value.GetUInt64();
        try
        {
            var until = Environment.TickCount64 + 60000;
            while (!plan.TryGetProperty("done", out _))
            {
                if (closed || Environment.TickCount64 > until) throw new TimeoutException();
                await Task.Delay(125);
                plan = await Task.Run(() => active.Command(generation, new { op = "desktop_room_channel_poll", lease }));
            }
        }
        finally
        {
            try { await Task.Run(() => active.Command(generation, new { op = "room_channel_abort", lease })); }
            catch (Exception) { }
        }
    }

    private async Task UpdateRoom(object action, bool poll = false)
    {
        if (poll)
        {
            if (!await roomRequests.WaitAsync(0)) return;
        }
        else await roomRequests.WaitAsync();
        try
        {
            if (closed || session is not { } active) return;
            room = await Task.Run(() => NativeWorker.Room(active, SyncVault, action));
            if (closed) return;
            if (!RoomActive())
            {
                if (roomTrack != null || roomStreamToken != null)
                {
                    StopTelegram(false);
                    await StopTelegramStream();
                }
                roomTrack = requestedRoomTrack = roomStreamToken = null;
                if (!RoomRecovering()) roomCleanupAt = 0;
                return;
            }
            if (room.GetProperty("track") is not { ValueKind: JsonValueKind.Object } track) return;
            var playback = room.GetProperty("playback");
            if (!playback.GetProperty("connected").GetBoolean())
            {
                if (roomTrack != null && queue == null)
                {
                    if (mpvPlaying && mpvStatus is { Ready: true }) MpvAction(new { action = "pause", paused = true });
                    else player.Pause();
                }
                return;
            }
            var id = track.GetProperty("id").GetString();
            var remote = track.GetProperty("telegram");
            long chat = remote.GetProperty("chat").GetInt64(), mediaMessage = remote.GetProperty("message").GetInt64();
            var position = playback.GetProperty("position_ms").GetInt64();
            var playing = playback.GetProperty("snapshot").GetProperty("playing").GetBoolean();
            var mediaId = $"{chat}:{mediaMessage}";
            if (roomTrack != id || activityMedia?.Id != mediaId)
            {
                if (requestedRoomTrack != id || roomStreamToken == null)
                {
                    var token = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32)).ToLowerInvariant();
                    await Task.Run(() => Write(active, new { op = "online_room_stream", id, token }));
                    roomStreamToken = token;
                    requestedRoomTrack = id;
                }
                var snapshot = await Task.Run(() => Write(active, new { op = "desktop_telegram", request = new { action = "poll" } }));
                if (snapshot.GetProperty("stream_url").GetString() is not { } url
                    || !url.EndsWith($"/{roomStreamToken}/media", StringComparison.Ordinal))
                {
                    if (!snapshot.GetProperty("busy").GetBoolean()) roomStreamToken = null;
                    return;
                }
                var account = snapshot.GetProperty("account").GetString();
                await PlayTelegram(url, new ActivityMedia(mediaId, track.GetProperty("title").GetString() ?? "",
                    track.GetProperty("artist").GetString() ?? "", true, false, account), position, !playing);
                roomTrack = id;
                roomStreamToken = null;
                return;
            }
            var sample = mpvPlaying ? mpvStatus : null;
            var localPosition = sample?.Position ?? (long)player.PlaybackSession.Position.TotalMilliseconds;
            var ready = mpvPlaying ? sample is { Ready: true, Buffering: false }
                : player.PlaybackSession.PlaybackState is MediaPlaybackState.Playing or MediaPlaybackState.Paused;
            var ended = sample?.Outcome == "ended";
            var directive = active.Query(new { op = "online_room_playback", id, position_ms = localPosition,
                now_ms = Environment.TickCount64, ready, ended });
            if (!directive.GetProperty("active").GetBoolean()) return;
            var seek = directive.GetProperty("seek").GetBoolean();
            position = directive.GetProperty("position_ms").GetInt64();
            playing = directive.GetProperty("playing").GetBoolean();
            if (mpvPlaying && sample is { Ready: true })
            {
                if (seek) MpvAction(new { action = "seek", position_ms = position });
                if (sample.Paused == playing) MpvAction(new { action = "pause", paused = !playing });
            }
            else if (!mpvPlaying && ready)
            {
                if (seek) player.PlaybackSession.Position = TimeSpan.FromMilliseconds(position);
                if (playing) player.Play(); else player.Pause();
            }
            if (directive.GetProperty("notify_ended").GetBoolean() && roomEnded != id)
            {
                await Task.Run(() => NativeWorker.Room(active, SyncVault, new { action = "control", control = "ended" }));
                roomEnded = id;
            }
        }
        finally { roomRequests.Release(); }
    }

    private async Task EditVideoGestures()
    {
        if(session is not { } active)return;
        var view=active.Query(new{op="video_presentation"});
        var config=view.TryGetProperty("gestureOptions",out var existing)&&existing.ValueKind==JsonValueKind.Object
            ?existing.EnumerateObject().ToDictionary(x=>x.Name,x=>(object)x.Value.Clone()):new Dictionary<string,object>();
        var disabled=existing.ValueKind==JsonValueKind.Object&&existing.TryGetProperty("disabled",out var ignored)&&ignored.ValueKind==JsonValueKind.Array?
            ignored.EnumerateArray().Select(x=>x.GetString()??"").ToHashSet():new HashSet<string>();
        var panel=new StackPanel{Spacing=8};
        panel.Children.Add(new TextBlock{Text="Individual gestures",FontSize=14,FontWeight=FontWeights.Bold,Foreground=NativeChrome.Primary});
        foreach(var (key,label) in new[]{("pinchZoom","Pinch to zoom"),("panZoom","Drag to pan a zoomed video"),("keyboard","Keyboard playback shortcuts"),("spaceHold","Hold Space for temporary speed")})
        {
            var toggle=new ToggleSwitch{Header=label,IsOn=!disabled.Contains(key)};
            toggle.Toggled+=(_,_)=>{if(toggle.IsOn)disabled.Remove(key);else disabled.Add(key);};
            panel.Children.Add(new Border{Child=toggle,Background=NativeChrome.Low,CornerRadius=new CornerRadius(16),Padding=new Thickness(12,4,12,4)});
        }
        panel.Children.Add(new TextBlock{Text="Sensitivity & timing",FontSize=14,FontWeight=FontWeights.Bold,Foreground=NativeChrome.Primary});
        void Numeric(string key,string label,double fallback,double[] values,string unit,bool integer=false)
        {
            double current=config.TryGetValue(key,out var obj)&&obj is JsonElement element&&element.TryGetDouble(out var saved)?saved:fallback;
            var choice=new ComboBox{Header=label,ItemsSource=values.Select(v=>$"{v:g}{unit}").ToArray(),SelectedIndex=Math.Max(0,Array.IndexOf(values,current)),
                HorizontalAlignment=HorizontalAlignment.Stretch,MinHeight=48,CornerRadius=new CornerRadius(14),Background=NativeChrome.High};
            choice.SelectionChanged+=(_,_)=>{if(choice.SelectedIndex>=0)config[key]=integer?(object)(int)values[choice.SelectedIndex]:values[choice.SelectedIndex];};
            panel.Children.Add(choice);
        }
        Numeric("zoomSensitivity","Pinch zoom sensitivity",1,new[]{.5,1d,1.5,2},"×");
        Numeric("boostRate","Temporary speed",2,new[]{1.25,1.5,1.75,2d,2.5,3},"×");
        Numeric("spaceHoldMs","Space-hold delay",400,new[]{250d,400,600,800}," ms",true);
        var dialog=new ContentDialog{XamlRoot=((FrameworkElement)Content).XamlRoot,Title="Gesture shortcuts & sensitivity",
            Content=new ScrollViewer{Content=panel},PrimaryButtonText="Apply",CloseButtonText="Cancel"};
        if(await dialog.ShowAuralisAsync(500,600)!=ContentDialogResult.Primary||closed)return;
        config["disabled"]=disabled.OrderBy(x=>x).ToArray();
        Write(active,new{op="set_video_presentation",key="gestureOptions",value=config});
        if(activityMedia is {Video:true} media)
            currentVideoTimeline=active.Query(new{op="video_timeline",id=media.Id,telegram=media.Telegram,expected_account=media.Account});
        nativeKeysSerial=-1;
    }

    private async Task EditVideoBehavior()
    {
        if (session is not { } active) return;
        var autoplay = new CheckBox { Content = "Play opened videos automatically", IsChecked = videoAutoplay };
        var advance = new CheckBox { Content = "Advance after a video ends", IsChecked = videoAutoAdvance };
        var pitch = new CheckBox { Content = "Preserve pitch when changing speed", IsChecked = videoPitchCorrection };
        var presentation = active.Query(new { op = "video_presentation" });
        string saved(string key, string fallback) => presentation.TryGetProperty(key, out var found) &&
            found.ValueKind == JsonValueKind.String ? found.GetString() ?? fallback : fallback;
        var ambient = new ComboBox { Header = "Ambient frame effect", ItemsSource = new[] { "off", "glow", "frame" }, SelectedItem = saved("ambientMode", "off") };
        var hdr = new ComboBox { Header = "HDR processing", ItemsSource = new[] { "off", "pq", "hlg", "gamut", "linear" }, SelectedItem = saved("hdrProfile", "off") };
        var panel = new StackPanel { Spacing = 6 };
        panel.Children.Add(ambient);
        panel.Children.Add(hdr);
        panel.Children.Add(autoplay);
        panel.Children.Add(advance);
        panel.Children.Add(pitch);
        var skip = new CheckBox { Content = "Automatically skip saved video segments", IsChecked = videoAutoSkip };
        panel.Children.Add(skip);
        var seek = new NumberBox { Header = "Seek step in seconds", Minimum = 1, Maximum = 60,
            SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact, Value = videoSeekSeconds };
        panel.Children.Add(seek);
        var speed = new NumberBox { Header = "Default video speed", Minimum = 0.25, Maximum = 4,
            SmallChange = 0.25, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact,
            Value = defaultVideoSpeed };
        panel.Children.Add(speed);
        var startup = new CheckBox { Content = "Start in Video mode",
            IsChecked = active.Query(new { op = "preferences" }).GetProperty("default_interface").GetString() == "video" };
        panel.Children.Add(startup);

        var dialog = new ContentDialog { XamlRoot = ((FrameworkElement)Content).XamlRoot,
            Title = "Video Playback", Content = panel, PrimaryButtonText = "Save", CloseButtonText = "Cancel" };
        if (await dialog.ShowAuralisAsync() != ContentDialogResult.Primary) return;
        var play = autoplay.IsChecked == true;
        var next = advance.IsChecked == true;
        var correct = pitch.IsChecked == true;
        var skipEnabled = skip.IsChecked == true;
        int seconds = double.IsFinite(seek.Value) ? Math.Clamp((int)seek.Value, 1, 60) : videoSeekSeconds;
        bool startInVideo = startup.IsChecked == true;
        var defaultSpeed = double.IsFinite(speed.Value) ? Math.Clamp(speed.Value, 0.25, 4.0) : defaultVideoSpeed;
        var settings = await Task.Run(() => Write(active, new { op = "set_video_behavior",
            autoplay = play, auto_advance = next, pitch_correction = correct, seek_seconds = seconds,
            auto_skip = skipEnabled, speed = defaultSpeed, start_in_video = startInVideo }));
        ApplyRepeat(settings);
        if (ambient.SelectedItem is string mode && mode != saved("ambientMode", "off"))
            Write(active, new { op = "set_video_presentation", key = "ambientMode", value = mode });
        if (hdr.SelectedItem is string profile && profile != saved("hdrProfile", "off"))
            Write(active, new { op = "set_video_presentation", key = "hdrProfile", value = profile });
        nativeKeysSerial = -1;
    }

    private async Task PublishProviderCredential()
    {
        if (session is not { } active || !active.Query(new { op = "worker_state" }).GetProperty("signed_in").GetBoolean()) return;
        var provider = new ComboBox { Header = "Provider", ItemsSource = new[] { "DeepL", "TMDB" }, SelectedIndex = 0 };
        var key = new PasswordBox { Header = "API key or read token", MaxLength = 4096 };
        var passphrase = new PasswordBox { Header = "Existing sync passphrase", MaxLength = 1024 };
        var form = new StackPanel { Spacing = 8 };
        form.Children.Add(provider);
        form.Children.Add(key);
        form.Children.Add(passphrase);
        var dialog = new ContentDialog { XamlRoot = ((FrameworkElement)Content).XamlRoot,
            Title = "Sync Provider Credential", Content = form,
            PrimaryButtonText = "Encrypt and Queue", CloseButtonText = "Cancel" };
        if (await dialog.ShowAuralisAsync() != ContentDialogResult.Primary || closed) return;
        var service = provider.SelectedIndex == 0 ? "deep_l" : "tmdb";
        var token = key.Password.Trim();
        var password = passphrase.Password;
        key.Password = "";
        passphrase.Password = "";
        await Task.Run(() => NativeAccountBackup.PublishCredential(active, service, token, password));
        message.Text = "Provider credential queued for Online Sync.";
    }

    private async Task ShowSync()
    {
        if (session is not { } active || (Content as FrameworkElement)?.XamlRoot is not { } xamlRoot) return;
        var current = active.Query(new { op = "worker_state" });
        var signedIn = current.GetProperty("signed_in").GetBoolean();
        var origin = new TextBox { Header = "Worker HTTPS URL" };
        var username = new TextBox { Header = "Username" };
        var password = new PasswordBox { Header = "Password" };
        var form = new StackPanel { Spacing = 8 };
        if (signedIn) form.Children.Add(new TextBlock { Text = current.GetProperty("username").GetString() });
        else foreach (var control in new UIElement[] { origin, username, password }) form.Children.Add(control);
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot, Title = "Online Sync", Content = form, CloseButtonText = "Cancel",
            PrimaryButtonText = signedIn ? "Merge settings now" : "Connect",
            SecondaryButtonText = signedIn ? "Sign out" : ""
        };
        var choice = await dialog.ShowAuralisAsync();
        if (choice == ContentDialogResult.None || closed) return;
        object? login = signedIn ? null : new { origin = origin.Text, username = username.Text,
            password = password.Password, platform = "windows" };
        password.Password = "";
        await Task.Run(() => NativeWorker.Exchange(active, SyncVault, login, choice == ContentDialogResult.Secondary));
        ApplySyncPreferences(active);
    }

    private void ApplySyncPreferences(AuralisSession active)
    {
        if (closed) return;
        var preferences = active.Query(new { op = "preferences" });
        volume.Value = preferences.GetProperty("volume").GetDouble();
        ApplyRepeat(preferences);
    }

    private async Task Initialize()
    {
        var active = await Task.Run(() =>
        {
            Directory.CreateDirectory(root);
            return new AuralisSession(Path.Combine(root, "application-v1.sqlite3"), null);
        });
        if (closed) { active.Dispose(); return; }
        session = active;
        try { await Task.Run(() => NativeWorker.Restore(active, SyncVault)); }
        catch (Exception) { if (!closed) message.Text = "Online sync needs to be reconnected."; }
        room = active.Query(new { op = "online_room", now_ms = Environment.TickCount64 });
        var settings = await Task.Run(() => active.Query(new { op = "preferences" }));
        if (closed) return;
        volume.Value = settings.GetProperty("volume").GetDouble();
        ApplyRepeat(settings);
        player.Volume = volume.Value / 100;
        if (settings.GetProperty("default_interface").GetString() == "video") source.SelectedIndex = 1;
        mpvReady = await Task.Run(() =>
        {
            try
            {
                Mpv(active, new { action = "open", library = Path.Combine(AppContext.BaseDirectory, "libmpv-2.dll") });
                return true;
            }
            catch (AuralisException) { return false; }
        });
        if (closed) return;
        await Browse(0, refreshIndex: true);
        if (!closed && File.Exists(Path.Combine(root, "telegram-credentials.dpapi")))
        {
            try { ApplyTelegramSnapshot(await Task.Run(() => TelegramWindow.Open(active, root, existing: true))); }
            catch (Exception) { if (!closed) message.Text = "Telegram could not reconnect. Open Telegram to try again."; }
        }
    }

    private static SolidColorBrush Ink(byte r, byte g, byte b) => (r,g,b) switch
    {
        (0x19,0x17,0x1e) => NativeChrome.Surface,
        (0x25,0x22,0x2c) => NativeChrome.Container,
        (0x4c,0x39,0x7b) => NativeChrome.PrimaryContainer,
        (0xc7,0xb5,0xff) => NativeChrome.Primary,
        (0xca,0xc3,0xd1) => NativeChrome.OnSurfaceVariant,
        (0x3b,0x36,0x42) => NativeChrome.Outline,
        _ => NativeChrome.Color(r,g,b)
    };

    private static Border Card(UIElement child, double radius) => new()
    {
        Child = child, CornerRadius = new CornerRadius(radius), Padding = new Thickness(16),
        Background = Ink(0x25, 0x22, 0x2c), BorderBrush = Ink(0x3b, 0x36, 0x42),
        BorderThickness = new Thickness(1)
    };

    private static Button NavButton(string icon, string title) => new()
    {
        Content = $"{icon}  {title}", HorizontalAlignment = HorizontalAlignment.Stretch,
        HorizontalContentAlignment = HorizontalAlignment.Left, Padding = new Thickness(14, 12, 14, 12),
        CornerRadius = new CornerRadius(18), BorderThickness = new Thickness(0),
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent)
    };

    private async Task LoadDailyMix(bool force = false)
    {
        if (closed || mixLoading || session is not { } active || telegramSnapshot is not { } snapshot ||
            snapshot.GetProperty("state").GetString() != "authorizationStateReady") return;
        var owner = snapshot.GetProperty("account").GetString();
        if (owner == null) return;
        int day = DateTime.Now.Year * 10000 + DateTime.Now.Month * 100 + DateTime.Now.Day;
        if (!force && mixAccount == owner && mixDay == day) return;
        mixLoading = true;
        mixAccount = owner;
        mixDay = day;
        mixData = null;
        try
        {
            var result = await Task.Run(() =>
            {
                var history = active.Query(new { op = "playback_activity_history", telegram = true, video = false,
                    limit = 12, expected_account = owner });
                var recent_ids = history.GetProperty("recent").EnumerateArray()
                    .Select(row => row.GetProperty("id").GetString()).Where(id => id != null).ToArray();
                var prefs = active.Query(new { op = "channel_preferences", expected_account = owner, video = false });
                long[] hidden_channels = prefs.GetProperty("hidden").EnumerateArray().Select(row => row.GetInt64()).ToArray();
                return Write(active, new { op = "desktop_telegram",
                    request = new { action = "home_mix", day, recent_ids, hidden_channels, expected_account = owner } });
            });
            if (!closed && telegramSnapshot is { } current && current.GetProperty("account").GetString() == owner)
                mixData = result;
        }
        catch (Exception) { if (!closed) message.Text = "Daily Mix could not load. Open Home to retry."; }
        finally { mixLoading = false; if (!closed) RenderDailyMix(); }
    }

    private void RenderDailyMix()
    {
        if (mixTracks == null) return;
        mixTracks.Children.Clear();
        if (mixTracks.Parent is Border holder)
            holder.Visibility = source.SelectedIndex % 2 == 1 ? Visibility.Collapsed : Visibility.Visible;
        mixTracks.Children.Add(new TextBlock { Text = "Daily Mix", FontSize = 23, FontWeight = FontWeights.Bold });
        if (mixData is not { } data || !data.TryGetProperty("tracks", out var tracks) || tracks.GetArrayLength() == 0)
        {
            mixTracks.Children.Add(new TextBlock { Text = "Tracks from your Telegram library will appear here.",
                TextWrapping = TextWrapping.Wrap });
            var refreshMix = new Button { Content = "Refresh Mix" };
            refreshMix.Click += async (_, _) => await LoadDailyMix(force: true);
            mixTracks.Children.Add(refreshMix);
            return;
        }
        string owner = data.GetProperty("account").GetString()!;
        var playMix = new Button { Content = "▶  Play Daily Mix" };
        playMix.Click += async (_, _) => await Run(() => PlayDailyMix(owner, tracks, 0));
        mixTracks.Children.Add(playMix);
        int index = 0;
        foreach (var track in tracks.EnumerateArray())
        {
            int selected = index++;
            var button = NavButton("♫", track.GetProperty("title").GetString() ?? "");
            button.Click += async (_, _) => await Run(() => PlayDailyMix(owner, tracks, selected));
            mixTracks.Children.Add(button);
        }
    }

    private async Task PlayDailyMix(string owner, JsonElement tracks, int selected)
    {
        if (session is not { } active || telegramSnapshot is not { } snapshot ||
            snapshot.GetProperty("account").GetString() != owner) return;
        var track = tracks[selected];
        string token = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
        string seed = Convert.ToHexString(System.Security.Cryptography.RandomNumberGenerator.GetBytes(32));
        var queue = new { tracks, selected, shuffled = false };
        var result = await Task.Run(() => Write(active, new { op = "desktop_telegram",
            request = new { action = "resume_music", queue, token, seed } }));
        for (int attempt = 0; attempt < 40 && !closed; attempt++)
        {
            if (result.GetProperty("account").GetString() != owner) return;
            if (result.TryGetProperty("stream_url", out var stream) && stream.GetString() is { } url &&
                url.Contains(token, StringComparison.Ordinal))
            {
                await PlayTelegram(url, new ActivityMedia(track.GetProperty("id").GetString()!,
                    track.GetProperty("title").GetString()!, track.GetProperty("artist").GetString()!, true, false, owner));
                return;
            }
            if (!result.GetProperty("busy").GetBoolean()) break;
            await Task.Delay(250);
            result = await Task.Run(() => Write(active, new { op = "desktop_telegram", request = new { action = "poll" } }));
        }
        throw new InvalidOperationException("Daily Mix stream could not open.");
    }

    private void RefreshHome()
    {
        bool video = source.SelectedIndex % 2 == 1;
        if (homeTitle != null) homeTitle.Text = video ? "Watch something" : "Your Mix";
        if (modeButton != null) modeButton.Content = video ? "↔  Video" : "↔  Music";
        UpdatePlayerPresentation();
        RenderDailyMix();
        if (homeTracks == null) return;
        homeTracks.Children.Clear();
        if (page == null || page.Video != video || page.Rows.Length == 0)
        {
            homeTracks.Children.Add(Card(new TextBlock { Text = "Choose a folder or open Telegram to add media.",
                TextWrapping = TextWrapping.Wrap }, 24));
            return;
        }
        foreach (var track in page.Rows.Take(6))
        {
            var item = NavButton(video ? "▣" : "♫", track.Label);
            item.Click += async (_, _) => await Run(() => Open(track));
            homeTracks.Children.Add(Card(item, 16));
        }
    }

    private static void Add(Grid grid, FrameworkElement child, GridLength? height = null)
    {
        Grid.SetRow(child, grid.RowDefinitions.Count);
        grid.RowDefinitions.Add(new RowDefinition { Height = height ?? GridLength.Auto });
        grid.Children.Add(child);
    }

    private async Task Run(Func<Task> action)
    {
        if (busy || closed) return;
        busy = true;
        message.Text = "";
        UpdateControls();
        try { await action(); }
        catch (Exception) { if (!closed) message.Text = "The operation could not be completed. Refresh the library or check file access."; }
        finally
        {
            busy = false;
            if (!closed) UpdateControls();
        }
    }

    private async Task InitializeNativePalette()
    {
        var fallback = await Task.Run(() => NativeArtworkPalette.Calculate(Array.Empty<uint>()));
        if (!closed) NativeChrome.SetFallback(fallback, activityMedia == null);
    }

    private void UpdatePlayerPresentation()
    {
        refreshRoomDismissal?.Invoke();
        if (miniDock != null) miniDock.Visibility = !RoomPlayerHidden && activityMedia != null && (currentDestination != "Now Playing" || activityMedia.Video == false) ? Visibility.Visible : Visibility.Collapsed;
        if (videoArea != null) videoArea.Visibility = activityMedia != null ? Visibility.Visible : Visibility.Collapsed;
        nativeOutput.MinHeight = activityMedia?.Video == true ? 128 : 72;
        nativeOutput.MaxHeight = activityMedia?.Video == true ? 320 : 100;
        if (musicArtworkFrame != null) musicArtworkFrame.Visibility = activityMedia?.Video == true ? Visibility.Collapsed : Visibility.Visible;
        if (musicTransport != null) musicTransport.Visibility = activityMedia is { Video: false } ? Visibility.Visible : Visibility.Collapsed;
        if (musicArtist != null) musicArtist.Text = activityMedia?.Artist ?? "";
        arrangePlayerHeader?.Invoke();
        RefreshMusicTransport();
    }

    private void UpdateNextMusicCard()
    {
        if (nextMusicCard == null) return;
        bool visible = currentDestination=="Now Playing" && musicViewportWidth>=680 && musicViewportHeight>=440 &&
            activityMedia is { Video:false } && queue is { Video:false } current && current.Selected+1<current.Count;
        if (!visible) { nextMusicCard.Visibility=Visibility.Collapsed; return; }
        var candidate=queue!;
        var key=(activitySerial,candidate.Id,candidate.Selected,candidate.Shuffled);
        if(nextMusicKey!=key) {
            nextMusicKey=key;nextMusicAvailable=false;nextMusicCard.Visibility=Visibility.Collapsed;
            _=LoadNextMusicCard(candidate,key);
        } else nextMusicCard.Visibility=nextMusicAvailable ? Visibility.Visible:Visibility.Collapsed;
    }

    private async Task LoadNextMusicCard(PlaybackQueue candidate,(long Serial,long Queue,int Position,bool Shuffled) key)
    {
        if (session is not { } active) return;
        try {
            var result=await Task.Run(() => {
                var row=Index(candidate.Saved,new { op="queue",command=new { operation="queue_window",queue=candidate.Id,offset=candidate.Selected+1,limit=1 } },candidate.Account);
                return Media.Decode(row.GetProperty("rows")[0]);
            });
            if(closed || nextMusicKey!=key || activitySerial!=key.Serial) return;
            nextMusicCaption!.Text=$"UP NEXT · {candidate.Count-candidate.Selected-1} tracks";
            nextMusicTitle!.Text=result.Title;nextMusicArtist!.Text=result.Artist;
            nextMusicArtwork!.Source=null;nextMusicAvailable=true;UpdateNextMusicCard();
            var data=await Task.Run(() => active.Query(new { op="artwork",id=result.Id,telegram=candidate.Saved,video=false,expected_account=candidate.Account }));
            if(closed || nextMusicKey!=key || activitySerial!=key.Serial) return;
            byte[]? raw=null;
            if(data.TryGetProperty("compressed",out var compressed) && compressed.ValueKind==JsonValueKind.String)
                raw=NativeAccountBackup.DecodePortable(compressed.GetString()!,512*1024);
            else if(data.TryGetProperty("artwork",out var art) && art.ValueKind==JsonValueKind.Object)
                raw=Convert.FromBase64String(art.GetProperty("data").GetString()!);
            if(raw is not { Length:>0 and <=524288 })return;
            using var stream=new MemoryStream(raw);using var input=stream.AsRandomAccessStream();
            var image=new Microsoft.UI.Xaml.Media.Imaging.BitmapImage { DecodePixelWidth=96 };
            await image.SetSourceAsync(input);
            if(!closed && nextMusicKey==key && activitySerial==key.Serial)nextMusicArtwork.Source=image;
        } catch(Exception) { /* An unavailable preview never interrupts playback. */ }
    }

    private void RefreshMusicTransport()
    {
        UpdateNextMusicCard();
        if (activityMedia == null) { dockWave?.UpdateMotion(false,reducedMotion); musicWave?.UpdateMotion(false,reducedMotion); return; }
        if (musicPosition == null || musicPlay == null) return;
        var duration = mpvPlaying ? mpvStatus?.Duration ?? 0L : (long)Math.Max(0, player.PlaybackSession.NaturalDuration.TotalMilliseconds);
        var position = PlaybackPosition;
        bool playing = mpvPlaying ? mpvStatus is { Playing: true } : player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing;
        if (dockWave != null && dockPlay != null)
        {
            updatingDock = true;
            if (!dockScrubbing) {
                dockWave.Input.Maximum = Math.Max(1, duration);
                dockWave.Input.Value = Math.Clamp(position, 0, Math.Max(1, duration));
            }
            dockWave.Input.IsEnabled = duration > 0;
            dockElapsed!.Text = FormatMusicTime(position); dockDuration!.Text = FormatMusicTime(duration);
            dockArtist!.Text = activityMedia.Artist;
            if (dockPlay.Tag is not bool last || last != playing) {
                dockPlay.Tag = playing;
                dockPlay.Content = NativeChrome.Icon(playing ? "Pause" : "Play", 24, NativeChrome.OnPrimary);
            }
            dockPrevious!.IsEnabled = previous.IsEnabled; dockNext!.IsEnabled = next.IsEnabled;
            dockWave.UpdateMotion(playing && miniDock?.Visibility == Visibility.Visible, reducedMotion);
            updatingDock = false;
        }
        if (activityMedia.Video) { musicWave?.UpdateMotion(false, reducedMotion); return; }
        musicWave?.UpdateMotion(playing && currentDestination == "Now Playing", reducedMotion);
        updatingMusicPosition = true;
        if (!scrubbingMusic)
        {
            musicPosition.Maximum = Math.Max(1, duration);
            musicPosition.Value = Math.Clamp(position, 0, Math.Max(1, duration));
        }
        musicPosition.IsEnabled = duration > 0;
        musicElapsed!.Text = FormatMusicTime(scrubbingMusic ? (long)musicPosition.Value : position);
        musicDuration!.Text = FormatMusicTime(duration);
        if (musicPlay.Tag is not bool previousPlaying || previousPlaying != playing) {
            musicPlay.Tag = playing;
            musicPlay.Content = NativeChrome.Icon(playing ? "Pause" : "Play", 32, NativeChrome.OnPrimary);
            musicPlay.CornerRadius = new CornerRadius(playing ? 22 : 32);
        }
        musicPrevious!.IsEnabled = previous.IsEnabled;
        musicNext!.IsEnabled = next.IsEnabled;
        updatingMusicPosition = false;
    }

    private static string FormatMusicTime(long position)
    {
        var value = TimeSpan.FromMilliseconds(Math.Max(0, position));
        return value.TotalHours >= 1 ? value.ToString(@"h\:mm\:ss") : value.ToString(@"m\:ss");
    }

    private void UpdateControls()
    {
        UpdatePlayerPresentation();
        shuffle.IsEnabled = !busy && queue is { Video: false };
        shuffle.IsChecked = queue?.Shuffled ?? false;
        source.IsEnabled = refresh.IsEnabled = rows.IsEnabled = search.IsEnabled = !busy;
        chooseFolder.IsEnabled = !busy && source.SelectedIndex < 2;
        previousPage.IsEnabled = !busy && page != null && page.Offset > 0;
        nextPage.IsEnabled = !busy && page != null && page.Offset + page.Rows.Length < page.Count;
        repeat.IsEnabled = !busy && session != null;
        previous.IsEnabled = !busy && (streamPrevious || queue != null && (queue.Selected > 0 || repeatMode == "all" && queue.Count > 1));
        next.IsEnabled = !busy && (streamNext || queue != null && (queue.Selected + 1 < queue.Count || repeatMode == "all" && queue.Count > 1));
        if (dockPrevious != null) dockPrevious.IsEnabled = previous.IsEnabled;
        if (dockNext != null) dockNext.IsEnabled = next.IsEnabled;
    }

    private JsonElement Index(bool saved, object request, string? account = null)
    {
        string repository = Path.Combine(root, "telegram");
        if (!saved)
            return AuralisSession.MediaIndex(repository, new { op = "device", request });
        var active = session ?? throw new InvalidOperationException();
        return Write(active, new { op = "desktop_saved_library", root = repository, account, request });
    }

    private async Task PickFolder()
    {
        var picker = new FolderPicker();
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        var selection = await picker.PickSingleFolderAsync();
        if (selection == null || closed) return;
        await Task.Run(() => Index(false, new { op = "set_folder", path = selection.Path }));
        if (!closed) await Browse(0, false);
    }

    private async Task Browse(int offset, bool refreshIndex)
    {
        bool saved = source.SelectedIndex >= 2;
        bool video = source.SelectedIndex % 2 == 1;
        long? revision = offset == 0 ? null : page?.Revision;
        string text = offset == 0 ? search.Text : page?.Search ?? "";
        string? pinnedAccount = page?.Account;
        var result = await Task.Run(() =>
        {
            string? location = null;
            if (!saved)
            {
                if (refreshIndex) Index(false, new { op = "refresh" });
                location = Index(false, new { op = "folder" }).GetProperty("folder").GetString();
                if (location == null) return new Page(false, video, 0, 0, 0, [], null, text, null);
            }
            var data = Index(saved, new { op = "page", video, offset, limit = PageSize, revision, search = text },
                offset > 0 ? pinnedAccount : null);
            if (data.TryGetProperty("stale", out var stale) && stale.GetBoolean())
                throw new InvalidOperationException("Stale library page");
            return new Page(saved, video, offset, data.GetProperty("count").GetInt32(),
                data.GetProperty("revision").GetInt64(), data.GetProperty("rows").EnumerateArray().Select(Media.Decode).ToArray(), location, text,
                saved ? data.GetProperty("account").GetString() : null);
        });
        if (closed) return;
        page = result;
        rows.ItemsSource = result.Rows;

        folder.Text = result.Saved ? "Saved media" : result.Location ?? "Choose a media folder to get started.";
        pageLabel.Text = result.Count == 0 ? "No media" : $"{result.Offset + 1}–{result.Offset + result.Rows.Length} of {result.Count}";
        RefreshHome();
    }

    private async Task Open(Media media)
    {
        var view = page ?? throw new InvalidOperationException();
        var captured = await Task.Run(() =>
        {
            var result = Index(view.Saved, new { op = "capture", video = view.Video, id = media.Id, revision = view.Revision, search = view.Search }, view.Account);
            return new PlaybackQueue(view.Saved, view.Video, result.GetProperty("queue").GetInt64(),
                result.GetProperty("selected").GetInt32(), result.GetProperty("count").GetInt32(), media, view.Account);
        });
        if (!closed) await Play(captured, resume: true);
    }

    private async Task Advance(int step, bool ended = false)
    {
        if (ended) await SaveBookmark(0);
        if (ended && activityMedia?.Video == true && !videoAutoAdvance) return;
        pendingMix = null;
        if (mpvPlaying) MpvAction(new { action = "cancel_mix" });
        if (queue == null && !ended && mpvPlaying && (step < 0 ? streamPrevious : streamNext))
        {
            await SaveBookmark();
            MpvAction(new { action = "step_stream", step });
            return;
        }
        if (queue == null && !mpvPlaying && fallbackVideoSource != null &&
            activityMedia is { Telegram: true, Video: true })
        {
            await AdvanceFallbackVideo(step, ended);
            return;
        }
        if (queue is not { } current) return;
        if (session is not { } active) return;
        var target = await Task.Run(() => active.Query(new {
            op = "queue_destination", count = current.Count, selected = current.Selected,
            step, repeat = repeatMode, automatic = ended,
        }).GetProperty("index"));
        if (closed || target.ValueKind == JsonValueKind.Null) return;
        int position = target.GetInt32();
        var media = await Task.Run(() =>
        {
            var result = Index(current.Saved, new { op = "queue", command = new {
                operation = "queue_window", queue = current.Id, offset = position, limit = 1 } }, current.Account);
            return Media.Decode(result.GetProperty("rows")[0]);
        });
        if (!closed) await Play(current with { Selected = position, Media = media }, resume: false, savePrevious: !ended);
    }

    private async Task AdvanceFallbackVideo(int step, bool ended)
    {
        if (session is not { } active || fallbackVideoSource is not { } source
            || activityMedia is not { Video: true, Telegram: true } outgoing) return;
        if (!ended) await SaveBookmark();
        var serial = activitySerial;
        bool paused = !ended && player.PlaybackSession.PlaybackState == MediaPlaybackState.Paused;
        var result = await FallbackVideoRequest(active, source, ended ? null : step, ended);
        while (result.GetProperty("pending").GetBoolean() && !closed && activitySerial == serial)
        {
            await Task.Delay(150);
            result = await FallbackVideoRequest(active, source);
        }
        if (closed || serial != activitySerial) return;
        if (result.TryGetProperty("media", out var media) && media.GetProperty("account").GetString() == outgoing.Account)
        {
            var next = new ActivityMedia(media.GetProperty("id").GetString()!, media.GetProperty("title").GetString() ?? "",
                media.GetProperty("artist").GetString() ?? "", true, true, outgoing.Account);
            await PlayTelegram(media.GetProperty("url").GetString()!, next, paused: paused, nativeOnly: true, savePrevious: false);
        }
        else if (result.TryGetProperty("replay", out var replay))
            await PlayTelegram(replay.GetString()!, outgoing, roomPosition: 0, nativeOnly: true, savePrevious: false);
        else
            ApplyFallbackCapabilities(result);
    }

    private static Task<JsonElement> FallbackVideoRequest(AuralisSession active, string source,
        int? step = null, bool ended = false) => Task.Run(() => Write(active, new
    {
        op = "desktop_telegram", request = new { action = "fallback_video", source, step, ended }
    }));

    private void ApplyFallbackCapabilities(JsonElement result)
    {
        streamPrevious = result.GetProperty("previous").GetBoolean();
        streamNext = result.GetProperty("next").GetBoolean();
        UpdateControls();
    }

    private async Task ReadFallbackCapabilities()
    {
        if (session is not { } active || fallbackVideoSource is not { } source) return;
        var serial = activitySerial;
        try
        {
            var result = await FallbackVideoRequest(active, source);
            if (!closed && !mpvPlaying && serial == activitySerial) ApplyFallbackCapabilities(result);
        }
        catch (AuralisException) { }
    }

    private void StopTelegram(bool signedOut)
    {
        if (signedOut) telegramEpoch++;
        fallbackVideoSource = null;
        activeMusicStream=null;
        if (signedOut && page?.Saved == true)
        {
            page = null;
            rows.ItemsSource = null;
            pageLabel.Text = "No media";
        }
        if (activityMedia?.Telegram != true || (queue != null && !signedOut)) return;
        queue = null;
        StopMpv();
        player.Pause();
        player.Source = null;
        playingSource?.Dispose();
        playingSource = null;
        resumeSource = null;
        activityMedia = null;
        activitySerial++;
        ResetLyrics();
        nowPlaying.Text = "";
        videoMarks.Visibility = Visibility.Collapsed;
        UpdateControls();
    }

    private async Task PlayTelegram(string path, ActivityMedia? media, long? roomPosition = null,
        bool paused = false, bool nativeOnly = false, bool savePrevious = true)
    {
        long epoch = telegramEpoch;
        Uri? uri = Uri.TryCreate(path, UriKind.Absolute, out var address) &&
            address.Scheme == Uri.UriSchemeHttp && address.Host == "127.0.0.1" ? address : null;
        var file = uri == null ? await StorageFile.GetFileFromPathAsync(path) : null;
        if (closed) return;
        if (savePrevious) await SaveBookmark();
        if (closed) return;
        if (file != null) await StopTelegramStream();
        if (closed) return;
        if (file != null && media is { Telegram: false } && session is { } localCore)
            await Task.Run(() => BindLocalMedia(localCore, media.Id, path));
        var position = roomPosition ?? (media is not null && session is { } active
            ? await Task.Run(() => BookmarkPosition(active, media)) : 0);
        if (closed || epoch != telegramEpoch) return;
        var replacement = file != null ? MediaSource.CreateFromStorageFile(file) : MediaSource.CreateFromUri(uri!);
        queue = null;
        activityMedia = media;
        activitySerial++;
        activityPaused = true;
        nowPlaying.Text = media?.Title ?? file?.DisplayName ?? "Telegram stream";
        StartPlayback(uri?.AbsoluteUri ?? path, replacement, position, paused: paused, nativeOnly: nativeOnly);
        Activate();
    }

    private static bool IsCurrentMusicStream(AuralisSession active,string stream,string account)
    {
        var snapshot=Write(active,new{op="desktop_telegram",request=new{action="poll"}});
        return snapshot.TryGetProperty("account",out var owner)&&owner.GetString()==account &&
            snapshot.TryGetProperty("stream_url",out var url)&&url.GetString()==stream;
    }

    private async Task StopTelegramStream()
    {
        if (session is not { } active) return;
        try
        {
            await Task.Run(() => Write(active, new { op = "desktop_telegram", request = new { action = "stop_stream" } }));
        }
        catch (AuralisException error) when (error.Code == "invalid_transition") { }
        catch (ObjectDisposedException) { }
    }

    private async Task ChangeShuffle()
    {
        if (queue is not { Video: false } current) return;
        var enabled = !current.Shuffled;
        pendingMix = null;
        if (mpvPlaying) MpvAction(new { action = "cancel_mix" });
        var state = await Task.Run(() => Index(current.Saved, new { op = "queue", command = new {
            operation = "queue_shuffle", queue = current.Id, enabled } }, current.Account));
        if (closed || queue?.Id != current.Id || queue?.Account != current.Account) return;
        queue = current with { Selected = state.GetProperty("selected").GetInt32(),
            Shuffled = state.GetProperty("shuffled").GetBoolean() };
        UpdateControls();
    }

    private async Task Play(PlaybackQueue candidate, bool resume, bool savePrevious = true, long? restoredPosition = null, bool paused = false)
    {
        long epoch = telegramEpoch;
        var active = session ?? throw new InvalidOperationException();
        var media = new ActivityMedia(candidate.Media.Id, candidate.Media.Title, candidate.Media.Artist,
            candidate.Saved, candidate.Video, candidate.Account);
        var path = await Task.Run(() =>
        {
            string? path = candidate.Saved ? Index(true, new { op = "locate", video = candidate.Video, id = candidate.Media.Id }, candidate.Account)
                .GetProperty("path").GetString() : candidate.Media.Path;
            if (path == null || !Path.IsPathFullyQualified(path)) throw new FileNotFoundException();
            return path;
        });
        var file = await StorageFile.GetFileFromPathAsync(path);
        if (closed) return;
        if (savePrevious) await SaveBookmark();
        if (closed) return;
        var position = await Task.Run(() =>
        {
            if (!candidate.Saved) BindLocalMedia(active, media.Id, path);
            return restoredPosition ?? (resume || candidate.Video ? BookmarkPosition(active, media) : 0);
        });
        await Task.Run(() => Index(candidate.Saved, new { op = "queue", command = new {
            operation = "queue_select", queue = candidate.Id, position = candidate.Selected } }, candidate.Account));
        if (closed) return;
        await StopTelegramStream();
        if (closed || (candidate.Saved && epoch != telegramEpoch)) return;
        var replacement = MediaSource.CreateFromStorageFile(file);
        queue = candidate;
        activityMedia = media;
        activitySerial++;
        activityPaused = true;
        nowPlaying.Text = candidate.Media.Label;
        StartPlayback(path, replacement, position, paused: paused);
    }

    private static void BindLocalMedia(AuralisSession active, string id, string path)
    {
        try { Write(active, new { op = "bind_local_media", id, path }); }
        catch (AuralisException) { }
    }

    private void RefreshPlaybackMedia(string path)
    {
        ResetLyrics();
        videoMarks.Visibility = activityMedia?.Video == true ? Visibility.Visible : Visibility.Collapsed;
        artworkPath = Path.IsPathFullyQualified(path) ? path : null;
        coverArtwork.Source = null;
        coverArtwork.Visibility = Visibility.Collapsed;
        NativeChrome.ApplyPalette(null);
        if (activityMedia is { } current)
        {
            _ = ReadArtwork(current, activitySerial);
            _ = ReadMediaDetails(current, activitySerial);
        }

        if (activityMedia is { Video: false } media)
        {
            lyricButton.IsEnabled = true;
            _ = ReadLyrics(media, lyricRevision);
        }
    }

    private void StartPlayback(string path, MediaSource replacement, long position, bool paused = false, bool nativeOnly = false)
    {
        pendingMix = null;
        activeMusicStream=activityMedia is {Telegram:true,Video:false} &&
            Uri.TryCreate(path,UriKind.Absolute,out var stream) && stream.Scheme=="http" && stream.Host=="127.0.0.1" ? path:null;
        fallbackVideoSource = activityMedia is { Telegram: true, Video: true }
            && Uri.TryCreate(path, UriKind.Absolute, out var remote) && remote.Host == "127.0.0.1" ? path : null;
        currentVideoTimeline = null;
        lastAutoSkip = -1;
        if (session is { } shared && activityMedia is { Video:true } current)
        {
            try
            {
                currentVideoTimeline = shared.Query(new { op = "video_timeline", id = current.Id,
                    telegram = current.Telegram, expected_account = current.Account });
            }
            catch (AuralisException) { }
        }
        if (activityMedia?.Video == true && !videoAutoplay) paused = true;
        RefreshPlaybackMedia(path);
        player.Pause();
        player.Source = null;
        playingSource?.Dispose();
        playingSource = replacement;
        resumeSource = null;
        resumeAt = position;
        mpvStatus = null;
        sourceStartSpeed = activityMedia?.Video == true ? defaultVideoSpeed : 1;
        sourceStartPaused = paused;
        if (nativeOnly) StopMpv();
        if (!nativeOnly && mpvReady && session is { } active)
        {
            try
            {
                Mpv(active, new { action = "load", source = path, position_ms = position, volume = volume.Value,
                    paused, speed = activityMedia?.Video == true ? sourceStartSpeed : (double?)null,
                    audio_only = activityMedia is { Video: false } playing &&
                        (playing.Telegram || autoMixEnabled && queue != null),
                    pitch_correction = activityMedia?.Video == true ? videoPitchCorrection : true });
                UseMpv(true);
                if (currentVideoTimeline is { } timeline)
                {
                    try { Mpv(active, new { action = "subtitle_style", options = timeline.GetProperty("subtitle_style") }); }
                    catch (AuralisException) { }
                }
                return;
            }
            catch (AuralisException) { StopMpv(); }
        }
        StartNative(position, speed: sourceStartSpeed, paused: paused);
    }

    private void StartNative(long position, double speed = 1, bool paused = false)
    {
        if (playingSource is not { } fallback) return;
        resumeAt = position;
        nativeResumeSpeed = speed;
        nativeResumePaused = paused;
        resumeSource = fallback;
        player.Source = fallback;
        _ = ReadFallbackCapabilities();
    }

    private async Task EditVideoTools()
    {
        var choices=new ComboBox{ItemsSource=new[]{"Playback configuration","Keyboard bindings","Custom button 1","Custom button 2","Custom button 3"},SelectedIndex=0,HorizontalAlignment=HorizontalAlignment.Stretch};
        var dialog=new ContentDialog{XamlRoot=((FrameworkElement)Content).XamlRoot,Title="Advanced configuration",Content=choices,PrimaryButtonText="Open",CloseButtonText="Cancel"};
        if(await dialog.ShowAuralisAsync()!=ContentDialogResult.Primary || closed)return;
        int index=choices.SelectedIndex;
        if(index==0||index==1) await EditVideoConfiguration(index==1);
        else if(index>=2&&index<=4) await EditVideoCommand(new[]{"customOne","customTwo","customThree"}[index-2]);
    }
    private async Task EditVideoConfiguration(bool input)
    {
        if(session is not { } active)return;
        var settings=active.Query(new {op="video_tools"}).GetProperty("settings");
        var key=input?"inputConfig":"mpvConfig";var filename=input?"input.conf":"mpv.conf";
        var text=new TextBox{Header=filename,AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,MinHeight=160,MaxHeight=240,MaxLength=32768,
            FontFamily=new FontFamily("Consolas"),Text=settings.GetProperty(key).GetString()??"",PlaceholderText=input?"Ctrl+j seek 10":"keep-open=yes"};
        var stack=new StackPanel{Spacing=10};
        stack.Children.Add(new TextBlock{Text="Advanced options. Changes load when you reopen the player.",TextWrapping=TextWrapping.Wrap});
        stack.Children.Add(text);
        var dialog=new ContentDialog{XamlRoot=((FrameworkElement)Content).XamlRoot,Title=filename,Content=stack,PrimaryButtonText="Save",CloseButtonText="Cancel"};
        if(await dialog.ShowAuralisAsync()!=ContentDialogResult.Primary || closed)return;
        if(text.Text.Contains('\0'))throw new InvalidOperationException("Invalid configuration");
        var update=settings.EnumerateObject().ToDictionary(x=>x.Name,x=>(object)x.Value.Clone());
        update[key]=text.Text;
        videoTools=Write(active,new{op="set_video_tools",settings=update});nativeKeysSerial=-1;playerLayoutStamp=null;
    }
    private async Task EditVideoCommand(string slot)
    {
        if(session is not { } active)return;
        var settings=active.Query(new {op="video_tools"}).GetProperty("settings");
        var commands=settings.GetProperty("commands").EnumerateObject().ToDictionary(x=>x.Name,x=>(object)x.Value.Clone());
        var existing=commands.TryGetValue(slot,out var old)&&old is JsonElement element?element:default;
        var label=new TextBox{Header="Button label",Text=existing.ValueKind==JsonValueKind.Object?existing.GetProperty("label").GetString()??"":""};
        var args=new TextBox{Header="Command arguments",AcceptsReturn=true,MinHeight=80,TextWrapping=TextWrapping.Wrap,
            FontFamily=new FontFamily("Consolas"),Text=existing.ValueKind==JsonValueKind.Object?existing.GetProperty("args").GetRawText():""};
        var panel=new StackPanel{Spacing=10};panel.Children.Add(label);panel.Children.Add(args);
        var dialog=new ContentDialog{XamlRoot=((FrameworkElement)Content).XamlRoot,Title=slot switch{"customOne"=>"Custom button 1","customTwo"=>"Custom button 2",_=>"Custom button 3"},
            Content=panel,PrimaryButtonText="Save",SecondaryButtonText="Remove",CloseButtonText="Cancel"};
        var result=await dialog.ShowAuralisAsync();
        if(closed||result==ContentDialogResult.None)return;
        if(result==ContentDialogResult.Secondary)commands.Remove(slot);
        else {
            using var parsed=JsonDocument.Parse(args.Text);
            if(parsed.RootElement.ValueKind!=JsonValueKind.Array||string.IsNullOrWhiteSpace(label.Text))throw new InvalidOperationException("Invalid command");
            commands[slot]=new{label=label.Text.Trim(),args=parsed.RootElement.Clone()};
        }
        var update=settings.EnumerateObject().ToDictionary(x=>x.Name,x=>(object)x.Value.Clone());update["commands"]=commands;
        videoTools=Write(active,new{op="set_video_tools",settings=update});nativeKeysSerial=-1;playerLayoutStamp=null;
    }

    private static Button QuickPlayerButton(string label, Action action)
    {
        var button = new Button { Content = label };
        button.Click += (_, _) => action();
        return button;
    }

    private void ApplyPlayerLayout()
    {
        bool wide = Content is FrameworkElement layout && layout.ActualWidth > layout.ActualHeight;
        string stamp = $"{activitySerial}:{wide}";
        if (playerLayoutStamp == stamp) return;
        videoShortcuts.Children.Clear();
        if (currentVideoTimeline is not { } timeline ||
            !timeline.TryGetProperty("controlLayouts", out var layouts) || layouts.ValueKind != JsonValueKind.Object) return;
        playerLayoutStamp = stamp;
        string orientation = wide ? "landscape" : "portrait";
        string[] zones = ["topStart", "topEnd", "bottomStart", "bottomEnd"];
        for (int index = 0; index < zones.Length; index++)
        {
            if (!layouts.TryGetProperty($"{orientation}:{zones[index]}", out var values) ||
                values.ValueKind != JsonValueKind.Array) continue;
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4,
                HorizontalAlignment = index % 2 == 0 ? HorizontalAlignment.Left : HorizontalAlignment.Right };
            foreach (var value in values.EnumerateArray().Take(index < 2 ? 3 : 5))
            {
                if (value.ValueKind != JsonValueKind.String || value.GetString() is not { } name) continue;
                if (playerActions.TryGetValue(name, out var button)) row.Children.Add(button());
                else if (name is ("customOne" or "customTwo" or "customThree") &&
                    videoTools.ValueKind == JsonValueKind.Object &&
                    videoTools.GetProperty("settings").GetProperty("commands").TryGetProperty(name, out var custom))
                {
                    var args = custom.GetProperty("args");
                    row.Children.Add(QuickPlayerButton(custom.GetProperty("label").GetString()!,
                        () => MpvAction(new { action = "video_command", args })));
                }
            }
            Grid.SetRow(row, index / 2);
            Grid.SetColumn(row, index % 2);
            videoShortcuts.Children.Add(row);
        }
    }

    private JsonElement? GestureOptions => currentVideoTimeline is { } timeline &&
        timeline.TryGetProperty("gestureOptions", out var options) && options.ValueKind == JsonValueKind.Object
        ? options : null;

    private bool GestureEnabled(string name) => GestureOptions is not { } options ||
        !options.TryGetProperty("disabled", out var disabled) || disabled.ValueKind != JsonValueKind.Array ||
        !disabled.EnumerateArray().Any(item => item.ValueKind == JsonValueKind.String && item.GetString() == name);

    private async void PlaybackKeyDown(object sender, KeyRoutedEventArgs args)
    {
        if (activityMedia?.Video != true) return;
        if (args.Key == VirtualKey.Escape && playerFullscreen)
        {
            TogglePlayerFullscreen();
            args.Handled = true;
            return;
        }
        if (!GestureEnabled("keyboard") || args.OriginalSource is TextBox or PasswordBox or ComboBox or Slider ||
            (sender is FrameworkElement root && FocusManager.GetFocusedElement(root.XamlRoot) is (TextBox or PasswordBox or ComboBox or Slider)))
            return;
        static bool Pressed(VirtualKey key) =>
            (Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key)
             & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;
        bool control = Pressed(VirtualKey.Control), alt = Pressed(VirtualKey.Menu);
        bool meta = Pressed(VirtualKey.LeftWindows) || Pressed(VirtualKey.RightWindows);
        var keyName = args.Key switch
        {
            VirtualKey.Left or VirtualKey.Right or VirtualKey.Up or VirtualKey.Down or
                VirtualKey.Space or VirtualKey.Enter => args.Key.ToString().ToUpperInvariant(),
            var letter when (int)letter >= (int)VirtualKey.A && (int)letter <= (int)VirtualKey.Z => letter.ToString().ToLowerInvariant(),
            var digit when (int)digit >= (int)VirtualKey.Number0 && (int)digit <= (int)VirtualKey.Number9 => ((int)digit - (int)VirtualKey.Number0).ToString(),
            _ => ""
        };
        var key = (meta ? "Meta+" : "") + (control ? "Ctrl+" : "") + (alt ? "Alt+" : "")
            + (Pressed(VirtualKey.Shift) ? "Shift+" : "") + keyName;
        if (mpvPlaying && keyName.Length > 0 && videoTools.ValueKind == JsonValueKind.Object &&
            videoTools.GetProperty("bindings").TryGetProperty(key, out var binding))
        {
            args.Handled = true;
            if (!args.KeyStatus.WasKeyDown) MpvAction(new { action = "video_command", args = binding });
            return;
        }
        if (control || alt || meta) return;
        if (args.Key == VirtualKey.Space)
        {
            args.Handled = true;
            if (spacePlayback != null || args.KeyStatus.WasKeyDown) return;
            var serial = activitySerial;
            var speed = mpvPlaying ? mpvStatus?.Speed ?? defaultVideoSpeed : player.PlaybackSession.PlaybackRate;
            spacePlayback = (serial, speed, false);
            if (!GestureEnabled("spaceHold")) return;
            using var hold = new CancellationTokenSource();
            spaceHold = hold;
            var options = GestureOptions;
            var delay = options is { } config && config.TryGetProperty("spaceHoldMs", out var time) &&
                time.TryGetInt32(out var ms) ? Math.Clamp(ms, 250, 800) : 400;
            try
            {
                await Task.Delay(delay, hold.Token);
                if (serial != activitySerial || spacePlayback is null ||
                    !(mpvPlaying ? mpvStatus is { Ready: true, Paused: false }
                        : player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing)) return;
                var boost = options is { } settings && settings.TryGetProperty("boostRate", out var rate) &&
                    rate.TryGetDouble(out var factor) ? Math.Clamp(factor, 1.25, 3) : 2;
                spacePlayback = (serial, speed, true);
                SetPlaybackSpeed(boost);
            }
            catch (OperationCanceledException) { }
            finally { if (spaceHold == hold) spaceHold = null; }
            return;
        }
        args.Handled = args.Key is VirtualKey.Left or VirtualKey.Right or VirtualKey.Up or VirtualKey.Down
            or VirtualKey.N or VirtualKey.P or VirtualKey.F;
        if (!args.Handled || args.KeyStatus.WasKeyDown) return;
        switch (args.Key)
        {
            case VirtualKey.Left: SeekPlayback(-1); break;
            case VirtualKey.Right: SeekPlayback(1); break;
            case VirtualKey.Up:
            case VirtualKey.Down:
                volume.Value = Math.Clamp(volume.Value + (args.Key == VirtualKey.Up ? 5 : -5), 0, 100);
                await SaveVolume();
                break;
            case VirtualKey.N: await Run(() => Advance(1)); break;
            case VirtualKey.P: await Run(() => Advance(-1)); break;
            case VirtualKey.F: TogglePlayerFullscreen(); break;
        }
    }

    private void PlaybackKeyUp(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != VirtualKey.Space || spacePlayback == null) return;
        args.Handled = true;
        FinishSpace(tap: true);
    }

    private void FinishSpace(bool tap)
    {
        spaceHold?.Cancel();
        var state = spacePlayback;
        spacePlayback = null;
        if (state is not { } held || held.Serial != activitySerial || closed) return;
        if (held.Boosted) SetPlaybackSpeed(held.Speed);
        else if (tap)
        {
            if (mpvPlaying && mpvStatus is { Ready: true } snapshot)
                MpvAction(new { action = "pause", paused = !snapshot.Paused });
            else if (!mpvPlaying && player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing) player.Pause();
            else if (!mpvPlaying) player.Play();
        }
    }

    private void SetPlaybackSpeed(double speed)
    {
        if (mpvPlaying) MpvAction(new { action = "speed", speed });
        else player.PlaybackSession.PlaybackRate = speed;
    }

    private void TogglePlayerFullscreen()
    {
        if (mpvPlaying)
        {
            MpvAction(new { action = "cycle_fullscreen" });
            return;
        }
        playerFullscreen = !playerFullscreen;
        AppWindow.SetPresenter(playerFullscreen
            ? Microsoft.UI.Windowing.AppWindowPresenterKind.FullScreen
            : Microsoft.UI.Windowing.AppWindowPresenterKind.Default);
    }

    private async Task SaveVideoFrame()
    {
        if (!mpvPlaying || activityMedia?.Video != true || mpvStatus is not { Ready: true }) return;
        var serial = activitySerial;
        var picker = new FileSavePicker { SuggestedFileName = "auralis-frame" };
        picker.FileTypeChoices.Add("PNG", new[] { ".png" });
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        var file = await picker.PickSaveFileAsync();
        if (file == null || closed || serial != activitySerial) return;
        bool subtitles = currentVideoTimeline is { } timeline &&
            timeline.TryGetProperty("snapshotSubtitles", out var include) && include.ValueKind == JsonValueKind.True;
        MpvAction(new { action = "save_frame", path = file.Path, subtitles });
    }

    private void TransformVideo(double zoom, double x, double y)
    {
        videoZoom = Math.Clamp(zoom, -1, 2);
        videoPanX = Math.Clamp(x, -1, 1);
        videoPanY = Math.Clamp(y, -1, 1);
        MpvAction(new { action = "video_transform", zoom = videoZoom, x = videoPanX, y = videoPanY });
    }

    private void UseMpv(bool active)
    {
        videoZoom = videoPanX = videoPanY = 0;
        playerLayoutStamp = null;
        mpvPlaying = active;
        streamPrevious = streamNext = false;
        nativeOutput.Visibility = active ? Visibility.Collapsed : Visibility.Visible;
        mpvControls.Visibility = active ? Visibility.Visible : Visibility.Collapsed;
        mpvControls.IsHitTestVisible = false;
        mpvTimeline.Value = 0;
        mpvPause.Content = "Pause";
    }

    private void StopMpv()
    {
        if (!mpvPlaying) return;
        MpvAction(new { action = "stop" });
        UseMpv(false);
        mpvStatus = null;
    }

    private async Task PollMpv()
    {
        if (closed || busy || mpvPolling || !mpvPlaying || session is not { } active) return;
        mpvPolling = true;
        long serial = activitySerial;
        try
        {
            var result = await Task.Run(() => Mpv(active, new { action = "poll" }));
            var snapshot = MpvStatus.Decode(result);
            if (closed || !mpvPlaying || serial != activitySerial) return;
            bool canBack = result.TryGetProperty("stream_previous", out var backwards) && backwards.GetBoolean();
            bool canNext = result.TryGetProperty("stream_next", out var forwards) && forwards.GetBoolean();
            if (canBack != streamPrevious || canNext != streamNext)
            {
                streamPrevious = canBack;
                streamNext = canNext;
                UpdateControls();
            }
            var previous = mpvStatus;
            mpvStatus = snapshot;
            if (snapshot.Ready && currentVideoTimeline != null && nativeKeysSerial != serial && activityMedia?.Video == true)
            {
                nativeKeysSerial = serial;
                videoTools = active.Query(new { op = "video_tools" });
                ApplyPlayerLayout();
                var options = GestureOptions;
                var delay = options is { } settings && settings.TryGetProperty("spaceHoldMs", out var ms) &&
                    ms.TryGetInt32(out var length) ? Math.Clamp(length, 250, 800) : 400;
                var rate = options is { } config && config.TryGetProperty("boostRate", out var boost) &&
                    boost.TryGetDouble(out var speed) ? Math.Clamp(speed, 1.25, 3) : 2;
                MpvAction(new { action = "video_keys", enabled = GestureEnabled("keyboard"),
                    hold = GestureEnabled("spaceHold"), delay_ms = delay, rate });
                MpvAction(new { action = "video_options", options = videoTools.GetProperty("options"),
                    bindings = GestureEnabled("keyboard") ? videoTools.GetProperty("bindings") : JsonSerializer.SerializeToElement(new { }) });
                var appearance = active.Query(new { op = "video_presentation" });
                var ambient = appearance.TryGetProperty("ambientMode", out var mode) ? mode.GetString() : null;
                var hdr = appearance.TryGetProperty("hdrProfile", out var profile) ? profile.GetString() : null;
                MpvAction(new { action = "video_ambient", mode = ambient ?? "off", aspect = 0.0 });
                MpvAction(new { action = "video_hdr", profile = hdr ?? "off", assets = Path.Combine(AppContext.BaseDirectory, "hdr-toys") });
            }
            if (result.TryGetProperty("shortcuts", out var shortcuts) && shortcuts.ValueKind == JsonValueKind.Array)
            {
                foreach (var shortcut in shortcuts.EnumerateArray())
                {
                    if (serial != activitySerial || closed) return;
                    switch (shortcut.GetString())
                    {
                        case "left": SeekPlayback(-1); break;
                        case "right": SeekPlayback(1); break;
                        case "up": case "down":
                            volume.Value = Math.Clamp(volume.Value + (shortcut.GetString() == "up" ? 5 : -5), 0, 100);
                            await SaveVolume(); break;
                        case "previous": await Run(() => Advance(-1)); break;
                        case "next": await Run(() => Advance(1)); break;
                    }
                }
            }
            if (serial != activitySerial || closed) return;
            if (snapshot.Ready && channelPreferencesSerial != serial && currentVideoTimeline is { } loadedTimeline &&
                loadedTimeline.TryGetProperty("channel_settings", out var channelSettings))
            {
                channelPreferencesSerial = serial;
                Mpv(active, new { action = "channel_preferences", options = channelSettings });
            }
            if (snapshot.Playing) ApplyVideoAutoSkip(snapshot.Position);
            mpvControls.IsHitTestVisible = snapshot.Ready;
            mpvPause.Content = snapshot.Paused ? "Play" : "Pause";
            mpvTimeline.Maximum = Math.Max(1L, snapshot.Duration);
            mpvTimeline.Header = $"Seek · {TimeSpan.FromMilliseconds(snapshot.Position):g} / {TimeSpan.FromMilliseconds(snapshot.Duration):g}";
            if (result.TryGetProperty("stream_transition", out var transition) &&
                activityMedia is { Telegram: true } outgoing &&
                transition.GetProperty("account").GetString() == outgoing.Account &&
                transition.GetProperty("url").GetString() is { } path)
            {
                var media = new ActivityMedia(transition.GetProperty("id").GetString()!,
                    transition.GetProperty("title").GetString() ?? "", transition.GetProperty("artist").GetString() ?? "",
                    true, outgoing.Video, outgoing.Account);
                if (!transition.TryGetProperty("manual", out var manual) || !manual.GetBoolean()) await SaveBookmark(0);
                if (closed || serial != activitySerial || !mpvPlaying) return;
                playingSource?.Dispose();
                playingSource = MediaSource.CreateFromUri(new Uri(path));
                resumeSource = null;
                resumeAt = snapshot.Position;
                if (media.Video) fallbackVideoSource = path;
                else activeMusicStream=path;
                activityMedia = media;
                activitySerial++;
                activityPaused = true;
                nowPlaying.Text = media.Title;
                if (media.Video)
                {
                    currentVideoTimeline = active.Query(new { op = "video_timeline", id = media.Id,
                        telegram = true, expected_account = media.Account });
                    lastAutoSkip = -1;
                    Mpv(active, new { action = "subtitle_style", options = currentVideoTimeline.Value.GetProperty("subtitle_style") });
                }
                RefreshPlaybackMedia(path);
                return;
            }
            if (snapshot.Mixed is { } key)
            {
                await AdoptMix(active, key, serial, snapshot);
                return;
            }
            if (snapshot.Outcome == "failed")
            {
                StopMpv();
                if (previous is { Ready: true }) StartNative(previous.Position, previous.Speed, previous.Paused);
                else StartNative(resumeAt, speed: sourceStartSpeed, paused: sourceStartPaused);
            }
            else if (snapshot.Outcome is "ended" or "stopped")
            {
                if (snapshot.Outcome == "ended")
                    await Run(() => Advance(1, ended: true));
                else if (previous is { Ready: true })
                    await SaveBookmark(previous.Position);
                if (serial == activitySerial) StopMpv();
            }
            else if (autoMixEnabled && snapshot.MixSupported && snapshot.Playing && snapshot.Speed == 1)
            {
                await PrepareMix(active, serial, snapshot);
            }
        }
        catch (AuralisException) { }
        catch (ObjectDisposedException) { }
        finally { mpvPolling = false; }
    }

    private async Task PrepareMix(AuralisSession active, long serial, MpvStatus status)
    {
        if (mixAttempt == serial || repeatMode == "one" || queue is not { Video:false, Count:>1 } current) return;
        var window = active.Query(new { op = "auto_mix_window", duration_ms = status.Duration, position_ms = status.Position });
        if (!window.GetProperty("prepare").GetBoolean()) return;
        mixAttempt = serial;
        string mode = repeatMode;
        try
        {
            var prepared = await Task.Run(() =>
            {
                var choice = active.Query(new { op = "queue_destination", count = current.Count, selected = current.Selected,
                    step = 1, repeat = mode, automatic = true }).GetProperty("index");
                if (choice.ValueKind == JsonValueKind.Null || choice.GetInt32() == current.Selected) return null;
                int index = choice.GetInt32();
                var item = Index(current.Saved, new { op = "queue", command = new {
                    operation = "queue_window", queue = current.Id, offset = index, limit = 1 } }, current.Account);
                var media = Media.Decode(item.GetProperty("rows")[0]);
                if (media.Id == current.Media.Id) return null;
                var path = current.Saved ? Index(true, new { op = "locate", video = false, id = media.Id }, current.Account)
                    .GetProperty("path").GetString() : media.Path;
                return path is not null && Path.IsPathFullyQualified(path)
                    ? new PendingMix(Guid.NewGuid().ToString("N"), current, current with { Selected = index, Media = media }, path) : null;
            });
            if (prepared is null || closed || serial != activitySerial || queue != current || repeatMode != mode) return;
            await Task.Run(() => Mpv(active, new { action = "prepare_mix", source = prepared.Path, key = prepared.Key }));
            pendingMix = prepared;
        }
        catch (Exception) { }
    }

    private async Task AdoptMix(AuralisSession active, string key, long serial, MpvStatus status)
    {
        var mix = pendingMix;
        pendingMix = null;
        if (mix == null || mix.Key != key || serial != activitySerial || queue != mix.Previous)
        {
            if (serial == activitySerial) StopMpv();
            return;
        }
        try
        {
            await SaveBookmark(0);
            var file = await StorageFile.GetFileFromPathAsync(mix.Path);
            if (!mix.Next.Saved)
                await Task.Run(() => BindLocalMedia(active, mix.Next.Media.Id, mix.Path));
            if (closed || serial != activitySerial || queue != mix.Previous) return;
            var next = mix.Next;
            await Task.Run(() => Index(next.Saved, new { op = "queue", command = new {
                operation = "queue_select", queue = next.Id, position = next.Selected } }, next.Account));
            if (closed || serial != activitySerial || queue != mix.Previous) return;
            queue = next;
            playingSource?.Dispose();
            playingSource = MediaSource.CreateFromStorageFile(file);
            resumeSource = null;
            resumeAt = status.Position;
            activityMedia = new ActivityMedia(next.Media.Id, next.Media.Title, next.Media.Artist, next.Saved, false, next.Account);
            activitySerial++;
            activityPaused = true;
            nowPlaying.Text = next.Media.Label;
            RefreshPlaybackMedia(mix.Path);
            UpdateControls();
        }
        catch (Exception)
        {
            if (serial == activitySerial) StopMpv();
        }
    }

    private async Task ChangeLyrics(bool importing)
    {
        if (activityMedia is not { Video: false } media || session is not { } active) return;
        long serial = activitySerial;
        string? text = null;
        bool qrc = false;
        if (importing)
        {
            var picker = new FileOpenPicker();
            foreach (var extension in new[] { ".lrc", ".qrc", ".txt" }) picker.FileTypeFilter.Add(extension);
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
            var file = await picker.PickSingleFileAsync();
            if (file == null || closed || serial != activitySerial) return;
            text = await ReadBackup(file, 256 * 1024);
            qrc = string.Equals(file.FileType, ".qrc", StringComparison.OrdinalIgnoreCase);
        }
        if (closed || serial != activitySerial) return;
        await StoreLyrics(active, media, text, qrc, publish: importing);
    }

    private async Task FindLyrics()
    {
        if (activityMedia is not { Video: false } media || session is not { } active) return;
        long serial = activitySerial;
        var duration = mpvStatus?.Duration ?? Math.Max(0L, (long)player.PlaybackSession.NaturalDuration.TotalMilliseconds);
        var sources = await Task.Run(() => active.Query(new { op = "configured_lyric_sources" }).GetProperty("sources"));
        using var client = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false });
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Auralis-Standalone");
        foreach (var source in sources.EnumerateArray())
        {
            if (closed || serial != activitySerial) return;
            var provider = source.GetString();
            var request = active.Query(new { op = "lyric_lookup", source = provider,
                title = media.Title, artist = media.Artist, duration_ms = duration });
            if (request.GetProperty("url").GetString() is not { } address) continue;
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(6));
            string? text;
            try
            {
                var response = await FetchLyricJson(client, address, timeout.Token);
                if (response is null) continue;
                text = active.Query(new { op = "lyric_response", source = provider,
                    title = media.Title, artist = media.Artist, duration_ms = duration, response })
                    .GetProperty("lyrics").GetString();
            }
            catch (Exception error) when (error is HttpRequestException or IOException or JsonException or OperationCanceledException or AuralisException)
            {
                continue;
            }
            if (!string.IsNullOrWhiteSpace(text) && !closed && serial == activitySerial)
            {
                await StoreLyrics(active, media, text, false);
                return;
            }
        }
        if (!closed && serial == activitySerial) message.Text = "Lyrics were unavailable for this track.";
    }

    private static async Task<JsonElement?> FetchLyricJson(HttpClient client, string address, CancellationToken token)
    {
        using var response = await client.GetAsync(address, HttpCompletionOption.ResponseHeadersRead, token);
        if (!response.IsSuccessStatusCode) return null;
        using var remote = await response.Content.ReadAsStreamAsync(token);
        using var bytes = new MemoryStream();
        var buffer = new byte[8192];
        for (int count; (count = await remote.ReadAsync(buffer.AsMemory(), token)) > 0;)
        {
            if (bytes.Length + count > 1024 * 1024) throw new InvalidDataException();
            bytes.Write(buffer, 0, count);
        }
        using var json = JsonDocument.Parse(bytes.ToArray());
        return json.RootElement.Clone();
    }

    private async Task TranslateLyrics(string? deepL = null)
    {
        if (activityMedia is not { Video: false } media || session is not { } active || lyrics == null)
        {
            message.Text = "Save lyrics for this track first.";
            return;
        }
        long sequence = lyricRevision;
        var plan = await Task.Run(() => active.Query(new {
            op = "prepare_lyric_translation", id = media.Id, telegram = media.Telegram, expected_account = media.Account, deepl = deepL != null,
        }));
        var lines = Enumerable.Repeat("", plan.GetProperty("line_count").GetInt32()).ToArray();
        if (plan.GetProperty("translation") is { ValueKind: JsonValueKind.Array } previous)
            lines = previous.EnumerateArray().Select(line => line.GetString() ?? "").ToArray();
        using var client = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false });
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Auralis-Standalone");
        using var overall = new CancellationTokenSource(TimeSpan.FromSeconds(45));
        bool changed = false;
        foreach (var request in plan.GetProperty("requests").EnumerateArray())
        {
            if (closed || sequence != lyricRevision) return;
            if (overall.IsCancellationRequested) break;
            var indices = request.GetProperty("indices").EnumerateArray().Select(index => index.GetInt32()).ToArray();
            if (indices.All(index => lines[index].Length > 0)) continue;
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(overall.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(6));
            try
            {
                object? response;
                if (deepL != null)
                {
                    var (status, translated) = await NativeWorker.Send(JsonSerializer.SerializeToElement(new {
                        method = "POST", url = request.GetProperty("url").GetString(), body = request.GetProperty("body"),
                        token = (string?)null, authorization = $"DeepL-Auth-Key {deepL}" }));
                    if (status != 200) continue;
                    response = translated;
                }
                else response = await FetchLyricJson(client, request.GetProperty("url").GetString()!, timeout.Token);
                if (response is null) continue;
                var result = active.Query(new {
                    op = "lyric_translation_response", provider = request.GetProperty("provider").GetString(),
                    count = indices.Length, response,
                }).GetProperty("lines");
                for (int i = 0; i < indices.Length; i++)
                {
                    if (lines[indices[i]].Length != 0) continue;
                    lines[indices[i]] = result[i].GetString() ?? "";
                    changed = true;
                }
            }
            catch (Exception error) when (error is HttpRequestException or IOException or JsonException or OperationCanceledException or AuralisException) { }
        }
        if (closed || sequence != lyricRevision) return;
        if (changed)
        {
            var result = await Task.Run(() => Write(active, new {
                op = "save_lyric_translation", id = media.Id, telegram = media.Telegram, expected_account = media.Account,
                revision = plan.GetProperty("revision").GetString(), direction = plan.GetProperty("direction").GetString(), lines,
            }));
            if (closed || sequence != lyricRevision) return;
            lyrics = LyricDocument.Decode(result);
            UpdateLyricText();
        }
        message.Text = changed ? "Translation saved." : lines.Any(line => line.Length > 0)
            ? "Saved translation is displayed." : "No aligned translation was available.";
    }

    private async Task StoreLyrics(AuralisSession active, ActivityMedia media, string? text, bool qrc, bool publish = false)
    {
        long revision = ++lyricRevision;
        var result = await Task.Run(() => Write(active, new {
            op = "save_lyrics", id = media.Id, telegram = media.Telegram, expected_account = media.Account, text, qrc, publish,
        }));
        if (closed || revision != lyricRevision) return;
        lyrics = LyricDocument.Decode(result);
        UpdateLyricText();
    }

    private async Task ReadLyrics(ActivityMedia media, long revision)
    {
        if (session is not { } active) return;
        try
        {
            var result = await Task.Run(() =>
            {
                var request = new { op = "saved_lyrics", id = media.Id, telegram = media.Telegram, expected_account = media.Account };
                var saved = active.Query(request);
                if (!media.Telegram || media.Account is null) return saved;
                try
                {
                    var generation = active.Query(new { op = "state" }).GetProperty("generation").GetUInt64();
                    var blob = active.Query(new { op = "worker_lyrics", id = media.Id, expected_account = media.Account });
                    if (blob.GetProperty("compressed").GetString() is not { } compressed) return saved;
                    var text = new System.Text.UTF8Encoding(false, true).GetString(
                        NativeAccountBackup.DecodePortable(compressed, 2 * 1024 * 1024));
                    return active.Command(generation, new { op = "install_synced_lyrics", id = media.Id,
                        expected_account = media.Account, text, portable_revision = blob.GetProperty("portable_revision").GetString() });
                }
                catch (Exception error) when (error is AuralisException or InvalidDataException or FormatException or System.Text.DecoderFallbackException)
                {
                    return saved;
                }
            });
            if (closed || revision != lyricRevision) return;
            lyrics = LyricDocument.Decode(result);
            UpdateLyricText();
        }
        catch (AuralisException) { }
        catch (ObjectDisposedException) { }
    }

    private void ResetLyrics()
    {
        lyricRevision++;
        lyrics = null;
        lyricButton.IsEnabled = false;
        UpdateLyricText();
    }

    private void UpdateLyricText()
    {
        if (lyrics == null && lyricText.Visibility == Visibility.Collapsed) return;
        long position = mpvPlaying ? mpvStatus?.Position ?? 0 : (long)player.PlaybackSession.Position.TotalMilliseconds;
        var line = lyrics?.CurrentLine(position);
        var text = line?.DisplayText ?? lyrics?.Plain ?? "";
        lyricText.Visibility = text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (line is not { Segments.Length: > 0 })
        {
            if (renderedLyricLine != null)
            {
                lyricText.Inlines.Clear();
                renderedLyricLine = null;
            }
            if (lyricText.Text != text) lyricText.Text = text;
            return;
        }

        // Compare the per-segment phases before replacing the visible inline runs.
        if (line == renderedLyricLine && renderedLyricProgress >= 0 && position >= renderedLyricProgress &&
            !line.Segments.Any(segment => segment.Start > renderedLyricProgress && segment.Start <= position ||
                                          segment.End > renderedLyricProgress && segment.End <= position))
            return;
        renderedLyricLine = line;
        renderedLyricProgress = position;
        lyricText.Inlines.Clear();
        foreach (var segment in line.Segments)
        {
            var run = new Microsoft.UI.Xaml.Documents.Run { Text = segment.Text };
            if (segment.Start is not null && segment.Start <= position && (segment.End is null || segment.End > position))
                run.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
            lyricText.Inlines.Add(run);
        }
        if (!string.IsNullOrEmpty(line.Translation))
        {
            lyricText.Inlines.Add(new Microsoft.UI.Xaml.Documents.LineBreak());
            lyricText.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = line.Translation });
        }
    }

    private sealed record LyricSegment(string Text, long? Start, long? End);

    private sealed record LyricLine(long Position, string Text, LyricSegment[] Segments, string? Translation)
    {
        public string DisplayText => string.IsNullOrEmpty(Translation) ? Text : Text + "\n" + Translation;
    }

    private sealed record LyricDocument(string? Plain, LyricLine[] Lines)
    {
        private static long? Timestamp(JsonElement value) => value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out long stamp) ? stamp : null;

        public static LyricDocument? Decode(JsonElement result)
        {
            if (!result.GetProperty("found").GetBoolean()) return null;
            var translation = result.TryGetProperty("translation", out var saved)
                ? saved.EnumerateArray().Select(line => line.GetString() ?? "").ToArray() : [];
            var plain = result.GetProperty("plain").GetString();
            if (plain != null && translation.Any(line => line.Length > 0))
                plain += "\n\n" + string.Join("\n", translation.Where(line => line.Length > 0));
            return new(plain, result.GetProperty("lines").EnumerateArray()
                .Select((line, index) => new LyricLine(line.GetProperty("position_ms").GetInt64(),
                    line.GetProperty("text").GetString() ?? "",
                    line.TryGetProperty("segments", out var pieces) ? pieces.EnumerateArray()
                        .Select(piece => new LyricSegment(piece.GetProperty("text").GetString() ?? "",
                            Timestamp(piece.GetProperty("start_ms")), Timestamp(piece.GetProperty("end_ms"))))
                        .ToArray() : [], index < translation.Length ? translation[index] : null)).ToArray());
        }

        public LyricLine? CurrentLine(long position)
        {
            int low = 0, high = Lines.Length;
            while (low < high)
            {
                int midpoint = (low + high) / 2;
                if (Lines[midpoint].Position <= position) low = midpoint + 1;
                else high = midpoint;
            }
            return low == 0 ? null : Lines[low - 1];
        }
    }

    private void PopulateTrackMenu(MenuFlyout menu, bool subtitles, bool secondary = false)
    {
        menu.Items.Clear();
        if (session is not { } active || mpvStatus is not { Ready: true }) return;
        try
        {
            var select = secondary ? "select_secondary_subtitle" : subtitles ? "select_subtitle" : "select_audio";
            var tracks = Mpv(active, new { action = secondary ? "secondary_subtitle_tracks" :
                subtitles ? "subtitle_tracks" : "audio_tracks" }).GetProperty("tracks");
            if (subtitles)
            {
                var off = new ToggleMenuFlyoutItem { Text = "Off",
                    IsChecked = !tracks.EnumerateArray().Any(track => track.GetProperty("selected").GetBoolean()) };
                off.Click += async (_, _) =>
                {
                    MpvAction(new { action = select, id = (long?)null });
                    if (!secondary) await RememberChannelTrack(active, "subtitles", "no", null, null);
                };
                menu.Items.Add(off);
            }
            foreach (var track in tracks.EnumerateArray())
            {
                long id = track.GetProperty("id").GetInt64();
                var title = track.GetProperty("title").GetString();
                var language = track.GetProperty("language").GetString();
                var label = string.IsNullOrWhiteSpace(title) ? $"Track {id}" : title;
                var item = new ToggleMenuFlyoutItem {
                    Text = string.IsNullOrWhiteSpace(language) ? label : $"{label} · {language}",
                    IsChecked = track.GetProperty("selected").GetBoolean(),
                };
                item.Click += async (_, _) =>
                {
                    MpvAction(new { action = select, id });
                    if (!secondary) await RememberChannelTrack(active, subtitles ? "subtitles" : "audio",
                        id.ToString(System.Globalization.CultureInfo.InvariantCulture), title, language);
                };
                menu.Items.Add(item);
            }
            if (!subtitles)
            {
                if (menu.Items.Count == 0) menu.Items.Add(new MenuFlyoutItem { Text = "No audio tracks", IsEnabled = false });
                return;
            }
            menu.Items.Add(new MenuFlyoutSeparator());
            var prefix = secondary ? "secondary-sub-" : "sub-";
            foreach (var (label, property, value, relative) in new[] {
                ("Subtitles 0.25 s Earlier", "delay", -0.25, true),
                ("Subtitles 0.25 s Later", "delay", 0.25, true),
                ("Reset Subtitle Delay", "delay", 0.0, false),
                ("Increase Subtitle Size", "scale", 0.1, true),
                ("Decrease Subtitle Size", "scale", -0.1, true),
                ("Reset Subtitle Size", "scale", 1.0, false),
            })
            {
                var item = new MenuFlyoutItem { Text = label };
                item.Click += (_, _) =>
                {
                    try
                    {
                        var options = Write(active, new { op = "adjust_subtitle_style", key = prefix + property, value, relative });
                        Mpv(active, new { action = "subtitle_style", options });
                    }
                    catch (AuralisException) { message.Text = "Subtitle settings could not be updated."; }
                };
                menu.Items.Add(item);
            }
        }
        catch (AuralisException) { message.Text = "Media tracks could not be read."; }
    }

    private Task RememberChannelTrack(AuralisSession active, string key, string id, string? title, string? language)
    {
        if (activityMedia is not { Video: true, Telegram: true, Account: { } account } media) return Task.CompletedTask;
        var value = new Dictionary<string, string> { ["id"] = id };
        if (title is { Length: <= 128 }) value["title"] = title;
        if (language is { Length: <= 128 }) value["language"] = language;
        return TryWrite(active, new { op = "set_video_channel_preference", id = media.Id,
            expected_account = account, key, value });
    }

    private async Task AddMpvSubtitle()
    {
        long serial = activitySerial;
        var picker = new FileOpenPicker();
        foreach (var extension in new[] { ".srt", ".ass", ".ssa", ".vtt", ".sup", ".sub" })
            picker.FileTypeFilter.Add(extension);
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        var file = await picker.PickSingleFileAsync();
        if (file != null && mpvPlaying && serial == activitySerial) MpvAction(new { action = "add_subtitle", path = file.Path });
    }

    private void MpvAction(object request)
    {
        if (closed || session is not { } active) return;
        try { Mpv(active, request); }
        catch (AuralisException) { message.Text = "The playback command could not be completed."; }
    }

    private static JsonElement Mpv(AuralisSession active, object request)
        => Write(active, new { op = "desktop_mpv", request });

    private object? BookmarkRequest(long? position = null)
    {
        if (activityMedia is not { } current || playingSource == null || resumeSource != null) return null;
        var mpv = mpvPlaying ? mpvStatus : null;
        if (mpvPlaying && position == null && mpv is not { Ready: true }) return null;
        var duration = mpv?.Duration ?? Math.Max(0, (long)player.PlaybackSession.NaturalDuration.TotalMilliseconds);
        var time = position ?? mpv?.Position ?? Math.Max(0, (long)player.PlaybackSession.Position.TotalMilliseconds);
        return new { op = "save_playback_bookmark", telegram = current.Telegram, video = current.Video,
            expected_account = current.Account, bookmark = new { id = current.Id, position_ms = time, duration_ms = duration } };
    }

    private async Task SaveBookmark(long? position = null)
    {
        var request = BookmarkRequest(position);
        if (request != null && session is { } active) await TryWrite(active, request);
    }

    private long PlaybackPosition => mpvPlaying ? mpvStatus?.Position ?? 0L
        : Math.Max(0L, (long)player.PlaybackSession.Position.TotalMilliseconds);

    private void PopulateVideoTimeline(MenuFlyout menu)
    {
        menu.Items.Clear();
        if (activityMedia is not { Video: true } media || session is not { } active) return;
        try
        {
            var timeline = active.Query(new { op = "video_timeline", id = media.Id, telegram = media.Telegram,
                expected_account = media.Account });
            long position = PlaybackPosition;
            long serial = activitySerial;
            bool watched = timeline.GetProperty("watched").GetBoolean();
            var toggle = new MenuFlyoutItem { Text = watched ? "Mark unwatched" : "Mark watched" };
            toggle.Click += async (_, _) =>
            {
                if (serial == activitySerial) await TryWrite(active, new { op = "set_watched", id = media.Id,
                    telegram = media.Telegram, expected_account = media.Account, watched = !watched });
            };
            menu.Items.Add(toggle);
            void AddMark(string label, long at)
            {
                var entry = new MenuFlyoutItem { Text = label };
                entry.Click += (_, _) => { if (serial == activitySerial) SeekPlaybackTo(at); };
                menu.Items.Add(entry);
            }
            foreach (var mark in timeline.GetProperty("bookmarks").EnumerateArray())
            {
                long at = mark.GetProperty("at").GetInt64();
                var title = mark.GetProperty("label").GetString();
                AddMark(string.IsNullOrWhiteSpace(title) ? $"Bookmark · {TimeSpan.FromMilliseconds(at):g}" : title, at);
            }
            foreach (var segment in timeline.GetProperty("segments").EnumerateArray())
            {
                long at = segment.GetProperty("at").GetInt64();
                if (position < segment.GetProperty("from").GetInt64() || position >= at) continue;
                var title = segment.GetProperty("label").GetString();
                AddMark(string.IsNullOrWhiteSpace(title) ? "Skip segment" : $"Skip {title}", at);
            }
        }
        catch (AuralisException) { }
        if (menu.Items.Count == 0) menu.Items.Add(new MenuFlyoutItem { Text = "No bookmarks here", IsEnabled = false });
    }

    private void ApplyVideoAutoSkip(long position)
    {
        if (!videoAutoSkip || activityMedia?.Video != true || currentVideoTimeline is not { } timeline) return;
        foreach (var segment in timeline.GetProperty("segments").EnumerateArray())
        {
            long end = segment.GetProperty("at").GetInt64();
            if (position >= end || position < segment.GetProperty("from").GetInt64()) continue;
            if (end != lastAutoSkip) SeekPlaybackTo(end);
            lastAutoSkip = end;
            return;
        }
        lastAutoSkip = -1;
    }

    private void SeekPlayback(int step) => SeekPlaybackTo(PlaybackPosition + step * videoSeekSeconds * 1000L);

    private void SeekPlaybackTo(long position)
    {
        if (playingSource == null) return;
        if (mpvPlaying && mpvStatus is { Ready: true } state)
            MpvAction(new { action = "seek", position_ms = Math.Clamp(position, 0L, state.Duration) });
        else if (!mpvPlaying && player.PlaybackSession.CanSeek)
        {
            var playback = player.PlaybackSession;
            playback.Position = TimeSpan.FromMilliseconds(Math.Clamp((double)position,
                0, playback.NaturalDuration.TotalMilliseconds));
        }
    }

    private async Task EditNativeChrome()
    {
        if (session is not { } active) return;
        var choices = new ComboBox { Header = "App navigation", ItemsSource = new[] { "Classic", "Expressive", "Full width" },
            SelectedIndex = navigationStyle == "classic" ? 0 : navigationStyle == "expressive" ? 1 : 2 };
        var radius = new Slider { Header = "Corner radius", Minimum = 0, Maximum = 40, StepFrequency = 5, Value = navigationRadius };
        var motion = new ToggleSwitch { Header = "Reduce motion", IsOn = reducedMotion };
        var controls = new StackPanel { Spacing = 14 };
        controls.Children.Add(choices); controls.Children.Add(radius); controls.Children.Add(motion);
        radius.Visibility = choices.SelectedIndex == 2 ? Visibility.Collapsed : Visibility.Visible;
        choices.SelectionChanged += (_, _) => radius.Visibility = choices.SelectedIndex == 2 ? Visibility.Collapsed : Visibility.Visible;
        var dialog = new ContentDialog { Title = "Appearance & startup", Content = controls,
            XamlRoot = ((FrameworkElement)Content).XamlRoot, PrimaryButtonText = "Save", CloseButtonText = "Cancel" };
        if (await dialog.ShowAuralisAsync() != ContentDialogResult.Primary) return;
        var selected = new[] { "classic", "expressive", "fullWidth" }[Math.Clamp(choices.SelectedIndex,0,2)];
        var value = radius.Value; var reduced = motion.IsOn;
        var settings = await Task.Run(() =>
        {
            var prefs = active.Query(new { op = "preferences" }).EnumerateObject()
                .ToDictionary(item => item.Name, item => (object)item.Value.Clone());
            prefs["navigation_style"] = selected; prefs["navigation_radius"] = value; prefs["reduced_motion"] = reduced;
            Write(active, new { op = "set_preferences", preferences = prefs });
            return active.Query(new { op = "preferences" });
        });
        ApplyRepeat(settings);
    }

    private void ApplyRepeat(JsonElement settings)
    {
        if (settings.TryGetProperty("navigation_style", out var nav)) navigationStyle = nav.GetString() ?? "fullWidth";
        if (settings.TryGetProperty("navigation_radius", out var radius) && radius.TryGetDouble(out var r)) navigationRadius = Math.Clamp(r, 0, 40);
        reducedMotion = settings.TryGetProperty("reduced_motion", out var motion) && motion.ValueKind == JsonValueKind.True;
        updateChrome?.Invoke();
        defaultVideoSpeed = settings.GetProperty("video_speed").GetDouble();
        autoMixEnabled = settings.GetProperty("auto_mix").GetBoolean();
        videoAutoplay = settings.GetProperty("video_autoplay").GetBoolean();
        videoSeekSeconds = settings.GetProperty("video_seek_seconds").GetInt32();
        videoAutoAdvance = settings.GetProperty("video_auto_advance").GetBoolean();
        videoAutoSkip = settings.GetProperty("video_auto_skip").GetBoolean();
        videoPitchCorrection = settings.GetProperty("video_pitch_correction").GetBoolean();
        repeatMode = settings.GetProperty("repeat").GetString() ?? "off";
        repeat.SelectedIndex = Array.IndexOf(RepeatModes, repeatMode);
    }

    private async Task SaveVolume()
    {
        if (session is { } active) await TryWrite(active, new { op = "set_volume", volume = volume.Value });
    }

    private async Task TryWrite(AuralisSession active, object request)
    {
        try { await Task.Run(() => Write(active, request)); }
        catch (Exception) { if (!closed) message.Text = "Playback settings could not be saved."; }
    }

    private static long BookmarkPosition(AuralisSession active, ActivityMedia media)
        => active.Query(new { op = "playback_bookmark", telegram = media.Telegram, video = media.Video,
            expected_account = media.Account, id = media.Id }).GetProperty("position_ms").GetInt64();

    private static JsonElement Write(AuralisSession active, object request)
    {
        var generation = active.Query(new { op = "state" }).GetProperty("generation").GetUInt64();
        return active.Command(generation, request);
    }

    private sealed record MpvStatus(bool Ready, bool Paused, bool Buffering, long Position, long Duration, double Speed, string? Outcome, bool MixSupported, string? Mixed)
    {
        public bool Playing => Ready && !Paused && !Buffering && Speed > 0;

        public static MpvStatus Decode(JsonElement value) => new(
            value.GetProperty("ready").GetBoolean(), value.GetProperty("paused").GetBoolean(),
            value.GetProperty("buffering").GetBoolean(), value.GetProperty("position_ms").GetInt64(),
            value.GetProperty("duration_ms").GetInt64(), value.GetProperty("speed").GetDouble(),
            value.GetProperty("outcome").GetString(),
            value.TryGetProperty("mix_supported", out var mix) && mix.GetBoolean(),
            value.TryGetProperty("mixed", out var mixed) ? mixed.GetString() : null);
    }

    private sealed record Page(bool Saved, bool Video, int Offset, int Count, long Revision, Media[] Rows, string? Location, string Search, string? Account);
    private sealed record PendingMix(string Key, PlaybackQueue Previous, PlaybackQueue Next, string Path);
    private sealed record PlaybackQueue(bool Saved, bool Video, long Id, int Selected, int Count, Media Media, string? Account, bool Shuffled = false);
    private sealed record Media(string Id, string Title, string Artist, string? Path)
    {
        public string Label => string.IsNullOrWhiteSpace(Artist) ? Title : $"{Title} — {Artist}";

        public static Media Decode(JsonElement row) => new(row.GetProperty("id").GetString()!,
            row.GetProperty("title").GetString()!, row.GetProperty("artist").GetString() ?? "",
            row.TryGetProperty("path", out var path) ? path.GetString() : null);
    }
}

using Auralis.Core;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Auralis.Standalone;

internal static class NativeWorker
{
    private static readonly HttpClient Client = new(new HttpClientHandler { AllowAutoRedirect = false })
    {
        Timeout = TimeSpan.FromSeconds(20)
    };

    private static long Now() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
    private static string Nonce() => Convert.ToBase64String(RandomNumberGenerator.GetBytes(24))
        .Replace('+', '-').Replace('/', '_');

    internal static void Restore(AuralisSession session, string path)
    {
        if (!File.Exists(path)) return;
        var generation = session.Query(new { op = "state" }).GetProperty("generation").GetUInt64();
        session.Command(generation, new { op = "worker_restore_windows", path });
        path = RoomVault(path);
        if (File.Exists(path))
            session.Command(generation, new { op = "online_room_restore_windows", path });
    }

    internal static async Task Exchange(AuralisSession session, string path, object? login = null, bool logout = false)
    {
        var generation = session.Query(new { op = "state" }).GetProperty("generation").GetUInt64();
        string Saved() => session.Query(new { op = "worker_session" }).GetProperty("saved").GetRawText();
        var previous = Saved();
        var request = logout
            ? session.Command(generation, new { op = "worker_logout" })
            : session.Command(generation, new { op = "worker_start", login, nonce = Nonce(), now_ms = Now(), library_root = Path.Combine(Path.GetDirectoryName(path)!, "telegram") });
        while (true)
        {
            var lease = request.TryGetProperty("lease", out var leaseValue) ? leaseValue.GetUInt64() : 0;
            var current = Saved();
            if (current != previous)
            {
                try { session.Command(generation, new { op = "worker_save_windows", path }); }
                catch
                {
                    try { session.Command(generation, new { op = "worker_abort", lease }); }
                    catch (Exception) { }
                    throw;
                }
                previous = current;
            }
            if (request.TryGetProperty("done", out _)) break;
            try
            {
                var (status, result) = await Send(request);
                request = session.Command(generation, new { op = "worker_reply",
                    reply = new { lease, status, body = result, now_ms = Now(), nonce = Nonce() } });
            }
            catch
            {
                try { session.Command(generation, new { op = "worker_abort", lease }); }
                catch (Exception) { }
                throw;
            }
        }
        if (request.TryGetProperty("http_error", out _))
            throw new HttpRequestException("The Worker rejected the sync request.");
        if (logout) return;
        try
        {
            if (session.Query(new { op = "telegram_session" }).GetProperty("saved_account").GetString() is not { } account) return;
            var state = session.Query(new { op = "queue_manifests", expected_account = account, changes_only = true });
            if (state.TryGetProperty("owner", out var owner))
                session.Command(generation, new { op = "apply_portable_settings", expected_account = account,
                    expected_worker = owner.GetString(), cursor = state.GetProperty("cursor").GetInt64(),
                    records = PortableManifestRecords(state) });
        }
        catch (AuralisException) { }
    }

    internal static List<object[]> PortableManifestRecords(JsonElement state)
    {
        var records = new List<object[]>();
        foreach (var entry in state.GetProperty("manifests").EnumerateArray())
        {
            try
            {
                using var item = JsonDocument.Parse(NativeAccountBackup.DecodePortable(
                    entry.GetProperty("compressed").GetString()!, 6000));
                records.Add([entry.GetProperty("key").GetString()!, item.RootElement.Clone()]);
            }
            catch (Exception error) when (error is InvalidDataException or FormatException or JsonException) { }
        }
        return records;
    }

    private static string RoomVault(string syncVault) =>
        Path.Combine(Path.GetDirectoryName(syncVault)!, "native-room.dpapi");

    internal static async Task<JsonElement> Room(AuralisSession core, string syncVault, object action)
    {
        var generation = core.Query(new { op = "state" }).GetProperty("generation").GetUInt64();
        JsonElement View() => core.Query(new { op = "online_room", now_ms = Environment.TickCount64 });
        string Saved() => core.Query(new { op = "online_room_recovery" }).GetProperty("saved").GetRawText();
        var previous = Saved();
        void Persist()
        {
            if (Saved() != previous)
                core.Command(generation, new { op = "online_room_save_windows", path = RoomVault(syncVault) });
        }
        var command = JsonSerializer.SerializeToElement(action);
        bool poll = command.GetProperty("action").GetString() == "poll";
        if (poll) command = JsonSerializer.SerializeToElement(new { action = "poll", clock_ms = Environment.TickCount64 });
        var request = core.Command(generation, new { op = "online_room_start", request = command, now_ms = Now() });
        if (request.TryGetProperty("deferred", out _))
        {
            Persist();
            return View();
        }
        var lease = request.GetProperty("lease").GetUInt64();
        try
        {
            var sent_ms = Environment.TickCount64;
            var (status, body) = await Send(request);
            var reply = core.Command(generation, new { op = "online_room_reply", lease, status, body,
                sent_ms, received_ms = Environment.TickCount64 });
            Persist();
            if (reply.TryGetProperty("http_error", out _))
                throw new HttpRequestException("The Worker rejected the room request.");
            return View();
        }
        catch
        {
            try { core.Command(generation, new { op = "online_room_abort", lease, clock_ms = Environment.TickCount64 }); }
            catch (Exception) { }
            if (poll) return View();
            throw;
        }
    }

    internal static async Task<string> Poster(string address)
    {
        if (!Uri.TryCreate(address, UriKind.Absolute, out var url) || url.Scheme != "https"
            || url.Host != "image.tmdb.org" || !url.AbsolutePath.StartsWith("/t/p/w342/", StringComparison.Ordinal))
            throw new InvalidDataException();
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        using var response = await Client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, deadline.Token);
        response.EnsureSuccessStatusCode();
        await using var input = await response.Content.ReadAsStreamAsync(deadline.Token);
        var bytes = new byte[512 * 1024 + 1];
        var count = await input.ReadAtLeastAsync(bytes, bytes.Length, throwIfEndOfStream: false, cancellationToken: deadline.Token);
        if (count == bytes.Length) throw new InvalidDataException();
        return Convert.ToBase64String(bytes, 0, count);
    }

    internal static async Task<(int Status, JsonElement Body)> Send(JsonElement request)
    {
        using var message = new HttpRequestMessage(new HttpMethod(request.GetProperty("method").GetString()!),
            request.GetProperty("url").GetString());
        message.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        if (request.TryGetProperty("authorization", out var authorization) && authorization.GetString() is { } value)
            message.Headers.TryAddWithoutValidation("Authorization", value);
        if (request.GetProperty("token").GetString() is { } token)
            message.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
        if (request.GetProperty("body") is { ValueKind: JsonValueKind.Object } body)
            message.Content = new StringContent(body.GetRawText(), Encoding.UTF8, "application/json");
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        using var response = await Client.SendAsync(message, HttpCompletionOption.ResponseHeadersRead, deadline.Token);
        var result = JsonSerializer.SerializeToElement(new { });
        if (response.IsSuccessStatusCode)
        {
            await using var input = await response.Content.ReadAsStreamAsync(deadline.Token);
            using var output = new MemoryStream();
            var buffer = new byte[8192];
            int count;
            while ((count = await input.ReadAsync(buffer.AsMemory(), deadline.Token)) != 0)
            {
                if (output.Length + count > 4 * 1024 * 1024) throw new InvalidDataException();
                output.Write(buffer, 0, count);
            }
            output.Position = 0;
            using var data = await JsonDocument.ParseAsync(output, cancellationToken: deadline.Token);
            result = data.RootElement.Clone();
        }
        return ((int)response.StatusCode, result);
    }
}

using Auralis.Core;
using System.Security.Cryptography;
using System.IO.Compression;
using System.Text;
using System.Text.Json;

namespace Auralis.Standalone;

internal sealed class NativeAccountBackup
{
    private readonly AuralisSession core;
    private readonly int iterations;
    private readonly byte[] aad;
    internal int Limit { get; }

    internal NativeAccountBackup(AuralisSession core)
    {
        this.core = core;
        var parameters = core.Query(new { op = "account_backup_parameters" });
        iterations = parameters.GetProperty("iterations").GetInt32();
        aad = Encoding.UTF8.GetBytes(parameters.GetProperty("aad").GetString()!);
        Limit = parameters.GetProperty("max_bytes").GetInt32();
    }

    internal static string SyncedDeepL(AuralisSession core, string passphrase)
    {
        if (passphrase.Length is < 1 or > 1024) throw new InvalidDataException("Invalid sync passphrase.");
        var record = core.Query(new { op = "worker_deep_l" });
        string Field(string name) => record.GetProperty(name).GetString()!;
        static byte[] Decode(string encoded)
        {
            var standard = encoded.Replace('-', '+').Replace('_', '/');
            return Convert.FromBase64String(standard.PadRight((standard.Length + 3) / 4 * 4, '='));
        }
        var key = Rfc2898DeriveBytes.Pbkdf2(passphrase, Encoding.UTF8.GetBytes(Field("salt")),
            record.GetProperty("iterations").GetInt32(), HashAlgorithmName.SHA256, 32);
        var box = Decode(Field("sealed"));
        var plain = new byte[box.Length - 28];
        try
        {
            bool Matches(string value, string expected) => CryptographicOperations.FixedTimeEquals(
                HMACSHA256.HashData(key, Encoding.UTF8.GetBytes($"auralis/deepl/id/{value}")), Decode(expected));
            if (!Matches("verification", Field("proof"))) throw new InvalidDataException("The sync passphrase did not match.");
            using var cipher = new AesGcm(key, 16);
            cipher.Decrypt(box.AsSpan(0, 12), box.AsSpan(12, plain.Length),
                box.AsSpan(12 + plain.Length, 16), plain, Encoding.UTF8.GetBytes(Field("aad")));
            using var payload = JsonDocument.Parse(plain);
            var secret = payload.RootElement.GetProperty("secret").GetString()!;
            if (payload.RootElement.GetProperty("label").ValueKind != JsonValueKind.String || !Matches(secret, Field("id")))
                throw new InvalidDataException("Invalid encrypted DeepL credential.");
            return secret;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(key);
            CryptographicOperations.ZeroMemory(plain);
        }
    }

    internal static void PublishCredential(AuralisSession core, string provider, string secret, string passphrase)
    {
        bool deepL = provider == "deep_l";
        int maximum = deepL ? 256 : 4096;
        if (passphrase.Length is < 1 or > 1024 || provider is not ("deep_l" or "tmdb")
            || secret.Length < (deepL ? 8 : 1) || secret.Length > maximum
            || secret.Any(ch => !char.IsAsciiLetterOrDigit(ch) && !(deepL ? "-_:" : "-_.").Contains(ch)))
            throw new InvalidDataException();
        var generation = core.Query(new { op = "state" }).GetProperty("generation").GetUInt64();
        var record = core.Query(new { op = "worker_credential_parameters" });
        string Field(string name) => record.GetProperty(name).GetString()!;
        var key = Rfc2898DeriveBytes.Pbkdf2(passphrase, Encoding.UTF8.GetBytes(Field("salt")),
            record.GetProperty("iterations").GetInt32(), HashAlgorithmName.SHA256, 32);
        try
        {
            byte[] Identify(string value) => HMACSHA256.HashData(key, Encoding.UTF8.GetBytes($"auralis/deepl/id/{value}"));
            static string UrlBase64(byte[] bytes) => Convert.ToBase64String(bytes).Replace('+', '-').Replace('/', '_');
            var verification = UrlBase64(Identify("verification")).TrimEnd('=');
            if (record.GetProperty("proof").GetString() is { } known &&
                !CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(verification), Encoding.ASCII.GetBytes(known)))
                throw new InvalidDataException("The sync passphrase did not match.");
            var id = UrlBase64(Identify(secret)).TrimEnd('=');
            var aad = Encoding.UTF8.GetBytes(deepL ? $"auralis/deepl/record/{id}" : Field("tmdb_aad"));
            var plaintext = deepL
                ? JsonSerializer.SerializeToUtf8Bytes(new { secret, label = "Auralis Native" })
                : JsonSerializer.SerializeToUtf8Bytes(new object[] { DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), secret });
            var combined = new byte[12 + plaintext.Length + 16];
            try
            {
                RandomNumberGenerator.Fill(combined.AsSpan(0, 12));
                using var cipher = new AesGcm(key, 16);
                cipher.Encrypt(combined.AsSpan(0, 12), plaintext, combined.AsSpan(12, plaintext.Length),
                    combined.AsSpan(12 + plaintext.Length, 16), aad);
            }
            finally { CryptographicOperations.ZeroMemory(plaintext); }
            object request = deepL ? new { provider, id, @sealed = UrlBase64(combined) }
                : new { provider, @sealed = Convert.ToBase64String(combined) };
            core.Command(generation, new { op = "worker_stage_credential",
                expected_worker = Field("owner"), verification, request });
        }
        finally { CryptographicOperations.ZeroMemory(key); }
    }

    internal static byte[] DecodePortable(string encoded, int limit)
    {
        using var compressed = new MemoryStream(Convert.FromBase64String(encoded));
        using var decoder = new GZipStream(compressed, CompressionMode.Decompress);
        var buffer = new byte[limit + 1];
        var count = decoder.ReadAtLeast(buffer, buffer.Length, throwIfEndOfStream: false);
        if (count > limit) throw new InvalidDataException();
        return buffer.AsSpan(0, count).ToArray();
    }

    internal static string? SyncedTmdb(AuralisSession core, string passphrase)
    {
        if (passphrase.Length is < 1 or > 1024) throw new InvalidDataException("Invalid sync passphrase.");
        var record = core.Query(new { op = "worker_tmdb" });
        string Field(string name) => record.GetProperty(name).GetString()!;
        var box = DecodePortable(Field("compressed"), 6000);
        if (box.Length <= 28) throw new InvalidDataException();
        var key = Rfc2898DeriveBytes.Pbkdf2(passphrase, Encoding.UTF8.GetBytes(Field("salt")),
            record.GetProperty("iterations").GetInt32(), HashAlgorithmName.SHA256, 32);
        var plain = new byte[box.Length - 28];
        try
        {
            using var cipher = new AesGcm(key, 16);
            cipher.Decrypt(box.AsSpan(0, 12), box.AsSpan(12, plain.Length),
                box.AsSpan(12 + plain.Length, 16), plain, Encoding.UTF8.GetBytes(Field("aad")));
            using var payload = JsonDocument.Parse(plain);
            if (payload.RootElement.GetArrayLength() != 2 || !payload.RootElement[0].TryGetInt64(out _))
                throw new InvalidDataException();
            return payload.RootElement[1].GetString();
        }
        finally
        {
            CryptographicOperations.ZeroMemory(key);
            CryptographicOperations.ZeroMemory(plain);
        }
    }

    internal string Seal(string payload, string password)
    {
        if (password.Length is < 10 or > 1024) throw new ArgumentException("Invalid backup password length.");
        var salt = RandomNumberGenerator.GetBytes(16);
        var key = Rfc2898DeriveBytes.Pbkdf2(password, salt, iterations, HashAlgorithmName.SHA256, 32);
        var plain = Encoding.UTF8.GetBytes(payload);
        var combined = new byte[12 + plain.Length + 16];
        RandomNumberGenerator.Fill(combined.AsSpan(0, 12));
        try
        {
            using var cipher = new AesGcm(key, 16);
            cipher.Encrypt(combined.AsSpan(0, 12), plain, combined.AsSpan(12, plain.Length),
                combined.AsSpan(12 + plain.Length, 16), aad);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(key);
            CryptographicOperations.ZeroMemory(plain);
        }
        return core.Query(new { op = "wrap_account_backup", salt = Convert.ToBase64String(salt),
            @sealed = Convert.ToBase64String(combined) }).GetProperty("text").GetString()!;
    }

    internal string Open(string text, string password)
    {
        if (password.Length > 1024) throw new ArgumentException("Invalid backup password length.");
        var envelope = core.Query(new { op = "unwrap_account_backup", text });
        var salt = Convert.FromBase64String(envelope.GetProperty("salt").GetString()!);
        var combined = Convert.FromBase64String(envelope.GetProperty("box").GetString()!);
        var key = Rfc2898DeriveBytes.Pbkdf2(password, salt, iterations, HashAlgorithmName.SHA256, 32);
        var plain = new byte[combined.Length - 28];
        try
        {
            using var cipher = new AesGcm(key, 16);
            cipher.Decrypt(combined.AsSpan(0, 12), combined.AsSpan(12, plain.Length),
                combined.AsSpan(12 + plain.Length, 16), plain, aad);
            return new UTF8Encoding(false, true).GetString(plain);
        }
        finally
        {
            CryptographicOperations.ZeroMemory(key);
            CryptographicOperations.ZeroMemory(plain);
        }
    }
}

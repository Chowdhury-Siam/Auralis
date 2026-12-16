using System;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace Auralis.Core;

public sealed class AuralisException(string code) : InvalidOperationException(code)
{
    public string Code { get; } = code;
}

/// <summary>Independent core session. Run disk and polling calls off the UI thread.</summary>
public sealed class AuralisSession : IDisposable
{
    private readonly object gate = new();
    private ulong handle;

    public AuralisSession(string? storage, string? account)
    {
        if (Native.auralis_core_abi() != 1)
            throw new AuralisException("unsupported_abi");
        handle = Send(new { storage, account }, Native.auralis_app_open).GetProperty("handle").GetUInt64();
    }

    public JsonElement Command(ulong generation, object command)
    {
        lock (gate)
            return Send(new { generation, command },
                (IntPtr input, nuint length, IntPtr size) => Native.auralis_app_command(
                    Active(), input, length, size));
    }

    public JsonElement Query(object query)
    {
        lock (gate)
            return Send(query,
                (IntPtr input, nuint length, IntPtr size) => Native.auralis_app_query(
                    Active(), input, length, size));
    }

    public ulong Subscribe()
    {
        lock (gate)
        {
            ulong id = Native.auralis_app_subscribe(Active());
            return id != 0 ? id : throw new AuralisException("subscription_unavailable");
        }
    }

    public JsonElement Poll(ulong subscription, int limit = 64)
    {
        if (limit is < 1 or > 64) throw new ArgumentOutOfRangeException(nameof(limit));
        lock (gate)
            return Unwrap(Read(size => Native.auralis_app_poll(Active(), subscription, (nuint)limit, size)));
    }

    public bool Unsubscribe(ulong subscription)
    {
        lock (gate)
            return Native.auralis_app_unsubscribe(Active(), subscription) == 1;
    }

    public void Dispose()
    {
        lock (gate)
        {
            if (handle != 0) Native.auralis_app_close(handle);
            handle = 0;
        }
    }

    public static JsonElement MediaIndex(string root, object request)
    {
        IntPtr path = Marshal.StringToCoTaskMemUTF8(root);
        try
        {
            var bytes = JsonSerializer.SerializeToUtf8Bytes(request);
            var pinned = GCHandle.Alloc(bytes, GCHandleType.Pinned);
            try
            {
                using var document = JsonDocument.Parse(Read(size =>
                    Native.auralis_offline_index(path, pinned.AddrOfPinnedObject(), (nuint)bytes.Length, size)));
                return document.RootElement.Clone();
            }
            finally { pinned.Free(); }
        }
        finally { Marshal.FreeCoTaskMem(path); }
    }

    private ulong Active() => handle != 0 ? handle : throw new ObjectDisposedException(nameof(AuralisSession));

    private delegate IntPtr JsonCall(IntPtr bytes, nuint length, IntPtr outputLength);

    private static JsonElement Send(object request, JsonCall call)
    {
        var bytes = JsonSerializer.SerializeToUtf8Bytes(request);
        var pinned = GCHandle.Alloc(bytes, GCHandleType.Pinned);
        try
        {
            return Unwrap(Read(size => call(pinned.AddrOfPinnedObject(), (nuint)bytes.Length, size)));
        }
        finally
        {
            pinned.Free();
        }
    }

    private static byte[] Read(Func<IntPtr, IntPtr> call)
    {
        IntPtr size = Marshal.AllocHGlobal(IntPtr.Size);
        try
        {
            Marshal.WriteIntPtr(size, IntPtr.Zero);
            IntPtr pointer = call(size);
            if (pointer == IntPtr.Zero) throw new AuralisException("native_io");
            nuint length = unchecked((nuint)Marshal.ReadIntPtr(size));
            try
            {
                var result = new byte[checked((int)length)];
                Marshal.Copy(pointer, result, 0, result.Length);
                return result;
            }
            finally
            {
                Native.auralis_bytes_destroy(pointer, length);
            }
        }
        finally
        {
            Marshal.FreeHGlobal(size);
        }
    }

    private static JsonElement Unwrap(byte[] result)
    {
        using var doc = JsonDocument.Parse(result);
        var root = doc.RootElement;
        if (!root.GetProperty("ok").GetBoolean())
            throw new AuralisException(root.GetProperty("error").GetString() ?? "unknown");
        return root.GetProperty("value").Clone();
    }
}

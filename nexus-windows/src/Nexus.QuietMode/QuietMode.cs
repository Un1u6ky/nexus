using System.Runtime.InteropServices;
using System.Buffers.Binary;
using System.Security.Cryptography;
using Nexus.Protocol;

namespace Nexus.QuietMode;

public sealed record QuietState(bool On, ulong Since)
{
    public string Feature { get; init; } = FeatureName.QuietMode;
    public string Kind { get; init; } = "state";
    public bool Takes(QuietState incoming) => incoming.Feature == Feature && incoming.Kind == Kind && (incoming.Since > Since || (incoming.Since == Since && incoming.On && !On));
}

public static class QuietBluetooth
{
    public const string Context = "NEXUS-BLE-DESKTOP-QUIET-1";
    public const string FromIosContext = "NEXUS-BLE-IOS-TO-DESKTOP-QUIET-1";

    public static bool IsQuiet(ReadOnlySpan<byte> packet) => packet.Length == 155 && packet.StartsWith("NXQ1"u8);

    public static QuietState? Open(ReadOnlySpan<byte> packet, ulong now, byte[] key)
    {
        if (!IsQuiet(packet) || key.Length != 32) return null;
        Span<byte> body = stackalloc byte[107];
        using var aes = new AesGcm(key, 16);
        try
        {
            aes.Decrypt(packet.Slice(20, 12), packet.Slice(32, 107), packet[139..], body, packet[..20]);
        }
        catch (CryptographicException) { return null; }
        ulong sent = BinaryPrimitives.ReadUInt64BigEndian(body);
        if (Math.Max(sent, now) - Math.Min(sent, now) > 60 || body[8] > 1) return null;
        return new QuietState(body[8] == 1, BinaryPrimitives.ReadUInt64BigEndian(body[9..]));
    }

    public static byte[] Seal(Guid presence, QuietState state, ulong sent, byte[] key, ReadOnlySpan<byte> nonce)
    {
        var packet = new byte[155];
        "NXQ1"u8.CopyTo(packet);
        presence.TryWriteBytes(packet.AsSpan(4, 16), bigEndian: true, out _);
        nonce.CopyTo(packet.AsSpan(20, 12));
        var body = new byte[107];
        BinaryPrimitives.WriteUInt64BigEndian(body, sent);
        body[8] = state.On ? (byte)1 : (byte)0;
        BinaryPrimitives.WriteUInt64BigEndian(body.AsSpan(9), state.Since);
        using var aes = new AesGcm(key, 16);
        aes.Encrypt(nonce, body, packet.AsSpan(32, 107), packet.AsSpan(139), packet.AsSpan(0, 20));
        return packet;
    }
}

/// The shell's Quiet Hours COM service is also used by Windows' Do Not Disturb toggle.
/// The interface is undocumented; treat an unavailable service or unfamiliar profile as unknown.
internal static class QuietHours
{
    private const string Off = "Microsoft.QuietHoursProfile.Unrestricted";
    private const string Priority = "Microsoft.QuietHoursProfile.PriorityOnly";
    private const string Alarms = "Microsoft.QuietHoursProfile.AlarmsOnly";
    private static readonly Guid ClassId = new("f53321fa-34f8-4b7f-b9a3-361877cb94cf");

    [ComImport, Guid("6bff4732-81ec-4ffb-ae67-b6c1bc29631f"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IQuietHoursSettings
    {
        [PreserveSig] int GetUserSelectedProfile(out IntPtr profile);
        [PreserveSig] int SetUserSelectedProfile([MarshalAs(UnmanagedType.LPWStr)] string profile);
    }

    private static T? WithSettings<T>(Func<IQuietHoursSettings, T?> action) where T : struct
    {
        object? instance = null;
        try
        {
            var type = Type.GetTypeFromCLSID(ClassId, throwOnError: true)!;
            instance = Activator.CreateInstance(type);
            return instance is IQuietHoursSettings settings ? action(settings) : null;
        }
        catch (COMException) { return null; }
        catch (InvalidCastException) { return null; }
        finally
        {
            if (instance is not null && Marshal.IsComObject(instance)) Marshal.ReleaseComObject(instance);
        }
    }

    public static bool? Read() => WithSettings<bool>(settings =>
    {
        int result = settings.GetUserSelectedProfile(out var pointer);
        if (result < 0 || pointer == IntPtr.Zero) return null;
        try
        {
            return Marshal.PtrToStringUni(pointer) switch
            {
                Off => false,
                Priority or Alarms => true,
                _ => null,
            };
        }
        finally { Marshal.FreeCoTaskMem(pointer); }
    });

    public static bool Write(bool on) => WithSettings<bool>(settings => settings.SetUserSelectedProfile(on ? Priority : Off) >= 0) == true;
}

/// Runs on the window's thread. Only confirmed shell state is shared.
public sealed class QuietModeModel
{
    private readonly string file;
    private QuietState? state;
    private QuietState? pending;
    private DateTimeOffset pendingUntil;
    public bool Enabled { get; private set; }
    public bool? Current { get; private set; }
    public bool ApplyFailed { get; private set; }
    public Action<string, Guid>? Send { get; set; }
    public Func<IEnumerable<Guid>> Peers { get; set; } = () => [];
    public event Action? Changed;
    public Action<QuietState>? SendBluetooth { get; set; }
    public Action? StopBluetooth { get; set; }

    public QuietModeModel(string directory)
    {
        file = Path.Combine(directory, "quiet-mode.json");
        try
        {
            var saved = FeatureWire.Decode<Saved>(File.ReadAllText(file));
            Enabled = saved?.Enabled ?? false;
            state = saved?.State;
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private sealed record Saved(bool Enabled, QuietState? State);

    public void SetEnabled(bool enabled)
    {
        Enabled = enabled;
        ApplyFailed = false;
        if (!enabled)
        {
            Current = null;
            pending = null;
            StopBluetooth?.Invoke();
        }
        Save();
        if (enabled)
        {
            Tick();
            Broadcast();
            foreach (var id in Peers()) Request(id);
        }
        Changed?.Invoke();
    }

    public void Tick()
    {
        if (!Enabled) return;
        var previous = Current;
        Current = QuietHours.Read();
        if (Current != previous) Changed?.Invoke();
        if (Current is not bool on) return;
        if (pending is { } request)
        {
            if (on == request.On)
            {
                pending = null;
                Record(request);
                return;
            }
            if (DateTimeOffset.UtcNow < pendingUntil) return;
            pending = null;
            ApplyFailed = true;
            Changed?.Invoke();
        }
        if (state?.On != on) Record(new QuietState(on, state is null ? 0 : NextTimestamp()));
        else if (previous is null) Broadcast();
    }

    public void SetLocal(bool on) => Apply(new QuietState(on, NextTimestamp()));

    private void Apply(QuietState value)
    {
        if (!Enabled || Current is null) return;
        ApplyFailed = false;
        if (Current == value.On && pending is null) { Record(value); Changed?.Invoke(); return; }
        if (!QuietHours.Write(value.On))
        {
            ApplyFailed = true;
            Changed?.Invoke();
            return;
        }
        pending = value;
        pendingUntil = DateTimeOffset.UtcNow.AddSeconds(5);
        Tick();
    }

    public void Request(Guid id)
    {
        if (Enabled) Send?.Invoke(FeatureWire.Encode(new FeatureEnvelope { Feature = FeatureName.QuietMode, Kind = "state-request" }), id);
    }

    public void Greet(Guid id)
    {
        if (Enabled && Current is bool on && state is { } known && on == known.On)
            Send?.Invoke(FeatureWire.Encode(known), id);
    }

    public void Receive(Guid id, string json)
    {
        if (!Enabled) return;
        if (FeatureWire.Envelope(json)?.Kind == "state-request") { Greet(id); return; }
        var incoming = FeatureWire.Decode<QuietState>(json);
        if (incoming is not null) ReceiveState(incoming);
    }

    public void ReceiveState(QuietState incoming)
    {
        if (!Enabled || incoming.Kind != "state" || incoming.Feature != FeatureName.QuietMode) return;
        Tick();
        if (pending is { } request && !request.Takes(incoming)) return;
        if (state is { } known && !known.Takes(incoming)) return;
        if (Current == incoming.On && state is { } same && same.On == incoming.On)
        {
            pending = null;
            if (incoming.Since > same.Since) Record(incoming);
            return;
        }
        Apply(incoming);
    }

    private ulong NextTimestamp()
    {
        ulong last = state?.Since ?? 0;
        return Math.Max(FeatureWire.Now(), last == ulong.MaxValue ? last : last + 1);
    }

    private void Record(QuietState value)
    {
        bool shouldBroadcast = state != value;
        state = value;
        Save();
        if (shouldBroadcast) Broadcast();
    }

    private void Broadcast()
    {
        if (Enabled && state is { } known && Current == known.On) SendBluetooth?.Invoke(known);
        foreach (var id in Peers()) Greet(id);
    }

    private void Save()
    {
        try { File.WriteAllText(file, FeatureWire.Encode(new Saved(Enabled, state))); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}

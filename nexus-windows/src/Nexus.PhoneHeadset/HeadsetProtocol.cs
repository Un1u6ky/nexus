using System.Text.Json;
using System.Text.Json.Serialization;

namespace Nexus.PhoneHeadset;

/// <summary>A paired phone that exposes the Bluetooth hands-free profile to Windows.</summary>
public sealed record HeadsetPhone(string Id, string Name);

/// <summary>The state the phone headset helper prints as one JSON line after every change.</summary>
public sealed class HeadsetState
{
    public List<HeadsetPhone> Phones { get; set; } = [];
    /// <summary>idle, connecting, connected or failed.</summary>
    public string Link { get; set; } = "idle";
    /// <summary>idle, incoming, outgoing, active or held.</summary>
    public string Call { get; set; } = "idle";
    public string Caller { get; set; } = "";
    public bool Audio { get; set; }
    public bool Muted { get; set; }
    public bool CanHold { get; set; }
    public bool AudioFailed { get; set; }

    public HeadsetState Copy() => new()
    {
        Phones = [.. Phones],
        Link = Link,
        Call = Call,
        Caller = Caller,
        Audio = Audio,
        Muted = Muted,
        CanHold = CanHold,
        AudioFailed = AudioFailed,
    };
}

/// <summary>One line from the helper: either a state snapshot or an error with a stable code.</summary>
public sealed class HeadsetWire
{
    public string Type { get; set; } = "state";
    public List<HeadsetPhone> Phones { get; set; } = [];
    public string Link { get; set; } = "idle";
    public string Call { get; set; } = "idle";
    public string Caller { get; set; } = "";
    public bool Audio { get; set; }
    public bool Muted { get; set; }
    public bool CanHold { get; set; }
    public bool AudioFailed { get; set; }
    public string? ErrorCode { get; set; }
    public string? Error { get; set; }

    public static HeadsetWire From(HeadsetState state, string? errorCode = null, string? error = null) => new()
    {
        Type = errorCode is null ? "state" : "error",
        Phones = [.. state.Phones],
        Link = state.Link,
        Call = state.Call,
        Caller = state.Caller,
        Audio = state.Audio,
        Muted = state.Muted,
        CanHold = state.CanHold,
        AudioFailed = state.AudioFailed,
        ErrorCode = errorCode,
        Error = error,
    };
}

/// <summary>Creates and parses the newline-delimited JSON spoken between Nexus and the helper.</summary>
public static class HeadsetWireFormat
{
    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    public static string Serialize(HeadsetWire wire) => JsonSerializer.Serialize(wire, Options);

    public static HeadsetWire? Parse(string line)
    {
        try
        {
            return JsonSerializer.Deserialize<HeadsetWire>(line, Options);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static string Command(string type, string? id = null, bool? muted = null, string? digit = null) =>
        JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["type"] = type,
            ["id"] = id,
            ["muted"] = muted,
            ["digit"] = digit,
        }, Options);
}

/// <summary>Stable error keys shared by the helper and the panel; the panel translates them.</summary>
public static class HeadsetErrors
{
    public const string Package = "package";
    public const string Missing = "helper-missing";
    public const string Unsupported = "unsupported";
    public const string Access = "access";
    public const string Registration = "registration";
    public const string Stopped = "helper-stopped";
    public const string Connect = "connect";
    public const string Bluetooth = "bluetooth";
    public const string Generic = "generic";
    public const string Command = "command";

    public static string Text(string? code) => code switch
    {
        Package => "The phone headset package is not registered. Install it in Settings › Drivers and plug-ins.",
        Missing => "The phone headset helper is missing from this install.",
        Unsupported => "This version of Windows does not support phone call audio through PhoneLineTransportDevice.",
        Access => "Windows did not grant access to the paired phone. If Windows asks for permission, allow it and press Refresh.",
        Registration => "Windows could not register Nexus for Bluetooth calls with this phone.",
        Stopped => "The phone headset helper stopped.",
        Connect => "Could not connect to the phone as a headset.",
        Bluetooth => "Turn on Bluetooth and pair the phone with this PC first.",
        Command => "The phone did not accept the command.",
        _ => "The phone headset could not start.",
    };
}

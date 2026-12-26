#nullable enable
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Nexus.Protocol;

// Feature messages (NXS1 FEATURE_MESSAGE, 0x0401). The Rust core checks every message against the same
// schema before it sends or delivers it, see nexus-core/docs/protocol.md. This is the Windows copy of
// nexus-macos/nexus-app/Sources/NexusCore/Protocol/FeatureWire.swift.

public static class FeatureName
{
    public const string Handoff = "handoff";
    public const string Notifications = "notifications";
    public const string Calls = "calls";
    public const string Messages = "messages";
    public const string CallsRemote = "calls-remote";
    public const string MessagesSync = "messages-sync";
    public const string DeviceControl = "device-control";
    public const string MediaControl = "media-control";
    public const string Presence = "presence";
    public const string RemoteInput = "remote-input";
    public const string Photos = "photos";
    public const string Contacts = "contacts";
    public const string Calendar = "calendar";
    /// The sound stream between a computer and a phone. Its own TLS connection, not a feature message.
    public const string MediaStreaming = "media-streaming";
    public const string QuietMode = "quiet-mode";
    /// Desktop-to-desktop browser camera and microphone relay (the `camera` and `microphone` capabilities).
    public const string Camera = "camera";

    /// Every name this PC speaks, after the core's file-transfer and the app's own.
    public static readonly string[] All =
    {
        Handoff, Notifications, Calls, CallsRemote, Messages, MessagesSync, DeviceControl, MediaControl, Presence,
        Photos, Contacts, Calendar, MediaStreaming, RemoteInput, QuietMode,
    };
}

public static class FeatureWire
{
    static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public static string Encode<T>(T value) => JsonSerializer.Serialize(value, Options);

    public static T? Decode<T>(string json) where T : class
    {
        try
        {
            return JsonSerializer.Deserialize<T>(json, Options);
        }
        catch (Exception)
        {
            return null;
        }
    }

    public static FeatureEnvelope? Envelope(string json) => Decode<FeatureEnvelope>(json);

    /// A short random id that ties a reply to its request.
    public static string RequestId() => Guid.NewGuid().ToString("D")[..12].ToLowerInvariant();

    public static ulong Now() => (ulong)Math.Max(0, DateTimeOffset.UtcNow.ToUnixTimeSeconds());

    public static int Utf8Length(string text) => Encoding.UTF8.GetByteCount(text);

    internal static string Prefix(string text, int count) => text.Length <= count ? text : text[..count];
}

public sealed class FeatureEnvelope
{
    public string Feature { get; set; } = "";
    public string Kind { get; set; } = "";
    public string? RequestId { get; set; }
}

// Activity handoff

/// Opens a link, or shows a piece of text, on the other device. Only http, https, mailto, tel, and sms links.
public sealed class HandoffOpen
{
    public string Feature { get; set; } = FeatureName.Handoff;
    public string Kind { get; set; } = "open";
    public string? Url { get; set; }
    public string? Text { get; set; }

    public static readonly string[] Schemes = { "http", "https", "mailto", "tel", "sms" };

    public static HandoffOpen ForUrl(string url) => new() { Url = url };

    public static HandoffOpen ForText(string text) => new() { Text = text };

    /// A link the other side will open, or null when the text is not one. A bare host gets https.
    public static Uri? Link(string text)
    {
        var trimmed = text.Trim();
        if (trimmed.Length == 0 || trimmed.Contains(' ') || trimmed.Contains('\n') || FeatureWire.Utf8Length(trimmed) > 8192)
        {
            return null;
        }

        var colon = trimmed.IndexOf(':');
        if (colon > 0 && trimmed[..colon].All(c => char.IsAsciiLetterOrDigit(c) || c is '+' or '-' or '.'))
        {
            var scheme = trimmed[..colon].ToLowerInvariant();
            if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var parsed))
            {
                return null;
            }

            var hostless = scheme is "mailto" or "tel" or "sms";
            return Schemes.Contains(scheme) && (hostless || parsed.Host.Length > 0) ? parsed : null;
        }

        if (trimmed.Contains('.') && Uri.TryCreate("https://" + trimmed, UriKind.Absolute, out var bare) && bare.Host.Contains('.'))
        {
            return bare;
        }

        return null;
    }
}

// Notifications

public sealed class NotificationPost
{
    public string Feature { get; set; } = FeatureName.Notifications;
    public string Kind { get; set; } = "post";
    public string Id { get; set; } = "";
    public string App { get; set; } = "";
    public string Title { get; set; } = "";
    public string Body { get; set; } = "";
    public ulong Time { get; set; }
    /// The phone can answer this notification with text (an Android app's reply action).
    public bool? Reply { get; set; }

    public static NotificationPost Make(string id, string app, string title, string body, ulong time) => new()
    {
        Id = id,
        App = FeatureWire.Prefix(app, 128),
        Title = FeatureWire.Prefix(title, 256),
        Body = FeatureWire.Prefix(body, 4096),
        Time = time,
    };
}

public sealed class NotificationDismiss
{
    public string Feature { get; set; } = FeatureName.Notifications;
    public string Kind { get; set; } = "dismiss";
    public string Id { get; set; } = "";
}

/// A computer answers a phone's notification: the phone hands the text to the app's own reply field.
public sealed class NotificationReply
{
    public string Feature { get; set; } = FeatureName.Notifications;
    public string Kind { get; set; } = "reply";
    public string Id { get; set; } = "";
    public string Text { get; set; } = "";

    public static NotificationReply Make(string id, string text) => new() { Id = id, Text = Bytes(text.Trim(), 4096) };

    /// The core counts the limit in UTF-8 bytes; the text is cut at a whole character, so Russian fits too.
    public static string Bytes(string text, int max)
    {
        if (System.Text.Encoding.UTF8.GetByteCount(text) <= max)
        {
            return text;
        }

        var used = 0;
        var end = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            used += rune.Utf8SequenceLength;
            if (used > max)
            {
                break;
            }

            end += rune.Utf16SequenceLength;
        }

        return text[..end];
    }
}

// Calls and messages

/// Asks a phone to show its own Call prompt for this number. The person taps Call on the phone.
public sealed class CallDial
{
    public string Feature { get; set; } = FeatureName.Calls;
    public string Kind { get; set; } = "dial";
    public string? RequestId { get; set; }
    public string Number { get; set; } = "";
    public string? Name { get; set; }

    /// Keeps the characters a phone dialer understands, or null when no digit is left.
    public static string? Clean(string text)
    {
        var raw = text.Trim();
        foreach (var prefix in new[] { "tel://", "tel:", "sms://", "sms:" })
        {
            if (raw.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
            {
                raw = raw[prefix.Length..];
                break;
            }
        }

        try
        {
            raw = Uri.UnescapeDataString(raw);
        }
        catch (Exception)
        {
        }

        var query = raw.IndexOf('?');
        if (query >= 0)
        {
            raw = raw[..query];
        }

        var kept = new string(raw.Where(c => c < 128 && (char.IsDigit(c) || " +-().*#,;".Contains(c))).ToArray()).Trim();
        return kept.Any(char.IsDigit) && kept.Length <= 64 ? kept : null;
    }
}

/// Asks a phone to open its message composer with these recipients and this text. The person taps Send.
public sealed class MessageCompose
{
    public string Feature { get; set; } = FeatureName.Messages;
    public string Kind { get; set; } = "compose";
    public string? RequestId { get; set; }
    public List<string> Recipients { get; set; } = new();
    public string Body { get; set; } = "";

    public static MessageCompose Make(IEnumerable<string> recipients, string body) => new()
    {
        Recipients = recipients.Take(20).ToList(),
        Body = FeatureWire.Prefix(body, 4096),
    };
}

// Device control and media control

/// A command from a phone used as a remote. Feature is device-control or media-control.
public sealed class ControlCommand
{
    public string Feature { get; set; } = FeatureName.DeviceControl;
    public string Kind { get; set; } = "command";
    public string Action { get; set; } = "";
    public double? Value { get; set; }

    public static readonly string[] DeviceActions = { "lock", "sleep", "display-sleep", "shutdown", "volume-up", "volume-down", "mute", "set-volume" };
    public static readonly string[] MediaActions = { "play-pause", "next", "previous" };
}

/// What the controlled computer can do now, and its volume from 0 to 1.
public sealed class ControlState
{
    public string Feature { get; set; } = FeatureName.DeviceControl;
    public string Kind { get; set; } = "state";
    public double? Volume { get; set; }
    public bool? Muted { get; set; }
    public List<string> Actions { get; set; } = new();

    public static ControlState Make(double? volume, bool? muted, IEnumerable<string> actions) => new()
    {
        Volume = volume is double level ? Math.Clamp(level, 0, 1) : null,
        Muted = muted,
        Actions = actions.ToList(),
    };
}

// Presence

public static class PresenceKind
{
    public const string Active = "active";
    public const string Idle = "idle";
    public const string Locked = "locked";
    public const string Background = "background";

    public static string Label(string state) => state switch
    {
        Active => "Active",
        Idle => "Idle",
        Locked => "Locked",
        Background => "In background",
        _ => "",
    };
}

public sealed class PresenceState
{
    public string Feature { get; set; } = FeatureName.Presence;
    public string Kind { get; set; } = "state";
    public string State { get; set; } = PresenceKind.Active;
    public ulong Since { get; set; }

    /// A computer adds where it keeps the receiver next to its screen for the shared pointer ("automatic",
    /// "left", "right") and when that was chosen, in seconds since 1970. Left out when nobody chose yet.
    public string? PointerSide { get; set; }
    public uint? PointerStamp { get; set; }
}

// Lists: photos and contacts

public sealed class ListRequest
{
    public string Feature { get; set; } = "";
    public string Kind { get; set; } = "list";
    public string RequestId { get; set; } = "";
    public int Offset { get; set; }
    public int Limit { get; set; }
    public string? Query { get; set; }

    public static ListRequest Make(string feature, int offset, int limit, string? query = null) => new()
    {
        Feature = feature,
        RequestId = FeatureWire.RequestId(),
        Offset = Math.Max(0, offset),
        Limit = Math.Clamp(limit, 1, 200),
        Query = query,
    };
}

public sealed class PhotoItem
{
    public string Id { get; set; } = "";
    public ulong Created { get; set; }
    /// photo, video, or live
    public string Kind { get; set; } = "photo";
    public int W { get; set; }
    public int H { get; set; }
    public double? Duration { get; set; }
}

public sealed class PhotoItems
{
    public string Feature { get; set; } = FeatureName.Photos;
    public string Kind { get; set; } = "items";
    public string RequestId { get; set; } = "";
    public int Total { get; set; }
    public int Offset { get; set; }
    public List<PhotoItem> Items { get; set; } = new();
}

/// Asks for thumbnails (thumbs) or the original files (fetch) of these photos.
public sealed class PhotoIdsRequest
{
    public string Feature { get; set; } = FeatureName.Photos;
    public string Kind { get; set; } = "thumbs";
    public string RequestId { get; set; } = "";
    public List<string> Ids { get; set; } = new();

    public static PhotoIdsRequest Make(string kind, IEnumerable<string> ids) => new()
    {
        Kind = kind,
        RequestId = FeatureWire.RequestId(),
        Ids = ids.Take(60).ToList(),
    };
}

/// One thumbnail: a JPEG of at most 40 000 bytes, in base64.
public sealed class PhotoThumb
{
    public string Feature { get; set; } = FeatureName.Photos;
    public string Kind { get; set; } = "thumb";
    public string RequestId { get; set; } = "";
    public string Id { get; set; } = "";
    public string Jpeg { get; set; } = "";

    public const int MaxBytes = 40_000;

    public byte[]? Bytes()
    {
        try
        {
            return Convert.FromBase64String(Jpeg);
        }
        catch (FormatException)
        {
            return null;
        }
    }
}

public sealed class Labelled
{
    public string Label { get; set; } = "";
    public string Value { get; set; } = "";
}

public sealed class ContactItem
{
    public string Id { get; set; } = "";
    public string Name { get; set; } = "";
    public string? Org { get; set; }
    public List<Labelled> Phones { get; set; } = new();
    public List<Labelled> Emails { get; set; } = new();
}

public sealed class ContactItems
{
    public string Feature { get; set; } = FeatureName.Contacts;
    public string Kind { get; set; } = "items";
    public string RequestId { get; set; } = "";
    public int Total { get; set; }
    public int Offset { get; set; }
    public List<ContactItem> Items { get; set; } = new();
}

// Calendar

public sealed class CalendarRequest
{
    public string Feature { get; set; } = FeatureName.Calendar;
    public string Kind { get; set; } = "list";
    public string RequestId { get; set; } = "";
    public ulong From { get; set; }
    public ulong To { get; set; }

    public static CalendarRequest Make(DateTimeOffset from, int days)
    {
        var start = (ulong)Math.Max(0, from.ToUnixTimeSeconds());
        return new CalendarRequest
        {
            RequestId = FeatureWire.RequestId(),
            From = start,
            To = start + (ulong)Math.Clamp(days, 1, 62) * 86_400,
        };
    }
}

public sealed class CalendarEvent
{
    public string Id { get; set; } = "";
    public string Title { get; set; } = "";
    public ulong Start { get; set; }
    public ulong End { get; set; }
    public bool AllDay { get; set; }
    public string? Location { get; set; }
    public string? Calendar { get; set; }
    /// The calendar colour as #RRGGBB.
    public string? Color { get; set; }
}

public sealed class CalendarItems
{
    public string Feature { get; set; } = FeatureName.Calendar;
    public string Kind { get; set; } = "items";
    public string RequestId { get; set; } = "";
    public List<CalendarEvent> Items { get; set; } = new();
    /// All events of the request. A busy range comes in several replies; the reader adds them up to this.
    public int? Total { get; set; }
}

// Errors

/// The answer when a request cannot be served: the feature is off, the permission is missing, or this
/// device does not share it.
public sealed class FeatureError
{
    public string Feature { get; set; } = "";
    public string Kind { get; set; } = "error";
    public string? RequestId { get; set; }
    public string Reason { get; set; } = "";

    public static FeatureError Make(string feature, string? requestId, string reason) => new()
    {
        Feature = feature,
        RequestId = requestId,
        Reason = FeatureWire.Prefix(reason, 512),
    };
}

/// A trusted device a feature page can talk to.
public sealed record FeaturePeer(Guid Id, string Name, DevicePlatform Platform, bool Online = true)
{
    public bool IsPhone => Platform is DevicePlatform.Ios or DevicePlatform.Android;
}

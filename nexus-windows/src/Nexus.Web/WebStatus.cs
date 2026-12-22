using System.Text.Json;

namespace Nexus.Web;

/// Which permissions a paired browser has. The window shows them as switches; only this PC's owner can change them.
public sealed record WebPermissions
{
    public bool DeviceInfo { get; init; } = true;
    public bool Files { get; init; }
    public bool Clipboard { get; init; }
    public bool Handoff { get; init; }
    public bool Screen { get; init; }
    public bool RemoteInput { get; init; }
    public bool Media { get; init; }
    public bool Notifications { get; init; }
    public bool DeviceControl { get; init; }
}

public enum WebPermission
{
    DeviceInfo,
    Files,
    Clipboard,
    Handoff,
    Screen,
    RemoteInput,
    Media,
    Notifications,
    DeviceControl,
}

public static class WebPermissionsExtensions
{
    public static readonly WebPermission[] All =
    [
        WebPermission.DeviceInfo,
        WebPermission.Files,
        WebPermission.Clipboard,
        WebPermission.Handoff,
        WebPermission.Screen,
        WebPermission.RemoteInput,
        WebPermission.Media,
        WebPermission.Notifications,
        WebPermission.DeviceControl,
    ];

    /// The name the core's C ABI expects.
    public static string Key(this WebPermission permission) => permission switch
    {
        WebPermission.DeviceInfo => "device-info",
        WebPermission.Files => "files",
        WebPermission.Clipboard => "clipboard",
        WebPermission.Handoff => "handoff",
        WebPermission.Screen => "screen",
        WebPermission.RemoteInput => "remote-input",
        WebPermission.Media => "media",
        WebPermission.Notifications => "notifications",
        WebPermission.DeviceControl => "device-control",
        _ => "device-info",
    };

    /// English label; the window translates it.
    public static string Title(this WebPermission permission) => permission switch
    {
        WebPermission.DeviceInfo => "Device name and capabilities",
        WebPermission.Files => "Files",
        WebPermission.Clipboard => "Clipboard",
        WebPermission.Handoff => "Handoff",
        WebPermission.Screen => "Screen",
        WebPermission.RemoteInput => "Mouse and keyboard",
        WebPermission.Media => "Camera and microphone",
        WebPermission.Notifications => "Notifications",
        WebPermission.DeviceControl => "Device control",
        _ => "Device name and capabilities",
    };

    public static bool Allows(this WebPermissions permissions, WebPermission permission) => permission switch
    {
        WebPermission.DeviceInfo => permissions.DeviceInfo,
        WebPermission.Files => permissions.Files,
        WebPermission.Clipboard => permissions.Clipboard,
        WebPermission.Handoff => permissions.Handoff,
        WebPermission.Screen => permissions.Screen,
        WebPermission.RemoteInput => permissions.RemoteInput,
        WebPermission.Media => permissions.Media,
        WebPermission.Notifications => permissions.Notifications,
        WebPermission.DeviceControl => permissions.DeviceControl,
        _ => false,
    };

    public static WebPermissions With(this WebPermissions permissions, WebPermission permission, bool allowed) => permission switch
    {
        WebPermission.DeviceInfo => permissions with { DeviceInfo = allowed },
        WebPermission.Files => permissions with { Files = allowed },
        WebPermission.Clipboard => permissions with { Clipboard = allowed },
        WebPermission.Handoff => permissions with { Handoff = allowed },
        WebPermission.Screen => permissions with { Screen = allowed },
        WebPermission.RemoteInput => permissions with { RemoteInput = allowed },
        WebPermission.Media => permissions with { Media = allowed },
        WebPermission.Notifications => permissions with { Notifications = allowed },
        WebPermission.DeviceControl => permissions with { DeviceControl = allowed },
        _ => permissions,
    };
}

public sealed record WebBrowser
{
    public Guid DeviceId { get; init; }
    public string Name { get; init; } = "";
    public string Platform { get; init; } = "web";
    public bool Connected { get; init; }
    public int ActiveSessions { get; init; }
    public ulong CreatedUnix { get; init; }
    public ulong LastSeenUnix { get; init; }
    public WebPermissions Permissions { get; init; } = new();
}

/// What browsers are doing with this PC now, and the counters the window shows.
public sealed record WebActivity
{
    public bool Screen { get; init; }
    public int ScreenViewers { get; init; }
    public int ScreenFps { get; init; }
    public ulong ScreenFrames { get; init; }
    public ulong ScreenDropped { get; init; }
    public bool Input { get; init; }
    public ulong InputDropped { get; init; }
    public bool Camera { get; init; }
    public bool Microphone { get; init; }
    public bool Sound { get; init; }
    public ulong MediaAudioBlocks { get; init; }
    public ulong MediaVideoFrames { get; init; }
    public ulong MediaVideoDropped { get; init; }
}

/// The local Nexus Web server as the core describes it: whether it runs, its addresses, the one-time pairing code,
/// and the browsers trusted on this PC.
public sealed record WebStatus
{
    public bool Enabled { get; init; }
    public bool Preferred { get; init; }
    public string Url { get; init; } = "";
    public string[] Urls { get; init; } = [];
    public string BootstrapUrl { get; init; } = "";
    public ushort HttpsPort { get; init; }
    public ushort BootstrapPort { get; init; }
    public string PairingCode { get; init; } = "";
    public ulong PairingCodeExpiresUnix { get; init; }
    public string QrSvg { get; init; } = "";
    public string[] QrMatrix { get; init; } = [];
    public string CertificateFingerprint { get; init; } = "";
    public string Hostname { get; init; } = "";
    public WebBrowser[] Browsers { get; init; } = [];
    public WebActivity? Activity { get; init; }

    public static WebStatus Disabled { get; } = new();

    static readonly JsonSerializerOptions Options = new()
    {
        PropertyNameCaseInsensitive = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
    };

    public static WebStatus Parse(string json)
    {
        if (string.IsNullOrWhiteSpace(json))
        {
            return Disabled;
        }
        try
        {
            return JsonSerializer.Deserialize<WebStatus>(json, Options) ?? Disabled;
        }
        catch (JsonException)
        {
            return Disabled;
        }
    }
}

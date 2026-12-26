using System.Text.Json;

namespace Nexus.PhoneNotifications;

/// <summary>On or off, the chosen iPhone, and whether toasts show. Stored in %LOCALAPPDATA%\Nexus\phone-notifications.json.</summary>
public sealed class PhoneNotificationSettings
{
    public bool Enabled { get; set; }

    /// The Windows device id of the paired iPhone (a BluetoothLE#... id).
    public string? DeviceId { get; set; }

    public string? DeviceName { get; set; }

    public bool ShowToasts { get; set; } = true;
    public bool ShowCallWindow { get; set; } = true;

    /// A one-time code goes to the clipboard as soon as its notification comes.
    public bool CopyCodes { get; set; } = true;

    public static string DefaultPath =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "phone-notifications.json");

    public static PhoneNotificationSettings Load(string? path = null)
    {
        try
        {
            var json = File.ReadAllText(path ?? DefaultPath);
            return JsonSerializer.Deserialize<PhoneNotificationSettings>(json) ?? new PhoneNotificationSettings();
        }
        catch (Exception)
        {
            return new PhoneNotificationSettings();
        }
    }

    public void Save(string? path = null)
    {
        try
        {
            var target = path ?? DefaultPath;
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            File.WriteAllText(target, JsonSerializer.Serialize(this));
        }
        catch (Exception)
        {
        }
    }
}

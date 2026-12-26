using System.Text.Json;

namespace Nexus.PhoneHeadset;

/// <summary>On or off and the chosen paired phone. Off by default; stored in %LOCALAPPDATA%\Nexus\phone-headset.json.</summary>
public sealed class PhoneHeadsetSettings
{
    public bool Enabled { get; set; }
    public string? PhoneId { get; set; }
    public string? PhoneName { get; set; }

    public static string DefaultPath =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "phone-headset.json");

    public static PhoneHeadsetSettings Load(string? path = null)
    {
        try
        {
            var file = path ?? DefaultPath;
            if (!File.Exists(file))
            {
                return new();
            }

            return JsonSerializer.Deserialize<PhoneHeadsetSettings>(File.ReadAllText(file)) ?? new();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            return new();
        }
    }

    public void Save(string? path = null)
    {
        try
        {
            var target = path ?? DefaultPath;
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            File.WriteAllText(target + ".tmp", JsonSerializer.Serialize(this));
            File.Move(target + ".tmp", target, true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
        }
    }
}

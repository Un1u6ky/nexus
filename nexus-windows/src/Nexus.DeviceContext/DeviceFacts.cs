using System.Text.Json;
using Microsoft.Win32;
using Nexus.Battery;

namespace Nexus.DeviceContext;

public sealed class DeviceFacts
{
    public required string Model { get; init; }
    public required string SystemName { get; init; }
    public int? Percent { get; init; }
    public required string State { get; init; }

    public static DeviceFacts Read()
    {
        var battery = WindowsBattery.Read();
        return new DeviceFacts
        {
            Model = ReadModel(),
            SystemName = ReadSystem(),
            Percent = battery.Percent,
            State = battery.State,
        };
    }

    public static bool Shares(IEnumerable<string> names)
    {
        var list = names.Where(name => name.Length > 0).ToArray();
        return list.Contains("device-context") || list.Length == 0 || (list.Length == 1 && list[0] == "file-transfer");
    }

    static string ReadModel()
    {
        try
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"HARDWARE\DESCRIPTION\System\BIOS");
            var maker = key?.GetValue("SystemManufacturer") as string ?? "";
            var product = key?.GetValue("SystemProductName") as string ?? "";
            var model = $"{maker} {product}".Trim();
            if (model.Length == 0)
            {
                model = "Windows PC";
            }

            return model.Length > 128 ? model[..128] : model;
        }
        catch (Exception)
        {
            return "Windows PC";
        }
    }

    static string ReadSystem()
    {
        try
        {
            using var key = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion");
            var product = key?.GetValue("ProductName") as string ?? "Windows";
            var display = key?.GetValue("DisplayVersion") as string ?? "";
            var build = key?.GetValue("CurrentBuild") as string ?? "";
            var number = int.TryParse(build, out var parsed) ? parsed : 0;
            var name = number >= 22000 ? "Windows 11" : product;
            var text = display.Length > 0 && build.Length > 0 ? $"{name} {display} ({build})" : name;
            return text.Length > 128 ? text[..128] : text;
        }
        catch (Exception)
        {
            return "Windows";
        }
    }
}

public sealed class DeviceDetail
{
    public string Model { get; set; } = "";
    public string SystemName { get; set; } = "";
    public int Percent { get; set; } = -1;
    public string State { get; set; } = "none";
    public DateTimeOffset Updated { get; set; }
}

public sealed class DeviceDetailStore
{
    readonly string path;
    readonly Dictionary<Guid, DeviceDetail> items = new();

    public DeviceDetailStore(string directory)
    {
        path = Path.Combine(directory, "device-details.json");
        try
        {
            if (!File.Exists(path))
            {
                return;
            }

            var saved = JsonSerializer.Deserialize<Dictionary<string, DeviceDetail>>(File.ReadAllText(path));
            if (saved is null)
            {
                return;
            }

            foreach (var (key, value) in saved)
            {
                if (Guid.TryParse(key, out var id))
                {
                    items[id] = value;
                }
            }
        }
        catch (Exception)
        {
        }
    }

    public DeviceDetail? Get(Guid id) => items.TryGetValue(id, out var detail) ? detail : null;

    public void Put(Guid id, DeviceDetail detail)
    {
        items[id] = detail;
        try
        {
            var saved = items.ToDictionary(item => item.Key.ToString(), item => item.Value);
            File.WriteAllText(path, JsonSerializer.Serialize(saved));
        }
        catch (Exception)
        {
        }
    }
}

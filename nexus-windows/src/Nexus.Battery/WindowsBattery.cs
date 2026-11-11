using Windows.System.Power;

namespace Nexus.Battery;

public static class WindowsBattery
{
    public static (int? Percent, string State) Read()
    {
        try
        {
            var report = Windows.Devices.Power.Battery.AggregateBattery.GetReport();
            if (report.Status == BatteryStatus.NotPresent || report.FullChargeCapacityInMilliwattHours is not int full || full <= 0)
            {
                return (null, "none");
            }

            var remaining = report.RemainingCapacityInMilliwattHours ?? 0;
            var percent = Math.Clamp((int)Math.Round(remaining * 100d / full), 0, 100);
            var state = report.Status switch
            {
                BatteryStatus.Charging => "charging",
                BatteryStatus.Discharging => "unplugged",
                BatteryStatus.Idle => "full",
                _ => "none",
            };
            return state == "none" ? (null, "none") : (percent, state);
        }
        catch (Exception)
        {
            return (null, "none");
        }
    }

    public static string Line(int? percent, string state)
    {
        return state switch
        {
            "charging" => percent is int charging ? $"{charging}%, charging" : "Charging",
            "full" => percent is int full ? $"{full}%, full" : "Full",
            "unplugged" => percent is int level ? $"{level}%" : "On battery",
            _ => "No battery",
        };
    }

    /// The battery picture for a level and a state, from the Segoe Fluent Icons font: eleven steps from
    /// empty to full, with a bolt while charging. Empty when the device has no battery.
    public static string Glyph(int? percent, string state)
    {
        if (state is not ("charging" or "full" or "unplugged"))
        {
            return "";
        }

        var step = percent is int level ? Math.Clamp((int)Math.Round(level / 10d), 0, 10) : state == "full" ? 10 : 5;
        var code = state == "charging"
            ? step == 10 ? 0xEA93 : 0xE85A + step
            : step == 10 ? 0xE83F : 0xE850 + step;
        return ((char)code).ToString();
    }

    /// True when the battery runs low and nothing charges it: 20% or less.
    public static bool Low(int? percent, string state) => state == "unplugged" && percent is int level && level <= 20;

    /// The words next to the percent: Charging, Full, On battery, or No battery.
    public static string StateName(string state) => state switch
    {
        "charging" => "Charging",
        "full" => "Full",
        "unplugged" => "On battery",
        _ => "No battery",
    };
}

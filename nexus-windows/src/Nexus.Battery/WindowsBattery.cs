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
}

using System.Runtime.InteropServices;
using Nexus.Protocol;

namespace Nexus.DeviceControl;

/// The volume one step up or down, in sixteenths as on the Mac, so the phone's remote moves the same on both.
public static class VolumeStep
{
    public static double Next(double level, bool up)
    {
        var steps = Math.Round(level * 16);
        return Math.Clamp(steps + (up ? 1 : -1), 0, 16) / 16;
    }
}

/// Runs a command from a trusted phone on this PC. Windows needs no extra permission for any of them.
public static class PcControl
{
    /// Runs one device action. The answer says what went wrong, or null.
    public static string? Run(ControlCommand command)
    {
        switch (command.Action)
        {
            case "lock":
                return Lock();
            case "sleep":
                // Sleep right away would come before the answer leaves, so it waits a moment.
                _ = Task.Run(async () =>
                {
                    await Task.Delay(500);
                    SetSuspendState(false, false, false);
                });
                return null;
            case "display-sleep":
                PostMessage(new IntPtr(0xFFFF), 0x0112, new IntPtr(0xF170), new IntPtr(2));
                return null;
            case "shutdown":
                // Windows waits for apps to close as the Start menu's Shut down does; the answer leaves first.
                _ = Task.Run(async () =>
                {
                    await Task.Delay(500);
                    try
                    {
                        System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("shutdown.exe", "/s /t 0") { CreateNoWindow = true, UseShellExecute = false });
                    }
                    catch (Exception)
                    {
                    }
                });
                return null;
            case "volume-up":
            case "volume-down":
                var now = SystemVolume.Volume ?? 0.5;
                return SystemVolume.SetVolume(VolumeStep.Next(now, command.Action == "volume-up")) ? null : "These speakers have no volume of their own.";
            case "set-volume":
                return command.Value is double value && !SystemVolume.SetVolume(value) ? "These speakers have no volume of their own." : null;
            case "mute":
                return SystemVolume.SetMuted(!(SystemVolume.Muted ?? false)) ? null : "These speakers cannot be muted.";
            default:
                return "Unknown command.";
        }
    }

    /// Locks the PC the way Windows+L does.
    public static string? Lock() => LockWorkStation() ? null : "Windows did not lock this PC.";

    public static ControlState State() => ControlState.Make(
        SystemVolume.Volume,
        SystemVolume.Muted,
        ControlCommand.DeviceActions.Concat(ControlCommand.MediaActions));

    [DllImport("user32.dll", SetLastError = true)]
    static extern bool LockWorkStation();

    [DllImport("powrprof.dll", SetLastError = true)]
    static extern bool SetSuspendState(bool hibernate, bool force, bool wakeupEventsDisabled);

    [DllImport("user32.dll")]
    static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
}

/// One command that a phone sent, for the list on the page.
public sealed record ControlRecord(string PeerName, string Action, string? Failure, DateTimeOffset Date);

/// The Remote control page: whether phones may control this PC, and what they did.
public sealed class RemoteControlModel
{
    readonly List<ControlRecord> recent = new();
    readonly string settingsFile;
    bool allowed = true;

    public RemoteControlModel(string? dataDirectory = null)
    {
        settingsFile = Path.Combine(dataDirectory ?? Path.GetTempPath(), "remote-control.txt");
        try
        {
            allowed = !File.Exists(settingsFile) || File.ReadAllText(settingsFile).Trim() != "off";
        }
        catch (Exception)
        {
        }
    }

    public IReadOnlyList<ControlRecord> Recent => recent;
    public event Action? Changed;

    public bool Allowed
    {
        get => allowed;
        set
        {
            allowed = value;
            try
            {
                File.WriteAllText(settingsFile, value ? "on" : "off");
            }
            catch (Exception)
            {
            }

            Changed?.Invoke();
        }
    }

    public void Note(string action, string from, string? failure)
    {
        recent.Insert(0, new ControlRecord(from, action, failure, DateTimeOffset.Now));
        if (recent.Count > 30)
        {
            recent.RemoveRange(30, recent.Count - 30);
        }

        Changed?.Invoke();
    }
}

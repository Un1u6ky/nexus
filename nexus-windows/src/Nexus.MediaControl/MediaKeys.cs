using System.Runtime.InteropServices;

namespace Nexus.MediaControl;

/// The media keys of a keyboard. Whatever app plays sound on this PC reacts to them through the system
/// media controls: Spotify, a browser tab, Media Player.
public static class MediaKeys
{
    /// VK_MEDIA_PLAY_PAUSE, VK_MEDIA_NEXT_TRACK, VK_MEDIA_PREV_TRACK.
    public static byte? Key(string action) => action switch
    {
        "play-pause" => 0xB3,
        "next" => 0xB0,
        "previous" => 0xB1,
        _ => null,
    };

    /// Presses the key. The answer says what went wrong, or null.
    public static string? Press(string action)
    {
        if (Key(action) is not byte key)
        {
            return "Unknown media key.";
        }

        const uint extended = 0x0001;
        const uint up = 0x0002;
        keybd_event(key, 0, extended, UIntPtr.Zero);
        keybd_event(key, 0, extended | up, UIntPtr.Zero);
        return null;
    }

    [DllImport("user32.dll")]
    static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
}

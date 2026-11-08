using System.Buffers.Binary;
using System.Globalization;
using System.Text;

namespace Nexus.PhoneNotifications;

/// <summary>
/// Apple Notification Center Service, the published Bluetooth LE protocol an iPhone offers to accessories.
/// The iPhone is the GATT server. This PC is the client. Byte layouts follow Apple's ANCS specification.
/// </summary>
public static class Ancs
{
    public static readonly Guid Service = Guid.Parse("7905F431-B5CE-4E99-A40F-4B1E122D00D0");
    public static readonly Guid NotificationSource = Guid.Parse("9FBF120D-6301-42D9-8C58-25E699A21DBD");
    public static readonly Guid ControlPoint = Guid.Parse("69D1D8F3-45E1-49A8-9821-9BBDFDAAD9D9");
    public static readonly Guid DataSource = Guid.Parse("22EAC6E9-24D6-4BB5-BE44-B36ACE7C7BFB");

    public const ushort TitleLength = 128;
    public const ushort SubtitleLength = 128;
    public const ushort MessageLength = 1024;

    /// The attributes asked for every new notification, in this order.
    public static readonly AncsAttribute[] NotificationAttributes =
    {
        AncsAttribute.AppIdentifier,
        AncsAttribute.Title,
        AncsAttribute.Subtitle,
        AncsAttribute.Message,
        AncsAttribute.Date,
        AncsAttribute.PositiveActionLabel,
        AncsAttribute.NegativeActionLabel,
    };

    /// Title, Subtitle and Message carry a two-byte maximum length. The others carry none.
    static bool HasLength(AncsAttribute attribute) =>
        attribute is AncsAttribute.Title or AncsAttribute.Subtitle or AncsAttribute.Message;

    static ushort MaxLength(AncsAttribute attribute) => attribute switch
    {
        AncsAttribute.Title => TitleLength,
        AncsAttribute.Subtitle => SubtitleLength,
        _ => MessageLength,
    };

    /// Notification Source: eight bytes per event.
    public static bool TryParseEvent(ReadOnlySpan<byte> data, out AncsEvent value)
    {
        value = default;
        if (data.Length < 8 || data[0] > (byte)AncsEventKind.Removed)
        {
            return false;
        }

        value = new AncsEvent(
            (AncsEventKind)data[0],
            (AncsEventFlags)data[1],
            (AncsCategory)data[2],
            data[3],
            BinaryPrimitives.ReadUInt32LittleEndian(data.Slice(4, 4)));
        return true;
    }

    /// Control Point: Get Notification Attributes.
    public static byte[] GetNotificationAttributes(uint uid, IReadOnlyList<AncsAttribute> attributes)
    {
        var bytes = new List<byte>(5 + attributes.Count * 3) { (byte)AncsCommand.GetNotificationAttributes };
        Span<byte> number = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32LittleEndian(number, uid);
        bytes.AddRange(number.ToArray());
        foreach (var attribute in attributes)
        {
            bytes.Add((byte)attribute);
            if (HasLength(attribute))
            {
                var max = MaxLength(attribute);
                bytes.Add((byte)(max & 0xFF));
                bytes.Add((byte)(max >> 8));
            }
        }

        return bytes.ToArray();
    }

    /// Control Point: Get App Attributes, asking for the display name only.
    public static byte[] GetAppAttributes(string appIdentifier)
    {
        var id = Encoding.UTF8.GetBytes(appIdentifier);
        var bytes = new byte[id.Length + 3];
        bytes[0] = (byte)AncsCommand.GetAppAttributes;
        id.CopyTo(bytes, 1);
        bytes[^2] = 0;
        bytes[^1] = (byte)AncsAppAttribute.DisplayName;
        return bytes;
    }

    /// Control Point: Perform Notification Action.
    public static byte[] PerformAction(uint uid, AncsAction action)
    {
        var bytes = new byte[6];
        bytes[0] = (byte)AncsCommand.PerformNotificationAction;
        BinaryPrimitives.WriteUInt32LittleEndian(bytes.AsSpan(1, 4), uid);
        bytes[5] = (byte)action;
        return bytes;
    }

    /// The Date attribute: yyyyMMdd'T'HHmmSS in the iPhone's local time.
    public static DateTimeOffset? ParseDate(string? text)
    {
        if (string.IsNullOrEmpty(text))
        {
            return null;
        }

        return DateTime.TryParseExact(text, "yyyyMMdd'T'HHmmss", CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out var local)
            ? new DateTimeOffset(local)
            : null;
    }

    /// The Control Point answers a bad request with a GATT error in the 0xA0 range.
    public static string ErrorText(byte code) => code switch
    {
        0xA0 => "The iPhone does not know that command.",
        0xA1 => "The iPhone refused the command.",
        0xA2 => "The iPhone does not have that notification any more.",
        0xA3 => "The iPhone could not do that action.",
        _ => $"Bluetooth error 0x{code:X2}.",
    };
}

public enum AncsEventKind : byte
{
    Added = 0,
    Modified = 1,
    Removed = 2,
}

[Flags]
public enum AncsEventFlags : byte
{
    None = 0,
    Silent = 1 << 0,
    Important = 1 << 1,
    PreExisting = 1 << 2,
    PositiveAction = 1 << 3,
    NegativeAction = 1 << 4,
}

public enum AncsCategory : byte
{
    Other = 0,
    IncomingCall = 1,
    MissedCall = 2,
    Voicemail = 3,
    Social = 4,
    Schedule = 5,
    Email = 6,
    News = 7,
    HealthAndFitness = 8,
    BusinessAndFinance = 9,
    Location = 10,
    Entertainment = 11,
}

public enum AncsCommand : byte
{
    GetNotificationAttributes = 0,
    GetAppAttributes = 1,
    PerformNotificationAction = 2,
}

public enum AncsAttribute : byte
{
    AppIdentifier = 0,
    Title = 1,
    Subtitle = 2,
    Message = 3,
    MessageSize = 4,
    Date = 5,
    PositiveActionLabel = 6,
    NegativeActionLabel = 7,
}

public enum AncsAppAttribute : byte
{
    DisplayName = 0,
}

public enum AncsAction : byte
{
    Positive = 0,
    Negative = 1,
}

public readonly record struct AncsEvent(AncsEventKind Kind, AncsEventFlags Flags, AncsCategory Category, byte CategoryCount, uint Uid)
{
    public bool Has(AncsEventFlags flag) => (Flags & flag) == flag;
}

/// A finished Data Source answer: the notification it is for (or the app) and the attribute strings.
public sealed record AncsResponse(AncsCommand Command, uint Uid, string? AppIdentifier, IReadOnlyDictionary<byte, string> Attributes)
{
    public string Get(AncsAttribute attribute) => Attributes.TryGetValue((byte)attribute, out var text) ? text : "";
}

/// <summary>
/// The Data Source splits a long answer across several GATT notifications.
/// This collects the pieces of the one answer that is pending until every asked attribute is in.
/// </summary>
public sealed class AncsAssembler
{
    readonly List<byte> buffer = new();
    AncsCommand command;
    byte[] expected = Array.Empty<byte>();

    public bool Waiting { get; private set; }

    public void ExpectNotification(IReadOnlyList<AncsAttribute> attributes)
    {
        Start(AncsCommand.GetNotificationAttributes, attributes.Select(item => (byte)item).ToArray());
    }

    public void ExpectApp()
    {
        Start(AncsCommand.GetAppAttributes, new[] { (byte)AncsAppAttribute.DisplayName });
    }

    public void Reset()
    {
        buffer.Clear();
        Waiting = false;
    }

    void Start(AncsCommand next, byte[] attributes)
    {
        buffer.Clear();
        command = next;
        expected = attributes;
        Waiting = true;
    }

    /// Adds one Data Source packet. Returns the answer once it is whole, otherwise null.
    public AncsResponse? Add(ReadOnlySpan<byte> packet)
    {
        if (!Waiting)
        {
            return null;
        }

        if (buffer.Count == 0 && (packet.Length == 0 || packet[0] != (byte)command))
        {
            return null;
        }

        buffer.AddRange(packet.ToArray());
        var response = TryParse(CollectionsMarshalSpan());
        if (response is not null)
        {
            Reset();
        }

        return response;
    }

    ReadOnlySpan<byte> CollectionsMarshalSpan() => System.Runtime.InteropServices.CollectionsMarshal.AsSpan(buffer);

    AncsResponse? TryParse(ReadOnlySpan<byte> data)
    {
        var at = 1;
        uint uid = 0;
        string? app = null;
        if (command == AncsCommand.GetNotificationAttributes)
        {
            if (data.Length < 5)
            {
                return null;
            }

            uid = BinaryPrimitives.ReadUInt32LittleEndian(data.Slice(1, 4));
            at = 5;
        }
        else
        {
            var end = data[1..].IndexOf((byte)0);
            if (end < 0)
            {
                return null;
            }

            app = Encoding.UTF8.GetString(data.Slice(1, end));
            at = end + 2;
        }

        var values = new Dictionary<byte, string>();
        while (values.Count < expected.Length)
        {
            if (data.Length < at + 3)
            {
                return null;
            }

            var id = data[at];
            var length = BinaryPrimitives.ReadUInt16LittleEndian(data.Slice(at + 1, 2));
            if (data.Length < at + 3 + length)
            {
                return null;
            }

            values[id] = Encoding.UTF8.GetString(data.Slice(at + 3, length));
            at += 3 + length;
        }

        return new AncsResponse(command, uid, app, values);
    }
}

using Nexus.Protocol;

namespace Nexus.Calls;

/// A number this PC asked a phone to call.
public sealed record DialRecord(string Number, string? Name, string Phone, DateTimeOffset Date);

/// The recent numbers of the Calls & Messages page. The phone shows its own Call prompt, so nothing is
/// dialled without a tap there.
public sealed class CallsModel
{
    readonly List<DialRecord> recent = new();

    public IReadOnlyList<DialRecord> Recent => recent;
    public string? Status { get; private set; }
    public event Action? Changed;

    public void Dialed(CallDial dial, string phone)
    {
        recent.Insert(0, new DialRecord(dial.Number, dial.Name, phone, DateTimeOffset.Now));
        if (recent.Count > 30)
        {
            recent.RemoveRange(30, recent.Count - 30);
        }

        Status = $"{phone} shows the call. Tap Call on the phone.";
        Changed?.Invoke();
    }

    /// The tel: link Windows opens for a dial request from another computer. Phone Link, or whichever
    /// app the person picked for tel: links, then places the call through the phone.
    public static string? TelLink(CallDial dial)
    {
        var number = new string(dial.Number.Where(c => !char.IsWhiteSpace(c)).ToArray());
        return CallDial.Clean(number) is null ? null : "tel:" + number;
    }
}

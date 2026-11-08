using Nexus.Protocol;

namespace Nexus.Messages;

public static class MessageDraft
{
    /// Recipients from a comma or semicolon separated field: phone numbers and email addresses.
    public static List<string> Recipients(string field) => field
        .Split(new[] { ',', ';', '\n' }, StringSplitOptions.RemoveEmptyEntries)
        .Select(item => item.Trim())
        .Select(item => item.Contains('@') ? (item.Length <= 128 ? item : null) : CallDial.Clean(item))
        .Where(item => !string.IsNullOrEmpty(item))
        .Select(item => item!)
        .ToList();

    /// The recipients and text from an sms: link, as other apps pass it.
    public static MessageCompose? Parse(string link)
    {
        if (!link.StartsWith("sms:", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        var raw = link[4..].Trim('/');
        var question = raw.IndexOf('?');
        var people = question >= 0 ? raw[..question] : raw;
        var body = "";
        if (question >= 0)
        {
            foreach (var pair in raw[(question + 1)..].Split('&'))
            {
                var equals = pair.IndexOf('=');
                if (equals > 0 && pair[..equals].Equals("body", StringComparison.OrdinalIgnoreCase))
                {
                    body = Unescape(pair[(equals + 1)..].Replace('+', ' '));
                }
            }
        }

        var recipients = Recipients(Unescape(people));
        return recipients.Count == 0 && body.Length == 0 ? null : MessageCompose.Make(recipients, body);
    }

    /// The sms: link Windows opens for a compose request from another computer.
    public static string Link(MessageCompose compose)
    {
        var link = "sms:" + string.Join(",", compose.Recipients);
        if (compose.Body.Length > 0)
        {
            link += "?body=" + Uri.EscapeDataString(compose.Body);
        }

        return link;
    }

    static string Unescape(string text)
    {
        try
        {
            return Uri.UnescapeDataString(text);
        }
        catch (Exception)
        {
            return text;
        }
    }
}

/// The message form of the Calls & Messages page. A message opens ready to send on the phone.
public sealed class MessagesModel
{
    public string To { get; set; } = "";
    public string Body { get; set; } = "";
    public string? Status { get; set; }
    public event Action? Changed;

    public void Fill(MessageCompose compose)
    {
        To = string.Join(", ", compose.Recipients);
        Body = compose.Body;
        Changed?.Invoke();
    }

    public void Composed(string phone)
    {
        Status = $"{phone} opens the message. Tap Send on the phone.";
        Body = "";
        Changed?.Invoke();
    }
}

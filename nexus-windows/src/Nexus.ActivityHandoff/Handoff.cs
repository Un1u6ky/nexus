using System.Text.Json;
using Nexus.Protocol;

namespace Nexus.ActivityHandoff;

/// One link or piece of text that went to or came from another device.
public sealed record HandoffItem(string PeerName, bool Incoming, string? Url, string? Text, DateTimeOffset Date)
{
    public string Shown => Url ?? Text ?? "";
}

/// What to do with a handoff that arrived on this PC.
public abstract record HandoffAction
{
    public sealed record Open(Uri Url) : HandoffAction;
    public sealed record Copy(string Text) : HandoffAction;
    public sealed record Ignore : HandoffAction;
}

public static class HandoffRule
{
    /// A link opens in its app when the person allows it, any other text goes to the clipboard.
    public static HandoffAction Action(HandoffOpen message, bool openLinks)
    {
        if (message.Url is string raw && Uri.TryCreate(raw, UriKind.Absolute, out var url) && HandoffOpen.Schemes.Contains(url.Scheme.ToLowerInvariant()))
        {
            return openLinks ? new HandoffAction.Open(url) : new HandoffAction.Copy(raw);
        }

        if (!string.IsNullOrEmpty(message.Text))
        {
            return new HandoffAction.Copy(message.Text);
        }

        return new HandoffAction.Ignore();
    }

    /// The message for what the person typed: a link when it is one, plain text otherwise.
    public static HandoffOpen? Message(string typed)
    {
        var trimmed = typed.Trim();
        if (trimmed.Length == 0)
        {
            return null;
        }

        if (HandoffOpen.Link(trimmed) is Uri url)
        {
            // The written form, not Uri's normalised one, which would add a slash after a bare host.
            return HandoffOpen.ForUrl(url.OriginalString);
        }

        return HandoffOpen.ForText(trimmed.Length > 60_000 ? trimmed[..60_000] : trimmed);
    }
}

/// The handoff page: what came and went, and whether links open by themselves.
public sealed class HandoffModel
{
    readonly List<HandoffItem> history = new();
    readonly string settingsFile;
    bool openLinks = true;

    public HandoffModel(string? dataDirectory = null)
    {
        settingsFile = Path.Combine(dataDirectory ?? Path.GetTempPath(), "handoff.json");
        try
        {
            if (File.Exists(settingsFile))
            {
                var saved = JsonSerializer.Deserialize<Saved>(File.ReadAllText(settingsFile));
                openLinks = saved?.OpenLinks ?? true;
                history.AddRange((saved?.History ?? new()).Where(item => item is not null).Take(HistoryLimit));
            }
        }
        catch (Exception)
        {
        }
    }

    /// The last links and texts, newest first: five, as on the Mac, the iPhone, and Android.
    /// They are kept in the settings file so the list is still there the next time Nexus opens.
    public const int HistoryLimit = 5;

    public IReadOnlyList<HandoffItem> History => history;
    public string? Status { get; set; }
    public event Action? Changed;

    /// Opens a link with the system, and puts text on the clipboard. The app fills these in.
    public Action<Uri>? OpenLink { get; set; }
    public Action<string>? CopyText { get; set; }

    public bool OpenLinks
    {
        get => openLinks;
        set
        {
            openLinks = value;
            Save();
            Changed?.Invoke();
        }
    }

    /// <paramref name="linksAllowed"/> is false when the sender's links are turned off on its device page:
    /// its link then goes to the clipboard, whatever Open links right away says.
    public void Receive(string json, string from, bool linksAllowed = true)
    {
        if (FeatureWire.Decode<HandoffOpen>(json) is not { } message)
        {
            return;
        }

        Remember(new HandoffItem(from, true, message.Url, message.Text, DateTimeOffset.Now));
        switch (HandoffRule.Action(message, OpenLinks && linksAllowed))
        {
            case HandoffAction.Open open:
                OpenLink?.Invoke(open.Url);
                break;
            case HandoffAction.Copy copy:
                CopyText?.Invoke(copy.Text);
                break;
        }

        Changed?.Invoke();
    }

    public void Sent(HandoffOpen message, string to)
    {
        Remember(new HandoffItem(to, false, message.Url, message.Text, DateTimeOffset.Now));
        Status = null;
        Changed?.Invoke();
    }

    public void Delete(HandoffItem item)
    {
        var index = history.FindIndex(entry => ReferenceEquals(entry, item));
        if (index < 0)
        {
            return;
        }

        history.RemoveAt(index);
        Save();
        Changed?.Invoke();
    }

    public void ClearHistory()
    {
        history.Clear();
        Save();
        Changed?.Invoke();
    }

    void Remember(HandoffItem item)
    {
        history.Insert(0, item);
        if (history.Count > HistoryLimit)
        {
            history.RemoveRange(HistoryLimit, history.Count - HistoryLimit);
        }

        Save();
    }

    void Save()
    {
        try
        {
            var part = settingsFile + ".part";
            File.WriteAllText(part, JsonSerializer.Serialize(new Saved { OpenLinks = openLinks, History = history.ToList() }));
            File.Move(part, settingsFile, overwrite: true);
        }
        catch (Exception)
        {
        }
    }

    sealed class Saved
    {
        public bool OpenLinks { get; set; } = true;
        public List<HandoffItem> History { get; set; } = new();
    }
}

using System.Text.Json;
using Nexus.Protocol;

namespace Nexus.Contacts;

public static class ContactSearch
{
    /// Contacts whose name, company, number, or email contains every word of the query.
    public static List<ContactItem> Filter(IEnumerable<ContactItem> items, string query)
    {
        var words = query.ToLowerInvariant().Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length == 0)
        {
            return items.ToList();
        }

        return items.Where(item =>
        {
            var haystack = string.Join(" ", new[] { item.Name, item.Org ?? "" }
                .Concat(item.Phones.Select(phone => phone.Value))
                .Concat(item.Emails.Select(email => email.Value))).ToLowerInvariant();
            var digits = new string(haystack.Where(char.IsDigit).ToArray());
            return words.All(word => haystack.Contains(word) || (word.All(char.IsDigit) && digits.Contains(word)));
        }).ToList();
    }
}

/// Reads the contacts of a trusted phone, page by page, and keeps a copy on disk for when the phone is away.
public sealed class ContactsBrowserModel
{
    readonly List<ContactItem> incoming = new();
    string? request;
    string? cacheFile;

    public Guid? Phone { get; set; }
    public IReadOnlyList<ContactItem> Items { get; private set; } = Array.Empty<ContactItem>();
    public DateTimeOffset? Updated { get; private set; }
    public string? Status { get; set; }
    public bool Loading { get; private set; }
    public Action<string, Guid>? Send { get; set; }
    public Action<TimeSpan, Action> After { get; set; } = (delay, action) => _ = Task.Delay(delay).ContinueWith(_ => action());
    public event Action? Changed;

    public void SetCache(string directory)
    {
        cacheFile = Path.Combine(directory, "phone-contacts.json");
        try
        {
            if (File.Exists(cacheFile) && JsonSerializer.Deserialize<Saved>(File.ReadAllText(cacheFile)) is { } saved)
            {
                Phone = saved.Phone;
                Items = saved.Items;
                Updated = saved.Updated;
            }
        }
        catch (Exception)
        {
        }
    }

    public void Load(Guid phone)
    {
        // Another phone's list must not stay on screen as if it were this one's.
        if (Phone != phone)
        {
            Items = Array.Empty<ContactItem>();
            Updated = null;
            Status = null;
        }

        Phone = phone;
        incoming.Clear();
        Ask(0);
    }

    void Ask(int offset)
    {
        if (Phone is not Guid phone)
        {
            return;
        }

        var message = ListRequest.Make(FeatureName.Contacts, offset, 200);
        request = message.RequestId;
        Loading = true;
        Send?.Invoke(FeatureWire.Encode(message), phone);
        Changed?.Invoke();
        After(TimeSpan.FromSeconds(8), () =>
        {
            if (request != message.RequestId || !Loading)
            {
                return;
            }

            Loading = false;
            Status = "The phone did not answer. Open Nexus on the phone and keep it on screen.";
            Changed?.Invoke();
        });
    }

    public void Receive(string json, Guid from)
    {
        if (from != Phone || FeatureWire.Envelope(json) is not { } envelope)
        {
            return;
        }

        if (envelope.Kind == "error")
        {
            Loading = false;
            Status = FeatureWire.Decode<FeatureError>(json) is { } error ? Explain(error.Reason) : null;
            Changed?.Invoke();
            return;
        }

        if (envelope.Kind != "items" || FeatureWire.Decode<ContactItems>(json) is not { } page || page.RequestId != request)
        {
            return;
        }

        incoming.AddRange(page.Items);
        var next = page.Offset + page.Items.Count;
        if (next < page.Total && page.Items.Count > 0)
        {
            Ask(next);
            return;
        }

        Loading = false;
        Items = incoming.OrderBy(item => item.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
        Updated = DateTimeOffset.Now;
        Status = Items.Count == 0 ? "The phone has no contacts to show." : null;
        Save();
        Changed?.Invoke();
    }

    void Save()
    {
        if (cacheFile is null || Phone is not Guid phone)
        {
            return;
        }

        try
        {
            File.WriteAllText(cacheFile, JsonSerializer.Serialize(new Saved { Phone = phone, Items = Items.ToList(), Updated = Updated ?? DateTimeOffset.Now }));
        }
        catch (Exception)
        {
        }
    }

    public static string Explain(string reason) => reason switch
    {
        "disabled" => "Contacts are not shared on the phone. Turn on Contacts in Nexus on the phone, under Settings › Share from this phone.",
        "denied" => "The phone has no access to Contacts. Allow it on an iPhone in Settings › Nexus › Contacts, on Android in Settings › Apps › Nexus › Permissions.",
        _ => reason,
    };

    sealed class Saved
    {
        public Guid Phone { get; set; }
        public List<ContactItem> Items { get; set; } = new();
        public DateTimeOffset Updated { get; set; }
    }
}

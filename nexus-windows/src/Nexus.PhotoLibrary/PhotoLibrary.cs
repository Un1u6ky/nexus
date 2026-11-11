using Nexus.Protocol;

namespace Nexus.PhotoLibrary;

/// Browses the photo library of a trusted phone while Nexus is open there. Thumbnails come as feature
/// messages; Download asks the phone to send the originals as an ordinary file transfer.
public sealed class PhotoBrowserModel
{
    const int Page = 120;
    /// How long a thumbnail may take before it is asked for again, and how many times.
    static readonly TimeSpan ThumbWait = TimeSpan.FromSeconds(6);
    const int ThumbTries = 3;
    readonly List<PhotoItem> items = new();
    readonly HashSet<string> asked = new();
    readonly HashSet<string> arrived = new();
    readonly Dictionary<string, int> tries = new();
    readonly List<string> pendingThumbs = new();
    string? listRequest;
    bool flushQueued;

    public Guid? Phone { get; private set; }
    public IReadOnlyList<PhotoItem> Items => items;
    public int Total { get; private set; }
    public string? Status { get; set; }
    public bool Loading { get; private set; }
    public HashSet<string> Selection { get; } = new();

    /// Sends a message to a phone. The app fills it in.
    public Action<string, Guid>? Send { get; set; }
    /// Called when Download asked for files, so the app takes the transfer that follows without a prompt.
    public Action<Guid, int>? ExpectFiles { get; set; }
    /// Runs an action later on the same thread as the model. The app fills it in.
    public Action<TimeSpan, Action> After { get; set; } = (delay, action) => _ = Task.Delay(delay).ContinueWith(_ => action());

    public event Action? Changed;
    /// A new page of items arrived; the list grows at the end.
    public event Action<IReadOnlyList<PhotoItem>>? ItemsAdded;
    public event Action<string, byte[]>? ThumbArrived;

    public void Open(Guid phone)
    {
        if (Phone == phone && items.Count > 0)
        {
            return;
        }

        Phone = phone;
        Clear();
        LoadMore();
    }

    public void Reload()
    {
        if (Phone is not Guid phone)
        {
            return;
        }

        Phone = null;
        Open(phone);
    }

    void Clear()
    {
        items.Clear();
        asked.Clear();
        arrived.Clear();
        tries.Clear();
        pendingThumbs.Clear();
        // A flush that was planned for the old list must not keep the new list waiting.
        flushQueued = false;
        Selection.Clear();
        Total = 0;
        Status = null;
        Loading = false;
        Changed?.Invoke();
    }

    public void LoadMore()
    {
        if (Phone is not Guid phone || Loading || (items.Count > 0 && items.Count >= Total))
        {
            return;
        }

        var request = ListRequest.Make(FeatureName.Photos, items.Count, Page);
        listRequest = request.RequestId;
        Loading = true;
        Send?.Invoke(FeatureWire.Encode(request), phone);
        Changed?.Invoke();
        After(TimeSpan.FromSeconds(8), () =>
        {
            if (listRequest != request.RequestId || !Loading)
            {
                return;
            }

            Loading = false;
            Status = "The phone did not answer. Open Nexus on the phone and keep it on screen.";
            Changed?.Invoke();
        });
    }

    /// Asks for the thumbnails of photos that came into view, a few at a time.
    public void Want(string id)
    {
        if (Phone is null || !asked.Add(id))
        {
            return;
        }

        Queue(id);
    }

    /// The photo left the screen before its thumbnail was asked for: it gives up its place in the queue,
    /// and is asked for again when it comes back into view.
    public void Unwant(string id)
    {
        if (!arrived.Contains(id) && pendingThumbs.Remove(id))
        {
            asked.Remove(id);
        }
    }

    void Queue(string id)
    {
        pendingThumbs.Add(id);
        if (flushQueued)
        {
            return;
        }

        flushQueued = true;
        After(TimeSpan.FromMilliseconds(50), FlushThumbs);
    }

    /// A thumbnail reply can be lost when the link to the phone drops or the phone is busy, so a
    /// thumbnail that has not arrived is asked for again a few times.
    void CheckThumbs(Guid phone, IReadOnlyList<string> batch)
    {
        if (Phone != phone)
        {
            return;
        }

        foreach (var id in batch)
        {
            if (arrived.Contains(id) || !asked.Contains(id))
            {
                continue;
            }

            var count = tries.GetValueOrDefault(id) + 1;
            if (count >= ThumbTries)
            {
                continue;
            }

            tries[id] = count;
            Queue(id);
        }
    }

    void FlushThumbs()
    {
        flushQueued = false;
        if (Phone is not Guid phone || pendingThumbs.Count == 0)
        {
            return;
        }

        // The newest wishes first: they are the photos on screen now, after a scroll or a jump down the
        // list. Within the batch they keep the order of the grid.
        var count = Math.Min(24, pendingThumbs.Count);
        var batch = pendingThumbs.GetRange(pendingThumbs.Count - count, count);
        pendingThumbs.RemoveRange(pendingThumbs.Count - count, count);
        Send?.Invoke(FeatureWire.Encode(PhotoIdsRequest.Make("thumbs", batch)), phone);
        After(ThumbWait, () => CheckThumbs(phone, batch));
        if (pendingThumbs.Count > 0)
        {
            flushQueued = true;
            After(TimeSpan.FromMilliseconds(20), FlushThumbs);
        }
    }

    /// Asks the phone for the originals of the selected items, 60 per message.
    public int Download()
    {
        if (Phone is not Guid phone || Selection.Count == 0)
        {
            return 0;
        }

        var ids = items.Select(item => item.Id).Where(Selection.Contains).ToList();
        foreach (var chunk in ids.Chunk(60))
        {
            Send?.Invoke(FeatureWire.Encode(PhotoIdsRequest.Make("fetch", chunk)), phone);
        }

        ExpectFiles?.Invoke(phone, ids.Count);
        Status = $"Asked for {ids.Count} item(s). They arrive in the save folder.";
        Selection.Clear();
        Changed?.Invoke();
        return ids.Count;
    }

    public void Receive(string json, Guid from)
    {
        if (from != Phone || FeatureWire.Envelope(json) is not { } envelope)
        {
            return;
        }

        switch (envelope.Kind)
        {
            case "items":
                if (FeatureWire.Decode<PhotoItems>(json) is not { } page || page.RequestId != listRequest)
                {
                    return;
                }

                Loading = false;
                Total = page.Total;
                var known = items.Select(item => item.Id).ToHashSet();
                var fresh = page.Items.Where(item => known.Add(item.Id)).ToList();
                items.AddRange(fresh);
                Status = items.Count == 0 ? "The phone has no photos to show." : null;
                ItemsAdded?.Invoke(fresh);
                Changed?.Invoke();
                break;
            case "thumb":
                if (FeatureWire.Decode<PhotoThumb>(json) is { } thumb && thumb.Bytes() is { Length: > 0 } bytes)
                {
                    arrived.Add(thumb.Id);
                    ThumbArrived?.Invoke(thumb.Id, bytes);
                }

                break;
            case "error":
                Loading = false;
                Status = FeatureWire.Decode<FeatureError>(json) is { } error ? Explain(error.Reason) : null;
                Changed?.Invoke();
                break;
        }
    }

    public static string Explain(string reason) => reason switch
    {
        "disabled" => "Photos are not shared on the phone. Turn on Photos in Nexus on the phone, under Settings › Share from this phone.",
        "denied" => "The phone has no access to Photos. Allow it on an iPhone in Settings › Nexus › Photos, on Android in Settings › Apps › Nexus › Permissions.",
        _ => reason,
    };
}

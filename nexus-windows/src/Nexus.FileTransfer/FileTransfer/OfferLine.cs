namespace Nexus.FileTransfer;

/// Incoming file offers that wait for Accept or Decline. The core's event thread adds them and never waits for
/// the answer; the window shows them one at a time. An offer the sender withdraws closes its dialog, or is
/// skipped if its dialog is not up yet, and its answer is not sent.
public sealed class OfferLine
{
    readonly Dictionary<Guid, Action?> pending = new();

    /// A new offer from the core.
    public void Add(Guid transferId)
    {
        lock (pending)
        {
            pending.TryAdd(transferId, null);
        }
    }

    public bool Holds(Guid transferId)
    {
        lock (pending)
        {
            return pending.ContainsKey(transferId);
        }
    }

    /// The window is about to show the offer; <paramref name="close"/> closes its dialog. False when the offer
    /// was withdrawn while it waited for an earlier dialog: then it is not shown at all.
    public bool Showing(Guid transferId, Action close)
    {
        lock (pending)
        {
            if (!pending.ContainsKey(transferId))
            {
                return false;
            }

            pending[transferId] = close;
            return true;
        }
    }

    /// The sender withdrew the offer, or it failed. Closes its dialog if one is up.
    public bool Withdraw(Guid transferId)
    {
        Action? close;
        lock (pending)
        {
            if (!pending.Remove(transferId, out close))
            {
                return false;
            }
        }

        close?.Invoke();
        return true;
    }

    /// The person answered or closed the dialog. True when the answer should still go to the core; false when
    /// the offer was withdrawn in the meantime.
    public bool Answer(Guid transferId)
    {
        lock (pending)
        {
            return pending.Remove(transferId);
        }
    }
}

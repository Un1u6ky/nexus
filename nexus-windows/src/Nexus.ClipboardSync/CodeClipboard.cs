namespace Nexus.ClipboardSync;

/// <summary>
/// Puts a one-time code on the clipboard as private content: Win+V history, the cloud clipboard, clipboard
/// managers, and Nexus clipboard sync leave it out. A code copied on its own arrival is taken away after
/// two minutes, and what was on the clipboard before comes back, unless something else was copied since.
/// </summary>
public sealed class CodeClipboard : IDisposable
{
    public static readonly TimeSpan DefaultKeep = TimeSpan.FromMinutes(2);

    readonly TimeSpan keep;
    readonly object gate = new();
    Timer? timer;
    uint written;
    bool putBack;
    string? oldText;
    byte[]? oldImage;

    public CodeClipboard(TimeSpan? keep = null) => this.keep = keep ?? DefaultKeep;

    /// <paramref name="putBackLater"/> is true for a code copied on its own, false for one the person copied.
    public void Copy(string code, bool putBackLater)
    {
        lock (gate)
        {
            timer?.Dispose();
            timer = null;
            // A code that follows one of ours still on the clipboard keeps what was there before the first.
            var ours = putBack && ClipboardBoard.Sequence() == written;
            if (!ours)
            {
                oldImage = ClipboardBoard.ReadImage();
                oldText = oldImage is null ? ClipboardBoard.Read() : null;
            }

            ClipboardBoard.Write(code, hidden: true);
            written = ClipboardBoard.Sequence();
            putBack = putBackLater;
            if (putBackLater)
            {
                timer = new Timer(_ => PutBack(), null, keep, Timeout.InfiniteTimeSpan);
            }
            else
            {
                oldText = null;
                oldImage = null;
            }
        }
    }

    void PutBack()
    {
        lock (gate)
        {
            timer?.Dispose();
            timer = null;
            var still = putBack && ClipboardBoard.Sequence() == written;
            putBack = false;
            var text = oldText;
            var image = oldImage;
            oldText = null;
            oldImage = null;
            if (!still)
            {
                return;
            }

            // What comes back was there already: it is not sent again and not added to the history.
            if (image is not null)
            {
                ClipboardBoard.WriteImage(image, hidden: true);
            }
            else if (!string.IsNullOrEmpty(text))
            {
                ClipboardBoard.Write(text, hidden: true);
            }
            else
            {
                ClipboardBoard.Clear();
            }
        }
    }

    public void Dispose()
    {
        lock (gate)
        {
            timer?.Dispose();
            timer = null;
        }
    }
}

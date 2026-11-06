using Xunit;

namespace Nexus.FileTransfer.Tests;

public class SavedFilesTests
{
    static TransferSnapshot Received(params string[] paths) => new()
    {
        Id = Guid.NewGuid(),
        PeerName = "Mac",
        Direction = TransferDirection.Incoming,
        FileName = "a.txt",
        Phase = TransferPhase.Completed,
        SavedPaths = paths,
    };

    [Fact]
    public void OnlyAFinishedIncomingTransferWithAPathCanBeShown()
    {
        Assert.False(Received().CanReveal);
        Assert.True(Received(@"C:\Users\me\Downloads\a.txt").CanReveal);
        var running = Received(@"C:\a.txt");
        running.Phase = TransferPhase.Transferring;
        Assert.False(running.CanReveal);
        var sent = new TransferSnapshot
        {
            Id = Guid.NewGuid(),
            PeerName = "Mac",
            Direction = TransferDirection.Outgoing,
            FileName = "a.txt",
            Phase = TransferPhase.Completed,
            SavedPaths = new[] { @"C:\a.txt" },
        };
        Assert.False(sent.CanReveal);
    }

    [Fact]
    public void AMovedOrDeletedFileIsLeftOut()
    {
        var kept = Path.Combine(Path.GetTempPath(), $"nexus-saved-{Guid.NewGuid()}.txt");
        File.WriteAllText(kept, "x");
        try
        {
            Assert.Equal(new[] { kept }, SavedFiles.Existing(new[] { kept, Path.Combine(Path.GetTempPath(), "nexus-gone", "b.txt") }));
        }
        finally
        {
            File.Delete(kept);
        }
    }
}

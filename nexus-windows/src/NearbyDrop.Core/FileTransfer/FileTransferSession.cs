using NearbyDrop.Logging;
using NearbyDrop.Protocol;

namespace NearbyDrop.FileTransfer;

public interface ITransferLink
{
    Task SendAsync(ProtocolMessage message, CancellationToken cancellationToken = default);
    Task<ProtocolMessage> ReceiveAsync(TimeSpan timeout, CancellationToken cancellationToken = default);
    void Close();
}

public sealed class CancelFlag
{
    private readonly object gate = new();
    private bool value;

    public void Cancel()
    {
        lock (gate)
        {
            value = true;
        }
    }

    public bool IsCancelled
    {
        get
        {
            lock (gate)
            {
                return value;
            }
        }
    }
}

public sealed class PreparedFile
{
    public required string Path { get; init; }
    public required string Filename { get; init; }
    public required long Size { get; init; }
    public required string MimeType { get; init; }
    public required byte[] Sha256 { get; init; }

    public static IReadOnlyList<PreparedFile> Prepare(IReadOnlyList<string> paths)
    {
        if (paths.Count == 0)
        {
            throw NearbyException.Protocol("No files selected");
        }

        if (paths.Count > ProtocolConstants.MaxFilesPerTransfer)
        {
            throw NearbyException.Unsupported("Too many files");
        }

        var items = new List<PreparedFile>(paths.Count);
        long total = 0;
        foreach (var path in paths)
        {
            if (Directory.Exists(path))
            {
                throw NearbyException.Unsupported("Folders are not supported yet");
            }

            if (!File.Exists(path))
            {
                throw NearbyException.FileSystem("File does not exist");
            }

            var filename = FilenameSanitizer.Sanitize(System.IO.Path.GetFileName(path))
                ?? throw NearbyException.InvalidFilename();
            var size = new FileInfo(path).Length;
            if (size < 0 || size > ProtocolConstants.MaxFileBytes)
            {
                throw NearbyException.Unsupported("File is too large");
            }

            total += size;
            if (total > ProtocolConstants.MaxFileBytes)
            {
                throw NearbyException.Unsupported("Transfer is too large");
            }

            items.Add(new PreparedFile
            {
                Path = path,
                Filename = filename,
                Size = size,
                MimeType = MimeTypes.ForFilename(filename),
                Sha256 = FileHasher.Sha256(path),
            });
        }

        return items;
    }
}

public static class MimeTypes
{
    public static string ForFilename(string filename)
    {
        var extension = System.IO.Path.GetExtension(filename).ToLowerInvariant();
        return extension switch
        {
            ".jpg" or ".jpeg" => "image/jpeg",
            ".png" => "image/png",
            ".gif" => "image/gif",
            ".webp" => "image/webp",
            ".heic" => "image/heic",
            ".txt" => "text/plain",
            ".pdf" => "application/pdf",
            ".zip" => "application/zip",
            ".json" => "application/json",
            ".mp4" => "video/mp4",
            ".mov" => "video/quicktime",
            ".mp3" => "audio/mpeg",
            _ => "application/octet-stream",
        };
    }
}

public static class TransferValidator
{
    public static void Validate(FileMetadataMessage metadata, Guid transferId, int expectedIndex)
    {
        if (metadata.Kind != "file")
        {
            throw NearbyException.Unsupported("Folders are not supported yet");
        }

        if (!WireUuid.TryParse(metadata.TransferId, out var id) || id != transferId)
        {
            throw NearbyException.Protocol("Transfer id mismatch");
        }

        if (metadata.FileIndex != expectedIndex)
        {
            throw NearbyException.Protocol("Unexpected file index");
        }

        if (metadata.Size < 0 || metadata.Size > ProtocolConstants.MaxFileBytes)
        {
            throw NearbyException.Unsupported("File is too large");
        }

        if (FilenameSanitizer.Sanitize(metadata.Filename) is null)
        {
            throw NearbyException.InvalidFilename();
        }

        var digest = Hex.Decode(metadata.Sha256);
        if (digest is null || digest.Length != 32)
        {
            throw NearbyException.Protocol("Missing file hash");
        }

        if (metadata.MimeType.Length > 255 || metadata.MimeType.Contains('\0'))
        {
            throw NearbyException.Protocol("Bad mime type");
        }
    }
}

public static class FileTransferSession
{
    public static async Task SendAsync(
        IReadOnlyList<string> paths,
        string peerName,
        ITransferLink link,
        CancelFlag cancel,
        Action<TransferSnapshot> progress,
        CancellationToken cancellationToken = default)
    {
        var files = PreparedFile.Prepare(paths);
        var transferId = Guid.NewGuid();
        var total = files.Sum(file => file.Size);
        var machine = new TransferStateMachine();
        var reporter = new ProgressReporter(transferId, peerName, TransferDirection.Outgoing, files[0].Filename, total, progress);
        try
        {
            Check(cancel);
            machine.Apply(TransferEvent.Request);
            NdLog.Write(LogCategory.Transfer, "Starting file transfer");
            reporter.Phase = machine.Phase;
            reporter.StatusText = "Hashing";
            reporter.Emit();
            await link.SendAsync(new ProtocolMessage.TransferRequest(new TransferRequestMessage
            {
                TransferId = WireUuid.Format(transferId),
                FileCount = files.Count,
                TotalBytes = total,
            }), cancellationToken);
            for (var index = 0; index < files.Count; index++)
            {
                var file = files[index];
                await link.SendAsync(new ProtocolMessage.FileMetadata(new FileMetadataMessage
                {
                    TransferId = WireUuid.Format(transferId),
                    FileIndex = index,
                    Filename = file.Filename,
                    Size = file.Size,
                    MimeType = file.MimeType,
                    Sha256 = Hex.Encode(file.Sha256),
                    Kind = "file",
                }), cancellationToken);
            }

            machine.Apply(TransferEvent.MetadataReady);
            reporter.Phase = machine.Phase;
            reporter.StatusText = "Waiting for acceptance";
            reporter.Emit();
            var decision = await link.ReceiveAsync(Timeouts.Accept, cancellationToken);
            switch (decision)
            {
                case ProtocolMessage.TransferAccept:
                    machine.Apply(TransferEvent.Accept);
                    break;
                case ProtocolMessage.TransferReject:
                    machine.Apply(TransferEvent.Reject);
                    reporter.Phase = machine.Phase;
                    reporter.StatusText = "Declined";
                    reporter.Emit();
                    throw NearbyException.Rejected();
                case ProtocolMessage.Cancel:
                    machine.Apply(TransferEvent.Cancel);
                    throw NearbyException.Cancelled();
                case ProtocolMessage.Error error:
                    machine.Apply(TransferEvent.Fail);
                    throw NearbyException.Protocol(error.Body.Message);
                default:
                    throw NearbyException.Protocol("Expected transfer decision");
            }

            machine.Apply(TransferEvent.StartBytes);
            reporter.Phase = machine.Phase;
            reporter.StatusText = "Transferring";
            long sent = 0;
            for (var index = 0; index < files.Count; index++)
            {
                Check(cancel);
                var file = files[index];
                reporter.FileName = file.Filename;
                await using var stream = new FileStream(file.Path, FileMode.Open, FileAccess.Read, FileShare.Read, ProtocolConstants.MaxChunkData, FileOptions.Asynchronous | FileOptions.SequentialScan);
                ulong offset = 0;
                var buffer = new byte[ProtocolConstants.MaxChunkData];
                while (offset < (ulong)file.Size)
                {
                    Check(cancel);
                    var wanted = (int)Math.Min(buffer.Length, (long)((ulong)file.Size - offset));
                    var read = await stream.ReadAsync(buffer.AsMemory(0, wanted), cancellationToken);
                    if (read == 0)
                    {
                        break;
                    }

                    var chunk = new byte[read];
                    Buffer.BlockCopy(buffer, 0, chunk, 0, read);
                    await link.SendAsync(new ProtocolMessage.FileChunkMessage(new FileChunk(transferId, (uint)index, offset, chunk)), cancellationToken);
                    offset += (ulong)read;
                    sent += read;
                    reporter.BytesDone = sent;
                    reporter.Emit();
                }

                if ((long)offset != file.Size)
                {
                    throw NearbyException.SizeMismatch();
                }
            }

            machine.Apply(TransferEvent.BytesFinished);
            reporter.Phase = machine.Phase;
            reporter.StatusText = "Verifying";
            reporter.Emit();
            await link.SendAsync(new ProtocolMessage.TransferComplete(new TransferCompleteMessage
            {
                TransferId = WireUuid.Format(transferId),
            }), cancellationToken);
            var finished = await link.ReceiveAsync(Timeouts.Verify, cancellationToken);
            switch (finished)
            {
                case ProtocolMessage.TransferComplete:
                    machine.Apply(TransferEvent.HashOk);
                    reporter.Phase = TransferPhase.Completed;
                    reporter.BytesDone = total;
                    reporter.StatusText = "Completed";
                    reporter.Emit();
                    NdLog.Write(LogCategory.Transfer, "Completed");
                    break;
                case ProtocolMessage.Error error when error.Body.Code == "hash_mismatch":
                    machine.Apply(TransferEvent.HashFailed);
                    throw NearbyException.HashMismatch();
                case ProtocolMessage.Error error:
                    machine.Apply(TransferEvent.Fail);
                    throw NearbyException.Protocol(error.Body.Message);
                case ProtocolMessage.Cancel:
                    machine.Apply(TransferEvent.Cancel);
                    throw NearbyException.Cancelled();
                default:
                    throw NearbyException.Protocol("Expected TRANSFER_COMPLETE");
            }
        }
        catch (Exception exception)
        {
            await FailAsync(exception, transferId, link, machine, reporter, cancel, cancellationToken);
            throw;
        }
    }

    public static async Task ReceiveAsync(
        ITransferLink link,
        VerifiedPeer peer,
        CancelFlag cancel,
        Action<TransferSnapshot> progress,
        Func<IncomingOffer, Task<IncomingDecision>> offer,
        string? defaultDirectory = null,
        CancellationToken cancellationToken = default)
    {
        var first = await link.ReceiveAsync(Timeouts.Accept, cancellationToken);
        if (first is not ProtocolMessage.TransferRequest request)
        {
            throw NearbyException.Protocol("Expected TRANSFER_REQUEST");
        }

        if (!WireUuid.TryParse(request.Body.TransferId, out var transferId))
        {
            throw NearbyException.Protocol("Bad transfer id");
        }

        if (request.Body.FileCount is <= 0 or > ProtocolConstants.MaxFilesPerTransfer)
        {
            throw NearbyException.Unsupported("Too many files");
        }

        if (request.Body.TotalBytes < 0 || request.Body.TotalBytes > ProtocolConstants.MaxFileBytes)
        {
            throw NearbyException.Unsupported("Transfer is too large");
        }

        var machine = new TransferStateMachine();
        machine.Apply(TransferEvent.Request);
        var metadata = new List<FileMetadataMessage>();
        while (metadata.Count < request.Body.FileCount)
        {
            var message = await link.ReceiveAsync(Timeouts.Accept, cancellationToken);
            if (message is ProtocolMessage.Cancel)
            {
                throw NearbyException.Cancelled();
            }

            if (message is not ProtocolMessage.FileMetadata item)
            {
                throw NearbyException.Protocol("Expected FILE_METADATA");
            }

            TransferValidator.Validate(item.Body, transferId, metadata.Count);
            metadata.Add(item.Body);
        }

        if (metadata.Sum(item => item.Size) != request.Body.TotalBytes)
        {
            throw NearbyException.SizeMismatch();
        }

        machine.Apply(TransferEvent.MetadataReady);
        var incoming = new IncomingOffer
        {
            TransferId = transferId,
            PeerName = peer.DeviceName,
            PeerId = peer.DeviceId,
            Files = metadata.Select(item => new IncomingFile
            {
                Index = item.FileIndex,
                Filename = item.Filename,
                Size = item.Size,
                MimeType = item.MimeType,
            }).ToArray(),
        };
        var reporter = new ProgressReporter(transferId, peer.DeviceName, TransferDirection.Incoming, metadata[0].Filename, request.Body.TotalBytes, progress);
        reporter.Phase = machine.Phase;
        reporter.StatusText = "Waiting for acceptance";
        reporter.Emit();
        var decision = await offer(incoming);
        if (!decision.Accepted)
        {
            machine.Apply(TransferEvent.Reject);
            await link.SendAsync(new ProtocolMessage.TransferReject(new TransferDecisionMessage
            {
                TransferId = request.Body.TransferId,
            }), cancellationToken);
            reporter.Phase = TransferPhase.Rejected;
            reporter.StatusText = "Declined";
            reporter.Emit();
            return;
        }

        var directory = string.IsNullOrWhiteSpace(decision.Directory) ? defaultDirectory ?? DownloadsDirectory() : decision.Directory;
        Directory.CreateDirectory(directory);
        var partials = new List<string>();
        var succeeded = false;
        try
        {
            machine.Apply(TransferEvent.Accept);
            await link.SendAsync(new ProtocolMessage.TransferAccept(new TransferDecisionMessage
            {
                TransferId = request.Body.TransferId,
            }), cancellationToken);
            machine.Apply(TransferEvent.StartBytes);
            reporter.Phase = machine.Phase;
            reporter.StatusText = "Transferring";
            NdLog.Write(LogCategory.Transfer, "Starting file transfer");
            long receivedTotal = 0;
            foreach (var item in metadata)
            {
                Check(cancel);
                reporter.FileName = item.Filename;
                var partial = PartialPath(directory, transferId, item.FileIndex);
                partials.Add(partial);
                await using (var stream = new FileStream(partial, FileMode.Create, FileAccess.Write, FileShare.None, ProtocolConstants.MaxChunkData, FileOptions.Asynchronous | FileOptions.SequentialScan))
                {
                    using var hasher = System.Security.Cryptography.IncrementalHash.CreateHash(System.Security.Cryptography.HashAlgorithmName.SHA256);
                    ulong received = 0;
                    while (received < (ulong)item.Size)
                    {
                        var message = await link.ReceiveAsync(Timeouts.Stall, cancellationToken);
                        if (message is ProtocolMessage.Cancel)
                        {
                            throw NearbyException.Cancelled();
                        }

                        if (message is not ProtocolMessage.FileChunkMessage chunk)
                        {
                            throw NearbyException.Protocol("Expected FILE_CHUNK");
                        }

                        if (chunk.Body.TransferId != transferId || chunk.Body.FileIndex != (uint)item.FileIndex)
                        {
                            throw NearbyException.Protocol("Unexpected chunk");
                        }

                        if (chunk.Body.Offset != received)
                        {
                            throw NearbyException.SizeMismatch();
                        }

                        var next = received + (ulong)chunk.Body.Data.Length;
                        if (next > (ulong)item.Size)
                        {
                            throw NearbyException.SizeMismatch();
                        }

                        await stream.WriteAsync(chunk.Body.Data, cancellationToken);
                        hasher.AppendData(chunk.Body.Data);
                        received = next;
                        receivedTotal += chunk.Body.Data.Length;
                        reporter.BytesDone = receivedTotal;
                        reporter.Emit();
                    }

                    var digest = Hex.Encode(hasher.GetHashAndReset());
                    if (!string.Equals(digest, item.Sha256, StringComparison.OrdinalIgnoreCase))
                    {
                        throw NearbyException.HashMismatch();
                    }
                }
            }

            var done = await link.ReceiveAsync(Timeouts.Verify, cancellationToken);
            if (done is ProtocolMessage.Cancel)
            {
                throw NearbyException.Cancelled();
            }

            if (done is not ProtocolMessage.TransferComplete)
            {
                throw NearbyException.Protocol("Expected TRANSFER_COMPLETE");
            }

            machine.Apply(TransferEvent.BytesFinished);
            reporter.Phase = machine.Phase;
            reporter.StatusText = "Verifying";
            reporter.Emit();
            foreach (var item in metadata)
            {
                var partial = PartialPath(directory, transferId, item.FileIndex);
                var destination = FilenameSanitizer.Destination(directory, item.Filename);
                File.Move(partial, destination, overwrite: false);
            }

            partials.Clear();
            machine.Apply(TransferEvent.HashOk);
            await link.SendAsync(new ProtocolMessage.TransferComplete(new TransferCompleteMessage
            {
                TransferId = request.Body.TransferId,
            }), cancellationToken);
            reporter.Phase = TransferPhase.Completed;
            reporter.BytesDone = request.Body.TotalBytes;
            reporter.StatusText = "Completed";
            reporter.Emit();
            NdLog.Write(LogCategory.Transfer, "Completed");
            succeeded = true;
        }
        catch (Exception exception)
        {
            await FailAsync(exception, transferId, link, machine, reporter, cancel, cancellationToken);
            throw;
        }
        finally
        {
            if (!succeeded)
            {
                foreach (var partial in partials)
                {
                    try
                    {
                        File.Delete(partial);
                    }
                    catch (IOException)
                    {
                    }
                }
            }
        }
    }

    public static string DownloadsDirectory()
    {
        var guid = new Guid("374DE290-123F-4565-9164-39C4925E467B");
        var result = SHGetKnownFolderPath(ref guid, 0, IntPtr.Zero, out var pointer);
        if (result == 0 && pointer != IntPtr.Zero)
        {
            try
            {
                var path = System.Runtime.InteropServices.Marshal.PtrToStringUni(pointer);
                if (!string.IsNullOrWhiteSpace(path))
                {
                    return path;
                }
            }
            finally
            {
                System.Runtime.InteropServices.Marshal.FreeCoTaskMem(pointer);
            }
        }

        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
    }

    private static void Check(CancelFlag flag)
    {
        if (flag.IsCancelled)
        {
            throw NearbyException.Cancelled();
        }
    }

    private static async Task FailAsync(
        Exception exception,
        Guid transferId,
        ITransferLink link,
        TransferStateMachine machine,
        ProgressReporter reporter,
        CancelFlag cancel,
        CancellationToken cancellationToken)
    {
        if (exception is NearbyException { Error: NearbyError.Rejected })
        {
            return;
        }

        var cancelled = cancel.IsCancelled || exception is NearbyException { Error: NearbyError.Cancelled };
        if (cancelled)
        {
            if (!machine.Phase.IsTerminal())
            {
                try
                {
                    machine.Apply(TransferEvent.Cancel);
                }
                catch (NearbyException)
                {
                }
            }

            try
            {
                await link.SendAsync(new ProtocolMessage.Cancel(new CancelMessage
                {
                    TransferId = WireUuid.Format(transferId),
                    Reason = "user",
                }), cancellationToken);
            }
            catch (Exception)
            {
            }

            reporter.Phase = TransferPhase.Cancelled;
            reporter.StatusText = "Cancelled";
            reporter.Emit();
            NdLog.Write(LogCategory.Transfer, "Cancelled");
            return;
        }

        if (!machine.Phase.IsTerminal())
        {
            try
            {
                machine.Apply(TransferEvent.Fail);
            }
            catch (NearbyException)
            {
            }
        }

        if (exception is NearbyException nearby && nearby.Error != NearbyError.Rejected)
        {
            try
            {
                await link.SendAsync(new ProtocolMessage.Error(new ErrorMessage
                {
                    Code = nearby.WireCode,
                    Message = nearby.Message,
                    TransferId = WireUuid.Format(transferId),
                }), cancellationToken);
            }
            catch (Exception)
            {
            }
        }

        reporter.Phase = TransferPhase.Failed;
        reporter.StatusText = "Failed";
        reporter.Emit();
        NdLog.Write(LogCategory.Error, $"Transfer failed: {exception.Message}");
    }

    private static string PartialPath(string directory, Guid transferId, int index) =>
        Path.Combine(directory, $".{WireUuid.Format(transferId)}.{index}.partial");

    [System.Runtime.InteropServices.DllImport("shell32.dll")]
    private static extern int SHGetKnownFolderPath(ref Guid id, uint flags, IntPtr token, out IntPtr path);
}

public sealed class VerifiedPeer
{
    public required Guid DeviceId { get; init; }
    public required string DeviceName { get; init; }
    public required DevicePlatform Platform { get; init; }
    public required byte[] PublicKeyX963 { get; init; }
    public required byte[] PublicKeyFingerprint { get; init; }
    public required byte[] CertificateFingerprint { get; init; }
    public required IReadOnlyList<Capability> Capabilities { get; init; }
}

public sealed class IncomingFile
{
    public required int Index { get; init; }
    public required string Filename { get; init; }
    public required long Size { get; init; }
    public required string MimeType { get; init; }
}

public sealed class IncomingOffer
{
    public required Guid TransferId { get; init; }
    public required string PeerName { get; init; }
    public required Guid PeerId { get; init; }
    public required IReadOnlyList<IncomingFile> Files { get; init; }
}

public sealed class IncomingDecision
{
    public required bool Accepted { get; init; }
    public string? Directory { get; init; }
}

public sealed class PairingPrompt
{
    public required Guid DeviceId { get; init; }
    public required string DeviceName { get; init; }
    public required string Platform { get; init; }
    public required string FingerprintHex { get; init; }
}

internal sealed class ProgressReporter
{
    private readonly Action<TransferSnapshot> onUpdate;
    private readonly SpeedEstimator speed = new();
    private int lastLoggedPercent = -1;
    private readonly TransferSnapshot snapshot;

    public ProgressReporter(Guid transferId, string peerName, TransferDirection direction, string fileName, long bytesTotal, Action<TransferSnapshot> onUpdate)
    {
        this.onUpdate = onUpdate;
        snapshot = new TransferSnapshot
        {
            Id = transferId,
            PeerName = peerName,
            Direction = direction,
            FileName = fileName,
            BytesTotal = bytesTotal,
            StatusText = "Connecting",
        };
    }

    public TransferPhase Phase
    {
        get => snapshot.Phase;
        set => snapshot.Phase = value;
    }

    public string StatusText
    {
        get => snapshot.StatusText;
        set => snapshot.StatusText = value;
    }

    public string FileName
    {
        get => snapshot.FileName;
        set => snapshot.FileName = value;
    }

    public long BytesDone
    {
        get => snapshot.BytesDone;
        set => snapshot.BytesDone = value;
    }

    public void Emit()
    {
        var rate = speed.Mark(snapshot.BytesDone);
        var remaining = snapshot.BytesTotal - snapshot.BytesDone;
        snapshot.SpeedBytesPerSecond = rate;
        snapshot.EtaSeconds = rate > 1 && remaining > 0 ? remaining / rate : null;
        onUpdate(snapshot);
        if (snapshot.BytesTotal <= 0)
        {
            return;
        }

        var percent = (int)((snapshot.BytesDone * 100) / snapshot.BytesTotal);
        if (percent != lastLoggedPercent)
        {
            lastLoggedPercent = percent;
            NdLog.Write(LogCategory.Transfer, $"{ByteFormat.Format(snapshot.BytesDone)} / {ByteFormat.Format(snapshot.BytesTotal)}");
        }
    }
}

internal sealed class SpeedEstimator
{
    private readonly Queue<(DateTime At, long Bytes)> samples = new();

    public double Mark(long bytes)
    {
        var now = DateTime.UtcNow;
        samples.Enqueue((now, bytes));
        while (samples.Count > 0 && (now - samples.Peek().At).TotalSeconds > 3)
        {
            samples.Dequeue();
        }

        if (samples.Count == 0)
        {
            return 0;
        }

        var first = samples.Peek();
        var last = samples.Last();
        var dt = (last.At - first.At).TotalSeconds;
        if (dt <= 0.05)
        {
            return 0;
        }

        return (last.Bytes - first.Bytes) / dt;
    }
}

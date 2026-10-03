using System.Net.Security;
using System.Net.Sockets;
using System.Security.Authentication;
using System.Security.Cryptography.X509Certificates;
using NearbyDrop.Logging;
using NearbyDrop.Protocol;

namespace NearbyDrop.Transport;

public sealed class TlsSession : IAsyncDisposable
{
    private readonly SslStream stream;
    private readonly TcpClient? client;
    private readonly NetworkStream? ownedNetwork;

    private TlsSession(SslStream stream, byte[] peerCertificateDer, TcpClient? client, NetworkStream? ownedNetwork)
    {
        this.stream = stream;
        PeerCertificateDer = peerCertificateDer;
        this.client = client;
        this.ownedNetwork = ownedNetwork;
    }

    public byte[] PeerCertificateDer { get; }
    public Stream Stream => stream;

    public static async Task<TlsSession> ConnectAsync(string host, int port, X509Certificate2 certificate, bool loopbackOnly, CancellationToken cancellationToken)
    {
        if (loopbackOnly && host is not ("127.0.0.1" or "::1" or "localhost"))
        {
            throw NearbyException.Tls("Loopback mode refused a non-local host");
        }

        var client = new TcpClient();
        try
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeout.CancelAfter(Timeouts.Handshake);
            await client.ConnectAsync(host, port, timeout.Token);
            client.NoDelay = true;
            var network = client.GetStream();
            var ssl = new SslStream(network, leaveInnerStreamOpen: false, userCertificateValidationCallback: null);
            byte[]? peer = null;
            var options = new SslClientAuthenticationOptions
            {
                TargetHost = host,
                ClientCertificates = new X509CertificateCollection { certificate },
                EnabledSslProtocols = SslProtocols.Tls13,
                CertificateRevocationCheckMode = X509RevocationMode.NoCheck,
                LocalCertificateSelectionCallback = (_, _, _, _, _) => certificate,
                RemoteCertificateValidationCallback = (_, remote, _, _) =>
                {
                    if (remote is null)
                    {
                        return false;
                    }

                    peer = remote.GetRawCertData();
                    return true;
                },
            };
            await ssl.AuthenticateAsClientAsync(options, timeout.Token);
            if (peer is null)
            {
                await ssl.DisposeAsync();
                throw NearbyException.Tls("Missing peer certificate");
            }

            NdLog.Write(LogCategory.Transport, "LAN connection ready");
            return new TlsSession(ssl, peer, client, null);
        }
        catch
        {
            client.Dispose();
            throw;
        }
    }

    public static async Task<TlsSession> AcceptAsync(TcpClient client, X509Certificate2 certificate, CancellationToken cancellationToken)
    {
        var network = client.GetStream();
        var ssl = new SslStream(network, leaveInnerStreamOpen: false);
        byte[]? peer = null;
        var options = new SslServerAuthenticationOptions
        {
            ServerCertificate = certificate,
            ClientCertificateRequired = true,
            EnabledSslProtocols = SslProtocols.Tls13,
            CertificateRevocationCheckMode = X509RevocationMode.NoCheck,
            RemoteCertificateValidationCallback = (_, remote, _, _) =>
            {
                if (remote is null)
                {
                    return false;
                }

                peer = remote.GetRawCertData();
                return true;
            },
        };
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(Timeouts.Handshake);
        await ssl.AuthenticateAsServerAsync(options, timeout.Token);
        if (peer is null)
        {
            await ssl.DisposeAsync();
            throw NearbyException.Tls("Missing peer certificate");
        }

        return new TlsSession(ssl, peer, client, null);
    }

    public async ValueTask DisposeAsync()
    {
        try
        {
            await stream.DisposeAsync();
        }
        catch (ObjectDisposedException)
        {
        }

        try
        {
            ownedNetwork?.Dispose();
            client?.Dispose();
        }
        catch (ObjectDisposedException)
        {
        }
    }
}

public sealed class FrameChannel : FileTransfer.ITransferLink
{
    private readonly Stream stream;
    private readonly FrameReader reader = new();
    private readonly Queue<Frame> pending = new();
    private readonly SemaphoreSlim writeLock = new(1, 1);
    private readonly SemaphoreSlim readLock = new(1, 1);
    private readonly byte[] scratch = new byte[16 * 1024];

    public FrameChannel(Stream stream)
    {
        this.stream = stream;
    }

    public async Task SendAsync(ProtocolMessage message, CancellationToken cancellationToken = default)
    {
        var frame = FrameCodec.Encode(message);
        await writeLock.WaitAsync(cancellationToken);
        try
        {
            await stream.WriteAsync(frame, cancellationToken);
            await stream.FlushAsync(cancellationToken);
        }
        catch (IOException)
        {
            throw NearbyException.Closed();
        }
        finally
        {
            writeLock.Release();
        }
    }

    public async Task<ProtocolMessage> ReceiveAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
    {
        await readLock.WaitAsync(cancellationToken);
        try
        {
            using var timeoutSource = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeoutSource.CancelAfter(timeout);
            while (pending.Count == 0)
            {
                int read;
                try
                {
                    read = await stream.ReadAsync(scratch, timeoutSource.Token);
                }
                catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
                {
                    throw NearbyException.Timeout();
                }
                catch (IOException)
                {
                    throw NearbyException.Closed();
                }

                if (read == 0)
                {
                    throw NearbyException.Closed();
                }

                foreach (var frame in reader.Append(scratch.AsSpan(0, read)))
                {
                    pending.Enqueue(frame);
                }
            }

            return FrameCodec.Decode(pending.Dequeue());
        }
        finally
        {
            readLock.Release();
        }
    }

    public void Close()
    {
        try
        {
            stream.Dispose();
        }
        catch (IOException)
        {
        }
    }
}

public interface INearbyTransport
{
    TransportKind Kind { get; }
    Task ConnectAsync(CancellationToken cancellationToken = default);
    Task SendAsync(ProtocolMessage message, CancellationToken cancellationToken = default);
    Task<ProtocolMessage> ReceiveAsync(CancellationToken cancellationToken = default);
    void Close();
}

public sealed class LocalNetworkTransport : INearbyTransport, FileTransfer.ITransferLink
{
    private readonly string host;
    private readonly int port;
    private readonly X509Certificate2 certificate;
    private readonly bool loopbackOnly;
    private TlsSession? session;
    private FrameChannel? channel;

    public LocalNetworkTransport(string host, int port, X509Certificate2 certificate, bool loopbackOnly)
    {
        this.host = host;
        this.port = port;
        this.certificate = certificate;
        this.loopbackOnly = loopbackOnly;
    }

    public TransportKind Kind => TransportKind.LocalNetwork;

    public async Task ConnectAsync(CancellationToken cancellationToken = default)
    {
        session = await TlsSession.ConnectAsync(host, port, certificate, loopbackOnly, cancellationToken);
        channel = new FrameChannel(session.Stream);
        NdLog.Write(LogCategory.Transport, "LAN connection ready");
    }

    public byte[] RequirePeerCertificate() => session?.PeerCertificateDer ?? throw NearbyException.Tls("Missing peer certificate");

    public Task SendAsync(ProtocolMessage message, CancellationToken cancellationToken = default)
    {
        if (channel is null)
        {
            throw NearbyException.Closed();
        }

        return channel.SendAsync(message, cancellationToken);
    }

    public Task<ProtocolMessage> ReceiveAsync(CancellationToken cancellationToken = default) =>
        ReceiveAsync(Timeout.InfiniteTimeSpan, cancellationToken);

    public Task<ProtocolMessage> ReceiveAsync(TimeSpan timeout, CancellationToken cancellationToken = default)
    {
        if (channel is null)
        {
            throw NearbyException.Closed();
        }

        return channel.ReceiveAsync(timeout, cancellationToken);
    }

    public void Close() => channel?.Close();
}

public sealed class BluetoothTransport : INearbyTransport
{
    public TransportKind Kind => TransportKind.Bluetooth;

    public Task ConnectAsync(CancellationToken cancellationToken = default) => throw NearbyException.BluetoothTransfer();

    public Task SendAsync(ProtocolMessage message, CancellationToken cancellationToken = default) => throw NearbyException.BluetoothTransfer();

    public Task<ProtocolMessage> ReceiveAsync(CancellationToken cancellationToken = default) => throw NearbyException.BluetoothTransfer();

    public void Close()
    {
    }
}

public sealed class InternetP2PTransport : INearbyTransport
{
    public TransportKind Kind => TransportKind.Internet;

    public Task ConnectAsync(CancellationToken cancellationToken = default) =>
        throw NearbyException.Unsupported("Internet transfer is not part of protocol version 1");

    public Task SendAsync(ProtocolMessage message, CancellationToken cancellationToken = default) =>
        throw NearbyException.Unsupported("Internet transfer is not part of protocol version 1");

    public Task<ProtocolMessage> ReceiveAsync(CancellationToken cancellationToken = default) =>
        throw NearbyException.Unsupported("Internet transfer is not part of protocol version 1");

    public void Close()
    {
    }
}

public sealed class RelayTransport : INearbyTransport
{
    public TransportKind Kind => TransportKind.Internet;

    public Task ConnectAsync(CancellationToken cancellationToken = default) =>
        throw NearbyException.Unsupported("Relay transfer is not part of protocol version 1");

    public Task SendAsync(ProtocolMessage message, CancellationToken cancellationToken = default) =>
        throw NearbyException.Unsupported("Relay transfer is not part of protocol version 1");

    public Task<ProtocolMessage> ReceiveAsync(CancellationToken cancellationToken = default) =>
        throw NearbyException.Unsupported("Relay transfer is not part of protocol version 1");

    public void Close()
    {
    }
}

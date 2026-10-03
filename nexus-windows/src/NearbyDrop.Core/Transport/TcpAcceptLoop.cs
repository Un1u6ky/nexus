using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography.X509Certificates;
using NearbyDrop.Logging;
using NearbyDrop.Protocol;

namespace NearbyDrop.Transport;

public sealed class TcpAcceptLoop : IAsyncDisposable
{
    private readonly X509Certificate2 certificate;
    private readonly Func<TlsSession, Task> onSession;
    private TcpListener? listener;
    private CancellationTokenSource? cancellation;

    public TcpAcceptLoop(X509Certificate2 certificate, Func<TlsSession, Task> onSession)
    {
        this.certificate = certificate;
        this.onSession = onSession;
    }

    public int Port { get; private set; }

    public Task StartAsync(IPAddress address, int port, CancellationToken cancellationToken)
    {
        listener = new TcpListener(address, port);
        listener.Start();
        Port = ((IPEndPoint)listener.LocalEndpoint).Port;
        cancellation = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        _ = Task.Run(() => AcceptLoop(cancellation.Token), CancellationToken.None);
        NdLog.Write(LogCategory.Transport, $"Listening on port {Port}");
        return Task.CompletedTask;
    }

    public async ValueTask DisposeAsync()
    {
        if (cancellation is not null)
        {
            await cancellation.CancelAsync();
        }

        listener?.Stop();
        cancellation?.Dispose();
    }

    private async Task AcceptLoop(CancellationToken cancellationToken)
    {
        while (!cancellationToken.IsCancellationRequested && listener is not null)
        {
            TcpClient client;
            try
            {
                client = await listener.AcceptTcpClientAsync(cancellationToken);
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch (ObjectDisposedException)
            {
                break;
            }
            catch (SocketException exception)
            {
                NdLog.Write(LogCategory.Error, $"Listener failed: {exception.Message}");
                break;
            }

            client.NoDelay = true;
            _ = Task.Run(() => HandleAsync(client, cancellationToken), CancellationToken.None);
        }
    }

    private async Task HandleAsync(TcpClient client, CancellationToken cancellationToken)
    {
        try
        {
            var session = await TlsSession.AcceptAsync(client, certificate, cancellationToken);
            await onSession(session);
            await session.DisposeAsync();
        }
        catch (Exception exception) when (exception is NearbyException or IOException or System.Security.Authentication.AuthenticationException or OperationCanceledException)
        {
            NdLog.Write(LogCategory.Error, $"Incoming session ended: {exception.Message}");
            client.Dispose();
        }
    }
}

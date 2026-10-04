using System.Net;
using System.Net.Sockets;

namespace Nexus.RemoteDesktop;

public sealed class DesktopSocket : IDisposable
{
    readonly Socket socket = new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);

    public DesktopSocket()
    {
        socket.SendBufferSize = 1 << 20;
        socket.ReceiveBufferSize = 1 << 20;
    }

    public ushort Bind()
    {
        socket.Bind(new IPEndPoint(IPAddress.Any, 0));
        return (ushort)((IPEndPoint)socket.LocalEndPoint!).Port;
    }

    public void Send(DesktopPacket packet, IPEndPoint remote) => socket.SendTo(packet.Encode(), remote);

    public bool TryReceive(byte[] buffer, out DesktopPacket? packet, out IPEndPoint? remote)
    {
        packet = null;
        remote = null;
        if (socket.Available == 0 && !socket.Poll(10_000, SelectMode.SelectRead))
        {
            return false;
        }

        if (socket.Available == 0)
        {
            return false;
        }

        EndPoint endpoint = new IPEndPoint(IPAddress.Any, 0);
        int count;
        try
        {
            count = socket.ReceiveFrom(buffer, ref endpoint);
        }
        catch (SocketException)
        {
            return false;
        }

        if (count <= 0 || endpoint is not IPEndPoint address)
        {
            return false;
        }

        packet = DesktopPacket.Decode(buffer.AsSpan(0, count));
        remote = address;
        return packet is not null;
    }

    public void Dispose() => socket.Dispose();
}

public sealed class DesktopException : Exception
{
    public DesktopException(string message) : base(message)
    {
    }
}

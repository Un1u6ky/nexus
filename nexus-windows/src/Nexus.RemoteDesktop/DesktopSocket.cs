using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;

namespace Nexus.RemoteDesktop;

public sealed class DesktopSocket : IDisposable
{
    const int FdRead = 1;
    const int FdClose = 0x20;
    const uint WakeInput = 0x04FF;
    readonly Socket socket = new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
    IntPtr readEvent;

    public DesktopSocket()
    {
        socket.SendBufferSize = 8 << 20;
        socket.ReceiveBufferSize = 8 << 20;
        socket.SendTimeout = 5;
        socket.ExclusiveAddressUse = false;
        socket.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
    }

    public ushort Bind(ushort port = 0)
    {
        socket.Bind(new IPEndPoint(IPAddress.Any, port));
        return (ushort)((IPEndPoint)socket.LocalEndPoint!).Port;
    }

    public void Send(DesktopPacket packet, IPEndPoint remote)
    {
        var bytes = packet.Encode();
        for (var attempt = 0; attempt < 8; attempt++)
        {
            try
            {
                socket.SendTo(bytes, remote);
                return;
            }
            catch (SocketException error) when (error.SocketErrorCode is SocketError.NoBufferSpaceAvailable or SocketError.WouldBlock or SocketError.TimedOut)
            {
                if (attempt == 7)
                {
                    return;
                }

                Thread.Sleep(1);
            }
        }
    }

    public bool TryReceive(byte[] buffer, out DesktopPacket? packet, out IPEndPoint? remote)
    {
        packet = null;
        remote = null;
        var idle = true;
        while (true)
        {
            if (socket.Available == 0)
            {
                if (!idle || !socket.Poll(10_000, SelectMode.SelectRead) || socket.Available == 0)
                {
                    return false;
                }
            }

            idle = false;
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
            if (packet is not null)
            {
                remote = address;
                return true;
            }
        }
    }

    public bool Incoming => socket.Available > 0;

    public void ArmWait()
    {
        if (readEvent != IntPtr.Zero)
        {
            return;
        }

        readEvent = WSACreateEvent();
        if (readEvent == IntPtr.Zero || WSAEventSelect(socket.Handle, readEvent, FdRead | FdClose) != 0)
        {
            if (readEvent != IntPtr.Zero)
            {
                WSACloseEvent(readEvent);
                readEvent = IntPtr.Zero;
            }
        }
    }

    public bool TryTake(byte[] buffer, out DesktopPacket? packet, out IPEndPoint? remote)
    {
        packet = null;
        remote = null;
        while (true)
        {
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
            catch (SocketException error) when (error.SocketErrorCode is SocketError.WouldBlock or SocketError.IOPending)
            {
                return false;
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
            if (packet is not null)
            {
                remote = address;
                return true;
            }
        }
    }

    public void Wait(int milliseconds)
    {
        if (socket.Available > 0)
        {
            return;
        }

        if (readEvent == IntPtr.Zero)
        {
            socket.Poll(milliseconds * 1000, SelectMode.SelectRead);
            return;
        }

        WSAResetEvent(readEvent);
        if (socket.Available > 0)
        {
            return;
        }

        MsgWaitForMultipleObjects(1, new[] { readEvent }, 0, (uint)milliseconds, WakeInput);
    }

    public void Rest()
    {
        if (readEvent != IntPtr.Zero && socket.Available == 0)
        {
            WSAResetEvent(readEvent);
        }
    }

    public void Dispose()
    {
        if (readEvent != IntPtr.Zero)
        {
            WSAEventSelect(socket.Handle, IntPtr.Zero, 0);
            WSACloseEvent(readEvent);
            readEvent = IntPtr.Zero;
        }

        socket.Dispose();
    }

    [DllImport("ws2_32.dll")]
    static extern IntPtr WSACreateEvent();

    [DllImport("ws2_32.dll")]
    static extern int WSAEventSelect(IntPtr socket, IntPtr readEvent, int networkEvents);

    [DllImport("ws2_32.dll")]
    static extern bool WSAResetEvent(IntPtr readEvent);

    [DllImport("ws2_32.dll")]
    static extern bool WSACloseEvent(IntPtr readEvent);

    [DllImport("user32.dll")]
    static extern uint MsgWaitForMultipleObjects(uint count, IntPtr[] handles, int waitAll, uint milliseconds, uint wakeMask);
}

public sealed class DesktopException : Exception
{
    public DesktopException(string message) : base(message)
    {
    }
}

using System.IO.Pipes;
using System.Text;

namespace Nexus.VirtualDisplay;

/// The control pipe of Virtual Display Driver. Commands are UTF-16 text such as "SETDISPLAYCOUNT 1".
/// The pipe takes one client at a time and closes after it answers, so a broken pipe after the write is success.
public static class VddPipe
{
    public const string Name = "MTTVirtualDisplayPipe";

    public static byte[] Encode(string command) => Encoding.Unicode.GetBytes(command);

    public static string SetDisplayCount(int count) => "SETDISPLAYCOUNT " + Math.Clamp(count, 0, 16).ToString(System.Globalization.CultureInfo.InvariantCulture);

    /// Sends `command` and returns the reply, or null when the driver did not answer.
    public static string? Send(string command, int attempts = 6)
    {
        var bytes = Encode(command);
        for (var attempt = 0; attempt < attempts; attempt++)
        {
            try
            {
                using var pipe = new NamedPipeClientStream(".", Name, PipeDirection.InOut);
                pipe.Connect(1000);
                pipe.Write(bytes, 0, bytes.Length);
                pipe.Flush();
                return ReadReply(pipe);
            }
            catch (TimeoutException)
            {
            }
            catch (IOException)
            {
                // ERROR_PIPE_BUSY while the driver makes the pipe again.
            }

            Thread.Sleep(250);
        }

        return null;
    }

    static string ReadReply(NamedPipeClientStream pipe)
    {
        var buffer = new byte[4096];
        var reply = new MemoryStream();
        try
        {
            int read;
            while ((read = pipe.Read(buffer, 0, buffer.Length)) > 0)
            {
                reply.Write(buffer, 0, read);
            }
        }
        catch (IOException)
        {
            // ERROR_BROKEN_PIPE or ERROR_PIPE_NOT_CONNECTED: the driver closed after answering.
        }

        return Encoding.Unicode.GetString(reply.ToArray()).TrimEnd('\0', '\r', '\n', ' ');
    }
}

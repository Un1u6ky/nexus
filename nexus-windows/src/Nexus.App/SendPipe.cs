using System.Text;

namespace Nexus.App;

static class SendPipe
{
    const string Name = "Nexus.App.Send";

    public static void Listen(Action<IReadOnlyList<string>> deliver)
    {
        _ = Task.Run(async () =>
        {
            while (true)
            {
                try
                {
                    await using var pipe = new System.IO.Pipes.NamedPipeServerStream(Name, System.IO.Pipes.PipeDirection.In, 1, System.IO.Pipes.PipeTransmissionMode.Byte, System.IO.Pipes.PipeOptions.Asynchronous);
                    await pipe.WaitForConnectionAsync();
                    using var reader = new StreamReader(pipe, Encoding.UTF8);
                    var text = await reader.ReadToEndAsync();
                    var paths = text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
                    if (paths.Length > 0)
                    {
                        deliver(paths);
                    }
                }
                catch (Exception)
                {
                    await Task.Delay(200);
                }
            }
        });
    }

    public static void Deliver(IReadOnlyList<string> paths)
    {
        for (var attempt = 0; attempt < 30; attempt++)
        {
            try
            {
                using var pipe = new System.IO.Pipes.NamedPipeClientStream(".", Name, System.IO.Pipes.PipeDirection.Out);
                pipe.Connect(200);
                using var writer = new StreamWriter(pipe, Encoding.UTF8) { AutoFlush = true };
                foreach (var path in paths)
                {
                    writer.WriteLine(path);
                }

                return;
            }
            catch (TimeoutException)
            {
            }
            catch (IOException)
            {
            }

            Thread.Sleep(100);
        }
    }
}

using Nexus;

namespace Nexus.Cli;

public static class Program
{
    public static int Main(string[] args)
    {
        if (args.Length == 0 || args.Contains("-h") || args.Contains("--help"))
        {
            Console.WriteLine("""
                nexus identity
                nexus listen [--port N] [--dir PATH] [--relay HOST:PORT]
                nexus send --host HOST --port PORT FILE
                nexus send --device UUID --relay HOST:PORT FILE

                Pairing and incoming files are accepted automatically.
                Off-LAN transfers need the same relay on both sides. Start it with the Rust command: nexus relay --port 7878
                """);
            return args.Length == 0 ? 2 : 0;
        }

        try
        {
            return args[0] switch
            {
                "identity" => Identity(args),
                "listen" => Listen(args),
                "send" => Send(args),
                _ => Fail($"Unknown command {args[0]}"),
            };
        }
        catch (NexusException exception)
        {
            return Fail(exception.UserMessage);
        }
    }

    static int Identity(string[] args)
    {
        using var client = Open(args, false, false);
        var id = client.Identity();
        Console.WriteLine($"{id.Id}\t{id.Name}\t{id.Fingerprint}");
        return 0;
    }

    static int Listen(string[] args)
    {
        using var client = Open(args, true, true);
        if (ushort.TryParse(Option(args, "--port"), out var requested) && requested != 0)
        {
            client.SetListenPort(requested);
        }

        var port = client.Start();
        var id = client.Identity();
        Console.WriteLine($"deviceId: {id.Id}");
        Console.WriteLine($"port: {port}");
        client.Event += ev =>
        {
            switch (ev)
            {
                case NexusEvent.TransferRequested transfer:
                    Console.WriteLine($"receiving {transfer.FileName}");
                    break;
                case NexusEvent.Completed:
                    Console.WriteLine("completed");
                    break;
                case NexusEvent.Failed failed:
                    Console.WriteLine(failed.Message);
                    break;
            }
        };
        Thread.Sleep(Timeout.Infinite);
        return 0;
    }

    static int Send(string[] args)
    {
        var file = args.LastOrDefault(File.Exists);
        if (string.IsNullOrEmpty(file))
        {
            return Fail("The file could not be sent.");
        }

        using var client = Open(args, true, true);
        client.Start();
        Guid peer;
        if (Guid.TryParse(Option(args, "--device"), out var device))
        {
            peer = client.ConnectDevice(device);
        }
        else
        {
            var host = Option(args, "--host");
            if (host is null || !ushort.TryParse(Option(args, "--port"), out var port))
            {
                return Fail("expected host and port");
            }

            peer = client.Connect(host, port);
        }

        Console.WriteLine($"sha256 {client.SendFile(file, peer)}");
        return 0;
    }

    static NexusClient Open(string[] args, bool autoPair, bool autoFiles)
    {
        var home = Option(args, "--home") ?? Path.Combine(Path.GetTempPath(), "nexus-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(home);
        var save = Option(args, "--dir") ?? Path.Combine(home, "in");
        Directory.CreateDirectory(save);
        var client = new NexusClient(home, Environment.MachineName, save, autoPair, autoFiles, false);
        var relay = Option(args, "--relay") ?? Environment.GetEnvironmentVariable("NEXUS_RELAY");
        if (!string.IsNullOrWhiteSpace(relay))
        {
            client.SetRelay(relay);
        }

        return client;
    }

    static string? Option(string[] args, string name)
    {
        var index = Array.IndexOf(args, name);
        return index >= 0 && index + 1 < args.Length ? args[index + 1] : null;
    }

    static int Fail(string message)
    {
        Console.Error.WriteLine(message);
        return 2;
    }
}

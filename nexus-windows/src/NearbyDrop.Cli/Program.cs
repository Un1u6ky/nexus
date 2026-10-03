using NearbyDrop.FileTransfer;
using NearbyDrop.Logging;
using NearbyDrop.Protocol;
using NearbyDrop.Session;

namespace NearbyDrop.Cli;

public static class Program
{
    public static async Task<int> Main(string[] args)
    {
        if (args.Length == 0 || args.Contains("-h") || args.Contains("--help"))
        {
            PrintUsage();
            return args.Length == 0 ? 2 : 0;
        }

        AppLog.Shared.IsVerbose = args.Contains("--verbose");
        AppLog.Shared.OnAppend = Console.WriteLine;
        var home = Option(args, "--home");
        var keyTag = Option(args, "--key-tag");
        var rest = Strip(args);
        if (rest.Count == 0)
        {
            PrintUsage();
            return 2;
        }

        Console.WriteLine("Nearby Drop debug mode. Pairing and incoming files are accepted automatically.");
        await using var node = NearbyNode.Create(home, keyTag);
        node.PairingHandler = prompt =>
        {
            Console.WriteLine($"[PAIRING] Auto-accepted {prompt.DeviceName} {prompt.FingerprintHex}");
            return Task.FromResult(true);
        };
        node.IncomingHandler = offer =>
        {
            var names = string.Join(", ", offer.Files.Select(file => $"{file.Filename} ({ByteFormat.Format(file.Size)})"));
            Console.WriteLine($"[TRANSFER] Auto-accepted {names}");
            return Task.FromResult(new IncomingDecision { Accepted = true, Directory = null });
        };
        node.ProgressHandler = snapshot =>
        {
            if (snapshot.Phase is TransferPhase.Completed or TransferPhase.Failed or TransferPhase.Cancelled)
            {
                Console.WriteLine($"[TRANSFER] {snapshot.StatusText} {snapshot.FileName}");
            }
        };

        try
        {
            switch (rest[0])
            {
                case "identity":
                    Console.WriteLine($"deviceId: {WireUuid.Format(node.Identity.DeviceId)}");
                    Console.WriteLine($"name: {node.Identity.DeviceName}");
                    Console.WriteLine($"fingerprint: {Hex.Encode(node.Identity.PublicKeyFingerprint)}");
                    return 0;
                case "listen":
                    var port = Option(rest, "--port");
                    var directory = Option(rest, "--dir");
                    if (directory is not null)
                    {
                        node.IncomingHandler = offer =>
                        {
                            Console.WriteLine($"[TRANSFER] Auto-accepted {string.Join(", ", offer.Files.Select(file => file.Filename))}");
                            return Task.FromResult(new IncomingDecision { Accepted = true, Directory = directory });
                        };
                    }

                    await node.StartAsync(port is null ? null : int.Parse(port), discover: true);
                    Console.WriteLine($"deviceId: {WireUuid.Format(node.Identity.DeviceId)}");
                    Console.WriteLine($"port: {node.ListeningPort}");
                    Console.WriteLine(node.NetworkStatus);
                    await Task.Delay(Timeout.Infinite);
                    return 0;
                case "send":
                    var host = Option(rest, "--host") ?? throw new InvalidOperationException("Missing --host");
                    var sendPort = int.Parse(Option(rest, "--port") ?? throw new InvalidOperationException("Missing --port"));
                    var files = rest.Skip(1).Where(argument => !argument.StartsWith("--", StringComparison.Ordinal) && argument != host && argument != sendPort.ToString()).ToArray();
                    if (files.Length == 0)
                    {
                        throw new InvalidOperationException("No files to send");
                    }

                    await node.StartAsync(discover: false);
                    await node.SendAsync(files, host, sendPort);
                    return 0;
                default:
                    PrintUsage();
                    return 2;
            }
        }
        catch (Exception exception)
        {
            Console.Error.WriteLine(exception.Message);
            return 1;
        }
    }

    private static void PrintUsage()
    {
        Console.WriteLine("""
            nearbydrop identity
            nearbydrop listen --port 8765 --dir <folder>
            nearbydrop send --host <ip> --port 8765 <file>
            """);
    }

    private static string? Option(IReadOnlyList<string> args, string name)
    {
        for (var index = 0; index < args.Count - 1; index++)
        {
            if (args[index] == name)
            {
                return args[index + 1];
            }
        }

        return null;
    }

    private static List<string> Strip(string[] args)
    {
        var rest = new List<string>();
        for (var index = 0; index < args.Length; index++)
        {
            if (args[index] is "--home" or "--key-tag" or "--verbose")
            {
                if (args[index] != "--verbose")
                {
                    index++;
                }

                continue;
            }

            rest.Add(args[index]);
        }

        return rest;
    }
}

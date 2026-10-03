using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using NearbyDrop.DeviceDiscovery;
using NearbyDrop.FileTransfer;
using NearbyDrop.Logging;
using NearbyDrop.Pairing;
using NearbyDrop.Protocol;
using NearbyDrop.Session;
using System.Collections.ObjectModel;

namespace NearbyDrop.App;

public sealed class SessionModel
{
    private readonly Microsoft.UI.Dispatching.DispatcherQueue dispatcher;
    private NearbyNode? node;
    private NearbyDevice? selected;

    public SessionModel(Microsoft.UI.Dispatching.DispatcherQueue dispatcher)
    {
        this.dispatcher = dispatcher;
    }

    public ObservableCollection<NearbyDevice> Devices { get; } = new();
    public ObservableCollection<TrustedDeviceRecord> Trusted { get; } = new();
    public ObservableCollection<string> Lines { get; } = new();
    public string StartupError { get; private set; } = "";
    public string StatusMessage { get; private set; } = "";
    public string NetworkStatus { get; private set; } = "";
    public string DeviceName { get; private set; } = "";
    public TransferSnapshot? ActiveTransfer { get; private set; }
    public event Action? Changed;

    public NearbyDevice? Selected => selected;

    public async Task StartAsync()
    {
        AppLog.Shared.OnAppend = line => dispatcher.TryEnqueue(() =>
        {
            Lines.Add(line);
            while (Lines.Count > 200)
            {
                Lines.RemoveAt(0);
            }

            Changed?.Invoke();
        });
        try
        {
            node = NearbyNode.Create();
            DeviceName = node.Identity.DeviceName;
            node.DevicesHandler = devices => dispatcher.TryEnqueue(() => ReplaceDevices(devices));
            node.ProgressHandler = snapshot => dispatcher.TryEnqueue(() =>
            {
                ActiveTransfer = snapshot;
                Changed?.Invoke();
            });
            node.PairingHandler = AskPairingAsync;
            node.IncomingHandler = AskIncomingAsync;
            await Task.Run(() => node.StartAsync());
            NetworkStatus = node.NetworkStatus;
            RefreshTrusted();
        }
        catch (Exception exception)
        {
            StartupError = exception.Message;
        }

        Changed?.Invoke();
    }

    public void Select(NearbyDevice? device)
    {
        selected = device;
        Changed?.Invoke();
    }

    public void Rename(string name)
    {
        if (node is null || string.IsNullOrWhiteSpace(name))
        {
            return;
        }

        node.Rename(name.Trim());
        DeviceName = node.Identity.DeviceName;
        Changed?.Invoke();
    }

    public Task SendAsync(IReadOnlyList<string> files)
    {
        if (node is null || selected is null)
        {
            return Task.CompletedTask;
        }

        var device = selected;
        return Task.Run(async () =>
        {
            try
            {
                await node.SendAsync(files, device);
            }
            catch (Exception exception)
            {
                dispatcher.TryEnqueue(() =>
                {
                    StatusMessage = exception.Message;
                    Changed?.Invoke();
                });
            }
        });
    }

    public void CancelTransfer()
    {
        if (node is not null && ActiveTransfer is not null)
        {
            node.Cancel(ActiveTransfer.Id);
        }
    }

    public void RemoveTrusted(Guid deviceId)
    {
        node?.RemoveTrusted(deviceId);
        RefreshTrusted();
    }

    public void Block(Guid deviceId)
    {
        node?.Block(deviceId);
        RefreshTrusted();
        Changed?.Invoke();
    }

    public string? SaveDirectory { get; set; }

    private void ReplaceDevices(IReadOnlyList<NearbyDevice> devices)
    {
        var selectedId = selected?.DeviceId;
        Devices.Clear();
        foreach (var device in devices)
        {
            Devices.Add(device);
        }

        selected = devices.FirstOrDefault(device => device.DeviceId == selectedId);
        RefreshTrusted();
        Changed?.Invoke();
    }

    private void RefreshTrusted()
    {
        if (node is null)
        {
            return;
        }

        Trusted.Clear();
        foreach (var record in node.TrustedDevices())
        {
            Trusted.Add(record);
        }
    }

    private Task<bool> AskPairingAsync(PairingPrompt prompt)
    {
        var completion = new TaskCompletionSource<bool>();
        dispatcher.TryEnqueue(async () =>
        {
            if (PromptAsync is null)
            {
                completion.TrySetResult(false);
                return;
            }

            completion.TrySetResult(await PromptAsync(prompt));
        });
        return completion.Task;
    }

    private Task<IncomingDecision> AskIncomingAsync(IncomingOffer offer)
    {
        var completion = new TaskCompletionSource<IncomingDecision>();
        dispatcher.TryEnqueue(async () =>
        {
            if (IncomingAsync is null)
            {
                completion.TrySetResult(new IncomingDecision { Accepted = false });
                return;
            }

            completion.TrySetResult(await IncomingAsync(offer));
        });
        return completion.Task;
    }

    public Func<PairingPrompt, Task<bool>>? PromptAsync { get; set; }
    public Func<IncomingOffer, Task<IncomingDecision>>? IncomingAsync { get; set; }
}

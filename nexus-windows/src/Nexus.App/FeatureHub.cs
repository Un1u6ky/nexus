using System.Diagnostics;
using Microsoft.UI.Dispatching;
using Nexus.ActivityHandoff;
using Nexus.Calendar;
using Nexus.Calls;
using Nexus.Contacts;
using Nexus.DeviceControl;
using Nexus.DeviceDiscovery;
using Nexus.Localization;
using Nexus.MediaControl;
using Nexus.MediaStreaming;
using Nexus.Messages;
using Nexus.Pairing;
using Nexus.PhoneHeadset;
using Nexus.PhoneNotifications;
using Nexus.PhotoLibrary;
using Nexus.Presence;
using Nexus.QuietMode;
using Nexus.Protocol;
using Nexus.RemoteDesktop;
using Nexus.RemoteInput;
using Windows.ApplicationModel.DataTransfer;

namespace Nexus.App;

/// Routes feature messages between the Rust core and the feature folders, as FeatureHub does on the Mac.
/// The pages hold their own models; this class only knows which device speaks which feature and how to
/// reach it. Everything here runs on the window's thread.
public sealed class FeatureHub : IDisposable
{
    readonly SessionModel session;
    readonly DispatcherQueue dispatcher;
    readonly PresenceMonitor presenceMonitor = new();
    readonly PhoneTrackpad trackpad = new();
    readonly Dictionary<Guid, (int Count, DateTimeOffset Until)> expected = new();
    readonly Dictionary<Guid, CallsModel> callModels = new();
    readonly Dictionary<Guid, MessagesModel> messageModels = new();
    readonly AwayWatch away = new();
    readonly string dataDirectory;
    DispatcherQueueTimer? awayTimer;
    DispatcherQueueTimer? trackpadTimer;
    DispatcherQueueTimer? quietTimer;

    public FeatureHub(SessionModel session, DispatcherQueue dispatcher)
    {
        this.session = session;
        this.dispatcher = dispatcher;
        dataDirectory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus");
        Directory.CreateDirectory(dataDirectory);
        Handoff = new HandoffModel(dataDirectory);
        Remote = new RemoteControlModel(dataDirectory);
        Streaming = new MediaStreamingModel(dataDirectory);
        Away = AwaySettings.Load(dataDirectory);
        Permissions = DevicePermissions.Load(PermissionsFile);
        Quiet = new QuietModeModel(dataDirectory);
        PhoneHeadset = new PhoneHeadsetModel(dispatch: action => dispatcher.TryEnqueue(() => action()));
        Quiet.Send = (json, id) => session.SendFeature(id, json);
        Quiet.SendBluetooth = session.SendQuietBluetooth;
        session.OnQuietBluetooth = Quiet.ReceiveState;
        Quiet.StopBluetooth = session.StopQuietBluetooth;
        Quiet.Peers = () => Peers(FeatureName.QuietMode).Select(peer => peer.Id);
        Quiet.Changed += () => Changed?.Invoke();

        Action<TimeSpan, Action> after = Later;
        Action<string, Guid> send = (json, id) => session.SendFeature(id, json);
        Photos.Send = send;
        Photos.After = after;
        Photos.ExpectFiles = (id, count) =>
        {
            lock (expected)
            {
                expected[id] = (count, DateTimeOffset.Now.AddMinutes(2));
            }
        };
        Contacts.Send = send;
        Contacts.After = after;
        Contacts.SetCache(dataDirectory);
        Calendar.Send = send;
        Calendar.After = after;
        Handoff.OpenLink = url => Launch(url.OriginalString);
        Handoff.CopyText = text =>
        {
            var package = new DataPackage();
            package.SetText(text);
            Clipboard.SetContent(package);
        };
        Streaming.Open = id => session.OpenStream(id);
        Streaming.SendSamples = (time, data, length) => session.SendStream(time, data, length);
        Streaming.Close = session.StopStream;
        Streaming.Post = action => dispatcher.TryEnqueue(() => action());

        session.FeatureArrived += (id, feature, json) => dispatcher.TryEnqueue(() => Receive(id, feature, json));
        session.PairingRemoved += ForgetPermissions;
        session.DeviceAppeared += Greet;
        session.DeviceDeparted += trackpad.Release;
        session.TrustedChanged += trusted =>
        {
            var peers = trusted.ToHashSet();
            trackpad.ReleaseWhere(peer => !peers.Contains(peer));
            foreach (var peer in trusted)
            {
                GreetCalls(peer);
            }
        };
        Remote.Changed += () =>
        {
            if (!Remote.Allowed)
            {
                trackpad.ReleaseWhere(_ => true);
            }
        };
        session.TakesTransfer = TakesTransfer;
        session.Media += media =>
        {
            // Phone sound goes straight to the player; only the start and the end touch the page.
            if (media is NexusMedia.StreamAudio audio)
            {
                Streaming.PhoneSamples(audio.Bytes);
            }
            else if (media is NexusMedia.StreamOpened or NexusMedia.StreamStopped)
            {
                dispatcher.TryEnqueue(() => Stream(media));
            }
        };
        session.Signal += (id, rssi) => dispatcher.TryEnqueue(() => Heard(id, rssi));
        presenceMonitor.Changed += state => dispatcher.TryEnqueue(() =>
        {
            if (state.State == PresenceKind.Locked)
            {
                trackpad.ReleaseWhere(_ => true);
            }
            Changed?.Invoke();
            Broadcast(state);
        });
    }

    public QuietModeModel Quiet { get; }
    public HandoffModel Handoff { get; }
    public PhoneHeadsetModel PhoneHeadset { get; }
    public RemoteNotificationList Notifications { get; } = new();
    public RemoteControlModel Remote { get; }
    public PhotoBrowserModel Photos { get; } = new();
    public ContactsBrowserModel Contacts { get; } = new();
    public CalendarBrowserModel Calendar { get; } = new();
    public MediaStreamingModel Streaming { get; }
    public PresenceBook Presence { get; } = new();
    public AwaySettings Away { get; }
    public Guid? CallPhone { get; set; }
    public Action<Guid, bool, bool>? WebMediaOpen { get; set; }
    public Action<Guid>? WebMediaStop { get; set; }

    /// What each confirmed device may do with this PC, from its page under Devices. This PC checks it here.
    public DevicePermissions Permissions { get; }

    string PermissionsFile => Path.Combine(dataDirectory, "device-permissions.json");

    string PhoneFile(Guid id, string feature) => Path.Combine(dataDirectory, "Phone", $"{id:D}-{feature}.json");

    /// The calls model of one paired phone. Requests, timers, and replies never cross phones.
    public CallsModel CallsFor(Guid id)
    {
        if (callModels.TryGetValue(id, out var existing))
        {
            return existing;
        }

        var model = new CallsModel(PhoneFile(id, FeatureName.Calls));
        model.Send = json =>
        {
            if (Permissions.Allows(DevicePermissions.Kind.Calls, id))
            {
                session.SendFeature(id, json);
            }
        };
        model.After = Later;
        model.Changed += () => Changed?.Invoke();
        model.LiveChanged += () => LiveCall?.Invoke(id, NameOf(id), model.Current);
        callModels[id] = model;
        return model;
    }

    /// The messages model of one paired phone. Requests, timers, and replies never cross phones.
    public MessagesModel MessagesFor(Guid id)
    {
        if (messageModels.TryGetValue(id, out var existing))
        {
            return existing;
        }

        var model = new MessagesModel(PhoneFile(id, FeatureName.Messages));
        model.Send = json =>
        {
            if (Permissions.Allows(DevicePermissions.Kind.Messages, id))
            {
                session.SendFeature(id, json);
            }
        };
        model.After = Later;
        model.Changed += () => Changed?.Invoke();
        model.IncomingSms += (thread, sms) => IncomingSms?.Invoke(id, NameOf(id), thread, sms);
        messageModels[id] = model;
        return model;
    }

    public bool HasFeature(Guid id, string feature) => session.Devices.Any(device => device.DeviceId == id
        && device.Trust == TrustState.Trusted && device.Capabilities.Any(capability => capability.RawValue == feature));

    public bool IsPhonePeer(Guid id) => session.Devices.Any(device => device.DeviceId == id
        && device.Trust == TrustState.Trusted && (device.Platform is DevicePlatform.Ios or DevicePlatform.Android));

    public PhoneCall? CurrentCall(Guid id) => callModels.TryGetValue(id, out var model) ? model.Current : null;

    /// Any live call from a phone this PC still allows Calls from. Used when the iPhone is only reachable
    /// through ANCS notifications and is not in the Phone menu.
    public (Guid Peer, string Name, PhoneCall Call)? ActiveCall()
    {
        foreach (var (peer, model) in callModels)
        {
            if (model.Current is { } call && Permissions.Allows(DevicePermissions.Kind.Calls, peer))
            {
                return (peer, NameOf(peer), call);
            }
        }

        return null;
    }

    public bool CallCommand(Guid id, PhoneCall call, string action, string? value = null)
    {
        if (!Permissions.Allows(DevicePermissions.Kind.Calls, id) || !HasFeature(id, FeatureName.CallsRemote))
        {
            return false;
        }

        var model = CallsFor(id);
        if (model.Current?.CallId != call.CallId || !model.Current.Can(action))
        {
            return false;
        }

        model.Command(model.Current, action, value);
        return true;
    }

    /// Runs after a device's permissions change, so the window can drop or take that device.
    public event Action? PermissionsChanged;

    /// A live call started, changed, or ended on a paired phone. The call is null when it ended.
    public event Action<Guid, string, PhoneCall?>? LiveCall;

    /// A new SMS arrived from a paired phone.
    public event Action<Guid, string, SmsThread, Sms>? IncomingSms;

    public void SetPermission(DevicePermissions.Kind kind, Guid id, bool allowed)
    {
        if (kind == DevicePermissions.Kind.Remote && !allowed)
        {
            trackpad.Release(id);
        }

        if (kind == DevicePermissions.Kind.Calls && !allowed && callModels.TryGetValue(id, out var calls))
        {
            calls.Disconnect();
        }

        if (kind == DevicePermissions.Kind.Messages && !allowed && messageModels.TryGetValue(id, out var messages))
        {
            messages.Disconnect();
        }

        Permissions.Set(kind, id, allowed);
        Permissions.Save(PermissionsFile);
        if (allowed && kind == DevicePermissions.Kind.Calls)
        {
            GreetCalls(id);
        }
        PermissionsChanged?.Invoke();
        Changed?.Invoke();
    }

    /// A removed device starts again with everything on when it is added back.
    public void ForgetPermissions(Guid id)
    {
        trackpad.Release(id);
        ForgetPhoneCopies(id);
        Permissions.Forget(id);
        Permissions.Save(PermissionsFile);
        PermissionsChanged?.Invoke();
    }

    void ForgetPhoneCopies(Guid id)
    {
        if (callModels.Remove(id, out var calls))
        {
            calls.Disconnect();
            LiveCall?.Invoke(id, NameOf(id), null);
        }

        if (messageModels.Remove(id, out var messages))
        {
            messages.Disconnect();
        }

        PhoneRequests.Delete(PhoneFile(id, FeatureName.Calls));
        PhoneRequests.Delete(PhoneFile(id, FeatureName.Messages));
    }

    /// A notification arrived (to show as a toast) or went away.
    public event Action<ReceivedNotification>? NotificationPosted;
    public event Action<ReceivedNotification>? NotificationRemoved;
    /// A line about a reply to a phone's notification, in English: sent, or why the phone could not pass it on.
    public event Action<string>? NotificationNoted;
    /// Anything a page shows changed.
    public event Action? Changed;

    public string LocalPresence => presenceMonitor.State;

    public void Start()
    {
        PhoneHeadset.Start();
        presenceMonitor.Start();
        Quiet.Tick();
        quietTimer = dispatcher.CreateTimer();
        quietTimer.Interval = TimeSpan.FromSeconds(2);
        quietTimer.Tick += (_, _) => Quiet.Tick();
        quietTimer.Start();
        session.WatchSignal = Away.Enabled;
        awayTimer = dispatcher.CreateTimer();
        awayTimer.Interval = TimeSpan.FromSeconds(1);
        awayTimer.Tick += (_, _) => CheckAway();
        awayTimer.Start();
        trackpadTimer = dispatcher.CreateTimer();
        trackpadTimer.Interval = TimeSpan.FromMilliseconds(100);
        trackpadTimer.Tick += (_, _) => trackpad.Tick();
        trackpadTimer.Start();
        foreach (var peer in Peers(FeatureName.Calls, true))
        {
            GreetCalls(peer.Id);
        }
    }

    public void Dispose()
    {
        session.PairingRemoved -= ForgetPermissions;
        quietTimer?.Stop();
        awayTimer?.Stop();
        trackpadTimer?.Stop();
        trackpad.Dispose();
        PhoneHeadset.Dispose();
        presenceMonitor.Dispose();
        Streaming.Dispose();
    }

    // Peers

    public IReadOnlyList<FeaturePeer> Peers(string feature, bool phonesOnly = false) => session.Devices
        .Where(device => device.Trust == TrustState.Trusted && device.Online && device.Capabilities.Contains(new Capability(feature)))
        .Where(device => !phonesOnly || device.Platform is DevicePlatform.Ios or DevicePlatform.Android)
        .Select(device => new FeaturePeer(device.DeviceId, device.DeviceName, device.Platform, device.Online))
        .ToList();

    /// Trusted phones, online or not, for the Lock when away picker.
    public IReadOnlyList<FeaturePeer> TrustedPhones() => session.Trusted
        .Where(record => record.State == TrustState.Trusted)
        .Select(record =>
        {
            var device = session.Devices.FirstOrDefault(item => item.DeviceId == record.DeviceId);
            return new FeaturePeer(record.DeviceId, record.DeviceName, device?.Platform ?? record.Platform, device?.Online ?? false);
        })
        .Where(peer => peer.IsPhone)
        .ToList();

    string NameOf(Guid id) => session.Devices.FirstOrDefault(device => device.DeviceId == id)?.DeviceName
        ?? session.Trusted.FirstOrDefault(record => record.DeviceId == id)?.DeviceName
        ?? "Device";

    public void Send<T>(T message, Guid id) => session.SendFeature(id, FeatureWire.Encode(message));

    /// Answers a phone's notification with text: the phone hands it to the app's own reply field.
    public void Reply(Guid peer, string id, string text)
    {
        if (peer == Guid.Empty || text.Trim().Length == 0)
        {
            return;
        }

        Send(NotificationReply.Make(id, text), peer);
        NotificationNoted?.Invoke("Reply sent.");
    }

    /// Adds what this PC tells one device beside its presence: where the shared pointer keeps that computer.
    public Action<Nexus.Protocol.PresenceState, Guid>? DecoratePresence { get; set; }

    /// A device said how it is doing; the window reads the shared pointer's place from it. On the window's thread.
    public event Action<Guid, Nexus.Protocol.PresenceState>? PresenceHeard;

    /// Tells a device that just appeared how this PC is doing.
    void Greet(Guid id)
    {
        if (Peers(FeatureName.QuietMode).Any(peer => peer.Id == id))
        {
            Quiet.Greet(id);
            Quiet.Request(id);
        }
        if (session.Devices.Any(device => device.DeviceId == id && device.Trust == TrustState.Trusted && device.Capabilities.Contains(new Capability(FeatureName.Presence))))
        {
            SendPresence(presenceMonitor.Current, id);
        }
        GreetCalls(id);
    }

    /// Asks a phone that shares calls for its current call, so a ringing call is not missed while the page is hidden.
    void GreetCalls(Guid id)
    {
        if (Permissions.Allows(DevicePermissions.Kind.Calls, id)
            && IsPhonePeer(id)
            && HasFeature(id, FeatureName.Calls)
            && HasFeature(id, FeatureName.CallsRemote)
            && session.Devices.Any(device => device.DeviceId == id && device.Online))
        {
            CallsFor(id).StateRequest();
        }
    }

    /// Sends this PC's presence again to the computers in <paramref name="ids"/> that speak it, such as after the pointer's place changed.
    public void RepeatPresence(IReadOnlyCollection<Guid> ids)
    {
        foreach (var peer in Peers(FeatureName.Presence).Where(peer => ids.Contains(peer.Id)))
        {
            SendPresence(presenceMonitor.Current, peer.Id);
        }
    }

    void Broadcast(Nexus.Protocol.PresenceState state)
    {
        foreach (var peer in Peers(FeatureName.Presence))
        {
            SendPresence(state, peer.Id);
        }
    }

    void SendPresence(Nexus.Protocol.PresenceState state, Guid id)
    {
        var copy = new Nexus.Protocol.PresenceState { State = state.State, Since = state.Since };
        DecoratePresence?.Invoke(copy, id);
        presenceSentAt[id] = DateTimeOffset.Now;
        Send(copy, id);
    }

    /// When this PC last told each device how it is doing.
    readonly System.Collections.Concurrent.ConcurrentDictionary<Guid, DateTimeOffset> presenceSentAt = new();

    /// A device that says how it is doing hears this PC's state back, unless it heard it a moment ago. The
    /// greeting goes out while the connection is still being set up and could be lost, and the state is sent
    /// again only when it changes: a Linux PC showed no state for this PC at all.
    void AnswerPresence(Guid id)
    {
        if (PresenceRule.Answers(presenceSentAt.TryGetValue(id, out var sent) ? sent : null, DateTimeOffset.Now))
        {
            Greet(id);
        }
    }

    /// Whether an incoming transfer is one this PC asked for. Each call counts one transfer. Any thread.
    bool TakesTransfer(Guid id)
    {
        lock (expected)
        {
            if (!expected.TryGetValue(id, out var entry) || entry.Until < DateTimeOffset.Now || entry.Count <= 0)
            {
                expected.Remove(id);
                return false;
            }

            if (entry.Count > 1)
            {
                expected[id] = (entry.Count - 1, entry.Until);
            }
            else
            {
                expected.Remove(id);
            }

            return true;
        }
    }

    // Outgoing

    public bool Dial(string number, string? name)
    {
        var phones = Peers(FeatureName.Calls, true)
            .Where(peer => Permissions.Allows(DevicePermissions.Kind.Calls, peer.Id)).ToList();
        var phone = phones.FirstOrDefault(peer => peer.Id == CallPhone) ?? phones.FirstOrDefault();
        if (phone is null || CallDial.Clean(number) is not string clean)
        {
            return false;
        }

        var dial = new CallDial { Number = clean, Name = name };
        CallsFor(phone.Id).Dialed(dial, phone.Name, HasFeature(phone.Id, FeatureName.CallsRemote));
        return true;
    }

    public bool Compose(string to, string body)
    {
        var phones = Peers(FeatureName.Messages, true)
            .Where(peer => Permissions.Allows(DevicePermissions.Kind.Messages, peer.Id)).ToList();
        var phone = phones.FirstOrDefault(peer => peer.Id == CallPhone) ?? phones.FirstOrDefault();
        var recipients = MessageDraft.Recipients(to);
        if (phone is null || (recipients.Count == 0 && body.Length == 0))
        {
            return false;
        }

        MessagesFor(phone.Id).Compose(MessageCompose.Make(recipients, body), HasFeature(phone.Id, FeatureName.MessagesSync));
        return true;
    }

    MessagesModel? MessageTarget()
    {
        var phones = Peers(FeatureName.Messages, true)
            .Where(peer => Permissions.Allows(DevicePermissions.Kind.Messages, peer.Id)).ToList();
        var phone = phones.FirstOrDefault(peer => peer.Id == CallPhone) ?? phones.FirstOrDefault();
        return phone is null ? null : MessagesFor(phone.Id);
    }

    /// A tel: or sms: link opened with Nexus. The answer is the page to show, or null when it was not one.
    public string? Open(string link)
    {
        if (link.StartsWith("tel:", StringComparison.OrdinalIgnoreCase))
        {
            if (CallDial.Clean(link) is string number)
            {
                Dial(number, null);
            }

            return "calls";
        }

        if (link.StartsWith("sms:", StringComparison.OrdinalIgnoreCase))
        {
            if (MessageDraft.Parse(link) is { } compose)
            {
                MessageTarget()?.Fill(compose);
            }

            return "calls";
        }

        return null;
    }

    public static void Launch(string link)
    {
        try
        {
            Process.Start(new ProcessStartInfo(link) { UseShellExecute = true })?.Dispose();
        }
        catch (Exception)
        {
        }
    }

    // Incoming

    void Receive(Guid id, string feature, string json)
    {
        if (feature == FeatureName.RemoteInput)
        {
            ReceiveTrackpad(id, json);
            return;
        }
        if (feature == FeatureName.Camera)
        {
            ReceiveWebMedia(id, json);
            return;
        }

        var sender = NameOf(id);
        var request = FeatureWire.Envelope(json);
        switch (feature)
        {
            case FeatureName.QuietMode:
                if (Peers(FeatureName.QuietMode).Any(peer => peer.Id == id)) Quiet.Receive(id, json);
                break;
            case FeatureName.Handoff:
                Handoff.Receive(json, sender, Permissions.Allows(DevicePermissions.Kind.Links, id));
                break;
            case FeatureName.Notifications:
                if (!Permissions.Allows(DevicePermissions.Kind.Notifications, id))
                {
                    break;
                }

                var (posted, removed) = Notifications.Receive(json, sender, id);
                if (Notifications.Note is { } note)
                {
                    // The phone could not pass a reply on.
                    Notifications.Note = null;
                    NotificationNoted?.Invoke(note);
                }

                if (posted is not null)
                {
                    NotificationPosted?.Invoke(posted);
                }

                if (removed is not null)
                {
                    NotificationRemoved?.Invoke(removed);
                }

                // An older phone has no call state messages: its call notification is all this PC gets.
                if ((request?.Kind is "post" or "dismiss") && IsPhonePeer(id)
                    && Permissions.Allows(DevicePermissions.Kind.Calls, id)
                    && HasFeature(id, FeatureName.Calls) && !HasFeature(id, FeatureName.CallsRemote))
                {
                    CallsFor(id).Notification(json, sender);
                }

                break;
            case FeatureName.Calls:
                if (request?.Kind == "dial")
                {
                    // Another computer asks this PC to call: Windows hands the tel: link to Phone Link or the
                    // app chosen for it, which calls through the phone and asks first.
                    if (FeatureWire.Decode<CallDial>(json) is { } dial && CallsModel.TelLink(dial) is string tel)
                    {
                        Launch(tel);
                    }
                    break;
                }

                if (IsPhonePeer(id) && Permissions.Allows(DevicePermissions.Kind.Calls, id)
                    && HasFeature(id, FeatureName.CallsRemote)
                    && (request?.Kind is "state" or "ringing" or "ended" or "changed" or "history" or "result" or "error"))
                {
                    CallsFor(id).Receive(json);
                }

                break;
            case FeatureName.Messages:
                if (request?.Kind == "compose")
                {
                    if (Permissions.Allows(DevicePermissions.Kind.Messages, id)
                        && FeatureWire.Decode<MessageCompose>(json) is { } compose)
                    {
                        MessageTarget()?.Fill(compose);
                        Launch(MessageDraft.Link(compose));
                    }
                    break;
                }

                if (IsPhonePeer(id) && Permissions.Allows(DevicePermissions.Kind.Messages, id)
                    && HasFeature(id, FeatureName.MessagesSync)
                    && (request?.Kind is "threads" or "thread" or "incoming" or "changed" or "result" or "status" or "error"))
                {
                    MessagesFor(id).Receive(json);
                }

                break;
            case FeatureName.DeviceControl:
            case FeatureName.MediaControl:
                if (request?.Kind == "state" && id != session.LocalId)
                {
                    // Another computer answered a browser's state request: the app passes it back to Nexus Web
                    // by sending it to its own id, which the core hands to the running web server.
                    session.SendFeature(session.LocalId, json);
                    break;
                }

                Control(json, request?.Kind, feature, id, sender);
                break;
            case FeatureName.Presence:
                Presence.Receive(json, id);
                if (FeatureWire.Decode<Nexus.Protocol.PresenceState>(json) is { } heard)
                {
                    PresenceHeard?.Invoke(id, heard);
                    AnswerPresence(id);
                }

                break;
            case FeatureName.Photos:
                if (request?.Kind is "list" or "thumbs" or "fetch")
                {
                    Send(FeatureError.Make(feature, request.RequestId, L.T("This PC does not share its photos.")), id);
                }
                else
                {
                    Photos.Receive(json, id);
                }

                break;
            case FeatureName.Contacts:
                if (request?.Kind == "list")
                {
                    Send(FeatureError.Make(feature, request.RequestId, L.T("This PC does not share its contacts.")), id);
                }
                else
                {
                    Contacts.Receive(json, id);
                }

                break;
            case FeatureName.Calendar:
                if (request?.Kind == "list")
                {
                    Send(FeatureError.Make(feature, request.RequestId, L.T("This PC does not share its calendar.")), id);
                }
                else
                {
                    Calendar.Receive(json, id);
                }

                break;
        }

        Changed?.Invoke();
    }

    void ReceiveWebMedia(Guid id, string json)
    {
        if (!Permissions.Allows(DevicePermissions.Kind.Remote, id))
        {
            return;
        }
        var request = FeatureWire.Envelope(json);
        if (request?.Kind == "web-stop")
        {
            WebMediaStop?.Invoke(id);
            return;
        }
        if (request?.Kind != "web-open")
        {
            return;
        }
        try
        {
            using var document = System.Text.Json.JsonDocument.Parse(json);
            var root = document.RootElement;
            var camera = root.TryGetProperty("camera", out var cameraValue) && cameraValue.ValueKind == System.Text.Json.JsonValueKind.True;
            var microphone = root.TryGetProperty("microphone", out var microphoneValue) && microphoneValue.ValueKind == System.Text.Json.JsonValueKind.True;
            if (camera || microphone)
            {
                WebMediaOpen?.Invoke(id, camera, microphone);
            }
        }
        catch (System.Text.Json.JsonException)
        {
        }
    }

    void ReceiveTrackpad(Guid id, string json)
    {
        var kind = FeatureWire.Envelope(json)?.Kind;
        if (kind == "release")
        {
            trackpad.Release(id);
            return;
        }

        if (kind != "state-request" && !PhoneTrackpad.TakesInput(kind))
        {
            return;
        }

        var phone = session.Trusted.Any(peer => peer.DeviceId == id && peer.State == TrustState.Trusted)
            && session.Devices.Any(device => device.DeviceId == id
                && device.Platform is DevicePlatform.Ios or DevicePlatform.Android);
        if (!phone)
        {
            return;
        }

        if (!Remote.Allowed || !Permissions.Allows(DevicePermissions.Kind.Remote, id)
            || !DesktopInput.Interactive() || !PresenceMonitor.IsUnlocked)
        {
            trackpad.Release(id);
            session.SendFeature(id, trackpad.State(false));
            return;
        }

        if (kind == "state-request")
        {
            session.SendFeature(id, trackpad.State(true));
            return;
        }

        trackpad.Receive(id, json);
    }

    void Control(string json, string? kind, string feature, Guid id, string name)
    {
        if (kind is not ("command" or "state-request"))
        {
            return;
        }

        if (!Permissions.Allows(DevicePermissions.Kind.Remote, id))
        {
            Send(FeatureError.Make(feature, null, L.T("This PC does not take remote commands from this phone. Turn it on in Nexus › Devices.")), id);
            return;
        }

        if (!Remote.Allowed)
        {
            Send(FeatureError.Make(feature, null, L.T("This PC does not take remote commands. Turn it on in Nexus › Settings › Phone remote.")), id);
            return;
        }

        if (kind == "command" && FeatureWire.Decode<ControlCommand>(json) is { } command)
        {
            var failure = feature == FeatureName.MediaControl ? MediaKeys.Press(command.Action) : PcControl.Run(command);
            Remote.Note(command.Action, name, failure);
            if (failure is not null)
            {
                Send(FeatureError.Make(feature, null, L.T(failure)), id);
            }
        }

        // The volume changes a moment after the command, so the answer waits for it.
        Later(TimeSpan.FromMilliseconds(150), () => _ = Task.Run(() => Send(PcControl.State(), id)));
    }

    /// Timers waiting to fire. A DispatcherQueueTimer that nothing holds is collected before it ticks, and
    /// the action is lost: the photo thumbnails stopped after the first batch that way.
    readonly HashSet<Microsoft.UI.Dispatching.DispatcherQueueTimer> waiting = new();

    /// Runs an action once on the window's thread after a delay.
    void Later(TimeSpan delay, Action action)
    {
        var timer = dispatcher.CreateTimer();
        timer.Interval = delay;
        timer.IsRepeating = false;
        waiting.Add(timer);
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            waiting.Remove(timer);
            action();
        };
        timer.Start();
    }

    // The sound stream

    void Stream(NexusMedia media)
    {
        switch (media)
        {
            case NexusMedia.StreamOpened opened:
                // The core names the sender in the event; without a name, the device that speaks the feature.
                var from = opened.Device is Guid id
                    ? session.Devices.FirstOrDefault(device => device.DeviceId == id)?.DeviceName
                    : Peers(FeatureName.MediaStreaming).FirstOrDefault()?.Name;
                Streaming.PhoneOpened(opened.SampleRate, opened.Channels, from ?? L.T("the other device"));
                break;
            case NexusMedia.StreamStopped stopped:
                if (Streaming.Playing is not null)
                {
                    Streaming.Ended(stopped.Reason);
                }
                else
                {
                    Streaming.PhoneStopped(stopped.Reason);
                }

                break;
            default:
                return;
        }

        Changed?.Invoke();
    }

    // Lock when the phone goes away

    public double? AwaySignal => away.SignalAt(DateTimeOffset.Now);
    public int? AwayQuiet { get; private set; }
    /// The phone is connected some other way now, so it counts as near without a signal.
    public bool AwayLinked { get; private set; }
    string shownAway = "";

    public void SetAway(bool enabled, Guid? phone)
    {
        Away.Enabled = enabled;
        Away.Phone = phone;
        Away.Save(dataDirectory);
        away.Reset();
        AwayQuiet = null;
        AwayLinked = false;
        shownAway = "";
        session.WatchSignal = enabled;
        Changed?.Invoke();
    }

    void Heard(Guid id, int rssi)
    {
        if (!Away.Enabled || id != Away.Phone)
        {
            return;
        }

        away.Heard(rssi, DateTimeOffset.Now);
    }

    /// While the phone is connected for its notifications or over classic Bluetooth, it is near even when its Nexus does not advertise.
    public Func<Guid, bool>? ConnectedOtherwise { get; set; }

    void CheckAway()
    {
        if (!Away.Enabled || Away.Phone is not Guid phone)
        {
            return;
        }

        // A connection counts as hearing the phone, also before its Nexus was ever heard: a locked iPhone
        // does not advertise Nexus, and the PC still has to lock once the connection drops. It says nothing
        // about the signal, so none is made up for it.
        var now = DateTimeOffset.Now;
        AwayLinked = ConnectedOtherwise?.Invoke(phone) == true;
        if (AwayLinked)
        {
            away.Connected(now);
        }

        AwayQuiet = away.LastHeard is DateTimeOffset heard ? (int)(now - heard).TotalSeconds : null;
        // Settings shows the signal, the connection, or the silence; it draws again when one of them changes.
        var shown = $"{(away.SignalAt(now) is double level ? Math.Round(level).ToString() : "")}|{AwayLinked}|{AwayQuiet}";
        if (shown != shownAway)
        {
            shownAway = shown;
            Changed?.Invoke();
        }

        if (!away.ShouldLock(DateTimeOffset.Now, PresenceMonitor.Idle, PresenceMonitor.IsLocked))
        {
            return;
        }

        away.Locked();
        PcControl.Lock();
    }
}

/// Settings › Lock when away.
public sealed class AwaySettings
{
    public bool Enabled { get; set; }
    public Guid? Phone { get; set; }

    public static AwaySettings Load(string directory)
    {
        try
        {
            var file = Path.Combine(directory, "lock-when-away.json");
            return File.Exists(file) ? System.Text.Json.JsonSerializer.Deserialize<AwaySettings>(File.ReadAllText(file)) ?? new() : new();
        }
        catch (Exception)
        {
            return new();
        }
    }

    public void Save(string directory)
    {
        try
        {
            File.WriteAllText(Path.Combine(directory, "lock-when-away.json"), System.Text.Json.JsonSerializer.Serialize(this));
        }
        catch (Exception)
        {
        }
    }
}

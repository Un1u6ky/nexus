using System.Runtime.InteropServices;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Nexus.Calls;
using Nexus.Localization;
using Nexus.Messages;
using Nexus.Pairing;
using Nexus.PhoneHeadset;
using Nexus.PhoneNotifications;
using Windows.Graphics;
using WinRT.Interop;

namespace Nexus.App;

/// Incoming call window, call toast actions, and incoming SMS toasts. The live call comes from the
/// per-phone calls models in FeatureHub; the page and the window show the same CallModel.Current call.
public sealed partial class MainWindow
{
    private Window? callPopup;
    private Grid? callPopupRoot;
    private TextBlock? callPopupCaller;
    private TextBlock? callPopupSource;
    private TextBlock? callPopupState;
    private TextBlock? callPopupTimer;
    private Button? callPopupAnswer;
    private Button? callPopupDecline;
    private Button? callPopupEnd;
    private Button? callPopupMute;
    private Button? callPopupHold;
    private Button? callPopupKeypad;
    private StackPanel? callPopupActions;
    private Grid? callPopupKeypadPanel;
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? callPopupClock;
    private Guid? callPopupPeer;
    private string callPopupPeerName = "";
    private string? callPopupCallId;
    private PhoneCall? callPopupCall;
    private bool callPopupKeypadOpen;
    private bool callPopupHiddenByClose;
    private bool closingCallPopup;
    private int callPopupHeight = 300;

    private Guid? activeCallPeer;
    private string activeCallName = "";
    private string? activeCallId;
    private PhoneCall? activeCall;
    // Local calls carried by the Bluetooth HFP helper. They use the same popup and toast as NXS1 calls.
    private static readonly Guid HeadsetCallPeer = new("8f6b5d4a-3c2e-4f1b-9a7d-6e5c4b3a2f10");
    private string headsetCallState = "idle";
    private bool headsetCallMuted;
    private long headsetCallSince;

    private Guid? callToastPeer;

    private const int GwlExStyle = -20;
    private const int WsExNoActivate = 0x08000000;
    private const int WsExToolWindow = 0x00000080;
    private const int SwShowNoActivate = 4;
    private const uint SwpNoSize = 0x0001;
    private const uint SwpNoMove = 0x0002;
    private const uint SwpNoActivate = 0x0010;

    private void HookCalls()
    {
        hub.LiveCall += (peer, name, call) => DispatcherQueue.TryEnqueue(() => HandleLiveCall(peer, name, call));
        hub.IncomingSms += (peer, name, thread, message) =>
            DispatcherQueue.TryEnqueue(() => IncomingSmsArrived(peer, name, thread, message));
        hub.PermissionsChanged += () => DispatcherQueue.TryEnqueue(CheckCallPermission);
        hub.PhoneHeadset.Changed += () => DispatcherQueue.TryEnqueue(SyncCallWindowSetting);
        hub.PhoneHeadset.CallChanged += state => DispatcherQueue.TryEnqueue(() => HandleHeadsetCall(state));
        phoneToasts.CallInvoked += (peer, action) => DispatcherQueue.TryEnqueue(() => HandleCallToast(peer, action));
        phoneToasts.MessageInvoked += _ => DispatcherQueue.TryEnqueue(OpenCallsPage);
    }

    private bool ShowCallWindowEnabled => Nexus.PhoneNotifications.PhoneNotificationSettings.Load().ShowCallWindow;

    private void SyncCallWindowSetting()
    {
        var show = ShowCallWindowEnabled;
        phoneSettings.ShowCallWindow = show;
        if (!show && callPopup is not null)
        {
            callPopupHiddenByClose = true;
            HideCallPopupWindow();
        }
    }

    private static bool IsHeadsetCallPeer(Guid peer) => peer == HeadsetCallPeer;

    private bool MutedFor(Guid peer) => IsHeadsetCallPeer(peer) ? headsetCallMuted : hub.CallsFor(peer).Muted;

    private void HandleHeadsetCall(HeadsetState state)
    {
        if (state.Call is "active" or "held")
        {
            if (headsetCallState is not ("active" or "held"))
            {
                headsetCallSince = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            }
        }
        else
        {
            headsetCallSince = 0;
        }

        headsetCallState = state.Call;
        headsetCallMuted = state.Muted;
        var caller = string.IsNullOrWhiteSpace(state.Caller) ? null : state.Caller.Trim();
        var number = caller is not null && caller.Any(char.IsDigit) ? caller : "";
        var name = caller is not null && number.Length == 0 ? caller : null;
        PhoneCall? call = state.Call switch
        {
            "incoming" => new PhoneCall("headset", "ringing", "incoming", number, name, null, 0,
                ["answer", "decline"]),
            "outgoing" => new PhoneCall("headset", "dialing", "outgoing", number, name, null,
                headsetCallSince > 0 ? headsetCallSince : DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(), ["end"]),
            "active" => new PhoneCall("headset", "active", "incoming", number, name, null, headsetCallSince,
                state.CanHold ? ["end", "mute", "keypad", "hold"] : ["end", "mute", "keypad"]),
            "held" => new PhoneCall("headset", "held", "incoming", number, name, null, headsetCallSince,
                state.CanHold ? ["end", "mute", "keypad", "resume"] : ["end", "mute", "keypad"]),
            _ => null,
        };
        HandleLiveCall(HeadsetCallPeer, hub.PhoneHeadset.PhoneName ?? L.T("Phone headset"), call);
    }

    private void HandleLiveCall(Guid peer, string name, PhoneCall? call)
    {
        if (!IsHeadsetCallPeer(peer) && !hub.Permissions.Allows(DevicePermissions.Kind.Calls, peer))
        {
            call = null;
        }

        var live = call is not null && call.State is "ringing" or "dialing" or "active" or "held" ? call : null;
        if (live is null)
        {
            if (callPopupPeer == peer && callPopup is not null)
            {
                HideCallPopup();
            }

            if (callToastPeer == peer)
            {
                RemoveCallToast();
            }

            if (activeCallPeer == peer)
            {
                activeCallPeer = null;
                activeCallId = null;
                activeCall = null;
                activeCallName = "";
            }

            return;
        }

        var isNew = activeCallPeer != peer || activeCallId != live.CallId;
        if (isNew)
        {
            activeCallPeer = peer;
            activeCallId = live.CallId;
            activeCallName = name;
            activeCall = live;
            callPopupKeypadOpen = false;
            callPopupHiddenByClose = false;
            RemoveCallToast();
            if (live.State == "ringing")
            {
                if (phoneSettings.ShowToasts && !IsIphoneCall(live))
                {
                    ShowCallToast(peer, name, live);
                }

                if (ShowCallWindowEnabled)
                {
                    ShowCallPopup(peer, name, live);
                }
            }
            else if (callPopup is not null)
            {
                HideCallPopup();
            }

            return;
        }

        var previous = activeCall;
        activeCall = live;
        activeCallName = name;
        if (live.State == "ringing")
        {
            if (previous?.State != "ringing")
            {
                if (phoneSettings.ShowToasts && !IsIphoneCall(live))
                {
                    ShowCallToast(peer, name, live);
                }

                if (ShowCallWindowEnabled && !callPopupHiddenByClose)
                {
                    ShowCallPopup(peer, name, live);
                }
            }
            else if (callPopupPeer == peer && callPopupCallId == live.CallId && callPopup is not null
                && !callPopupHiddenByClose)
            {
                UpdateCallPopup(live, MutedFor(peer));
            }

            return;
        }

        RemoveCallToast();
        if (callPopupPeer == peer && callPopupCallId == live.CallId && callPopup is not null && !callPopupHiddenByClose)
        {
            UpdateCallPopup(live, MutedFor(peer));
        }
    }

    private void CheckCallPermission()
    {
        if (activeCallPeer is Guid peer && !IsHeadsetCallPeer(peer) && !hub.Permissions.Allows(DevicePermissions.Kind.Calls, peer))
        {
            activeCallPeer = null;
            activeCallId = null;
            activeCall = null;
            activeCallName = "";
            RemoveCallToast();
            HideCallPopup();
        }

        if (callToastPeer is Guid toastPeer && !hub.Permissions.Allows(DevicePermissions.Kind.Calls, toastPeer))
        {
            RemoveCallToast();
        }
    }

    private void ShowCallToast(Guid peer, string peerName, PhoneCall call)
    {
        RemoveCallToast();
        callToastPeer = peer;
        var caller = CallerName(call);
        phoneToasts.ShowCall(peer, peerName, caller, call.App, call.Can("answer"), call.Can("decline"));
    }

    private void RemoveCallToast()
    {
        if (callToastPeer is Guid peer)
        {
            phoneToasts.RemoveCall(peer);
        }

        callToastPeer = null;
    }

    private void HandleCallToast(Guid peer, string? action)
    {
        if (action is "answer" or "decline")
        {
            var call = IsHeadsetCallPeer(peer) ? activeCall : hub.CallsFor(peer).Current;
            if (activeCallPeer == peer && call is not null && call.Can(action))
            {
                CallAction(peer, call, action);
            }

            return;
        }

        Go("calls");
        AppWindow.Show();
        Activate();
        if (ShowCallWindowEnabled && activeCallPeer == peer && activeCall is { } ringing
            && (IsHeadsetCallPeer(peer) || hub.Permissions.Allows(DevicePermissions.Kind.Calls, peer)))
        {
            callPopupHiddenByClose = false;
            ShowCallPopup(peer, activeCallName, ringing);
        }
    }

    private void OpenCallsPage()
    {
        Go("calls");
        AppWindow.Show();
        Activate();
    }

    private void IncomingSmsArrived(Guid peer, string peerName, SmsThread thread, Sms message)
    {
        if (!hub.Permissions.Allows(DevicePermissions.Kind.Messages, peer) || !phoneSettings.ShowToasts)
        {
            return;
        }

        var sender = string.IsNullOrWhiteSpace(thread.Name) ? thread.Address : thread.Name;
        phoneToasts.ShowMessage(peer, peerName, sender, message.Body);
    }

    private void EnsureCallPopup()
    {
        if (callPopup is not null)
        {
            return;
        }

        callPopup = new Window { Title = "Nexus" };
        callPopupRoot = new Grid
        {
            Padding = new Thickness(20),
            Background = ThemeBrush.Get("SolidBackgroundFillColorBaseBrush"),
        };
        var panel = new StackPanel { Spacing = 8 };
        callPopupCaller = new TextBlock
        {
            Style = (Style)Application.Current.Resources["SubtitleTextBlockStyle"],
            TextWrapping = TextWrapping.WrapWholeWords,
        };
        callPopupSource = new TextBlock
        {
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush"),
            TextWrapping = TextWrapping.WrapWholeWords,
        };
        callPopupState = new TextBlock { TextWrapping = TextWrapping.WrapWholeWords };
        callPopupTimer = new TextBlock
        {
            Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"],
            Foreground = ThemeBrush.Get("TextFillColorSecondaryBrush"),
        };
        callPopupActions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 6, 0, 0) };

        Button MakeButton(string text, Action click, bool accent = false)
        {
            var button = new Button { Content = text, MinWidth = 64 };
            if (accent)
            {
                button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
            }

            button.Click += (_, _) => click();
            return button;
        }

        callPopupAnswer = MakeButton(L.T("Accept"), () => PopupCommand("answer"), true);
        callPopupDecline = MakeButton(L.T("Decline"), () => PopupCommand("decline"));
        callPopupEnd = MakeButton(L.T("End"), () => PopupCommand("end"));
        callPopupMute = MakeButton(L.T("Mute"), () => PopupCommand("mute"));
        callPopupHold = MakeButton(L.T("Hold"), () => PopupCommand("hold"));
        callPopupKeypad = MakeButton(L.T("Keypad"), () =>
        {
            callPopupKeypadOpen = !callPopupKeypadOpen;
            if (callPopupCall is { } call && callPopupPeer is Guid peer)
            {
                UpdateCallPopup(call, MutedFor(peer));
            }
        });
        callPopupActions.Children.Add(callPopupAnswer);
        callPopupActions.Children.Add(callPopupDecline);
        callPopupActions.Children.Add(callPopupEnd);
        callPopupActions.Children.Add(callPopupMute);
        callPopupActions.Children.Add(callPopupHold);
        callPopupActions.Children.Add(callPopupKeypad);

        callPopupKeypadPanel = new Grid { ColumnSpacing = 6, RowSpacing = 6, Visibility = Visibility.Collapsed };
        for (var column = 0; column < 3; column++)
        {
            callPopupKeypadPanel.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        }

        for (var row = 0; row < 4; row++)
        {
            callPopupKeypadPanel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        }

        var keys = new[] { "1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#" };
        for (var index = 0; index < keys.Length; index++)
        {
            var key = keys[index];
            var button = new Button { Content = key, Padding = new Thickness(8, 6, 8, 6), HorizontalAlignment = HorizontalAlignment.Stretch };
            button.Click += (_, _) => PopupCommand("keypad", key);
            Grid.SetRow(button, index / 3);
            Grid.SetColumn(button, index % 3);
            callPopupKeypadPanel.Children.Add(button);
        }

        panel.Children.Add(callPopupCaller);
        panel.Children.Add(callPopupSource);
        panel.Children.Add(callPopupState);
        panel.Children.Add(callPopupTimer);
        panel.Children.Add(callPopupActions);
        panel.Children.Add(callPopupKeypadPanel);
        callPopupRoot.Children.Add(panel);
        callPopup.Content = callPopupRoot;
        var window = callPopup;
        PrepareCallPopup(window);
        window.AppWindow.Closing += (_, args) =>
        {
            if (closingCallPopup)
            {
                return;
            }

            args.Cancel = true;
            callPopupHiddenByClose = true;
            HideCallPopupWindow();
        };
        window.Closed += (_, _) =>
        {
            if (ReferenceEquals(callPopup, window))
            {
                callPopup = null;
            }
        };
    }

    static void PrepareCallPopup(Window window)
    {
        var hwnd = WindowNative.GetWindowHandle(window);
        var style = GetWindowLong(hwnd, GwlExStyle);
        SetWindowLong(hwnd, GwlExStyle, style | WsExNoActivate | WsExToolWindow);
        if (window.AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.IsResizable = false;
            presenter.IsMaximizable = false;
            presenter.IsMinimizable = false;
        }

        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "Nexus.ico");
        if (File.Exists(icon))
        {
            window.AppWindow.SetIcon(icon);
        }
    }

    private void ShowCallPopup(Guid peer, string name, PhoneCall call)
    {
        EnsureCallPopup();
        if (callPopup is null)
        {
            return;
        }

        callPopupPeer = peer;
        callPopupPeerName = name;
        callPopupCallId = call.CallId;
        callPopupHiddenByClose = false;
        UpdateCallPopup(call, MutedFor(peer));
        ShowCallPopupWindow();
    }

    private void UpdateCallPopup(PhoneCall call, bool muted)
    {
        if (callPopup is null)
        {
            return;
        }

        callPopupCall = call;
        if (callPopupCaller is not null)
        {
            callPopupCaller.Text = CallerName(call);
        }

        if (callPopupSource is not null)
        {
            var parts = new List<string>();
            if (!string.IsNullOrWhiteSpace(call.Name) && !string.IsNullOrWhiteSpace(call.Number))
            {
                parts.Add(call.Number);
            }

            if (!string.IsNullOrWhiteSpace(call.App))
            {
                parts.Add(call.App);
            }

            if (!string.IsNullOrWhiteSpace(callPopupPeerName))
            {
                parts.Add(callPopupPeerName);
            }

            callPopupSource.Text = string.Join(" · ", parts);
        }

        if (callPopupState is not null)
        {
            callPopupState.Text = L.T(StateLabel(call));
        }

        if (callPopupTimer is not null)
        {
            var elapsed = ElapsedText(call);
            callPopupTimer.Text = elapsed;
            callPopupTimer.Visibility = elapsed.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        }

        if (callPopupAnswer is not null)
        {
            callPopupAnswer.Visibility = call.Can("answer") ? Visibility.Visible : Visibility.Collapsed;
        }

        if (callPopupDecline is not null)
        {
            callPopupDecline.Visibility = call.Can("decline") ? Visibility.Visible : Visibility.Collapsed;
        }

        if (callPopupEnd is not null)
        {
            callPopupEnd.Visibility = call.Can("end") ? Visibility.Visible : Visibility.Collapsed;
        }

        if (callPopupMute is not null)
        {
            callPopupMute.Visibility = call.Can("mute") ? Visibility.Visible : Visibility.Collapsed;
            callPopupMute.Content = L.T(muted ? "Unmute" : "Mute");
        }

        if (callPopupHold is not null)
        {
            var resume = call.Can("resume");
            callPopupHold.Visibility = call.Can("hold") || resume ? Visibility.Visible : Visibility.Collapsed;
            callPopupHold.Content = L.T(resume ? "Resume" : "Hold");
        }

        if (callPopupKeypad is not null)
        {
            callPopupKeypad.Visibility = call.Can("keypad") ? Visibility.Visible : Visibility.Collapsed;
        }

        if (callPopupKeypadPanel is not null)
        {
            callPopupKeypadPanel.Visibility = callPopupKeypadOpen && call.Can("keypad") ? Visibility.Visible : Visibility.Collapsed;
        }

        if (callPopup is not null)
        {
            callPopupHeight = callPopupKeypadOpen && call.Can("keypad") ? 470 : call.Can("answer") ? 250 : 300;
            callPopup.AppWindow.Resize(new SizeInt32(380, callPopupHeight));
            PositionCallPopup(callPopup, callPopupHeight);
            if (!callPopupHiddenByClose)
            {
                EnsureCallClock();
            }
        }
    }

    private void ShowCallPopupWindow()
    {
        if (callPopup is null)
        {
            return;
        }

        var hwnd = WindowNative.GetWindowHandle(callPopup);
        PositionCallPopup(callPopup, callPopupHeight);
        SetWindowPos(hwnd, new IntPtr(-1), 0, 0, 0, 0, SwpNoActivate | SwpNoSize | SwpNoMove);
        ShowCallPopupNoActivate(hwnd, SwShowNoActivate);
        EnsureCallClock();
    }

    private static void PositionCallPopup(Window window, int height)
    {
        var hwnd = WindowNative.GetWindowHandle(window);
        var area = DisplayArea.GetFromWindowId(Microsoft.UI.Win32Interop.GetWindowIdFromWindow(hwnd), DisplayAreaFallback.Primary);
        var work = area.WorkArea;
        var width = 380;
        var x = Math.Max(work.X, work.X + work.Width - width - 16);
        var y = work.Y + Math.Max(0, (work.Height - height) / 2);
        if (y + height > work.Y + work.Height)
        {
            y = Math.Max(work.Y, work.Y + work.Height - height);
        }

        window.AppWindow.MoveAndResize(new RectInt32(x, y, width, height));
    }

    private void EnsureCallClock()
    {
        if (callPopupClock is null)
        {
            callPopupClock = DispatcherQueue.CreateTimer();
            callPopupClock.Interval = TimeSpan.FromSeconds(1);
            callPopupClock.Tick += (_, _) =>
            {
                if (callPopupCall is not null && callPopupTimer is not null)
                {
                    var elapsed = ElapsedText(callPopupCall);
                    callPopupTimer.Text = elapsed;
                    callPopupTimer.Visibility = elapsed.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
                }
            };
        }

        if (callPopupCall is not null)
        {
            callPopupClock.Start();
        }
    }

    private void HideCallPopupWindow()
    {
        callPopupClock?.Stop();
        if (callPopup is not null)
        {
            callPopup.AppWindow.Hide();
        }
    }

    private void HideCallPopup()
    {
        HideCallPopupWindow();
        callPopupPeer = null;
        callPopupCallId = null;
        callPopupCall = null;
        callPopupPeerName = "";
        callPopupKeypadOpen = false;
        callPopupHiddenByClose = false;
    }

    private void CloseCallPopup()
    {
        closingCallPopup = true;
        callPopupClock?.Stop();
        callPopupClock = null;
        if (callPopup is not null)
        {
            try
            {
                callPopup.Close();
            }
            catch (Exception)
            {
            }

            callPopup = null;
        }
    }

    private void PopupCommand(string action, string? value = null)
    {
        if (callPopupPeer is not Guid peer || callPopupCall is not { } call)
        {
            return;
        }

        if (action == "mute")
        {
            var muted = MutedFor(peer);
            CallAction(peer, call, "mute", (!muted).ToString().ToLowerInvariant());
            return;
        }

        if (action == "hold")
        {
            CallAction(peer, call, call.State == "held" ? "resume" : "hold");
            return;
        }

        CallAction(peer, call, action, value);
    }

    private bool CallAction(Guid peer, PhoneCall call, string action, string? value = null)
    {
        if (IsHeadsetCallPeer(peer))
        {
            switch (action)
            {
                case "answer":
                    hub.PhoneHeadset.Answer();
                    return true;
                case "decline":
                    hub.PhoneHeadset.Decline();
                    return true;
                case "end":
                    hub.PhoneHeadset.End();
                    return true;
                case "hold":
                case "resume":
                    hub.PhoneHeadset.Hold();
                    return true;
                case "mute":
                    hub.PhoneHeadset.Mute(!string.Equals(value, "false", StringComparison.OrdinalIgnoreCase));
                    return true;
                case "keypad":
                    if (!string.IsNullOrEmpty(value))
                    {
                        hub.PhoneHeadset.Tone(value);
                    }

                    return true;
                default:
                    return false;
            }
        }

        if (IsIphoneCall(call))
        {
            if (action is not ("answer" or "decline") || !uint.TryParse(call.CallId[5..], out var uid))
            {
                return false;
            }

            if (!hub.Permissions.Allows(DevicePermissions.Kind.Calls, peer))
            {
                return false;
            }

            _ = PerformAncsCallAsync(uid, action == "answer");
            return true;
        }

        return hub.CallCommand(peer, call, action, value);
    }

    private async Task PerformAncsCallAsync(uint uid, bool answer)
    {
        var error = await ancs.PerformAsync(uid, answer ? AncsAction.Positive : AncsAction.Negative);
        DispatcherQueue.TryEnqueue(() =>
        {
            phoneNote = error ?? L.T(answer ? "Answer sent to the iPhone." : "Decline sent to the iPhone.");
            RenderPhoneNotifications();
        });
    }

    private static bool IsIphoneCall(PhoneCall call) => call.CallId.StartsWith("ancs-", StringComparison.Ordinal);

    private static string CallerName(PhoneCall call)
    {
        if (!string.IsNullOrWhiteSpace(call.Name))
        {
            return call.Name;
        }

        return string.IsNullOrWhiteSpace(call.Number) ? L.T("Unknown caller") : call.Number;
    }

    private static string StateLabel(PhoneCall call) => call.State switch
    {
        "ringing" => call.Direction == "outgoing" ? "Calling…" : "Incoming call",
        "dialing" => "Calling…",
        "active" => "Call active",
        "held" => "Call on hold",
        _ => "",
    };

    private static string ElapsedText(PhoneCall call)
    {
        if (call.State is not ("active" or "held" or "dialing"))
        {
            return "";
        }

        if (call.Since <= 0)
        {
            return "0:00";
        }

        var elapsed = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() - call.Since;
        if (elapsed < 0)
        {
            elapsed = 0;
        }

        var span = TimeSpan.FromMilliseconds(elapsed);
        return span.TotalHours >= 1 ? span.ToString(@"h\:mm\:ss") : span.ToString(@"m\:ss");
    }

    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")]
    private static extern int GetWindowLong(IntPtr window, int index);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongW")]
    private static extern int SetWindowLong(IntPtr window, int index, int value);

    [DllImport("user32.dll", EntryPoint = "ShowWindow")]
    private static extern bool ShowCallPopupNoActivate(IntPtr window, int command);

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(IntPtr window, IntPtr insertAfter, int x, int y, int width, int height, uint flags);
}

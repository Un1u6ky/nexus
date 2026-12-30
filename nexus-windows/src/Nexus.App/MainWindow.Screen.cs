using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Nexus.DeviceDiscovery;
using Nexus.Localization;
using Nexus.Pairing;
using Nexus.Protocol;
using Nexus.RemoteDesktop;
using Nexus.SharedPointer;

namespace Nexus.App;

/// Screen › Remote desktop, Display, and Pointer, and Share › Clipboard. Each tab works with the computer
/// in the section's device menu; there are no device lists of their own.
public sealed partial class MainWindow
{
    private PointerSide pointerSide;
    /// When <see cref="pointerSide"/> was chosen, here or on the other computer; 0 before anyone chose.
    private uint pointerSideStamp;
    private bool fillingSide;
    Guid? screenDirect;
    bool screenDirectDisplay;
    bool screenDirectReady;
    int screenDirectGeneration;
    Guid? screenDirectErrorDevice;
    bool screenDirectErrorDisplay;
    string screenDirectError = "";

    bool CanScreenDirect(NearbyDevice? device) =>
        device is not null
        && model.DirectAvailable
        && device.Trust == TrustState.Trusted
        && device.Online
        && !IsPhone(device.Platform)
        && device.CanTryDirect;

    void ClearScreenDirect()
    {
        screenDirectGeneration++;
        screenDirect = null;
        screenDirectReady = false;
    }

    void CancelScreenDirect()
    {
        ClearScreenDirect();
        screenDirectError = "";
        screenDirectErrorDevice = null;
    }

    void StartScreenDirect(bool displayMode)
    {
        var chosen = Chosen("screen");
        if (chosen is null || screenDirect is not null || !CanScreenDirect(chosen))
        {
            return;
        }

        screenDirect = chosen.DeviceId;
        screenDirectDisplay = displayMode;
        screenDirectReady = false;
        screenDirectError = "";
        screenDirectErrorDevice = null;
        var id = chosen.DeviceId;
        var token = ++screenDirectGeneration;
        Render();
        _ = FinishScreenDirectAsync(id, token);
    }

    async Task FinishScreenDirectAsync(Guid id, int token)
    {
        var route = Guid.Empty;
        try
        {
            route = await model.OpenDirectRoute(id).ConfigureAwait(false);
        }
        catch (Exception)
        {
        }

        DispatcherQueue.TryEnqueue(() =>
        {
            if (token != screenDirectGeneration || screenDirect != id)
            {
                return;
            }

            if (route == Guid.Empty || route != id)
            {
                var displayMode = screenDirectDisplay;
                ClearScreenDirect();
                screenDirectError = "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.";
                screenDirectErrorDevice = id;
                screenDirectErrorDisplay = displayMode;
                Render();
                return;
            }

            model.Refresh();
            screenDirectReady = true;
            Render();
            _ = ScreenDirectTimeoutAsync(id, token);
        });
    }

    async Task ScreenDirectTimeoutAsync(Guid id, int token)
    {
        await Task.Delay(12000);
        DispatcherQueue.TryEnqueue(() =>
        {
            if (token != screenDirectGeneration || screenDirect != id || !screenDirectReady)
            {
                return;
            }

            var displayMode = screenDirectDisplay;
            ClearScreenDirect();
            screenDirectError = "Connected. Start screen sharing or Add Display on the computer.";
            screenDirectErrorDevice = id;
            screenDirectErrorDisplay = displayMode;
            Render();
        });
    }

    void OpenDisplayPeer(DesktopPeer peer)
    {
        // The monitor this window is on, in pixels.
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Nearest);
        var bounds = area.OuterBounds;
        display.Use(peer, new DesktopDisplay(bounds.X, bounds.Y, bounds.Width, bounds.Height, area.IsPrimary, L.T("This screen")));
    }

    /// Keeps the screen and display controllers told about the trusted computers, and the lists they found.
    private void SyncScreenPeers()
    {
        if (screenDirect is not null && mode != "desktop" && mode != "display")
        {
            CancelScreenDirect();
        }
        var computers = model.Devices
            .Where(device => device.Trust == TrustState.Trusted)
            .Select(device => new DesktopComputer
            {
                Id = device.DeviceId,
                Name = device.DeviceName,
                Host = device.Lan?.Host ?? "",
                Online = device.Online,
                Phone = IsPhone(device.Platform),
                Tablet = IsPhone(device.Platform) && device.Capabilities.Contains(new Capability("phone-client")),
            })
            .ToArray();
        desktop.SetComputers(computers);
        display.Desktop.SetComputers(computers);
        Replace(desktopPeers, desktop.Peers);
        Replace(displayPeers, display.Desktop.Peers);
        var chosen = Chosen("screen")?.DeviceId;
        selectedDesktop = chosen;
        selectedDisplay = chosen;
    }

    private static void Replace(System.Collections.ObjectModel.ObservableCollection<DesktopPeer> list, IReadOnlyList<DesktopPeer> incoming)
    {
        if (incoming.Count == list.Count && incoming.Zip(list).All(pair => pair.First.Id == pair.Second.Id && pair.First.Host == pair.Second.Host && pair.First.Port == pair.Second.Port && pair.First.Name == pair.Second.Name))
        {
            return;
        }

        list.Clear();
        foreach (var item in incoming)
        {
            list.Add(item);
        }
    }

    /// Remote desktop: the chosen computer, or the line that waits for it to share its screen; then this
    /// PC's own sharing with its frame rate, monitor, and resolution.
    private void RenderDesktop()
    {
        var chosen = Chosen("screen");
        if (screenDirect is Guid active && (chosen?.DeviceId != active || screenDirectDisplay))
        {
            ClearScreenDirect();
        }
        if (screenDirectErrorDevice is Guid errorDevice && (errorDevice != chosen?.DeviceId || screenDirectErrorDisplay))
        {
            screenDirectError = "";
            screenDirectErrorDevice = null;
        }

        var peer = desktopPeers.FirstOrDefault(item => item.Id == selectedDesktop);
        if (chosen is not null && screenDirect == chosen.DeviceId && !screenDirectDisplay && screenDirectReady
            && peer is not null && !string.IsNullOrWhiteSpace(peer.Host) && peer.Port > 0)
        {
            var id = chosen.DeviceId;
            ClearScreenDirect();
            screenDirectError = "";
            screenDirectErrorDevice = null;
            DispatcherQueue.TryEnqueue(() =>
            {
                if (selectedDesktop == id && mode == "desktop")
                {
                    desktop.View(peer);
                }
            });
        }

        var pendingDirect = chosen is not null && screenDirect == chosen.DeviceId && !screenDirectDisplay;
        DesktopPeerName.Text = chosen?.DeviceName ?? L.T("No device");
        if (chosen is null)
        {
            DesktopPeerHost.Text = L.T("Add a device on the Devices page. It shows up here.");
        }
        else if (pendingDirect)
        {
            DesktopPeerHost.Text = screenDirectReady
                ? L.F("Waiting for {0} to share its screen…", chosen.DeviceName)
                : L.T("Connecting");
        }
        else if (peer is null)
        {
            DesktopPeerHost.Text = L.F("Waiting for {0} to share its screen…", chosen.DeviceName);
        }
        else
        {
            DesktopPeerHost.Text = L.T("On the local network");
        }
        if (!pendingDirect && chosen is not null && screenDirectErrorDevice == chosen.DeviceId && screenDirectError.Length > 0)
        {
            DesktopPeerHost.Text = L.T(screenDirectError);
        }

        if (pendingDirect)
        {
            ViewButton.Content = L.T("Cancel");
            ViewButton.IsEnabled = true;
        }
        else if (peer is not null)
        {
            ViewButton.Content = L.T("View desktop");
            ViewButton.IsEnabled = !string.IsNullOrWhiteSpace(peer.Host) && peer.Port > 0;
        }
        else if (chosen is not null && CanScreenDirect(chosen))
        {
            ViewButton.Content = L.T("Connect");
            ViewButton.IsEnabled = true;
        }
        else
        {
            ViewButton.Content = L.T("View desktop");
            ViewButton.IsEnabled = false;
        }

        DesktopStatus.Text = L.T(desktop.Status);
        if (desktop.Status == "The other computer stopped sharing.")
        {
            if (!desktopStoppedOpen)
            {
                desktopStoppedOpen = true;
                _ = ShowDesktopStoppedAsync();
            }
        }
        else
        {
            desktopStoppedOpen = false;
        }

        ShareButton.Visibility = desktop.Sharing ? Visibility.Collapsed : Visibility.Visible;
        StopShareButton.Visibility = desktop.Sharing ? Visibility.Visible : Visibility.Collapsed;
    }

    /// Display: the chosen computer offered as a display, or the line that waits for it; then this PC as a display.
    private void RenderDisplay()
    {
        var chosen = Chosen("screen");
        if (screenDirect is Guid active && (chosen?.DeviceId != active || !screenDirectDisplay))
        {
            ClearScreenDirect();
        }
        if (screenDirectErrorDevice is Guid errorDevice && (errorDevice != chosen?.DeviceId || !screenDirectErrorDisplay))
        {
            screenDirectError = "";
            screenDirectErrorDevice = null;
        }

        var peer = displayPeers.FirstOrDefault(item => item.Id == selectedDisplay);
        if (chosen is not null && screenDirect == chosen.DeviceId && screenDirectDisplay && screenDirectReady
            && peer is not null && !string.IsNullOrWhiteSpace(peer.Host) && peer.Port > 0)
        {
            var id = chosen.DeviceId;
            ClearScreenDirect();
            screenDirectError = "";
            screenDirectErrorDevice = null;
            DispatcherQueue.TryEnqueue(() =>
            {
                if (selectedDisplay == id && mode == "display")
                {
                    OpenDisplayPeer(peer);
                }
            });
        }

        var pendingDirect = chosen is not null && screenDirect == chosen.DeviceId && screenDirectDisplay;
        DisplayPeerName.Text = chosen?.DeviceName ?? L.T("No device");
        var iconKey = chosen is null ? "" : $"{chosen.Platform}{IsTablet(chosen)}";
        if (DisplayPeerIcon.Tag as string != iconKey)
        {
            DisplayPeerIcon.Tag = iconKey;
            DisplayPeerIcon.Children.Clear();
            DisplayPeerIcon.Children.Add(chosen is null
                ? new FontIcon { Glyph = "\uE8A7", FontSize = 24 }
                : Tile(chosen.Platform, 40, null, false, isTablet: IsTablet(chosen)));
        }
        if (chosen is null)
        {
            DisplayPeerHost.Text = L.T("Add a device on the Devices page. It shows up here.");
        }
        else if (pendingDirect)
        {
            DisplayPeerHost.Text = screenDirectReady
                ? L.F("Waiting for {0} to offer itself as a display…", chosen.DeviceName)
                : L.T("Connecting");
        }
        else if (IsPhone(chosen.Platform))
        {
            // A phone asks from its own Nexus once Add Display is pressed here; this PC never calls it.
            DisplayPeerHost.Text = display.Desktop.DisplayViewer == chosen.DeviceId
                ? L.T("This PC's display now")
                : !chosen.Online
                    ? L.T("Offline")
                    : display.Desktop.Sharing
                        ? L.T("Press Use as Display in Nexus on the phone.")
                        : L.T("Press Add Display, then Use as Display in Nexus on the phone.");
        }
        else if (peer is null)
        {
            DisplayPeerHost.Text = L.F("Waiting for {0} to offer itself as a display…", chosen.DeviceName);
        }
        else
        {
            DisplayPeerHost.Text = L.T("On the local network");
        }
        if (!pendingDirect && chosen is not null && screenDirectErrorDevice == chosen.DeviceId && screenDirectError.Length > 0)
        {
            DisplayPeerHost.Text = L.T(screenDirectError);
        }

        if (pendingDirect)
        {
            UseDisplayButton.Content = L.T("Cancel");
            UseDisplayButton.IsEnabled = true;
            UseDisplayButton.Visibility = Visibility.Visible;
        }
        else
        {
            var peerReady = peer is not null && !string.IsNullOrWhiteSpace(peer.Host) && peer.Port > 0;
            var canDirect = chosen is not null && !IsPhone(chosen.Platform) && CanScreenDirect(chosen);
            UseDisplayButton.Content = peerReady || !canDirect ? L.T("Use as display") : L.T("Connect");
            UseDisplayButton.IsEnabled = peerReady || canDirect;
            UseDisplayButton.Visibility = chosen is not null && IsPhone(chosen.Platform) ? Visibility.Collapsed : Visibility.Visible;
        }
        var host = display.Desktop;
        DisplayStatus.Text = L.T(host.Status);
        var driverReady = display.DriverInstalled && !display.DriverOutdated;
        DisplayInstallButton.Content = L.T(display.Installing ? "Installing…" : display.DriverOutdated ? "Update driver" : "Install driver");
        DisplayInstallButton.IsEnabled = !display.Installing;
        DisplayInstallButton.Visibility = driverReady ? Visibility.Collapsed : Visibility.Visible;
        DisplayDriverHint.Visibility = driverReady ? Visibility.Collapsed : Visibility.Visible;
        DisplayDriverHint.Text = L.T(display.DriverHint);
        DisplayOfferButton.Visibility = host.Sharing ? Visibility.Collapsed : Visibility.Visible;
        DisplayOfferButton.IsEnabled = driverReady;
        DisplayStopButton.Visibility = host.Sharing ? Visibility.Visible : Visibility.Collapsed;
    }

    // Pointer

    /// Tells the pointer engine which computers it may reach: the trusted computers whose pointer is not
    /// turned off on their page. The chosen one in the Screen menu is the target.
    private void SyncPointer()
    {
        var computers = model.Devices
            .Where(device => device.Trust == TrustState.Trusted && !IsPhone(device.Platform))
            .Where(device => hub.Permissions.Allows(DevicePermissions.Kind.Pointer, device.DeviceId))
            .OrderBy(device => device.DeviceName, StringComparer.OrdinalIgnoreCase)
            .ToArray();
        pointerPeers.Clear();
        pointerPeers.AddRange(computers.Select(device => new PointerPeer { Id = device.DeviceId, Name = device.DeviceName }));
        var chosen = Chosen("screen")?.DeviceId;
        selectedPointer = chosen is Guid id && pointerPeers.Any(peer => peer.Id == id) ? id : null;
        // A computer taken out of the pointer leaves both ways: SetTrusted brings the pointer home from it.
        pointer.SetTrusted(pointerPeers.Select(peer => peer.Id));
        pointer.SetNaturalScroll(computers.Where(device => device.Platform == DevicePlatform.Macos).Select(device => device.DeviceId));
        var deviceKey = model.DevicePublicKey();
        if (deviceKey is { Length: 65 })
        {
            desktop.SetIdentity(deviceKey, model.AgreeUdp);
            display.Desktop.SetIdentity(deviceKey, model.AgreeUdp);
            pointer.SetCipher(deviceKey, model.AgreeUdp);
            desktop.Presence ??= model.PresenceId;
            desktop.Resolve ??= model.ResolvePresence;
            display.Desktop.Presence ??= model.PresenceId;
            display.Desktop.Resolve ??= model.ResolvePresence;
            pointer.Presence ??= model.PresenceId;
            pointer.Resolve ??= model.ResolvePresence;
        }

        pointer.SetHosts(computers
            .Where(device => !string.IsNullOrWhiteSpace(device.Lan?.Host))
            .Select(device => (device.DeviceId, device.Lan!.Host!)));
        pointer.SetTarget(selectedPointer);
        if (windowReady && model.LocalId != Guid.Empty)
        {
            pointer.SetEnabled(PointerEnabled.IsOn, model.LocalId, model.DeviceName);
            pointer.SetKeyboard(PointerEnabled.IsOn && KeyboardEnabled.IsOn);
        }

        ShowPointerPanel();
    }

    private void ShowPointerPanel()
    {
        var on = PointerEnabled.IsOn;
        KeyboardRow.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        PointerOffNote.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
        PointerAwayNote.Visibility = on && pointerAway ? Visibility.Visible : Visibility.Collapsed;
        var peer = pointerPeers.FirstOrDefault(item => item.Id == selectedPointer);
        var chosen = Chosen("screen");
        if (!on)
        {
            PointerHint.Text = "";
        }
        else if (chosen is null)
        {
            PointerHint.Text = L.T("Add a device on the Devices page. The pointer can then leave this screen.");
        }
        else if (peer is null)
        {
            PointerHint.Text = L.F("The shared pointer is off for {0} on its page under Devices.", chosen.DeviceName);
        }
        else
        {
            PointerHint.Text = PointerStatus.Text(peer.Name, pointerFound.Contains(peer.Id), pointerSeen.Contains(peer.Id));
        }

        PointerHint.Visibility = PointerHint.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        RenderArrangement(chosen?.DeviceName);
    }

    private static string PointerSidePath() => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "shared-pointer-side.txt");

    /// The file holds the side on its first line and the stamp of that choice on the second.
    private void LoadPointerSide()
    {
        try
        {
            var lines = File.Exists(PointerSidePath()) ? File.ReadAllLines(PointerSidePath()) : [];
            pointerSide = PointerSides.Parse(lines.FirstOrDefault());
            pointerSideStamp = lines.Length > 1 && uint.TryParse(lines[1].Trim(), out var stamp) ? stamp : 0;
        }
        catch (Exception)
        {
            pointerSide = PointerSide.Automatic;
            pointerSideStamp = 0;
        }

        pointer.SetSide(pointerSide);
        // The place travels in the presence message, so it reaches the other computer while the pointer is off too.
        hub.DecoratePresence = (state, id) =>
        {
            if (pointerSideStamp > 0 && PlaceReceivers().Contains(id))
            {
                state.PointerSide = pointerSide.Wire();
                state.PointerStamp = pointerSideStamp;
            }
        };
        hub.PresenceHeard += (id, state) =>
        {
            if (state.PointerSide is { } side && state.PointerStamp is uint stamp && (selectedPointer is null || selectedPointer == id)
                && new PointerPlace(pointerSide, pointerSideStamp).Heard(PointerSides.Parse(side), stamp) is { } next)
            {
                AdoptPlace(next);
            }
        };
    }

    /// The computers that hear where this PC keeps them: the one the pointer goes to, or every computer
    /// of the pointer while none is chosen.
    private IReadOnlyCollection<Guid> PlaceReceivers() =>
        selectedPointer is Guid chosen ? [chosen] : pointerPeers.Select(peer => peer.Id).ToArray();

    private void SavePointerSide()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(PointerSidePath())!);
            File.WriteAllLines(PointerSidePath(), [pointerSide.Wire(), pointerSideStamp.ToString(System.Globalization.CultureInfo.InvariantCulture)]);
        }
        catch (Exception)
        {
        }
    }

    /// The other computer was placed later than here: show its choice, mirrored, without sending it back as new.
    private void AdoptPlace(PointerPlace place)
    {
        if (place.Stamp <= pointerSideStamp)
        {
            return;
        }

        pointerSide = place.Side;
        pointerSideStamp = place.Stamp;
        SavePointerSide();
        fillingSide = true;
        PointerSideBox.SelectedIndex = (int)pointerSide;
        fillingSide = false;
        pointer.SetSide(pointerSide);
        ShowPointerPanel();
    }

    /// Arrangement › Other computer stands: Find out myself, On the left, or On the right. The items are
    /// put into the app language here: a ComboBox draws its items itself.
    private void BuildPointerSideBox()
    {
        fillingSide = true;
        PointerSideBox.Items.Clear();
        foreach (var (side, name) in new[] { (PointerSide.Automatic, "Find out myself"), (PointerSide.Left, "On the left"), (PointerSide.Right, "On the right") })
        {
            PointerSideBox.Items.Add(new ComboBoxItem { Content = L.T(name), Tag = side.Wire() });
        }

        PointerSideBox.SelectedIndex = (int)pointerSide;
        fillingSide = false;
    }

    private void PointerSideChanged(object sender, SelectionChangedEventArgs e)
    {
        if (fillingSide || PointerSideBox.SelectedItem is not ComboBoxItem { Tag: string wire })
        {
            return;
        }

        var picked = PointerSides.Parse(wire);
        if (picked == pointerSide)
        {
            return;
        }

        pointerSide = picked;
        pointerSideStamp = PointerPlace.Now();
        pointer.SetSide(pointerSide);
        SavePointerSide();
        hub.RepeatPresence(PlaceReceivers());
        ShowPointerPanel();
    }

    /// The picture of the screens: this PC in the middle and the other computer on its side, or on both
    /// sides, faded, while Nexus finds out by itself.
    private void RenderArrangement(string? other)
    {
        var name = other ?? L.T("Other computer");
        PointerSideNote.Text = L.T(pointerSide == PointerSide.Automatic
            ? "The pointer goes to the other computer from either side of this screen."
            : "The pointer goes to the other computer only from this side. The other edge stays an edge.");
        LeftScreenText.Text = pointerSide == PointerSide.Right ? "" : name;
        RightScreenText.Text = pointerSide == PointerSide.Left ? "" : name;
        var strong = ThemeBrush.Get("AccentFillColorDefaultBrush");
        var faint = ThemeBrush.Get("ControlStrongStrokeColorDefaultBrush");
        LeftScreen.BorderBrush = pointerSide == PointerSide.Left ? strong : faint;
        RightScreen.BorderBrush = pointerSide == PointerSide.Right ? strong : faint;
        LeftScreen.Opacity = pointerSide == PointerSide.Right ? 0.35 : 1;
        RightScreen.Opacity = pointerSide == PointerSide.Left ? 0.35 : 1;
        LeftScreen.BorderThickness = new Thickness(pointerSide == PointerSide.Left ? 2 : 1.5);
        RightScreen.BorderThickness = new Thickness(pointerSide == PointerSide.Right ? 2 : 1.5);
    }

    // Clipboard

    /// The one line under the switch: the devices a copy goes to, without those whose clipboard is off on their page.
    private void SyncClipboard()
    {
        var names = model.Devices
            .Where(device => device.Trust == TrustState.Trusted && device.DeviceId != model.LocalId)
            .Where(device => hub.Permissions.Allows(DevicePermissions.Kind.Clipboard, device.DeviceId))
            .OrderBy(device => device.DeviceName, StringComparer.CurrentCultureIgnoreCase)
            .Select(device => device.DeviceName)
            .ToList();
        var on = ClipboardEnabled.IsOn;
        ClipboardOffNote.Visibility = on ? Visibility.Collapsed : Visibility.Visible;
        ClipboardPeersText.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        ClipboardPeersText.Text = names.Count == 0
            ? L.T("Add a device on the Devices page. A copy on this PC then goes to its clipboard.")
            : L.F("Syncs with {0}", JoinNames(names));
        clipboard.SetWatching(on);
    }

    /// "A", "A and B", "A, B and C", in the app language.
    private static string JoinNames(IReadOnlyList<string> names) => names.Count switch
    {
        0 => "",
        1 => names[0],
        _ => L.F("{0} and {1}", string.Join(", ", names.Take(names.Count - 1)), names[^1]),
    };

    private void ClipboardSearchChanged(AutoSuggestBox sender, AutoSuggestBoxTextChangedEventArgs args) => ShowClipboardHistory();

    /// The history as the search lets it show: text that holds the words; a photo only while the search is empty.
    private void ShowClipboardHistory()
    {
        var query = ClipboardSearch.Text.Trim();
        var wanted = clipboardHistory
            .Where(entry => query.Length == 0 || (entry.Text?.Contains(query, StringComparison.CurrentCultureIgnoreCase) ?? false))
            .ToList();
        if (!wanted.SequenceEqual(clipboardShown))
        {
            clipboardShown.Clear();
            foreach (var entry in wanted)
            {
                clipboardShown.Add(entry);
            }
        }

        ClipboardClear.IsEnabled = clipboardHistory.Count > 0;
        ClipboardHistoryNote.Text = L.T(clipboardHistory.Count == 0 ? "Nothing copied yet." : "Nothing matches the search.");
        ClipboardHistoryNote.Visibility = clipboardShown.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }
}

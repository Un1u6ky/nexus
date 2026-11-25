using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Nexus.Localization;
using Nexus.Protocol;
using Nexus.RemoteAudio;

namespace Nexus.App;

/// Phone › Camera and sound, as on the Mac: one list of rows for the camera, the microphone, this PC's
/// sound on the phone, and the phone's sound here. A start that fails says why in red under its own row;
/// Start is never greyed out for a phone that is away, so a press can say what is missing.
public sealed partial class MainWindow
{
    const int LevelCount = 24;
    private readonly List<Border> levelBlocks = new();
    private string cameraError = "";
    private string microphoneError = "";
    private string streamError = "";
    private bool? cableInstalled;

    private void BuildLevelBlocks()
    {
        for (var index = 0; index < LevelCount; index++)
        {
            var block = new Border { Width = 6, Height = 6, CornerRadius = new CornerRadius(1) };
            levelBlocks.Add(block);
            LevelBlocks.Children.Add(block);
        }

        CameraPreviewSwitch.OnContent = L.T("Preview");
        CameraPreviewSwitch.OffContent = L.T("Preview");
        ShowMicrophoneLevel(0);
    }

    private void RenderMedia()
    {
        var chosen = Chosen("phone");
        MediaEmpty.Visibility = chosen is null ? Visibility.Visible : Visibility.Collapsed;
        // The section's phone is the one the camera and the microphone open, unless one of them is live.
        if (chosen is not null && phone.CameraConnection == "Not connected" && phone.AudioConnection == "Not connected")
        {
            if (phone.CameraSelection != chosen.DeviceId)
            {
                phone.SelectCamera(chosen.DeviceId);
            }

            if (phone.AudioSelection != chosen.DeviceId)
            {
                phone.SelectAudio(chosen.DeviceId);
            }
        }

        // Camera
        var cameraOn = phone.CameraConnection == "Connected";
        CameraStateText.Text = cameraOn
            ? L.F("On · {0}×{1} · {2} fps", phone.CameraWidth, phone.CameraHeight, phone.CameraFps)
            : L.T(phone.CameraConnection == "Connecting" ? "Connecting" : "Off");
        var cameraRunning = phone.CameraConnection != "Not connected";
        CameraStartButton.Visibility = cameraRunning ? Visibility.Collapsed : Visibility.Visible;
        CameraStopButton.Visibility = cameraRunning ? Visibility.Visible : Visibility.Collapsed;
        CameraPreviewSwitch.IsEnabled = cameraOn;
        var cameraLine = cameraError.Length > 0 ? cameraError : L.T(phone.CameraFailure);
        CameraNotice.Text = cameraLine;
        CameraNotice.Visibility = cameraLine.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        CameraHost.Visibility = cameraOn && cameraPreview ? Visibility.Visible : Visibility.Collapsed;
        if (cameraOn)
        {
            cameraLive = true;
            PlaceCamera();
        }
        else if (cameraLive)
        {
            cameraLive = false;
            camera.Reset();
        }

        // Microphone
        cableInstalled ??= SystemMicrophone.CableInstalled();
        var audioOn = phone.AudioConnection == "Connected";
        var input = phone.Sound.SystemInput;
        MicrophoneStateText.Text = audioOn
            ? input.Length > 0 ? $"{L.F("On · {0} Hz", phone.SampleRate)} · {L.F("System input: {0}", input)}" : L.F("On · {0} Hz", phone.SampleRate)
            : cableInstalled == false
                ? L.T("No virtual microphone is installed. The sound plays through the speakers.")
                : L.T(phone.AudioConnection == "Connecting" ? "Connecting" : "Off");
        CableInstallButton.Visibility = cableInstalled == false ? Visibility.Visible : Visibility.Collapsed;
        var audioRunning = phone.AudioConnection != "Not connected";
        MicrophoneStartButton.Visibility = audioRunning ? Visibility.Collapsed : Visibility.Visible;
        MicrophoneStopButton.Visibility = audioRunning ? Visibility.Visible : Visibility.Collapsed;
        var microphoneLine = microphoneError.Length > 0 ? microphoneError : L.T(phone.AudioFailure);
        MicrophoneNotice.Text = microphoneLine;
        MicrophoneNotice.Visibility = microphoneLine.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        LevelBlocks.Visibility = audioOn ? Visibility.Visible : Visibility.Collapsed;

        // This PC's sound on the phone, and the phone's sound here.
        var streaming = hub.Streaming;
        var playingName = hub.Peers(FeatureName.MediaStreaming, true).FirstOrDefault(peer => peer.Id == streaming.Playing)?.Name ?? L.T("the phone");
        StreamText.Text = streaming.Playing is null ? L.T("The phone and its headphones work as a speaker.") : L.F("Playing on {0}", playingName);
        StreamPlayButton.Visibility = streaming.Playing is null ? Visibility.Visible : Visibility.Collapsed;
        StreamStopButton.Visibility = streaming.Playing is null ? Visibility.Collapsed : Visibility.Visible;
        var streamLine = streamError.Length > 0 ? streamError : streaming.Status is { Length: > 0 } status ? L.T(status) : "";
        StreamNotice.Text = streamLine;
        StreamNotice.Visibility = streamLine.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (StreamMute.IsOn != streaming.MuteHere)
        {
            StreamMute.IsOn = streaming.MuteHere;
        }

        HearingText.Text = streaming.Hearing is string from ? L.F("Playing the sound of {0}", from) : L.T("Nothing is playing from a phone.");
        HearingStopButton.Visibility = streaming.Hearing is null ? Visibility.Collapsed : Visibility.Visible;
        HearingNotice.Text = streaming.HearingStatus is { Length: > 0 } hearing ? L.T(hearing) : "";
        HearingNotice.Visibility = HearingNotice.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    /// Why the section's phone cannot start now, or null when it can.
    private string? PhoneAway()
    {
        var chosen = Chosen("phone");
        if (chosen is null)
        {
            return L.T("Add a device on the Devices page first.");
        }

        if (!chosen.Online || string.IsNullOrEmpty(chosen.Lan?.Host) || chosen.Lan?.Port is not > 0)
        {
            return L.T("The phone is not on this network.");
        }

        return null;
    }

    private void StartCamera(object sender, RoutedEventArgs e)
    {
        cameraError = PhoneAway() ?? "";
        if (cameraError.Length == 0)
        {
            phone.SelectCamera(Chosen("phone")!.DeviceId);
            phone.StartCamera();
            cameraError = phone.Notice.Length > 0 ? L.T(phone.Notice) : "";
        }

        Render();
    }

    private void StopCamera(object sender, RoutedEventArgs e)
    {
        cameraError = "";
        phone.StopCamera();
    }

    private void StartMicrophone(object sender, RoutedEventArgs e)
    {
        microphoneError = PhoneAway() ?? "";
        if (microphoneError.Length == 0)
        {
            phone.SelectAudio(Chosen("phone")!.DeviceId);
            phone.StartAudio();
            microphoneError = phone.Notice.Length > 0 ? L.T(phone.Notice) : "";
        }

        Render();
    }

    private void StopMicrophone(object sender, RoutedEventArgs e)
    {
        microphoneError = "";
        phone.StopAudio();
    }

    // The preview in this window is off until asked for. The camera keeps running for apps that use Nexus Camera.
    private void CameraPreviewToggled(object sender, RoutedEventArgs e)
    {
        if (!windowReady || cameraPreview == CameraPreviewSwitch.IsOn)
        {
            return;
        }

        cameraPreview = CameraPreviewSwitch.IsOn;
        camera.SetPreview(cameraPreview);
        Render();
    }

    /// Opens the page of the virtual microphone: Nexus has no microphone driver of its own on Windows.
    private async void InstallCable(object sender, RoutedEventArgs e)
    {
        try
        {
            await Windows.System.Launcher.LaunchUriAsync(new Uri(SystemMicrophone.CablePage));
        }
        catch (Exception)
        {
        }

        // Checked again the next time the page shows, after the cable is installed.
        cableInstalled = null;
    }

    private void StreamPlay(object sender, RoutedEventArgs e)
    {
        streamError = PhoneAway() ?? "";
        var chosen = Chosen("phone");
        if (streamError.Length == 0 && chosen is not null)
        {
            if (hub.Peers(FeatureName.MediaStreaming, true).All(peer => peer.Id != chosen.DeviceId))
            {
                streamError = L.F("{0} cannot play this PC's sound.", chosen.DeviceName);
            }
            else
            {
                hub.Streaming.Phone = chosen.DeviceId;
                hub.Streaming.Start(chosen.DeviceId);
            }
        }

        Render();
    }

    private void StreamStop(object sender, RoutedEventArgs e)
    {
        streamError = "";
        hub.Streaming.Stop();
    }

    private void StreamMuteToggled(object sender, RoutedEventArgs e)
    {
        if (windowReady && hub.Streaming.MuteHere != StreamMute.IsOn)
        {
            hub.Streaming.MuteHere = StreamMute.IsOn;
        }
    }

    private void HearingStop(object sender, RoutedEventArgs e) => hub.Streaming.StopHearing();

    /// The level as a row of small squares: green, then orange near the top, red when it clips.
    private void ShowMicrophoneLevel(double level)
    {
        microphoneLevel = Math.Clamp(level, 0, 1);
        var lit = (int)Math.Round(microphoneLevel * LevelCount);
        for (var index = 0; index < levelBlocks.Count; index++)
        {
            levelBlocks[index].Background = index >= lit
                ? (Brush)Application.Current.Resources["ControlFillColorSecondaryBrush"]
                : index < LevelCount * 2 / 3
                    ? (Brush)Application.Current.Resources["SystemFillColorSuccessBrush"]
                    : index < LevelCount * 7 / 8
                        ? (Brush)Application.Current.Resources["SystemFillColorCautionBrush"]
                        : (Brush)Application.Current.Resources["SystemFillColorCriticalBrush"];
        }
    }
}

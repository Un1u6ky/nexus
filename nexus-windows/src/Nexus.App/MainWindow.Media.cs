using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Nexus.Localization;
using Nexus.Protocol;
using Nexus.RemoteAudio;

namespace Nexus.App;

/// Media, as on the Mac: one tab at a time — this PC's sound on the other device and the other device's
/// sound here, the other device's camera, or its microphone into this PC. A trusted computer can also ask
/// this PC for its own camera or microphone; the rows then say "Sending to …". A start that fails says why
/// in red under its own row; Start is never greyed out for a device that is away, so a press can say what
/// is missing.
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
        var chosen = Chosen("media");
        MediaEmpty.Visibility = chosen is null && !phone.SendingCamera && !phone.SendingMicrophone ? Visibility.Visible : Visibility.Collapsed;
        // The section's device is the one the camera and the microphone open, unless one of them is live
        // or this PC is sending its own.
        if (chosen is not null && !phone.SendingCamera && !phone.SendingMicrophone
            && phone.CameraConnection == "Not connected" && phone.AudioConnection == "Not connected")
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

        // One tab at a time, as on the Mac: Sound, Camera, or Microphone.
        var showCamera = mode == "camera";
        var showMicrophone = mode == "microphone";
        var showSound = mode == "sound";
        CameraRow.Visibility = showCamera ? Visibility.Visible : Visibility.Collapsed;
        MicrophoneRow.Visibility = showMicrophone ? Visibility.Visible : Visibility.Collapsed;
        StreamRow.Visibility = StreamMuteRow.Visibility = HearingRow.Visibility = showSound ? Visibility.Visible : Visibility.Collapsed;
        var otherMedia = mode == "camera" ? "microphone" : mode == "microphone" ? "camera" : "";
        MediaSessionNote.Visibility = otherMedia.Length > 0 && shell.PageEnabled(otherMedia) ? Visibility.Visible : Visibility.Collapsed;

        // Camera
        var cameraPending = phone.CameraPending;
        var cameraOn = phone.CameraConnection == "Connected" && !cameraPending;
        if (phone.SendingCamera)
        {
            CameraStateText.Text = L.F("Sending to {0}", SendingName());
            CameraStartButton.Visibility = Visibility.Collapsed;
            CameraStopButton.Visibility = Visibility.Visible;
            CameraPreviewSwitch.IsEnabled = false;
        }
        else
        {
            CameraStateText.Text = cameraOn
                ? L.F("On · {0}×{1} · {2} fps", phone.CameraWidth, phone.CameraHeight, phone.CameraFps)
                : L.T(cameraPending || phone.CameraConnection == "Connecting" ? "Connecting" : "Off");
            var cameraRunning = cameraPending || phone.CameraConnection != "Not connected";
            CameraStartButton.Visibility = cameraRunning ? Visibility.Collapsed : Visibility.Visible;
            CameraStopButton.Visibility = cameraRunning ? Visibility.Visible : Visibility.Collapsed;
            CameraPreviewSwitch.IsEnabled = cameraOn;
        }

        var cameraNotice = cameraError.Length > 0 ? cameraError
            : phone.CameraDirectNotice.Length > 0 ? L.T(phone.CameraDirectNotice)
            : L.T(phone.CameraSendingNotice);
        CameraNotice.Text = cameraNotice;
        CameraNotice.Visibility = cameraNotice.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        CameraHost.Visibility = showCamera && cameraOn && cameraPreview && !phone.SendingCamera ? Visibility.Visible : Visibility.Collapsed;
        if (cameraOn && !phone.SendingCamera)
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
        var audioPending = phone.AudioPending;
        var audioOn = phone.AudioConnection == "Connected" && !audioPending;
        var input = phone.Sound.SystemInput;
        if (phone.SendingMicrophone)
        {
            MicrophoneStateText.Text = L.F("Sending to {0}", SendingName());
            MicrophoneStartButton.Visibility = Visibility.Collapsed;
            MicrophoneStopButton.Visibility = Visibility.Visible;
        }
        else
        {
            MicrophoneStateText.Text = audioOn
                ? input.Length > 0 ? $"{L.F("On · {0} Hz", phone.SampleRate)} · {L.F("System input: {0}", input)}" : L.F("On · {0} Hz", phone.SampleRate)
                : audioPending || phone.AudioConnection == "Connecting"
                    ? L.T("Connecting")
                    : cableInstalled == false
                        ? L.T("No virtual microphone is installed. The sound plays through the speakers.")
                        : L.T("Off");
            var audioRunning = audioPending || phone.AudioConnection != "Not connected";
            MicrophoneStartButton.Visibility = audioRunning ? Visibility.Collapsed : Visibility.Visible;
            MicrophoneStopButton.Visibility = audioRunning ? Visibility.Visible : Visibility.Collapsed;
        }

        var microphoneNotice = microphoneError.Length > 0 ? microphoneError
            : phone.MicrophoneDirectNotice.Length > 0 ? L.T(phone.MicrophoneDirectNotice)
            : L.T(phone.MicrophoneSendingNotice);
        MicrophoneNotice.Text = microphoneNotice;
        MicrophoneNotice.Visibility = microphoneNotice.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        LevelBlocks.Visibility = audioOn && !phone.SendingMicrophone ? Visibility.Visible : Visibility.Collapsed;

        // This PC's sound on the other device, and the other device's sound here.
        var streaming = hub.Streaming;
        StreamTitle.Text = L.F("PC sound → {0}", chosen?.DeviceName ?? L.T("the other device"));
        StreamMuteTitle.Text = L.F("Mute this PC while {0} plays", chosen?.DeviceName ?? L.T("the other device"));
        HearingTitle.Text = L.F("{0} sound → PC", streaming.Hearing ?? chosen?.DeviceName ?? L.T("The other device"));
        var playingName = hub.Peers(FeatureName.MediaStreaming).FirstOrDefault(peer => peer.Id == streaming.Playing)?.Name ?? L.T("the other device");
        StreamText.Text = streaming.Playing is null
            ? chosen is not null && IsPhone(chosen.Platform) ? L.T("The phone and its headphones work as a speaker.") : L.T("The other device and its headphones work as a speaker.")
            : L.F("Playing on {0}", playingName);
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

    /// The device this PC sends its camera or microphone to, by name.
    private string SendingName()
    {
        if (phone.SendingTo is Guid id && model.Devices.FirstOrDefault(device => device.DeviceId == id) is { } device)
        {
            return device.DeviceName;
        }

        return L.T("the other device");
    }

    /// Why the section's device cannot start now, or null when it can.
    private string? PhoneAway()
    {
        var chosen = Chosen("media");
        if (chosen is null)
        {
            return L.T("Add a device on the Devices page first.");
        }

        if (!chosen.Online || string.IsNullOrEmpty(chosen.Lan?.Host) || chosen.Lan?.Port is not > 0)
        {
            return IsPhone(chosen.Platform)
                ? L.T("The phone is not on this network.")
                : L.F("{0} is not on this network.", chosen.DeviceName);
        }

        return null;
    }

    private void StartCamera(object sender, RoutedEventArgs e)
    {
        cameraError = "";
        var chosen = Chosen("media");
        if (chosen is null)
        {
            cameraError = L.T("Add a device on the Devices page first.");
        }
        else if (chosen.Online && phone.CanDirectMedia(chosen, "camera")
                 && (string.IsNullOrEmpty(chosen.Lan?.Host) || chosen.Lan?.Port is not > 0))
        {
            phone.SelectCamera(chosen.DeviceId);
            phone.StartCamera();
            cameraError = phone.Notice.Length > 0 ? L.T(phone.Notice) : "";
        }
        else
        {
            cameraError = PhoneAway() ?? "";
            if (cameraError.Length == 0)
            {
                phone.SelectCamera(chosen.DeviceId);
                phone.StartCamera();
                cameraError = phone.Notice.Length > 0 ? L.T(phone.Notice) : "";
            }
        }

        Render();
    }

    private void StopCamera(object sender, RoutedEventArgs e)
    {
        cameraError = "";
        if (phone.SendingCamera)
        {
            phone.StopSending(camera: true);
        }
        else
        {
            phone.StopCamera();
        }
    }

    private void StartMicrophone(object sender, RoutedEventArgs e)
    {
        microphoneError = "";
        var chosen = Chosen("media");
        if (chosen is null)
        {
            microphoneError = L.T("Add a device on the Devices page first.");
        }
        else if (chosen.Online && phone.CanDirectMedia(chosen, "microphone")
                 && (string.IsNullOrEmpty(chosen.Lan?.Host) || chosen.Lan?.Port is not > 0))
        {
            phone.SelectAudio(chosen.DeviceId);
            phone.StartAudio();
            microphoneError = phone.Notice.Length > 0 ? L.T(phone.Notice) : "";
        }
        else
        {
            microphoneError = PhoneAway() ?? "";
            if (microphoneError.Length == 0)
            {
                phone.SelectAudio(chosen.DeviceId);
                phone.StartAudio();
                microphoneError = phone.Notice.Length > 0 ? L.T(phone.Notice) : "";
            }
        }

        Render();
    }

    private void StopMicrophone(object sender, RoutedEventArgs e)
    {
        microphoneError = "";
        if (phone.SendingMicrophone)
        {
            phone.StopSending(camera: false);
        }
        else
        {
            phone.StopAudio();
        }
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

    private void StreamPlay(object sender, RoutedEventArgs e)
    {
        streamError = PhoneAway() ?? "";
        var chosen = Chosen("media");
        if (streamError.Length == 0 && chosen is not null)
        {
            if (hub.Peers(FeatureName.MediaStreaming).All(peer => peer.Id != chosen.DeviceId))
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
                ? ThemeBrush.Get("ControlFillColorSecondaryBrush")
                : index < LevelCount * 2 / 3
                    ? ThemeBrush.Get("SystemFillColorSuccessBrush")
                    : index < LevelCount * 7 / 8
                        ? ThemeBrush.Get("SystemFillColorCautionBrush")
                        : ThemeBrush.Get("SystemFillColorCriticalBrush");
        }
    }
}

using Nexus.DeviceDiscovery;
using Nexus.Pairing;
using Nexus.Protocol;
using Nexus.RemoteAudio;
using Nexus.RemoteCamera;

namespace Nexus.App;

public sealed class PhoneMedia : IDisposable
{
    readonly SessionModel model;
    readonly Microsoft.UI.Dispatching.DispatcherQueue dispatcher;
    bool cameraWanted;
    bool audioWanted;
    string? mediaHost;
    int mediaPort;

    public PhoneMedia(SessionModel model, Microsoft.UI.Dispatching.DispatcherQueue dispatcher)
    {
        this.model = model;
        this.dispatcher = dispatcher;
        Sound = new MicrophonePlayback();
    }

    public MicrophonePlayback Sound { get; }
    public int CameraWidth { get; private set; }
    public int CameraHeight { get; private set; }
    public int CameraFps { get; private set; }
    public int SampleRate { get; private set; }
    public event Action<byte[], bool, ulong>? VideoFrame;
    public Guid? CameraSelection { get; private set; }
    public Guid? AudioSelection { get; private set; }
    public string CameraConnection { get; private set; } = "Not connected";
    public string AudioConnection { get; private set; } = "Not connected";
    public string CameraState { get; private set; } = "Off";
    public string MicrophoneState { get; private set; } = "Off";
    public string Notice { get; private set; } = "";
    /// Why the phone did not start the camera or the microphone it was asked for, in English, or empty.
    /// The phone says the reason on its own screen; this PC only learns that the stream came without it.
    public string CameraFailure { get; private set; } = "";
    public string AudioFailure { get; private set; } = "";
    public event Action? Changed;

    public IReadOnlyList<NearbyDevice> Phones => model.Devices.Where(device =>
        device.Trust == TrustState.Trusted
        && (device.Platform == DevicePlatform.Ios || device.Platform == DevicePlatform.Android)
        && device.Online
        && !string.IsNullOrEmpty(device.Lan?.Host)
        && device.Lan?.Port is > 0).ToList();

    public bool CanStartCamera => Target(CameraSelection) is not null && CameraConnection is not "Connecting" and not "Connected";
    public bool CanStopCamera => CameraConnection != "Not connected";
    public bool CanStartAudio => Target(AudioSelection) is not null && AudioConnection is not "Connecting" and not "Connected";
    public bool CanStopAudio => AudioConnection != "Not connected";

    public void SelectCamera(Guid id)
    {
        CameraSelection = id;
        Changed?.Invoke();
    }

    public void SelectAudio(Guid id)
    {
        AudioSelection = id;
        Changed?.Invoke();
    }

    public void StartCamera()
    {
        var phone = Target(CameraSelection);
        if (phone?.Lan?.Host is not string host || phone.Lan.Port is not int port || port <= 0)
        {
            return;
        }

        CameraSelection = phone.DeviceId;
        CameraFailure = "";
        if (audioWanted)
        {
            AudioSelection = phone.DeviceId;
        }

        cameraWanted = true;
        mediaHost = host;
        mediaPort = port;
        Reconcile();
        Changed?.Invoke();
    }

    public void StopCamera()
    {
        cameraWanted = false;
        CameraWidth = 0;
        CameraHeight = 0;
        CameraConnection = "Not connected";
        CameraState = "Off";
        Reconcile();
        Changed?.Invoke();
    }

    public void StartAudio()
    {
        var phone = Target(AudioSelection);
        if (phone?.Lan?.Host is not string host || phone.Lan.Port is not int port || port <= 0)
        {
            return;
        }

        AudioSelection = phone.DeviceId;
        AudioFailure = "";
        if (cameraWanted)
        {
            CameraSelection = phone.DeviceId;
        }

        audioWanted = true;
        mediaHost = host;
        mediaPort = port;
        Reconcile();
        Changed?.Invoke();
    }

    public void StopAudio()
    {
        audioWanted = false;
        Sound.Reset();
        AudioConnection = "Not connected";
        MicrophoneState = "Off";
        Reconcile();
        Changed?.Invoke();
    }

    public void Apply(NexusMedia media)
    {
        switch (media)
        {
            case NexusMedia.Video video:
                VideoFrame?.Invoke(video.Bytes, video.Keyframe, video.TimestampUs);
                return;
            case NexusMedia.Audio audio:
                Sound.Push(audio.Bytes);
                return;
            case NexusMedia.StreamOpened or NexusMedia.StreamAudio or NexusMedia.StreamStopped:
                // The sound stream belongs to Sound on phone (FeatureHub), not to the camera and microphone.
                return;
            default:
                dispatcher.TryEnqueue(() => ApplyControl(media));
                return;
        }
    }

    public void Dispose()
    {
        try
        {
            model.StopMedia();
        }
        catch (Exception)
        {
        }

        Sound.Dispose();
    }

    void ApplyControl(NexusMedia media)
    {
        switch (media)
        {
            case NexusMedia.Ready ready:
                if (ready.Width > 0 && ready.Height > 0)
                {
                    CameraConnection = "Connected";
                    CameraWidth = (int)ready.Width;
                    CameraHeight = (int)ready.Height;
                    CameraFps = (int)ready.Fps;
                    CameraState = $"On · {ready.Width}×{ready.Height} · {ready.Fps} fps";
                    Notice = "";
                }
                else if (cameraWanted)
                {
                    CameraFailure = "The phone could not start its camera. It says why on its screen.";
                    cameraWanted = false;
                    CameraWidth = 0;
                    CameraHeight = 0;
                    CameraConnection = "Not connected";
                    CameraState = "Off";
                }

                if (ready.SampleRate > 0 && ready.Channels > 0)
                {
                    AudioConnection = "Connected";
                    SampleRate = (int)ready.SampleRate;
                    MicrophoneState = $"On · {ready.SampleRate} Hz";
                    Notice = "";
                    _ = Sound.StartAsync();
                }
                else if (audioWanted)
                {
                    AudioFailure = "The phone could not start its microphone. It says why on its screen.";
                    audioWanted = false;
                    Sound.Reset();
                    AudioConnection = "Not connected";
                    MicrophoneState = "Off";
                }

                break;
            case NexusMedia.Stopped:
                cameraWanted = false;
                audioWanted = false;
                mediaHost = null;
                CameraWidth = 0;
                CameraHeight = 0;
                Sound.Reset();
                CameraConnection = "Not connected";
                AudioConnection = "Not connected";
                CameraState = "Off";
                MicrophoneState = "Off";
                break;
        }

        Changed?.Invoke();
    }

    void Reconcile()
    {
        if ((!cameraWanted && !audioWanted) || string.IsNullOrEmpty(mediaHost) || mediaPort <= 0)
        {
            mediaHost = null;
            model.StopMedia();
            return;
        }

        if (cameraWanted && CameraConnection == "Not connected")
        {
            CameraConnection = "Connecting";
            CameraState = "Off";
        }

        if (audioWanted && AudioConnection == "Not connected")
        {
            AudioConnection = "Connecting";
            MicrophoneState = "Off";
        }

        try
        {
            model.OpenMedia(
                mediaHost,
                mediaPort,
                cameraWanted,
                audioWanted,
                cameraWanted ? 1920 : 0,
                cameraWanted ? 1080 : 0,
                cameraWanted ? 60 : 0);
            Notice = "";
        }
        catch (Exception exception)
        {
            if (CameraConnection == "Connecting")
            {
                cameraWanted = false;
                CameraConnection = "Not connected";
            }

            if (AudioConnection == "Connecting")
            {
                audioWanted = false;
                AudioConnection = "Not connected";
            }

            Notice = exception is NexusException nexus ? nexus.UserMessage : "The phone media could not start.";
        }
    }

    NearbyDevice? Target(Guid? selected)
    {
        var phones = Phones;
        if (selected is Guid id)
        {
            var match = phones.FirstOrDefault(item => item.DeviceId == id);
            if (match is not null)
            {
                return match;
            }
        }

        return phones.Count == 1 ? phones[0] : null;
    }
}

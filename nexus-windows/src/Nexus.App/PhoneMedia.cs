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
    Guid? pendingDirect;
    bool pendingCamera;
    bool pendingAudio;
    int directGeneration;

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
    /// True while an incoming camera/microphone session belongs to Nexus Web's relay to another PC:
    /// that session carries the browser's frames, so it must not start this PC's own camera.
    public Func<Guid?, bool>? IsRelayOpen { get; set; }
    public string CameraConnection { get; private set; } = "Not connected";
    public string AudioConnection { get; private set; } = "Not connected";
    public string CameraState { get; private set; } = "Off";
    public string MicrophoneState { get; private set; } = "Off";
    public string Notice { get; private set; } = "";
    /// Why a camera or microphone start through Nexus Direct stopped.
    public string CameraDirectNotice { get; private set; } = "";
    public string MicrophoneDirectNotice { get; private set; } = "";
    public bool CameraPending => pendingDirect is Guid id && id == CameraSelection && pendingCamera;
    public bool AudioPending => pendingDirect is Guid id && id == AudioSelection && pendingAudio;
    public event Action? Changed;

    /// This PC is sending its own camera to the device that opened the session.
    public bool SendingCamera { get; private set; }
    /// This PC is sending its own microphone to the device that opened the session.
    public bool SendingMicrophone { get; private set; }
    /// The device this PC sends its camera or microphone to, when it named itself.
    public Guid? SendingTo { get; private set; }
    /// Why this PC's own camera did not start, shown under its row.
    public string CameraSendingNotice { get; private set; } = "";
    /// Why this PC's own microphone did not start, shown under its row.
    public string MicrophoneSendingNotice { get; private set; } = "";

    volatile LocalCameraCapture? localCamera;
    volatile MicrophoneCapture? localMicrophone;
    (int Width, int Height, int Fps)? pendingVideo;
    bool localAudioReady;

    static bool IsPhoneDevice(NearbyDevice device) => device.Platform is DevicePlatform.Ios or DevicePlatform.Android;

    /// Devices whose camera or microphone this PC can take: phones always, and computers that announced
    /// they can send their own (`camera` / `microphone`), as a Mac or another PC does.
    public IReadOnlyList<NearbyDevice> MediaTargets(string capability) => model.Devices.Where(device =>
        device.Trust == TrustState.Trusted
        && device.DeviceId != model.LocalId
        && device.Online
        && !string.IsNullOrEmpty(device.Lan?.Host)
        && device.Lan?.Port is > 0
        && (IsPhoneDevice(device) || device.Capabilities.Contains(new Capability(capability)))).ToList();

    public IReadOnlyList<NearbyDevice> Phones => MediaTargets("camera");

    public bool CanDirectMedia(NearbyDevice device, string capability) =>
        model.DirectAvailable
        && device.Trust == TrustState.Trusted
        && device.Online
        && device.DeviceId != model.LocalId
        && device.CanTryDirect
        && (IsPhoneDevice(device) || device.Capabilities.Contains(new Capability(capability)));

    public bool CanStartCamera => Target(CameraSelection, "camera") is not null && CameraConnection is not "Connecting" and not "Connected" && !SendingCamera;
    public bool CanStopCamera => CameraConnection != "Not connected";
    public bool CanStartAudio => Target(AudioSelection, "microphone") is not null && AudioConnection is not "Connecting" and not "Connected" && !SendingMicrophone;
    public bool CanStopAudio => AudioConnection != "Not connected";

    public void SelectCamera(Guid id)
    {
        if (pendingDirect is Guid active && active != id) ClearPending();
        CameraSelection = id;
        CameraDirectNotice = "";
        Changed?.Invoke();
    }

    public void SelectAudio(Guid id)
    {
        if (pendingDirect is Guid active && active != id) ClearPending();
        AudioSelection = id;
        MicrophoneDirectNotice = "";
        Changed?.Invoke();
    }

    public void StartCamera()
    {
        if (CameraPending)
        {
            return;
        }

        var phone = Target(CameraSelection, "camera");
        if (phone?.Lan?.Host is string host && phone.Lan.Port is int port && port > 0)
        {
            CameraSelection = phone.DeviceId;
            if (audioWanted)
            {
                AudioSelection = phone.DeviceId;
            }

            cameraWanted = true;
            mediaHost = host;
            mediaPort = port;
            Reconcile();
            Changed?.Invoke();
            return;
        }

        var device = CameraSelection is Guid id ? model.Devices.FirstOrDefault(item => item.DeviceId == id) : null;
        if (device is not null && CanDirectMedia(device, "camera"))
        {
            BeginDirect(device.DeviceId, camera: true, audio: false);
        }
    }

    public void StopCamera()
    {
        if (CameraPending)
        {
            pendingCamera = false;
            CameraDirectNotice = "";
            if (pendingAudio)
            {
                Changed?.Invoke();
            }
            else
            {
                CancelPending();
            }
            return;
        }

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
        if (AudioPending)
        {
            return;
        }

        var phone = Target(AudioSelection, "microphone");
        if (phone?.Lan?.Host is string host && phone.Lan.Port is int port && port > 0)
        {
            AudioSelection = phone.DeviceId;
            if (cameraWanted)
            {
                CameraSelection = phone.DeviceId;
            }

            audioWanted = true;
            mediaHost = host;
            mediaPort = port;
            Reconcile();
            Changed?.Invoke();
            return;
        }

        var device = AudioSelection is Guid id ? model.Devices.FirstOrDefault(item => item.DeviceId == id) : null;
        if (device is not null && CanDirectMedia(device, "microphone"))
        {
            BeginDirect(device.DeviceId, camera: false, audio: true);
        }
    }

    public void StopAudio()
    {
        if (AudioPending)
        {
            pendingAudio = false;
            MicrophoneDirectNotice = "";
            if (pendingCamera)
            {
                Changed?.Invoke();
            }
            else
            {
                CancelPending();
            }
            return;
        }

        audioWanted = false;
        Sound.Reset();
        AudioConnection = "Not connected";
        MicrophoneState = "Off";
        Reconcile();
        Changed?.Invoke();
    }

    void ClearPending()
    {
        if (pendingDirect is null)
        {
            return;
        }

        directGeneration++;
        pendingDirect = null;
        pendingCamera = false;
        pendingAudio = false;
    }

    void CancelPending()
    {
        if (pendingDirect is null)
        {
            return;
        }

        ClearPending();
        Changed?.Invoke();
    }

    void BeginDirect(Guid id, bool camera, bool audio)
    {
        var device = model.Devices.FirstOrDefault(item => item.DeviceId == id);
        if (device is null || !model.DirectAvailable)
        {
            return;
        }

        if (pendingDirect is Guid active)
        {
            if (active != id)
            {
                return;
            }

            if (camera && !CanDirectMedia(device, "camera"))
            {
                return;
            }

            if (audio && !CanDirectMedia(device, "microphone"))
            {
                return;
            }

            if (camera)
            {
                pendingCamera = true;
                CameraDirectNotice = "";
            }

            if (audio)
            {
                pendingAudio = true;
                MicrophoneDirectNotice = "";
            }

            Changed?.Invoke();
            return;
        }

        if (camera && !CanDirectMedia(device, "camera"))
        {
            return;
        }

        if (audio && !CanDirectMedia(device, "microphone"))
        {
            return;
        }

        pendingDirect = id;
        pendingCamera = camera;
        pendingAudio = audio;
        if (camera)
        {
            CameraDirectNotice = "";
        }

        if (audio)
        {
            MicrophoneDirectNotice = "";
        }

        Notice = "";
        var token = ++directGeneration;
        Changed?.Invoke();
        _ = FinishDirectAsync(id, token);
    }

    async Task FinishDirectAsync(Guid id, int token)
    {
        var connected = Guid.Empty;
        try
        {
            connected = await model.OpenDirectRoute(id).ConfigureAwait(false);
        }
        catch (Exception)
        {
        }

        dispatcher.TryEnqueue(() =>
        {
            if (token != directGeneration || pendingDirect != id)
            {
                return;
            }

            var camera = pendingCamera;
            var audio = pendingAudio;
            ClearPending();
            if (connected == Guid.Empty || connected != id)
            {
                const string failed = "Nexus Direct could not connect. Check Bluetooth and Wi-Fi on both devices.";
                if (camera)
                {
                    CameraDirectNotice = failed;
                }

                if (audio)
                {
                    MicrophoneDirectNotice = failed;
                }

                Changed?.Invoke();
                return;
            }

            model.Refresh();
            var device = model.Devices.FirstOrDefault(item => item.DeviceId == id);
            if (device?.Lan?.Host is not string host || device.Lan.Port is not int port || port <= 0)
            {
                const string gone = "The device is no longer available for Nexus Direct.";
                if (camera)
                {
                    CameraDirectNotice = gone;
                }

                if (audio)
                {
                    MicrophoneDirectNotice = gone;
                }

                Changed?.Invoke();
                return;
            }

            if (camera)
            {
                if (audioWanted)
                {
                    AudioSelection = id;
                }

                cameraWanted = true;
                CameraSelection = id;
            }

            if (audio)
            {
                if (cameraWanted)
                {
                    CameraSelection = id;
                }

                audioWanted = true;
                AudioSelection = id;
            }

            mediaHost = host;
            mediaPort = port;
            Notice = "";
            Reconcile();
            Changed?.Invoke();
        });
    }

    /// Nexus Web sends a browser camera and microphone through another computer: open one media session
    /// to that PC and receive its picture and sound here, as this PC does for a phone's media.
    public void ReceiveWebMedia(Guid id, bool camera, bool microphone)
    {
        if (!camera && !microphone)
        {
            StopWebMedia(id);
            return;
        }

        var target = model.Devices.FirstOrDefault(item => item.DeviceId == id && item.Trust == TrustState.Trusted && item.Online);
        if (target?.Lan?.Host is not string host || target.Lan.Port is not int port || port <= 0)
        {
            return;
        }

        StopLocalCaptures();
        CameraSelection = id;
        AudioSelection = id;
        mediaHost = host;
        mediaPort = port;
        cameraWanted = camera;
        audioWanted = microphone;
        pendingVideo = null;
        localAudioReady = false;
        Sound.Reset();
        Notice = "";
        CameraWidth = 0;
        CameraHeight = 0;
        CameraFps = 0;
        CameraConnection = camera ? "Connecting" : "Not connected";
        AudioConnection = microphone ? "Connecting" : "Not connected";
        CameraState = "Off";
        MicrophoneState = "Off";
        try
        {
            model.OpenMedia(host, port, camera, microphone, camera ? 1920 : 0, camera ? 1080 : 0, camera ? 60 : 0);
        }
        catch (Exception exception)
        {
            cameraWanted = false;
            audioWanted = false;
            mediaHost = null;
            CameraConnection = "Not connected";
            AudioConnection = "Not connected";
            Notice = exception is NexusException nexus ? nexus.UserMessage : "The browser media could not start.";
        }

        Changed?.Invoke();
    }

    public void StopWebMedia(Guid id)
    {
        if (CameraSelection != id && AudioSelection != id)
        {
            return;
        }

        if (SendingCamera || SendingMicrophone || (!cameraWanted && !audioWanted && CameraConnection == "Not connected" && AudioConnection == "Not connected"))
        {
            return;
        }

        cameraWanted = false;
        audioWanted = false;
        mediaHost = null;
        pendingVideo = null;
        localAudioReady = false;
        Sound.Reset();
        CameraWidth = 0;
        CameraHeight = 0;
        CameraConnection = "Not connected";
        AudioConnection = "Not connected";
        CameraState = "Off";
        MicrophoneState = "Off";
        StopLocalCaptures();
        try
        {
            model.StopMedia();
        }
        catch (Exception)
        {
        }

        Changed?.Invoke();
    }

    public void Apply(NexusMedia media)
    {
        switch (media)
        {
            case NexusMedia.Video video:
                // The session has one direction: while this PC sends its own camera, nothing is taken.
                if (cameraWanted && !SendingCamera)
                {
                    VideoFrame?.Invoke(video.Bytes, video.Keyframe, video.TimestampUs);
                }

                return;
            case NexusMedia.Audio audio:
                if (audioWanted && !SendingMicrophone)
                {
                    Sound.Push(audio.Bytes);
                }

                return;
            case NexusMedia.KeyframeWanted:
                localCamera?.RequestKeyframe();
                return;
            case NexusMedia.StreamOpened or NexusMedia.StreamAudio or NexusMedia.StreamStopped:
                // The sound stream belongs to the Sound tab (FeatureHub), not to the camera and microphone.
                return;
            default:
                dispatcher.TryEnqueue(() => ApplyControl(media));
                return;
        }
    }

    public void Dispose()
    {
        ClearPending();
        StopLocalCaptures();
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
            case NexusMedia.Opened opened:
                if (IsRelayOpen?.Invoke(opened.Device) == true)
                {
                    return;
                }

                BeginLocalCapture(opened);
                break;
            case NexusMedia.Ready ready:
                if (cameraWanted && ready.Width > 0 && ready.Height > 0)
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
                    cameraWanted = false;
                    CameraWidth = 0;
                    CameraHeight = 0;
                    CameraConnection = "Not connected";
                    CameraState = "Off";
                }

                if (audioWanted && ready.SampleRate > 0 && ready.Channels > 0)
                {
                    var wasConnected = AudioConnection == "Connected";
                    AudioConnection = "Connected";
                    SampleRate = (int)ready.SampleRate;
                    MicrophoneState = $"On · {ready.SampleRate} Hz";
                    Notice = "";
                    if (!wasConnected)
                    {
                        _ = Sound.StartAsync();
                    }
                }
                else if (audioWanted)
                {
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
                StopLocalCaptures();
                break;
        }

        Changed?.Invoke();
    }

    /// Another trusted device opened a camera/microphone session to this PC: take this PC's own camera
    /// and microphone, as a phone does, and tell the asker their size once both sides are ready.
    void BeginLocalCapture(NexusMedia.Opened opened)
    {
        StopLocalCaptures();
        SendingTo = opened.Device;
        CameraSendingNotice = "";
        MicrophoneSendingNotice = "";

        if (opened.HasVideo)
        {
            var capture = new LocalCameraCapture();
            capture.OnEncoded = (bytes, keyframe, timestamp) =>
            {
                if (ReferenceEquals(localCamera, capture))
                {
                    model.MediaSend(true, keyframe, timestamp, bytes);
                }
            };
            capture.OnReady = (w, h, fps) => dispatcher.TryEnqueue(() =>
            {
                if (ReferenceEquals(localCamera, capture))
                {
                    pendingVideo = (w, h, fps);
                    PublishReady();
                }
            });
            capture.OnFailed = reason => dispatcher.TryEnqueue(() =>
            {
                if (ReferenceEquals(localCamera, capture))
                {
                    CameraSendingNotice = reason;
                    StopSending(camera: true);
                }
            });
            localCamera = capture;
            SendingCamera = true;
            var maxW = opened.MaxWidth > 0 ? (int)opened.MaxWidth : 1920;
            var maxH = opened.MaxHeight > 0 ? (int)opened.MaxHeight : 1080;
            var maxFps = opened.MaxFps > 0 ? (int)opened.MaxFps : 60;
            capture.Start(maxW, maxH, maxFps);
        }

        if (opened.HasAudio)
        {
            var capture = new MicrophoneCapture();
            capture.OnSamples = (timestamp, data, length) =>
            {
                if (ReferenceEquals(localMicrophone, capture))
                {
                    model.MediaSend(false, false, timestamp, data.AsSpan(0, length).ToArray());
                }
            };
            capture.OnStop = reason => ReportMicrophoneFailure(capture, reason);
            localMicrophone = capture;
            SendingMicrophone = true;
            _ = StartLocalMicrophoneAsync(capture);
        }

        Changed?.Invoke();
    }

    async Task StartLocalMicrophoneAsync(MicrophoneCapture capture)
    {
        try
        {
            await capture.StartAsync();
        }
        catch (Exception)
        {
            ReportMicrophoneFailure(capture, "Windows did not start the microphone.");
            return;
        }

        dispatcher.TryEnqueue(() =>
        {
            if (ReferenceEquals(localMicrophone, capture))
            {
                localAudioReady = true;
                PublishReady();
            }
        });
    }

    void ReportMicrophoneFailure(MicrophoneCapture capture, string reason) => dispatcher.TryEnqueue(() =>
    {
        if (ReferenceEquals(localMicrophone, capture))
        {
            MicrophoneSendingNotice = reason;
            StopSending(camera: false);
        }
    });

    void PublishReady()
    {
        if ((SendingCamera && pendingVideo is null) || (SendingMicrophone && !localAudioReady))
        {
            return;
        }

        var (w, h, fps) = pendingVideo ?? (0, 0, 0);
        model.MediaReady(w, h, fps, SendingMicrophone ? MicrophoneCapture.SampleRate : 0, SendingMicrophone ? 1 : 0);
        localCamera?.RequestKeyframe();
    }

    /// Stops one local capture, updating the format of the session if the other remains.
    public void StopSending(bool camera)
    {
        if (camera)
        {
            StopLocalCamera();
        }
        else
        {
            StopLocalMicrophone();
        }

        if (SendingCamera || SendingMicrophone)
        {
            PublishReady();
        }
        else
        {
            SendingTo = null;
            model.StopMedia();
        }

        Changed?.Invoke();
    }

    void StopLocalCaptures()
    {
        StopLocalCamera();
        StopLocalMicrophone();
        SendingTo = null;
    }

    void StopLocalCamera()
    {
        var capture = localCamera;
        localCamera = null;
        capture?.Dispose();
        SendingCamera = false;
        pendingVideo = null;
    }

    void StopLocalMicrophone()
    {
        var capture = localMicrophone;
        localMicrophone = null;
        capture?.Dispose();
        SendingMicrophone = false;
        localAudioReady = false;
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

    NearbyDevice? Target(Guid? selected, string capability)
    {
        var targets = MediaTargets(capability);
        if (selected is Guid id)
        {
            return targets.FirstOrDefault(item => item.DeviceId == id);
        }

        return targets.Count == 1 ? targets[0] : null;
    }
}

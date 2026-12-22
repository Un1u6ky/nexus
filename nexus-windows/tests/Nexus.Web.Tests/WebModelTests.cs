using System.Text.Json;
using Nexus.Web;
using Xunit;

namespace Nexus.Web.Tests;

public sealed class WebModelTests
{
    static string Json(WebStatus status) => JsonSerializer.Serialize(status, new JsonSerializerOptions
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
    });

    sealed class FakeBackend : IWebBackend
    {
        public WebStatus State { get; set; } = new();
        public string? FailStart { get; set; }
        public List<string> Calls { get; } = [];
        public bool AutostartCalled { get; private set; }

        public string Status() => Json(State);

        public void Start(ushort httpsPort, ushort bootstrapPort, bool advertise)
        {
            Calls.Add("start");
            if (FailStart is not null)
            {
                throw new WebOperationException(FailStart);
            }
            State = State with
            {
                Enabled = true,
                Preferred = true,
                Url = "https://nexus-test.local:47624/",
                BootstrapUrl = "http://nexus-test.local:47625/",
                PairingCode = "1234 5678",
                PairingCodeExpiresUnix = (ulong)DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 300,
            };
        }

        public void Autostart()
        {
            AutostartCalled = true;
            Calls.Add("autostart");
            if (State.Preferred)
            {
                Start(0, 0, true);
            }
        }

        public void Stop()
        {
            Calls.Add("stop");
            State = State with { Enabled = false, Preferred = false };
        }

        public string RotateCode()
        {
            Calls.Add("rotate");
            if (!State.Enabled)
            {
                return "";
            }
            State = State with { PairingCode = "8765 4321" };
            return Json(State);
        }

        public void SetPermission(Guid deviceId, string name, bool allowed)
        {
            Calls.Add($"permission:{name}:{(allowed ? "true" : "false")}");
            var index = Array.FindIndex(State.Browsers, browser => browser.DeviceId == deviceId);
            if (index < 0 || !Enum.TryParse<WebPermission>(name.Replace("-", ""), true, out var permission))
            {
                throw new WebOperationException("Unknown browser.");
            }
            var browser = State.Browsers[index];
            State.Browsers[index] = browser with { Permissions = browser.Permissions.With(permission, allowed) };
        }

        public void Disconnect(Guid deviceId)
        {
            Calls.Add("disconnect");
            var index = Array.FindIndex(State.Browsers, browser => browser.DeviceId == deviceId);
            if (index >= 0)
            {
                State.Browsers[index] = State.Browsers[index] with { Connected = false, ActiveSessions = 0 };
            }
        }

        public void Revoke(Guid deviceId)
        {
            Calls.Add("revoke");
            State = State with { Browsers = State.Browsers.Where(browser => browser.DeviceId != deviceId).ToArray() };
        }

        public void StopBrowserMedia()
        {
            Calls.Add("stopMedia");
            if (State.Activity is { } activity)
            {
                State = State with { Activity = activity with { Camera = false, Microphone = false, Sound = false } };
            }
        }
    }

    [Fact]
    public void ParsesStatusAndPermissionsFromCoreJson()
    {
        var id = Guid.NewGuid();
        var json = JsonSerializer.Serialize(new
        {
            enabled = true,
            preferred = true,
            url = "https://nexus-test.local:47624/",
            bootstrapUrl = "http://nexus-test.local:47625/",
            httpsPort = 47624,
            bootstrapPort = 47625,
            pairingCode = "1234 5678",
            pairingCodeExpiresUnix = 1234567890UL,
            qrSvg = "<svg/>",
            qrMatrix = new[] { "101", "010" },
            certificateFingerprint = "AA:BB",
            hostname = "nexus-test.local",
            browsers = new[]
            {
                new
                {
                    deviceId = id,
                    name = "Test iPad",
                    platform = "web",
                    connected = true,
                    activeSessions = 1,
                    createdUnix = 1UL,
                    lastSeenUnix = 2UL,
                    permissions = new { deviceInfo = true, files = true, clipboard = false, screen = false, remoteInput = false, media = false, notifications = false, deviceControl = false },
                },
            },
        });

        var status = WebStatus.Parse(json);

        Assert.True(status.Enabled);
        Assert.True(status.Preferred);
        Assert.Equal("1234 5678", status.PairingCode);
        Assert.Equal(new[] { "101", "010" }, status.QrMatrix);
        Assert.Single(status.Browsers);
        Assert.Equal(id, status.Browsers[0].DeviceId);
        Assert.True(status.Browsers[0].Permissions.Files);
        Assert.False(status.Browsers[0].Permissions.RemoteInput);
        Assert.True(WebPermission.Files.Allows(status.Browsers[0].Permissions));
    }

    [Fact]
    public void OffByDefaultAndTurningOnStartsTheServer()
    {
        var backend = new FakeBackend();
        var model = new WebModel(backend);
        Assert.False(model.IsOn);
        Assert.False(model.Status.Preferred);

        model.SetEnabled(true);

        Assert.True(model.IsOn);
        Assert.Equal("https://nexus-test.local:47624/", model.Status.Url);
        Assert.Equal(new[] { "start" }, backend.Calls);
        Assert.Equal("", model.Error);
    }

    [Fact]
    public void StartFailureStaysOffAndShowsTheMessage()
    {
        var backend = new FakeBackend { FailStart = "The Nexus Web HTTPS port could not be opened." };
        var model = new WebModel(backend);

        model.SetEnabled(true);

        Assert.False(model.IsOn);
        Assert.Equal("The Nexus Web HTTPS port could not be opened.", model.Error);
    }

    [Fact]
    public void AutostartOnlyStartsWhenThePersonLeftItOn()
    {
        var backend = new FakeBackend();
        var model = new WebModel(backend);
        model.Autostart();
        Assert.False(model.IsOn);
        Assert.True(backend.AutostartCalled);

        backend.State = backend.State with { Preferred = true };
        model.Autostart();
        Assert.True(model.IsOn);
    }

    [Fact]
    public void RotateReplacesThePairingCode()
    {
        var backend = new FakeBackend();
        var model = new WebModel(backend);
        model.SetEnabled(true);
        Assert.Equal("1234 5678", model.Status.PairingCode);

        model.RotateCode();

        Assert.Equal("8765 4321", model.Status.PairingCode);
        Assert.Contains("rotate", backend.Calls);
    }

    [Fact]
    public void PermissionChangesReachTheBackendAndRefreshTheList()
    {
        var backend = new FakeBackend();
        var id = Guid.NewGuid();
        backend.State = backend.State with
        {
            Enabled = true,
            Browsers = [new WebBrowser { DeviceId = id, Name = "Test iPad", Connected = true, ActiveSessions = 1 }],
        };
        var model = new WebModel(backend);
        Assert.False(model.Status.Browsers[0].Permissions.Files);

        model.SetPermission(WebPermission.Files, id, true);

        Assert.True(model.Status.Browsers[0].Permissions.Files);
        Assert.Equal("permission:files:true", backend.Calls[^1]);
        Assert.False(model.Status.Browsers[0].Permissions.RemoteInput);
    }

    [Fact]
    public void DisconnectKeepsTrustAndRevokeRemovesTheBrowser()
    {
        var backend = new FakeBackend();
        var id = Guid.NewGuid();
        backend.State = backend.State with
        {
            Enabled = true,
            Browsers = [new WebBrowser { DeviceId = id, Name = "Test iPad", Connected = true, ActiveSessions = 1 }],
        };
        var model = new WebModel(backend);

        model.Disconnect(id);
        Assert.Single(model.Status.Browsers);
        Assert.False(model.Status.Browsers[0].Connected);

        model.Revoke(id);
        Assert.Empty(model.Status.Browsers);
        Assert.Equal(new[] { "disconnect", "revoke" }, backend.Calls);
    }

    [Fact]
    public void PermissionKeysMatchTheCoreNames()
    {
        Assert.Equal(
            new[] { "device-info", "files", "clipboard", "handoff", "screen", "remote-input", "media", "notifications", "device-control" },
            WebPermissionsExtensions.All.Select(permission => permission.Key()));
        Assert.All(WebPermissionsExtensions.All, permission => Assert.False(string.IsNullOrWhiteSpace(permission.Title())));
    }
}

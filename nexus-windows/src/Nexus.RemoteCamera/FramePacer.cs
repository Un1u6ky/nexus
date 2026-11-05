namespace Nexus.RemoteCamera;

/// Decides when a decoded camera frame goes on screen, from the time the phone captured it.
/// Frames reach the PC unevenly, sometimes two at once after a pause. Shown on arrival, 30 fps looked jerky.
/// Each frame is shown at its capture time plus a small delay instead. The delay grows by however late a frame
/// was, up to MaxDelayMs, and shrinks back slowly while frames arrive on time, so it does not keep adding up.
public sealed class FramePacer
{
    public const double StartDelayMs = 40;
    public const double MaxDelayMs = 200;

    // How fast the delay shrinks back toward StartDelayMs, per frame shown on time.
    const double ShrinkMs = 0.25;

    // A capture time this far from the last one is a new stream, for example after the phone restarted its camera.
    const double JumpMs = 1000;

    double offset;
    double lastCapture;
    bool anchored;

    /// The screen time, in the same clock as nowMs, at which the frame captured at captureMs should appear.
    public double Due(double nowMs, double captureMs)
    {
        if (!anchored || captureMs < lastCapture - 1 || captureMs - lastCapture > JumpMs)
        {
            offset = nowMs + StartDelayMs - captureMs;
            anchored = true;
        }

        lastCapture = captureMs;
        var due = captureMs + offset;
        if (due < nowMs)
        {
            offset += nowMs - due;
            return nowMs;
        }

        if (due - nowMs > MaxDelayMs)
        {
            offset -= due - nowMs - MaxDelayMs;
            return nowMs + MaxDelayMs;
        }

        if (due - nowMs > StartDelayMs)
        {
            offset -= ShrinkMs;
            due -= ShrinkMs;
        }

        return due;
    }

    public void Reset() => anchored = false;
}

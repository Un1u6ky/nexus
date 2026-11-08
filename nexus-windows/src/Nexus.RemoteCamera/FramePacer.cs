namespace Nexus.RemoteCamera;

/// Decides when a decoded camera frame goes on screen, from the time the phone captured it.
/// Frames reach the PC unevenly, sometimes two at once after a pause. Shown on arrival, 30 fps looked jerky.
/// Each frame is shown at its capture time plus a small delay instead. The delay grows by however late a frame
/// was and shrinks back slowly while frames arrive on time, so it does not keep adding up.
/// After a long pause, when the delay would pass MaxDelayMs, the schedule starts again StartDelayMs behind the
/// newest frame. Holding a 200 ms delay kept more frames waiting than the preview queue holds, so the oldest were
/// dropped while the next one always waited: the picture stood still for seconds after every phone pause.
public sealed class FramePacer
{
    public const double StartDelayMs = 40;
    public const double MaxDelayMs = 120;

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
            offset = nowMs + StartDelayMs - captureMs;
            return nowMs + StartDelayMs;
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

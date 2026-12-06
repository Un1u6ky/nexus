using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Nexus.RemoteInput;

/// Reports two device-relative contacts to the Windows precision touchpad gesture recognizer.
internal sealed class SyntheticTouchpad : IDisposable
{
    const uint Touchpad = 5;
    const uint Confidence = 0x4000;
    const uint ContactsDown = Confidence | 0x0002 | 0x0004;
    const int Width = 10000;
    const int Height = 6000;
    const int InitialDistance = 4000;

    readonly PointerTypeInfo[] contacts = new PointerTypeInfo[2];
    IntPtr device;
    bool entryPointMissing;
    long started;
    uint frameTime;
    double distance;

    public bool Available
    {
        get
        {
            if (device == IntPtr.Zero && !entryPointMissing)
            {
                var parameters = new DeviceParameters
                {
                    PointerType = Touchpad,
                    MaxCount = 2,
                    FeedbackMode = 3, // POINTER_FEEDBACK_NONE
                    Width = Width,
                    Height = Height,
                    Options = 3, // SDCO_PHYSICAL_SIZE | SDCO_TOUCHPAD_GESTURE_ONLY
                };

                try
                {
                    device = CreateSyntheticPointerDevice2(in parameters);
                }
                catch (EntryPointNotFoundException)
                {
                    entryPointMissing = true;
                }
            }

            return device != IntPtr.Zero;
        }
    }

    public bool Pinch(double scale)
    {
        if (!Available)
        {
            return false;
        }

        if (frameTime == 0)
        {
            started = Stopwatch.GetTimestamp();
            distance = InitialDistance;
            if (!Send(ContactsDown))
            {
                Dispose();
                return false;
            }
        }

        distance = Math.Clamp(distance * scale, 200, Width - 200);
        if (!Send(ContactsDown))
        {
            Dispose();
            return false;
        }

        return true;
    }

    public void EndPinch()
    {
        if (frameTime != 0 && !Send(Confidence))
        {
            Dispose();
        }

        frameTime = 0;
    }

    bool Send(uint flags)
    {
        var elapsed = (uint)Stopwatch.GetElapsedTime(started).TotalMilliseconds;
        frameTime = Math.Max(frameTime + 1, elapsed + 1);
        var half = (int)Math.Round(distance / 2);
        for (var index = 0; index < contacts.Length; index++)
        {
            contacts[index].Type = Touchpad;
            ref var pointer = ref contacts[index].Touch.Pointer;
            pointer.PointerId = (uint)index;
            pointer.Flags = flags;
            pointer.Himetric = new Point { X = Width / 2 + (index == 0 ? -half : half), Y = Height / 2 };
            pointer.Time = frameTime;
        }

        return InjectSyntheticPointerInput(device, contacts, (uint)contacts.Length);
    }

    public void Dispose()
    {
        if (device != IntPtr.Zero)
        {
            DestroySyntheticPointerDevice(device);
            device = IntPtr.Zero;
        }

        frameTime = 0;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct DeviceParameters
    {
        public uint PointerType, MaxCount, FeedbackMode;
        public IntPtr Monitor;
        public uint Width, Height, Options;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Point
    {
        public int X, Y;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct Rect
    {
        public int Left, Top, Right, Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PointerInfo
    {
        public uint Type, PointerId, FrameId, Flags;
        public IntPtr SourceDevice, Target;
        public Point Pixel, Himetric, PixelRaw, HimetricRaw;
        public uint Time, HistoryCount;
        public int InputData;
        public uint KeyStates;
        public ulong PerformanceCount;
        public uint ButtonChange;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct TouchInfo
    {
        public PointerInfo Pointer;
        public uint TouchFlags, TouchMask;
        public Rect Contact, ContactRaw;
        public uint Orientation, Pressure;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PointerTypeInfo
    {
        public uint Type;
        // The touch member is the largest member of the native union.
        public TouchInfo Touch;
    }

    [DllImport("user32.dll", ExactSpelling = true)]
    static extern IntPtr CreateSyntheticPointerDevice2(in DeviceParameters parameters);

    [DllImport("user32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    static extern bool InjectSyntheticPointerInput(IntPtr device, [In] PointerTypeInfo[] inputs, uint count);

    [DllImport("user32.dll", ExactSpelling = true)]
    static extern void DestroySyntheticPointerDevice(IntPtr device);
}

using System.Diagnostics;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.UI;

namespace Nexus.App;

/// The launch animation over the main window, as on the Mac: the deep blue background, the Nexus mark, a light
/// pulse along its links, the name with a progress bar, then a fade into the app. About a second in all;
/// <see cref="LaunchSplash"/> says when it plays. It draws on each frame only while it is on screen.
sealed class SplashView : Grid
{
    static readonly Color Link = Color.FromArgb(255, 79, 242, 232);
    static readonly Color Detail = Color.FromArgb(255, 26, 31, 92);

    readonly Action drawn;
    readonly Action finished;
    int frames;
    readonly bool still;
    readonly Stopwatch clock = new();
    readonly Grid backdrop = new();
    readonly Grid mark = new() { Width = 150, Height = 160 };
    readonly ScaleTransform markScale = new();
    readonly List<Line> cores = new();
    readonly List<Line> glows = new();
    readonly List<Line> halos = new();
    readonly TextBlock name = new();
    readonly TranslateTransform nameShift = new();
    readonly Grid bar = new() { Width = 140, Height = 4, Margin = new Thickness(0, 22, 0, 0) };
    readonly Border barFill = new() { HorizontalAlignment = HorizontalAlignment.Left, CornerRadius = new CornerRadius(2) };
    bool done;

    /// <paramref name="drawn"/> runs once the animation is on screen, <paramref name="finished"/> once it has faded.
    public SplashView(Action drawn, Action finished)
    {
        this.drawn = drawn;
        this.finished = finished;
        try
        {
            still = !new Windows.UI.ViewManagement.UISettings().AnimationsEnabled;
        }
        catch (Exception)
        {
            still = false;
        }

        AutomationProperties.SetName(this, "Nexus");
        Background = new LinearGradientBrush
        {
            StartPoint = new Point(0, 0),
            EndPoint = new Point(1, 1),
            GradientStops =
            {
                new GradientStop { Color = Color.FromArgb(255, 10, 18, 66), Offset = 0 },
                new GradientStop { Color = Color.FromArgb(255, 18, 28, 115), Offset = 0.5 },
                new GradientStop { Color = Color.FromArgb(255, 31, 26, 128), Offset = 1 },
            },
        };
        backdrop.Children.Add(Glow(Color.FromArgb(89, 92, 77, 242), new Point(0.95, 0.1), 0.6, 0.5));
        backdrop.Children.Add(Glow(Color.FromArgb(89, 56, 51, 217), new Point(0.1, 0.95), 0.55, 0.45));
        backdrop.Children.Add(Glow(Color.FromArgb(89, 77, 92, 255), new Point(0.5, 0.5), 0.35, 0.45));
        Children.Add(backdrop);

        BuildMark();
        name.Text = "NEXUS";
        name.FontSize = 30;
        name.CharacterSpacing = 270;
        name.Foreground = new SolidColorBrush(Microsoft.UI.Colors.White);
        name.HorizontalAlignment = HorizontalAlignment.Center;
        name.Margin = new Thickness(0, 26, 0, 0);
        name.RenderTransform = nameShift;
        bar.Children.Add(new Border { Background = new SolidColorBrush(Color.FromArgb(36, 255, 255, 255)), CornerRadius = new CornerRadius(2) });
        barFill.Background = new LinearGradientBrush
        {
            StartPoint = new Point(0, 0),
            EndPoint = new Point(1, 0),
            GradientStops =
            {
                new GradientStop { Color = Link, Offset = 0 },
                new GradientStop { Color = Color.FromArgb(191, Link.R, Link.G, Link.B), Offset = 1 },
            },
        };
        bar.Children.Add(barFill);

        var column = new StackPanel
        {
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            RenderTransform = new TranslateTransform { Y = 6 },
        };
        column.Children.Add(mark);
        column.Children.Add(name);
        column.Children.Add(bar);
        Children.Add(column);

        Draw(0);
        Microsoft.UI.Xaml.Media.CompositionTarget.Rendering += Frame;
    }

    /// A soft round light in the background, like the blurred waves of the Nexus icon.
    static Rectangle Glow(Color color, Point center, double radiusX, double radiusY) => new()
    {
        Fill = new RadialGradientBrush
        {
            Center = center,
            GradientOrigin = center,
            RadiusX = radiusX,
            RadiusY = radiusY,
            GradientStops =
            {
                new GradientStop { Color = color, Offset = 0 },
                new GradientStop { Color = Color.FromArgb(0, color.R, color.G, color.B), Offset = 1 },
            },
        },
    };

    /// The Nexus mark from the app icon (`assets/AppIcon.svg`), drawn in its 1024-point grid and scaled into the frame:
    /// a laptop above a phone and a tablet, joined by glowing links.
    void BuildMark()
    {
        // The icon's grid is 1024 points; the mark fills x 120…930 and y 80…940 of it.
        var frame = new Canvas { Width = 810, Height = 860 };
        var canvas = new Canvas { Width = 1024, Height = 1024 };
        Canvas.SetLeft(canvas, -120);
        Canvas.SetTop(canvas, -80);
        frame.Children.Add(canvas);
        (int, int, int, int)[] lines =
        [
            (421, 467, 358, 575), (369, 437, 307, 545),
            (603, 467, 666, 575), (655, 437, 717, 545),
            (354, 712, 630, 712), (354, 772, 630, 772),
        ];
        foreach (var (layer, list) in new[] { (2, halos), (1, glows), (0, cores) })
        {
            foreach (var (x1, y1, x2, y2) in lines)
            {
                var line = new Line
                {
                    X1 = x1,
                    Y1 = y1,
                    X2 = x2,
                    Y2 = y2,
                    Stroke = new SolidColorBrush(Link),
                    StrokeThickness = 22,
                    StrokeStartLineCap = PenLineCap.Round,
                    StrokeEndLineCap = PenLineCap.Round,
                };
                list.Add(line);
                canvas.Children.Add(line);
            }
        }

        var body = new LinearGradientBrush
        {
            StartPoint = new Point(0, 0),
            EndPoint = new Point(0, 1),
            GradientStops =
            {
                new GradientStop { Color = Microsoft.UI.Colors.White, Offset = 0 },
                new GradientStop { Color = Color.FromArgb(255, 219, 227, 255), Offset = 1 },
            },
        };
        var shade = new SolidColorBrush(Color.FromArgb(140, 5, 8, 41));
        foreach (var (fill, dy) in new[] { ((Brush)shade, 10.0), (body, 0.0) })
        {
            canvas.Children.Add(Box(332, 96 + dy, 360, 252, 30, fill));
            var laptopBase = new Microsoft.UI.Xaml.Shapes.Path { Data = LaptopBase(), Fill = fill };
            Canvas.SetTop(laptopBase, dy);
            canvas.Children.Add(laptopBase);
            canvas.Children.Add(Box(138, 600 + dy, 174, 284, 40, fill));
            canvas.Children.Add(Box(672, 600 + dy, 244, 320, 40, fill));
        }

        var detail = new SolidColorBrush(Detail);
        canvas.Children.Add(Box(472, 368, 80, 13, 6.5, detail));
        canvas.Children.Add(Box(201, 616, 48, 10, 5, detail));
        canvas.Children.Add(Dot(212, 843, 26, detail));
        canvas.Children.Add(Box(770, 616, 48, 10, 5, detail));
        canvas.Children.Add(Dot(780, 876, 28, detail));

        mark.Children.Add(new Viewbox { Child = frame, Stretch = Stretch.Uniform });
        mark.RenderTransform = markScale;
        mark.RenderTransformOrigin = new Point(0.5, 0.5);
    }

    static Rectangle Box(double x, double y, double width, double height, double radius, Brush fill)
    {
        var box = new Rectangle { Width = width, Height = height, RadiusX = radius, RadiusY = radius, Fill = fill };
        Canvas.SetLeft(box, x);
        Canvas.SetTop(box, y);
        return box;
    }

    static Ellipse Dot(double x, double y, double size, Brush fill)
    {
        var dot = new Ellipse { Width = size, Height = size, Fill = fill };
        Canvas.SetLeft(dot, x);
        Canvas.SetTop(dot, y);
        return dot;
    }

    /// The laptop's base: a bar with rounded lower corners under the screen.
    static Geometry LaptopBase()
    {
        var figure = new PathFigure { StartPoint = new Point(292, 360), IsClosed = true, IsFilled = true };
        figure.Segments.Add(new LineSegment { Point = new Point(732, 360) });
        figure.Segments.Add(new QuadraticBezierSegment { Point1 = new Point(732, 410), Point2 = new Point(686, 410) });
        figure.Segments.Add(new LineSegment { Point = new Point(338, 410) });
        figure.Segments.Add(new QuadraticBezierSegment { Point1 = new Point(292, 410), Point2 = new Point(292, 360) });
        var geometry = new PathGeometry();
        geometry.Figures.Add(figure);
        return geometry;
    }

    void Frame(object? sender, object args)
    {
        if (done)
        {
            return;
        }

        // The clock starts with the first frame on screen, not when the window was made. By the second frame
        // the picture has been presented, and the window may show.
        if (!clock.IsRunning)
        {
            clock.Start();
        }

        if (++frames == 2)
        {
            drawn();
        }

        var elapsed = clock.Elapsed.TotalSeconds;
        Draw(still ? LaunchSplash.Duration : elapsed);
        var end = still ? LaunchSplash.StillHold : LaunchSplash.Duration;
        if (elapsed < end)
        {
            return;
        }

        var leaving = Math.Clamp((elapsed - end) / LaunchSplash.Fade, 0, 1);
        Opacity = 1 - (leaving * leaving * (3 - (2 * leaving)));
        if (leaving >= 1)
        {
            done = true;
            Microsoft.UI.Xaml.Media.CompositionTarget.Rendering -= Frame;
            finished();
        }
    }

    void Draw(double time)
    {
        var background = LaunchSplash.Progress(time, 0, LaunchSplash.LogoStart);
        var logo = LaunchSplash.Progress(time, LaunchSplash.LogoStart, LaunchSplash.PulseStart);
        var pulse = LaunchSplash.Progress(time, LaunchSplash.PulseStart, LaunchSplash.TextStart);
        var text = LaunchSplash.Progress(time, LaunchSplash.TextStart, LaunchSplash.AppStart);
        var fill = LaunchSplash.Progress(time, LaunchSplash.TextStart, LaunchSplash.Duration);
        // The pulse flares and settles into a steady glow.
        var flare = pulse < 1 ? Math.Sin(pulse * Math.PI) : 0;
        var links = 0.25 + (0.75 * pulse);
        var glow = 0.55 + (0.45 * pulse) + (0.6 * flare);

        backdrop.Opacity = background;
        mark.Opacity = logo;
        var scale = 0.9 + (0.1 * logo) + (0.03 * flare);
        markScale.ScaleX = scale;
        markScale.ScaleY = scale;
        foreach (var line in cores)
        {
            line.Opacity = links;
        }

        foreach (var line in glows)
        {
            line.StrokeThickness = 22 + (14 * glow);
            line.Opacity = 0.35 * links;
        }

        foreach (var line in halos)
        {
            line.StrokeThickness = 22 + (36 * glow);
            line.Opacity = 0.14 * links;
        }

        name.Opacity = text;
        nameShift.Y = 8 * (1 - text);
        bar.Opacity = text;
        barFill.Width = Math.Max(bar.Height, bar.Width * fill);
    }
}

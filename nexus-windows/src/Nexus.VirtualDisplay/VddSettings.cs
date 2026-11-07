using System.Globalization;
using System.Xml.Linq;

namespace Nexus.VirtualDisplay;

/// vdd_settings.xml of Virtual Display Driver (VirtualDrivers/Virtual-Display-Driver).
/// The driver reads it when it adds a monitor: the monitor count, the refresh rates and the resolutions it offers.
public static class VddSettings
{
    public const string Folder = @"C:\VirtualDisplayDriver";
    public static string FilePath => Path.Combine(Folder, "vdd_settings.xml");

    /// Returns the file with one monitor, 60 and 120 Hz listed, and `width` × `height` at `rate` Hz among the resolutions.
    /// Everything else in the file is kept.
    public static string WithResolution(string? xml, int width, int height, int rate)
    {
        XDocument document;
        try
        {
            document = string.IsNullOrWhiteSpace(xml) ? Empty() : XDocument.Parse(xml);
        }
        catch (System.Xml.XmlException)
        {
            document = Empty();
        }

        var root = document.Root;
        if (root is null || root.Name.LocalName != "vdd_settings")
        {
            document = Empty();
            root = document.Root!;
        }

        var monitors = Child(root, "monitors");
        Child(monitors, "count").Value = "1";

        var global = Child(root, "global");
        foreach (var hz in new[] { 60, 120 })
        {
            var text = hz.ToString(CultureInfo.InvariantCulture);
            if (!global.Elements("g_refresh_rate").Any(item => item.Value.Trim() == text))
            {
                global.Add(new XElement("g_refresh_rate", text));
            }
        }

        var resolutions = Child(root, "resolutions");
        var wanted = resolutions.Elements("resolution").FirstOrDefault(item =>
            Number(item, "width") == width && Number(item, "height") == height && Number(item, "refresh_rate") == rate);
        if (wanted is not null)
        {
            // The first entry is the mode Windows starts the monitor in.
            wanted.Remove();
        }

        resolutions.AddFirst(new XElement(
            "resolution",
            new XElement("width", width.ToString(CultureInfo.InvariantCulture)),
            new XElement("height", height.ToString(CultureInfo.InvariantCulture)),
            new XElement("refresh_rate", rate.ToString(CultureInfo.InvariantCulture))));

        var writer = new Utf8StringWriter();
        document.Save(writer);
        return writer.ToString();
    }

    static XDocument Empty() => new(new XDeclaration("1.0", "utf-8", null), new XElement("vdd_settings"));

    static XElement Child(XElement parent, string name)
    {
        var found = parent.Element(name);
        if (found is null)
        {
            found = new XElement(name);
            parent.Add(found);
        }

        return found;
    }

    static int Number(XElement item, string name) =>
        int.TryParse(item.Element(name)?.Value.Trim(), NumberStyles.Integer, CultureInfo.InvariantCulture, out var value) ? value : -1;

    sealed class Utf8StringWriter : StringWriter
    {
        public override System.Text.Encoding Encoding => System.Text.Encoding.UTF8;
    }
}

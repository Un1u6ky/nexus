using System.Text;
using System.Xml;

namespace Nexus.PhoneNotifications;

/// <summary>One button of a Windows notification: its label and the arguments it hands back when pressed.</summary>
/// <paramref name="InputId"/> ties the button to the text box of the notification: pressing it sends what was typed.
public sealed record ToastButton(string Label, IReadOnlyDictionary<string, string> Arguments, string? InputId = null);

/// <summary>A text box in a Windows notification. What is typed comes back under its id.</summary>
public sealed record ToastInput(string Id, string Placeholder);

/// <summary>
/// The XML of a classic Windows notification and the argument string its toast and buttons carry.
/// Arguments are a query string, <c>ancs=12&amp;action=positive</c>, so Windows hands them back as one line.
/// </summary>
public static class ToastPayload
{
    public static string Xml(
        IReadOnlyDictionary<string, string> launch,
        IReadOnlyList<string> lines,
        string? attribution,
        IReadOnlyList<ToastButton> buttons,
        bool incomingCall,
        ToastInput? input = null)
    {
        var text = new StringBuilder();
        var settings = new XmlWriterSettings { OmitXmlDeclaration = true, Indent = false };
        using (var xml = XmlWriter.Create(text, settings))
        {
            xml.WriteStartElement("toast");
            xml.WriteAttributeString("launch", Arguments(launch));
            xml.WriteAttributeString("activationType", "foreground");
            if (incomingCall)
            {
                xml.WriteAttributeString("scenario", "incomingCall");
            }

            xml.WriteStartElement("visual");
            xml.WriteStartElement("binding");
            xml.WriteAttributeString("template", "ToastGeneric");
            foreach (var line in lines.Where(line => !string.IsNullOrWhiteSpace(line)))
            {
                xml.WriteElementString("text", line);
            }

            if (!string.IsNullOrWhiteSpace(attribution))
            {
                xml.WriteStartElement("text");
                xml.WriteAttributeString("placement", "attribution");
                xml.WriteString(attribution);
                xml.WriteEndElement();
            }

            xml.WriteEndElement();
            xml.WriteEndElement();
            if (buttons.Count > 0 || input is not null)
            {
                xml.WriteStartElement("actions");
                // Windows wants the text box before the buttons.
                if (input is not null)
                {
                    xml.WriteStartElement("input");
                    xml.WriteAttributeString("id", input.Id);
                    xml.WriteAttributeString("type", "text");
                    xml.WriteAttributeString("placeHolderContent", input.Placeholder);
                    xml.WriteEndElement();
                }

                foreach (var button in buttons)
                {
                    xml.WriteStartElement("action");
                    xml.WriteAttributeString("content", button.Label);
                    xml.WriteAttributeString("arguments", Arguments(button.Arguments));
                    xml.WriteAttributeString("activationType", "foreground");
                    if (button.InputId is { } inputId)
                    {
                        xml.WriteAttributeString("hint-inputId", inputId);
                    }

                    xml.WriteEndElement();
                }

                xml.WriteEndElement();
            }

            xml.WriteEndElement();
        }

        return text.ToString();
    }

    public static string Arguments(IReadOnlyDictionary<string, string> values) =>
        string.Join("&", values.Select(pair => Uri.EscapeDataString(pair.Key) + "=" + Uri.EscapeDataString(pair.Value)));

    public static Dictionary<string, string> Parse(string? arguments)
    {
        var values = new Dictionary<string, string>();
        if (string.IsNullOrEmpty(arguments))
        {
            return values;
        }

        foreach (var part in arguments.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var equals = part.IndexOf('=');
            var key = Uri.UnescapeDataString(equals < 0 ? part : part[..equals]);
            values[key] = equals < 0 ? "" : Uri.UnescapeDataString(part[(equals + 1)..]);
        }

        return values;
    }
}

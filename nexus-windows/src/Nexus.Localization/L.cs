using System.Globalization;
using System.Reflection;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Nexus.Localization;

/// The app language. The code and the XAML write English; this class turns that English into Russian
/// when Russian is chosen. Keys are the English text, with {0}, {1} where a value goes in.
public static class L
{
    public const string System = "system";
    public const string English = "en";
    public const string Russian = "ru";

    static readonly object gate = new();
    static Table? table;

    /// What the person picked in Settings: system, en, or ru. Read once when Nexus starts.
    public static string Choice { get; private set; } = ReadChoice();

    /// The language in use since Nexus started: en or ru.
    public static string Language { get; } = Resolve(Choice, CultureInfo.CurrentUICulture);

    public static bool IsRussian => Language == Russian;

    /// Saves the choice. It takes effect after Nexus restarts.
    public static void Choose(string choice)
    {
        Choice = choice is English or Russian ? choice : System;
        try
        {
            var file = SettingsFile();
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllText(file, Choice);
        }
        catch (Exception)
        {
        }
    }

    /// The text in the app language.
    public static string T(string english) => IsRussian ? Russian_().Translate(english) : english;

    /// A text with values, such as F("Send to {0}", name).
    public static string F(string english, params object?[] values)
    {
        try
        {
            return string.Format(CultureInfo.InvariantCulture, T(english), values);
        }
        catch (FormatException)
        {
            return string.Format(CultureInfo.InvariantCulture, english, values);
        }
    }

    internal static string Resolve(string choice, CultureInfo culture) => choice switch
    {
        English => English,
        Russian => Russian,
        _ => culture.TwoLetterISOLanguageName == "ru" ? Russian : English,
    };

    static string ReadChoice()
    {
        try
        {
            var text = File.ReadAllText(SettingsFile()).Trim();
            return text is English or Russian ? text : System;
        }
        catch (Exception)
        {
            return System;
        }
    }

    static string SettingsFile() =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Nexus", "language.txt");

    static Table Russian_()
    {
        lock (gate)
        {
            return table ??= Table.Load(LoadEmbedded());
        }
    }

    static Dictionary<string, string> LoadEmbedded()
    {
        try
        {
            using var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("Nexus.Localization.ru.json");
            if (stream is null)
            {
                return new();
            }

            return JsonSerializer.Deserialize<Dictionary<string, string>>(stream) ?? new();
        }
        catch (Exception)
        {
            return new();
        }
    }

    /// Exact keys first, then keys with {0}-style holes, then the parts of a "a · b" line one by one.
    internal sealed class Table
    {
        readonly Dictionary<string, string> exact;
        readonly List<(Regex Pattern, string Template, int Length)> patterns = new();
        readonly Dictionary<string, string> cache = new();
        static readonly Regex Hole = new(@"\{(\d+)\}", RegexOptions.Compiled);

        Table(Dictionary<string, string> exact)
        {
            this.exact = exact;
            foreach (var (key, value) in exact)
            {
                if (!Hole.IsMatch(key))
                {
                    continue;
                }

                var pattern = "^" + Hole.Replace(Regex.Escape(key).Replace(@"\{", "{"), match => $"(?<v{match.Groups[1].Value}>.+?)") + "$";
                try
                {
                    patterns.Add((new Regex(pattern, RegexOptions.Singleline | RegexOptions.CultureInvariant), value, key.Length));
                }
                catch (ArgumentException)
                {
                }
            }

            // Longer keys first, so "Playing the sound of {0}" wins over "Playing {0}".
            patterns.Sort((a, b) => b.Length.CompareTo(a.Length));
        }

        public static Table Load(Dictionary<string, string> entries) => new(entries);

        public string Translate(string text)
        {
            if (string.IsNullOrEmpty(text))
            {
                return text;
            }

            lock (cache)
            {
                if (cache.TryGetValue(text, out var known))
                {
                    return known;
                }

                var result = Find(text, true);
                if (cache.Count > 4000)
                {
                    cache.Clear();
                }

                cache[text] = result;
                return result;
            }
        }

        string Find(string text, bool split)
        {
            if (exact.TryGetValue(text, out var direct))
            {
                return direct;
            }

            foreach (var (pattern, template, _) in patterns)
            {
                var match = pattern.Match(text);
                if (!match.Success)
                {
                    continue;
                }

                return Hole.Replace(template, hole =>
                {
                    var group = match.Groups["v" + hole.Groups[1].Value];
                    // Values are names and numbers, they stay as they are.
                    return group.Success ? group.Value : hole.Value;
                });
            }

            if (split && text.Contains(" · "))
            {
                var parts = text.Split(" · ");
                return string.Join(" · ", parts.Select(part => Find(part, false)));
            }

            return text;
        }
    }
}

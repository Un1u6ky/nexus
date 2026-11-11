namespace Nexus.App;

/// Which groups of the sidebar are folded, kept between runs as their English names, one per line.
static class NavGroups
{
    public static HashSet<string> Read(string file)
    {
        try
        {
            return File.Exists(file)
                ? File.ReadAllLines(file).Select(line => line.Trim()).Where(line => line.Length > 0).ToHashSet()
                : new HashSet<string>();
        }
        catch (Exception)
        {
            return new HashSet<string>();
        }
    }

    public static void Write(string file, IEnumerable<string> collapsed)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllLines(file, collapsed.OrderBy(name => name, StringComparer.Ordinal));
        }
        catch (Exception)
        {
        }
    }
}

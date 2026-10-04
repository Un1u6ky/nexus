namespace Nexus.Support;

public sealed class AppPaths
{
    public AppPaths(string root)
    {
        Root = root;
    }

    public string Root { get; }
    public string IdentityFile => Path.Combine(Root, "identity.json");
    public string TrustFile => Path.Combine(Root, "trust.json");

    public static AppPaths Production()
    {
        var home = Environment.GetEnvironmentVariable("NEXUS_HOME");
        if (!string.IsNullOrWhiteSpace(home))
        {
            return new AppPaths(home);
        }

        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        return new AppPaths(Path.Combine(local, "Nexus"));
    }

    public void Ensure() => Directory.CreateDirectory(Root);
}

public static class KeyTag
{
    public const string Production = "local.nexus.identity.v1";

    public static string Current(string? explicitTag = null)
    {
        if (!string.IsNullOrWhiteSpace(explicitTag))
        {
            return explicitTag;
        }

        var env = Environment.GetEnvironmentVariable("NEXUS_KEY_TAG");
        return string.IsNullOrWhiteSpace(env) ? Production : env;
    }
}

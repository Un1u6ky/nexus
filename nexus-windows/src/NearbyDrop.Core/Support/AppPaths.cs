namespace NearbyDrop.Support;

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
        var home = Environment.GetEnvironmentVariable("NEARBYDROP_HOME");
        if (!string.IsNullOrWhiteSpace(home))
        {
            return new AppPaths(home);
        }

        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        return new AppPaths(Path.Combine(local, "NearbyDrop"));
    }

    public void Ensure() => Directory.CreateDirectory(Root);
}

public static class KeyTag
{
    public const string Production = "local.nearbydrop.identity.v1";

    public static string Current(string? explicitTag = null)
    {
        if (!string.IsNullOrWhiteSpace(explicitTag))
        {
            return explicitTag;
        }

        var env = Environment.GetEnvironmentVariable("NEARBYDROP_KEY_TAG");
        return string.IsNullOrWhiteSpace(env) ? Production : env;
    }
}

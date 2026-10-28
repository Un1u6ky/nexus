var folder = AppContext.BaseDirectory;
var listed = Path.Combine(folder, "host.txt");
var app = File.Exists(listed) ? File.ReadAllText(listed).Trim() : "";
if (!File.Exists(app))
{
    app = Path.GetFullPath(Path.Combine(folder, "..", "Nexus.App.exe"));
}

if (File.Exists(app))
{
    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(app) { UseShellExecute = true });
}

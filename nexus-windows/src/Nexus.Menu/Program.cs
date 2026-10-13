var app = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "..", "Nexus.App.exe"));
if (File.Exists(app))
{
    System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(app) { UseShellExecute = true });
}

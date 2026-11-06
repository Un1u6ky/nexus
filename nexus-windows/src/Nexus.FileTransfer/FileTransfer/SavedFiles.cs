using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Nexus.FileTransfer;

/// Received files in Explorer: the saved items selected in their folder.
public static class SavedFiles
{
    /// The saved items that still exist. A file moved or deleted since then is left out.
    public static IReadOnlyList<string> Existing(IEnumerable<string> paths) =>
        paths.Where(path => File.Exists(path) || Directory.Exists(path)).ToArray();

    /// Opens Explorer with the saved items selected. If they are gone, opens the folder they were saved in.
    public static void Reveal(IReadOnlyList<string> paths)
    {
        var found = Existing(paths);
        if (found.Count > 0 && SelectInFolder(found))
        {
            return;
        }

        var folder = paths.Count > 0 ? Path.GetDirectoryName(paths[0]) : null;
        if (found.Count > 0)
        {
            Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{found[0]}\"") { UseShellExecute = true });
        }
        else if (folder is not null && Directory.Exists(folder))
        {
            Process.Start(new ProcessStartInfo("explorer.exe", $"\"{folder}\"") { UseShellExecute = true });
        }
    }

    /// Selects every item at once. explorer.exe /select takes only one.
    static bool SelectInFolder(IReadOnlyList<string> paths)
    {
        var folder = Path.GetDirectoryName(paths[0]);
        if (folder is null || paths.Any(path => !string.Equals(Path.GetDirectoryName(path), folder, StringComparison.OrdinalIgnoreCase)))
        {
            return false;
        }

        var parent = ILCreateFromPath(folder);
        if (parent == IntPtr.Zero)
        {
            return false;
        }

        var items = paths.Select(ILCreateFromPath).Where(item => item != IntPtr.Zero).ToArray();
        try
        {
            return items.Length > 0 && SHOpenFolderAndSelectItems(parent, (uint)items.Length, items.Select(ILFindLastID).ToArray(), 0) == 0;
        }
        finally
        {
            foreach (var item in items)
            {
                ILFree(item);
            }

            ILFree(parent);
        }
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    static extern IntPtr ILCreateFromPath(string path);

    [DllImport("shell32.dll")]
    static extern IntPtr ILFindLastID(IntPtr pidl);

    [DllImport("shell32.dll")]
    static extern void ILFree(IntPtr pidl);

    [DllImport("shell32.dll")]
    static extern int SHOpenFolderAndSelectItems(IntPtr folder, uint count, IntPtr[] items, uint flags);
}

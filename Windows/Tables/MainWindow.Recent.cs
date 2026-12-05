using System.Text.Json;
using Microsoft.UI.Xaml.Controls;

namespace Tables;

public sealed partial class MainWindow
{
    const int RecentLimit = 10;
    static readonly string RecentStore = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Tables", "recent.json");
    readonly MenuFlyoutSubItem recentItem = new();
    List<string> recents = LoadRecents();

    static List<string> LoadRecents()
    {
        try
        {
            return JsonSerializer.Deserialize<List<string>>(File.ReadAllText(RecentStore)) ?? new();
        }
        catch
        {
            return new();
        }
    }

    void NoteRecent(string path)
    {
        recents.RemoveAll(entry => string.Equals(entry, path, StringComparison.OrdinalIgnoreCase));
        recents.Insert(0, path);
        if (recents.Count > RecentLimit) recents.RemoveRange(RecentLimit, recents.Count - RecentLimit);
        StoreRecents();
    }

    void StoreRecents()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(RecentStore)!);
            File.WriteAllText(RecentStore, JsonSerializer.Serialize(recents));
        }
        catch
        {
        }
        ShowRecents();
    }

    void ShowRecents()
    {
        recentItem.Text = Loc.T("Mac.Menu.OpenRecent");
        recentItem.Items.Clear();
        foreach (var path in recents)
        {
            var item = Item(Path.GetFileName(path), () => _ = Replacing(() => OpenRecent(path)));
            ToolTipService.SetToolTip(item, path);
            recentItem.Items.Add(item);
        }
        if (recents.Count > 0) recentItem.Items.Add(new MenuFlyoutSeparator());
        var clear = Item(Loc.T("Mac.Menu.ClearRecent"), () => { recents.Clear(); StoreRecents(); });
        clear.IsEnabled = recents.Count > 0;
        recentItem.Items.Add(clear);
    }

    async Task OpenRecent(string path)
    {
        if (!File.Exists(path))
        {
            recents.Remove(path);
            StoreRecents();
        }
        await Open(path);
        grid.FocusGrid();
    }
}

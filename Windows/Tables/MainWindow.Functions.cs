using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Tables;

/// The function reference, browsed and searched, with a function put into the cell from it.
public sealed partial class MainWindow
{
    static readonly (string Value, string Key)[] FunctionCategories =
    [
        ("math", "FunctionCategory.Math"), ("statistical", "FunctionCategory.Statistical"), ("logical", "FunctionCategory.Logical"),
        ("text", "FunctionCategory.Text"), ("dateTime", "FunctionCategory.DateTime"), ("lookup", "FunctionCategory.Lookup"),
        ("financial", "FunctionCategory.Financial"), ("engineering", "FunctionCategory.Engineering"), ("database", "FunctionCategory.Database"),
        ("information", "FunctionCategory.Information"), ("web", "FunctionCategory.Web"), ("compatibility", "FunctionCategory.Compatibility"),
    ];

    async Task ShowFunctions()
    {
        var search = new TextBox { PlaceholderText = Loc.T("FunctionReference.Search") };
        var category = new ComboBox { MinWidth = 150 };
        category.Items.Add(Loc.T("FunctionReference.All"));
        foreach (var (_, key) in FunctionCategories) category.Items.Add(Loc.T(key));
        category.SelectedIndex = 0;
        var list = new ListView { Height = 220, SelectionMode = ListViewSelectionMode.Single };
        var detail = new StackPanel { Spacing = 4, MinHeight = 110 };

        void Describe()
        {
            detail.Children.Clear();
            if (list.SelectedItem is not ListViewItem { Tag: FunctionEntry entry })
            {
                detail.Children.Add(Note(Loc.T("FunctionReference.NoSelection")));
                return;
            }
            detail.Children.Add(Note(entry.Summary));
            foreach (var (key, value) in new[] { ("FunctionReference.Syntax", entry.Syntax), ("FunctionReference.Example", entry.Example) })
            {
                detail.Children.Add(new TextBlock { Text = Loc.T(key), FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Margin = new Thickness(0, 4, 0, 0) });
                detail.Children.Add(new TextBlock { Text = value, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, FontFamily = new Microsoft.UI.Xaml.Media.FontFamily("Consolas") });
            }
        }

        void Fill()
        {
            list.Items.Clear();
            var chosen = category.SelectedIndex > 0 ? FunctionCategories[category.SelectedIndex - 1].Value : null;
            foreach (var entry in FunctionCatalog.Matching(search.Text, chosen)) list.Items.Add(new ListViewItem { Content = entry.Name, Tag = entry, MinHeight = 30 });
            if (list.Items.Count > 0 && search.Text.Trim().Length > 0) list.SelectedIndex = 0;
            Describe();
        }
        search.TextChanged += (_, _) => Fill();
        category.SelectionChanged += (_, _) => Fill();
        list.SelectionChanged += (_, _) => Describe();
        Fill();

        var top = new Grid { ColumnSpacing = 8 };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.Children.Add(search);
        Grid.SetColumn(category, 1);
        top.Children.Add(category);
        var form = Form(top, list, detail);
        form.Width = 440;
        var choice = await Ask(Loc.T("FunctionReference.Title"), form, Loc.T("FunctionReference.Insert"));
        if (choice != ContentDialogResult.Primary || list.SelectedItem is not ListViewItem { Tag: FunctionEntry picked }) return;
        grid.BeginEditing("=" + picked.Name + "(");
    }
}

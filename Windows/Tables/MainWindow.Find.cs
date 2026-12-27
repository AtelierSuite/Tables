using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Tables.Engine;
using Windows.System;

namespace Tables;

/// Find and replace, in a bar over the sheet's top corner.
public sealed partial class MainWindow
{
    readonly TextBox findBox = new() { Width = 220 };
    readonly TextBox replaceBox = new() { Width = 220 };
    readonly TextBlock findCount = new() { VerticalAlignment = VerticalAlignment.Center, MinWidth = 70 };
    readonly ToggleMenuFlyoutItem findCase = new(), findWhole = new();
    readonly RadioMenuFlyoutItem[] findLookIn = [new(), new(), new()];
    static readonly string[] LookInValues = ["formulasAndValues", "formulas", "values"];
    List<JsonElement> findMatches = new();
    int findIndex = -1;
    string findQuery = "";
    int findVersion = -1;
    string findSheet = "";
    bool StaleMatches => findQuery != findBox.Text || findVersion != engine.State?.ContentVersion || findSheet != engine.State?.Sheet;

    void BuildFindBar()
    {
        findBox.PlaceholderText = Loc.T("Find.Placeholder");
        replaceBox.PlaceholderText = Loc.T("Find.ReplacePlaceholder");
        Button Tool(string glyph, string key, Action action)
        {
            var button = new Button { Content = new FontIcon { Glyph = glyph, FontSize = 12 }, Padding = new Thickness(0), Width = 32, Height = 32 };
            ToolTipService.SetToolTip(button, Loc.T(key));
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, Loc.T(key));
            button.Click += (_, _) => action();
            return button;
        }
        var options = new MenuFlyout();
        findCase.Text = Loc.T("Find.MatchCase");
        findWhole.Text = Loc.T("Find.MatchWholeCell");
        options.Items.Add(findCase);
        options.Items.Add(findWhole);
        options.Items.Add(new MenuFlyoutSeparator());
        var keys = new[] { "Find.LookIn.FormulasAndValues", "Find.LookIn.Formulas", "Find.LookIn.Values" };
        for (var index = 0; index < findLookIn.Length; index++)
        {
            findLookIn[index].Text = Loc.T(keys[index]);
            findLookIn[index].GroupName = "LookIn";
            findLookIn[index].Click += (_, _) => _ = Search(true);
            options.Items.Add(findLookIn[index]);
        }
        findLookIn[0].IsChecked = true;
        findCase.Click += (_, _) => _ = Search(true);
        findWhole.Click += (_, _) => _ = Search(true);
        var more = new Button { Content = new FontIcon { Glyph = "", FontSize = 12 }, Padding = new Thickness(0), Width = 32, Height = 32, Flyout = options };

        var replace = new Button { Content = Loc.T("Find.Replace") };
        var replaceAll = new Button { Content = Loc.T("Find.ReplaceAll") };
        replace.Click += (_, _) => _ = Replace(false);
        replaceAll.Click += (_, _) => _ = Replace(true);

        var first = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        first.Children.Add(findBox);
        first.Children.Add(Tool("", "Mac.Menu.FindPrevious", () => _ = Step(-1)));
        first.Children.Add(Tool("", "Mac.Menu.FindNext", () => _ = Step(1)));
        first.Children.Add(more);
        first.Children.Add(findCount);
        first.Children.Add(Tool("", "Common.Close", CloseFind));
        var second = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        second.Children.Add(replaceBox);
        second.Children.Add(replace);
        second.Children.Add(replaceAll);
        FindHost.Child = new StackPanel { Spacing = 6, Children = { first, second } };

        findBox.TextChanged += (_, _) => _ = Search(true);
        findBox.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter)
            {
                var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
                _ = Step(shift ? -1 : 1);
                e.Handled = true;
            }
            else if (e.Key == VirtualKey.Escape)
            {
                CloseFind();
                e.Handled = true;
            }
        };
        replaceBox.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter) { _ = Replace(false); e.Handled = true; }
            else if (e.Key == VirtualKey.Escape) { CloseFind(); e.Handled = true; }
        };
    }

    void ShowFind()
    {
        FindHost.Visibility = Visibility.Visible;
        if (engine.State is { } state && state.Selection.Top == state.Selection.Bottom && state.Selection.Left == state.Selection.Right
            && state.EditText.Length > 0 && findBox.Text.Length == 0)
        {
            findBox.Text = state.EditText;
        }
        findBox.Focus(FocusState.Programmatic);
        findBox.SelectAll();
    }

    void CloseFind()
    {
        FindHost.Visibility = Visibility.Collapsed;
        grid.FocusGrid();
    }

    JsonObject FindRequest() => new()
    {
        ["query"] = findBox.Text, ["matchCase"] = findCase.IsChecked, ["wholeCell"] = findWhole.IsChecked,
        ["lookIn"] = LookInValues[Math.Max(Array.FindIndex(findLookIn, item => item.IsChecked), 0)],
    };

    async Task Search(bool reset)
    {
        var query = findBox.Text;
        var result = await engine.Call("find", FindRequest(), quiet: true);
        if (!result.Ok || query != findBox.Text) return;
        findQuery = query;
        findVersion = result.State?.ContentVersion ?? -1;
        findSheet = result.State?.Sheet ?? "";
        findMatches = result.Result.GetProperty("matches").EnumerateArray().ToList();
        if (reset) findIndex = -1;
        findIndex = Math.Min(findIndex, findMatches.Count - 1);
        var count = result.Result.GetProperty("count").GetInt32();
        findCount.Text = query.Length == 0 ? "" : Loc.T("Find.Count", count);
    }

    async Task Step(int by)
    {
        if (StaleMatches) await Search(true);
        if (findMatches.Count == 0) return;
        if (findIndex < 0 && engine.State is { } state)
        {
            // From the selected cell on, on the sheet in front.
            var after = findMatches.FindIndex(match => Text(match, "sheet") == state.Sheet
                && (match.GetProperty("row").GetInt32(), match.GetProperty("column").GetInt32()).CompareTo((state.ActiveRow, state.ActiveColumn)) >= 0);
            findIndex = by > 0 ? (after < 0 ? 0 : after) : (after <= 0 ? findMatches.Count - 1 : after - 1);
        }
        else
        {
            findIndex = (findIndex + by + findMatches.Count) % findMatches.Count;
        }
        await Reveal(findMatches[findIndex]);
    }

    async Task Reveal(JsonElement match)
    {
        if (engine.State?.Sheet != Text(match, "sheet")) await engine.Call("selectSheet", new JsonObject { ["id"] = Text(match, "sheet") });
        await engine.Call("select", new JsonObject { ["row"] = match.GetProperty("row").GetInt32(), ["column"] = match.GetProperty("column").GetInt32() });
        findSheet = Text(match, "sheet");
    }

    async Task Replace(bool all)
    {
        if (findBox.Text.Length == 0) return;
        var request = FindRequest();
        request["replacement"] = replaceBox.Text;
        if (all)
        {
            request["all"] = true;
        }
        else
        {
            if (StaleMatches || findIndex < 0)
            {
                await Step(1);
                return;
            }
            var match = findMatches[findIndex];
            request["sheet"] = Text(match, "sheet");
            request["row"] = match.GetProperty("row").GetInt32();
            request["column"] = match.GetProperty("column").GetInt32();
        }
        var result = await engine.Call("replace", request);
        if (!result.Ok) return;
        var parts = new List<string> { Loc.T("Find.Replaced", result.Result.GetProperty("replaced").GetInt32()) };
        foreach (var (key, label) in new[] { ("invalidFormula", "Find.Skipped.InvalidFormula"), ("formulaResult", "Find.Skipped.FormulaResult"), ("notANumber", "Find.Skipped.NotANumber") })
        {
            var skipped = result.Result.GetProperty(key).GetInt32();
            if (skipped > 0) parts.Add(Loc.T(label, skipped));
        }
        var at = findIndex;
        static (string, string) Address(JsonElement match) => (Text(match, "sheet"), Text(match, "name"));
        var previous = at >= 0 && at < findMatches.Count ? Address(findMatches[at]) : default;
        await Search(false);
        findCount.Text = string.Join("\n", parts);
        if (!all && findMatches.Count > 0)
        {
            var remains = at >= 0 && at < findMatches.Count && Address(findMatches[at]) == previous;
            findIndex = (Math.Max(0, at) + (remains ? 1 : 0)) % findMatches.Count;
            await Reveal(findMatches[findIndex]);
        }
    }
}

using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace Tables;

/// Data validation: the rule editor, and the list a cell's arrow opens.
public sealed partial class MainWindow
{
    readonly MenuFlyoutItem validationItem = new();

    static readonly (string Value, string Key)[] ValidationKinds =
    [
        ("none", "DataValidation.Kind.Any"), ("whole", "DataValidation.Kind.Whole"), ("decimal", "DataValidation.Kind.Decimal"),
        ("list", "DataValidation.Kind.List"), ("date", "DataValidation.Kind.Date"), ("time", "DataValidation.Kind.Time"),
        ("textLength", "DataValidation.Kind.TextLength"), ("custom", "DataValidation.Kind.Custom"),
    ];

    static readonly (string Value, string Key)[] ValidationComparisons =
    [
        ("between", "DataValidation.Comparison.Between"), ("notBetween", "DataValidation.Comparison.NotBetween"),
        ("equal", "DataValidation.Comparison.Equal"), ("notEqual", "DataValidation.Comparison.NotEqual"),
        ("greaterThan", "DataValidation.Comparison.GreaterThan"), ("lessThan", "DataValidation.Comparison.LessThan"),
        ("greaterThanOrEqual", "DataValidation.Comparison.GreaterThanOrEqual"), ("lessThanOrEqual", "DataValidation.Comparison.LessThanOrEqual"),
    ];

    static readonly (string Value, string Key)[] ValidationStyles =
    [
        ("stop", "DataValidation.Style.Stop"), ("warning", "DataValidation.Style.Warning"), ("information", "DataValidation.Style.Information"),
    ];

    static ComboBox Choice((string Value, string Key)[] options, string selected, string header)
    {
        var box = new ComboBox { Header = Loc.T(header), HorizontalAlignment = HorizontalAlignment.Stretch };
        foreach (var (_, key) in options) box.Items.Add(Loc.T(key));
        box.SelectedIndex = Math.Max(Array.FindIndex(options, option => option.Value == selected), 0);
        return box;
    }

    async Task ShowValidation()
    {
        var result = await engine.Call("validationInfo", quiet: true);
        if (!result.Ok || !Flag(result.Result, "allowed")) return;
        var exists = result.Result.TryGetProperty("rule", out var rule);
        string Value(string key, string fallback = "") => exists ? Text(rule, key) : fallback;
        bool On(string key) => !exists || Flag(rule, key);

        var kind = Choice(ValidationKinds, Value("kind", "list"), "DataValidation.Allow");
        var comparison = Choice(ValidationComparisons, Value("comparison", "between"), "DataValidation.Condition");
        var first = new TextBox { Text = Value("value1") };
        var second = new TextBox { Text = Value("value2"), Header = Loc.T("DataValidation.Maximum") };
        var hint = Note("");
        var blank = new CheckBox { Content = Loc.T("DataValidation.IgnoreBlank"), IsChecked = On("allowsBlank") };
        var arrow = new CheckBox { Content = Loc.T("DataValidation.ShowDropDown"), IsChecked = On("showsDropDown") };
        var showInput = new CheckBox { Content = Loc.T("DataValidation.Input.Show"), IsChecked = On("showsInput") };
        var inputTitle = new TextBox { Text = Value("promptTitle"), PlaceholderText = Loc.T("DataValidation.Field.Title") };
        var inputMessage = new TextBox { Text = Value("promptMessage"), PlaceholderText = Loc.T("DataValidation.Field.Message") };
        var showError = new CheckBox { Content = Loc.T("DataValidation.Error.Show"), IsChecked = On("showsError") };
        var style = Choice(ValidationStyles, Value("style", "stop"), "DataValidation.Error.Style");
        var errorTitle = new TextBox { Text = Value("errorTitle"), PlaceholderText = Loc.T("DataValidation.Field.Title") };
        var errorMessage = new TextBox { Text = Value("errorMessage"), PlaceholderText = Loc.T("DataValidation.Field.Message") };

        void Arrange()
        {
            var chosen = ValidationKinds[kind.SelectedIndex].Value;
            var compares = chosen is "whole" or "decimal" or "date" or "time" or "textLength";
            var two = compares && comparison.SelectedIndex < 2;
            comparison.Visibility = compares ? Visibility.Visible : Visibility.Collapsed;
            first.Visibility = chosen == "none" ? Visibility.Collapsed : Visibility.Visible;
            first.Header = Loc.T(chosen == "list" ? "DataValidation.Source" : chosen == "custom" ? "DataValidation.Formula" : two ? "DataValidation.Minimum" : "DataValidation.Value");
            second.Visibility = two ? Visibility.Visible : Visibility.Collapsed;
            hint.Text = Loc.T(chosen == "list" ? "DataValidation.Source.Footer" : "DataValidation.Value.Footer");
            hint.Visibility = first.Visibility;
            arrow.Visibility = chosen == "list" ? Visibility.Visible : Visibility.Collapsed;
            blank.Visibility = first.Visibility;
        }
        kind.SelectionChanged += (_, _) => Arrange();
        comparison.SelectionChanged += (_, _) => Arrange();
        Arrange();

        static TextBlock Section(string key) => new() { Text = Loc.T(key), FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Margin = new Thickness(0, 6, 0, 0) };
        var form = Flag(result.Result, "listsOnly") ? Form(first, Note(Loc.T("DataValidation.Menu.Footer"))) : Form(kind, comparison, first, second, hint, blank, arrow,
            Section("DataValidation.Input.Section"), showInput, inputTitle, inputMessage,
            Section("DataValidation.Error.Section"), showError, style, errorTitle, errorMessage);
        form.Margin = new Thickness(0, 0, 14, 0);
        var choice = await Ask(Loc.T("DataValidation.Title"), new ScrollViewer { Content = form, MaxHeight = 440 },
            Loc.T("DataValidation.Done"), exists ? Loc.T("DataValidation.Clear") : null);
        if (choice == ContentDialogResult.Secondary)
        {
            await engine.Call("clearValidation");
        }
        else if (choice == ContentDialogResult.Primary)
        {
            await engine.Call("setValidation", new JsonObject
            {
                ["kind"] = ValidationKinds[kind.SelectedIndex].Value, ["comparison"] = ValidationComparisons[comparison.SelectedIndex].Value,
                ["value1"] = first.Text, ["value2"] = second.Visibility == Visibility.Visible ? second.Text : "",
                ["allowsBlank"] = blank.IsChecked == true, ["showsDropDown"] = arrow.IsChecked == true,
                ["showsInput"] = showInput.IsChecked == true, ["promptTitle"] = inputTitle.Text, ["promptMessage"] = inputMessage.Text,
                ["showsError"] = showError.IsChecked == true, ["style"] = ValidationStyles[style.SelectedIndex].Value,
                ["errorTitle"] = errorTitle.Text, ["errorMessage"] = errorMessage.Text,
            });
        }
    }

    async Task ShowDropDown(Rect cell)
    {
        var result = await engine.Call("validationItems", quiet: true);
        if (!result.Ok) return;
        var menu = new MenuFlyout();
        foreach (var entry in result.Result.GetProperty("items").EnumerateArray())
        {
            var text = entry.GetString() ?? "";
            menu.Items.Add(Item(text, () => _ = engine.Call("enter", new JsonObject { ["text"] = text })));
        }
        if (menu.Items.Count == 0) return;
        menu.ShowAt(grid, new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions
        {
            Position = new Point(cell.X, cell.Bottom), Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedLeft,
        });
    }
}

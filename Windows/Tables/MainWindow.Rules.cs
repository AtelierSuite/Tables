using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.UI;

namespace Tables;

/// Conditional formatting: rules added from presets, and the sheet's rules reordered and removed.
public sealed partial class MainWindow
{
    readonly MenuFlyoutSubItem rulesItem = new();

    static readonly (string Value, string Key)[] RuleStyles =
    [
        ("lightRed", "CellRules.Style.LightRed"), ("yellow", "CellRules.Style.Yellow"), ("green", "CellRules.Style.Green"),
        ("lightRedFill", "CellRules.Style.LightRedFill"), ("redText", "CellRules.Style.RedText"), ("bold", "CellRules.Style.Bold"),
    ];

    void BuildRulesMenu()
    {
        rulesItem.Text = Loc.T("CellRules.Formatting");
        MenuFlyoutItem Preset(string key, string preset) => Item(Loc.T(key), () => _ = AddRule(preset, Loc.T(key)));
        rulesItem.Items.Add(new MenuFlyoutSubItem
        {
            Text = Loc.T("CellRules.Add.Highlight"),
            Items =
            {
                Preset("CellRules.Preset.GreaterThan", "greaterThan"), Preset("CellRules.Preset.LessThan", "lessThan"),
                Preset("CellRules.Preset.Between", "between"), Preset("CellRules.Preset.EqualTo", "equalTo"),
                Preset("CellRules.Preset.TextContains", "textContains"), Preset("CellRules.Kind.Duplicates", "duplicates"),
                Preset("CellRules.Kind.Unique", "unique"),
            },
        });
        rulesItem.Items.Add(new MenuFlyoutSubItem
        {
            Text = Loc.T("CellRules.Add.Ranking"),
            Items =
            {
                Preset("CellRules.Preset.Top10", "top"), Preset("CellRules.Preset.Bottom10", "bottom"),
                Preset("CellRules.Kind.AboveAverage", "aboveAverage"), Preset("CellRules.Kind.BelowAverage", "belowAverage"),
            },
        });
        rulesItem.Items.Add(new MenuFlyoutSubItem
        {
            Text = Loc.T("CellRules.Add.Visual"),
            Items =
            {
                Preset("CellRules.Kind.DataBar", "dataBar"), Preset("CellRules.Kind.ColorScale", "colorScale"), Preset("CellRules.Kind.IconSet", "iconSet"),
            },
        });
        rulesItem.Items.Add(Item(Loc.T("CellRules.Kind.Formula") + "…", () => _ = AddRule("formula", Loc.T("CellRules.Kind.Formula"))));
        rulesItem.Items.Add(new MenuFlyoutSeparator());
        rulesItem.Items.Add(Item(Loc.T("Windows.Rules.Manage"), () => _ = ManageRules()));
    }

    async Task AddRule(string preset, string title)
    {
        var arguments = new JsonObject { ["preset"] = preset };
        if (preset is not ("dataBar" or "colorScale" or "iconSet"))
        {
            var rows = new List<UIElement>();
            var first = new TextBox { Header = Loc.T(preset == "formula" ? "CellRules.Formula" : preset == "between" ? "DataValidation.Minimum" : "CellRules.Value") };
            var second = new TextBox { Header = Loc.T("DataValidation.Maximum") };
            var count = new NumberBox { Header = Loc.T("CellRules.Rank.Count"), Value = 10, Minimum = 1, SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline };
            var percent = new CheckBox { Content = Loc.T("CellRules.Rank.Percent") };
            var style = Choice(RuleStyles, "lightRed", "CellRules.Style");
            if (preset is "greaterThan" or "lessThan" or "equalTo" or "between" or "textContains" or "formula") rows.Add(first);
            if (preset == "between") rows.Add(second);
            if (preset == "formula") rows.Add(Note(Loc.T("CellRules.Formula.Footer", engine.State is { } state ? SheetNameOfCell(state) : "A1")));
            if (preset is "top" or "bottom") { rows.Add(count); rows.Add(percent); }
            rows.Add(style);
            if (await Ask(title.TrimEnd('…'), Form(rows.ToArray()), Loc.T("Common.OK")) != ContentDialogResult.Primary) return;
            arguments["value1"] = first.Text;
            arguments["value2"] = second.Text;
            arguments["count"] = double.IsNaN(count.Value) ? 10 : (int)count.Value;
            arguments["percent"] = percent.IsChecked == true;
            arguments["style"] = RuleStyles[style.SelectedIndex].Value;
        }
        await engine.Call("addRule", arguments);
        grid.FocusGrid();
    }

    static string SheetNameOfCell(Engine.EngineState state) =>
        Sheet.SheetMetrics.ColumnName(Math.Min(state.Selection.Left, state.Selection.Right)) + (Math.Min(state.Selection.Top, state.Selection.Bottom) + 1);

    static string RuleSummary(JsonElement rule)
    {
        string Symbol(string comparison) => comparison switch
        {
            "lessThan" => "<", "lessThanOrEqual" => "≤", "equal" => "=", "notEqual" => "≠", "greaterThanOrEqual" => "≥", "greaterThan" => ">", _ => "",
        };
        switch (Text(rule, "category"))
        {
            case "cellValue":
                var values = rule.GetProperty("values").EnumerateArray().Select(value => value.GetString() ?? "").ToList();
                var comparison = Text(rule, "comparison");
                string first = values.ElementAtOrDefault(0) ?? "", second = values.ElementAtOrDefault(1) ?? "";
                var condition = comparison switch
                {
                    "between" => Loc.T("CellRules.Summary.Between", first, second),
                    "notBetween" => Loc.T("CellRules.Summary.NotBetween", first, second),
                    _ => $"{Symbol(comparison)} {first}",
                };
                return Loc.T("CellRules.Summary.CellValue", condition);
            case "formula": return "=" + Text(rule, "formula");
            case "topBottom":
                var amount = rule.GetProperty("count").GetInt32() + (Flag(rule, "percent") ? "%" : "");
                return Loc.T(Flag(rule, "bottom") ? "CellRules.Summary.Bottom" : "CellRules.Summary.Top", amount);
            case "average": return Loc.T(Flag(rule, "above") ? "CellRules.Kind.AboveAverage" : "CellRules.Kind.BelowAverage");
            case "duplicates": return Loc.T("CellRules.Kind.Duplicates");
            case "unique": return Loc.T("CellRules.Kind.Unique");
            case "colorScale": return Loc.T(rule.GetProperty("stops").GetInt32() > 2 ? "CellRules.Summary.ThreeColorScale" : "CellRules.Summary.TwoColorScale");
            case "dataBar": return Loc.T("CellRules.Kind.DataBar");
            default: return Loc.T("CellRules.Kind.IconSet");
        }
    }

    static Color? RuleColor(JsonElement rule, string key)
    {
        var hex = Text(rule, key);
        if (hex.Length != 8 || !uint.TryParse(hex, System.Globalization.NumberStyles.HexNumber, null, out var value)) return null;
        return Color.FromArgb(255, (byte)(value >> 16), (byte)(value >> 8), (byte)value);
    }

    async Task ManageRules()
    {
        var scope = new ComboBox { Items = { Loc.T("CellRules.Formatting.Selection"), Loc.T("CellRules.Formatting.Sheet") }, SelectedIndex = 0, MinWidth = 160 };
        var list = new StackPanel { Spacing = 6 };

        Button Tool(string glyph, string key, bool enabled, Func<Task> action)
        {
            var button = new Button { Content = new FontIcon { Glyph = glyph, FontSize = 12 }, Padding = new Thickness(8, 6, 8, 6), IsEnabled = enabled };
            ToolTipService.SetToolTip(button, Loc.T(key));
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, Loc.T(key));
            button.Click += async (_, _) => { await action(); await Fill(); };
            return button;
        }

        async Task Fill()
        {
            list.Children.Clear();
            var result = await engine.Call("rules", quiet: true);
            if (!result.Ok) return;
            var rules = result.Result.GetProperty("rules").EnumerateArray().ToList();
            foreach (var rule in rules)
            {
                if (scope.SelectedIndex == 0 && !Flag(rule, "touches")) continue;
                var index = rule.GetProperty("index").GetInt32();
                var swatch = new Border
                {
                    Width = 30, Height = 22, CornerRadius = new CornerRadius(4), VerticalAlignment = VerticalAlignment.Center,
                    BorderThickness = new Thickness(1), BorderBrush = (Brush)Application.Current.Resources["ControlStrokeColorDefaultBrush"],
                    Background = new SolidColorBrush(RuleColor(rule, "fill") ?? (rule.TryGetProperty("colors", out var colors) && colors.GetArrayLength() > 0
                        && uint.TryParse(colors[colors.GetArrayLength() - 1].GetString(), System.Globalization.NumberStyles.HexNumber, null, out var last)
                        ? Color.FromArgb(255, (byte)(last >> 16), (byte)(last >> 8), (byte)last) : Microsoft.UI.Colors.Transparent)),
                    Child = new TextBlock
                    {
                        Text = "Aa", FontSize = 11, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
                        FontWeight = Flag(rule, "bold") ? Microsoft.UI.Text.FontWeights.Bold : Microsoft.UI.Text.FontWeights.Normal,
                        Foreground = RuleColor(rule, "text") is { } text ? new SolidColorBrush(text) : (Brush)Application.Current.Resources["TextFillColorPrimaryBrush"],
                    },
                };
                var labels = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
                labels.Children.Add(new TextBlock { Text = RuleSummary(rule), TextTrimming = TextTrimming.CharacterEllipsis });
                var ranges = Note(Text(rule, "ranges"));
                ranges.FontSize = 12;
                ranges.TextWrapping = TextWrapping.NoWrap;
                ranges.TextTrimming = TextTrimming.CharacterEllipsis;
                labels.Children.Add(ranges);
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var tools = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
                tools.Children.Add(Tool("", "CellRules.MoveUp", index > 0, () => engine.Call("moveRule", new JsonObject { ["index"] = index, ["by"] = -1 })));
                tools.Children.Add(Tool("", "CellRules.MoveDown", index < rules.Count - 1, () => engine.Call("moveRule", new JsonObject { ["index"] = index, ["by"] = 1 })));
                tools.Children.Add(Tool("", "CellRules.DeleteRule", true, () => engine.Call("removeRule", new JsonObject { ["index"] = index })));
                row.Children.Add(swatch);
                Grid.SetColumn(labels, 1);
                row.Children.Add(labels);
                Grid.SetColumn(tools, 2);
                row.Children.Add(tools);
                list.Children.Add(row);
            }
            if (list.Children.Count == 0) list.Children.Add(Note(Loc.T("CellRules.Formatting.Empty")));
        }
        scope.SelectionChanged += async (_, _) => await Fill();
        await Fill();
        var form = Form(scope, new ScrollViewer { Content = list, MaxHeight = 320, MinHeight = 120 });
        form.Width = 440;
        await Ask(Loc.T("CellRules.Formatting"), form, null, close: Loc.T("DataValidation.Done"));
    }
}

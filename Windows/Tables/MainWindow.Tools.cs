using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Tables.Engine;
using Windows.System;

namespace Tables;

/// The dialogs behind the menus: sorting and filtering, links, comments, names, protection and properties.
public sealed partial class MainWindow
{
    static string Heading(string key) => Loc.T(key).TrimEnd('…');

    static string Text(JsonElement element, string key) =>
        element.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() ?? "" : "";

    static bool Flag(JsonElement element, string key) =>
        element.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.True;

    static StackPanel Form(params UIElement[] rows)
    {
        var panel = new StackPanel { Spacing = 10, MinWidth = 340 };
        foreach (var row in rows) panel.Children.Add(row);
        return panel;
    }

    static TextBlock Note(string text) => new()
    {
        Text = text, TextWrapping = TextWrapping.Wrap, Foreground = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
    };

    async Task<ContentDialogResult> Ask(string title, object content, string? primary, string? secondary = null, string? close = null, Func<bool>? validate = null)
    {
        if (prompting) return ContentDialogResult.None;
        prompting = true;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot, Title = title, Content = content, CloseButtonText = close ?? Loc.T("Common.Cancel"),
                DefaultButton = primary != null ? ContentDialogButton.Primary : ContentDialogButton.Close,
            };
            if (primary != null) dialog.PrimaryButtonText = primary;
            if (secondary != null) dialog.SecondaryButtonText = secondary;
            if (validate != null) dialog.PrimaryButtonClick += (_, args) => args.Cancel = !validate();
            return await dialog.ShowAsync();
        }
        catch
        {
            return ContentDialogResult.None;
        }
        finally
        {
            prompting = false;
            grid.FocusGrid();
        }
    }

    async Task Try(string command, JsonObject? arguments = null)
    {
        var result = await engine.Call(command, arguments);
        if (!result.Ok && !string.IsNullOrEmpty(result.Error)) await ShowMessage(result.Error);
    }

    async Task EditNumbersChart()
    {
        var response = await engine.Call("numbersCharts", quiet: true);
        if (!response.Ok) return;
        var charts = response.Result.GetProperty("charts").EnumerateArray().ToArray();
        if (charts.Length == 0) return;
        var picker = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch, Header = Heading("Chart.Menu.Edit") };
        foreach (var chart in charts)
            picker.Items.Add($"{picker.Items.Count + 1}. {Text(chart, "title")}");
        var title = new TextBox { Header = Loc.T("Chart.Title.Placeholder") };
        var legend = new CheckBox { Content = Loc.T("Chart.Legend") };
        var alt = new TextBox { Header = Loc.T("Object.AltText"), TextWrapping = TextWrapping.Wrap, AcceptsReturn = true };
        var summary = Note("");
        var dimensions = new[] { "x", "y", "width", "height" }.ToDictionary(key => key, key => new NumberBox
        {
            Header = Loc.T("Chart.Frame." + char.ToUpperInvariant(key[0]) + key[1..]),
            Minimum = key is "width" or "height" ? double.Epsilon : double.MinValue,
            SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact
        });
        var canvas = new Microsoft.Graphics.Canvas.UI.Xaml.CanvasControl { Height = 210 };
        Sheet.LineChart? plot = null;
        canvas.Draw += (_, args) => plot?.Draw(args.DrawingSession, new Windows.Foundation.Rect(0, 0, canvas.ActualWidth, canvas.ActualHeight), 1);
        picker.SelectionChanged += (_, _) =>
        {
            if (picker.SelectedIndex < 0) return;
            var item = charts[picker.SelectedIndex];
            title.Text = Text(item, "title");
            legend.IsChecked = Flag(item, "legend");
            alt.Text = Text(item, "alt");
            title.IsEnabled = legend.IsEnabled = alt.IsEnabled = Flag(item, "editable");
            foreach (var (key, box) in dimensions)
            {
                var show = item.TryGetProperty("frame", out var frame) && (key is "x" or "y" || Flag(item, "canResize"));
                box.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
                box.IsEnabled = show && title.IsEnabled;
                if (show) box.Value = frame.GetProperty(key).GetDouble();
            }
            CheckDraft();
            var hasPreview = item.TryGetProperty("preview", out var preview);
            plot = hasPreview && Sheet.LineChart.Supports(preview) ? new Sheet.LineChart(preview) : null;
            canvas.Visibility = plot == null ? Visibility.Collapsed : Visibility.Visible;
            canvas.Invalidate();
            summary.Visibility = hasPreview && plot == null ? Visibility.Visible : Visibility.Collapsed;
            summary.Text = hasPreview && plot == null
                ? string.Join("\n", preview.GetProperty("series").EnumerateArray().Take(6).Select(series =>
                    Text(series, "name") + "  " + string.Join(", ", series.GetProperty("values").EnumerateArray().Take(8))))
                : "";
        };
        void CheckDraft()
        {
            if (picker.SelectedIndex < 0) return;
            var item = charts[picker.SelectedIndex];
            picker.IsEnabled = title.Text == Text(item, "title") && alt.Text == Text(item, "alt")
                && legend.IsChecked == Flag(item, "legend") && (!item.TryGetProperty("frame", out var frame)
                    || dimensions.All(pair => !pair.Value.IsEnabled || pair.Value.Value == frame.GetProperty(pair.Key).GetDouble()));
        }
        foreach (var box in dimensions.Values) box.ValueChanged += (_, _) => CheckDraft();
        title.TextChanged += (_, _) => CheckDraft();
        alt.TextChanged += (_, _) => CheckDraft();
        legend.Checked += (_, _) => CheckDraft();
        legend.Unchecked += (_, _) => CheckDraft();
        picker.SelectedIndex = 0;
        var panel = Form(picker, canvas, summary, title, legend, alt);
        foreach (var box in dimensions.Values) panel.Children.Add(box);
        var result = await Ask(Heading("Chart.Menu.Edit"), new ScrollViewer { Content = panel, MaxHeight = 460 }, Loc.T("Common.OK"));
        canvas.RemoveFromVisualTree();
        if (result != ContentDialogResult.Primary || picker.SelectedIndex < 0 || !title.IsEnabled) return;
        var update = new JsonObject
        {
            ["chart"] = Text(charts[picker.SelectedIndex], "id"), ["title"] = title.Text,
            ["legend"] = legend.IsChecked == true, ["alt"] = alt.Text,
        };
        var placement = new JsonObject();
        foreach (var (key, box) in dimensions)
            if (box.IsEnabled && double.IsFinite(box.Value)) placement[key] = box.Value;
        if (placement.Count > 0) update["frame"] = placement;
        await Try("updateNumbersChart", update);
    }

    async Task EditLineChart(string id)
    {
        var response = await engine.Call("charts", new JsonObject { ["chartsOnly"] = true }, quiet: true);
        if (!response.Ok || !Flag(response.Result, "allowed")) return;
        var chart = response.Result.GetProperty("charts").EnumerateArray().FirstOrDefault(c => Text(c, "id") == id);
        if (chart.ValueKind != JsonValueKind.Object) return;
        var title = new TextBox { Header = Loc.T("Chart.Title.Placeholder"), Text = Text(chart, "ownTitle"), PlaceholderText = Text(chart, "title") };
        var legend = new CheckBox { Content = Loc.T("Chart.Legend"), IsChecked = Text(chart, "legend") != "" };
        var canDelete = chart.GetProperty("frame").ValueKind == JsonValueKind.Array;
        var result = await Ask(Heading("Chart.Menu.Edit"), Form(title, legend, Note(Text(chart, "alt"))),
            Loc.T("Common.OK"), canDelete ? Loc.T("Chart.Menu.Delete") : null);
        if (result == ContentDialogResult.None) return;
        var args = new JsonObject { ["chart"] = id };
        if (result == ContentDialogResult.Secondary) { await Try("deleteChart", args); return; }
        if (title.Text != Text(chart, "ownTitle")) args["title"] = title.Text;
        if (legend.IsChecked != (Text(chart, "legend") != "")) args["legend"] = legend.IsChecked == true ? "b" : "";
        if (args.Count > 1) await Try("updateChart", args);
    }

    // MARK: - View

    void ToggleView(string option, bool isOn) => _ = engine.Call("viewOption", new JsonObject { ["option"] = option, ["on"] = isOn });

    // MARK: - Sorting

    async Task ShowSort()
    {
        var result = await engine.Call("sortInfo", quiet: true);
        if (!result.Ok) return;
        var info = result.Result;
        var columns = info.GetProperty("columns").EnumerateArray().ToList();
        var hasHeader = new CheckBox { Content = Loc.T("Sort.HasHeader"), IsChecked = Flag(info, "hasHeader") };
        var levels = new List<(ComboBox Column, ComboBox Order)>();
        var rows = new List<UIElement> { Note($"{Loc.T("Sort.Range")}: {Text(info, "name")}"), hasHeader };

        void Fill(ComboBox box, bool optional)
        {
            var chosen = box.SelectedIndex;
            box.Items.Clear();
            if (optional) box.Items.Add("—");
            foreach (var column in columns)
            {
                var header = Text(column, "header");
                box.Items.Add(hasHeader.IsChecked == true && header.Length > 0 ? header : Loc.T("Sort.ColumnName", Text(column, "letter")));
            }
            box.SelectedIndex = chosen;
        }

        for (var level = 0; level < 3; level++)
        {
            var column = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch, Header = Loc.T(level == 0 ? "Sort.SortBy" : "Sort.ThenBy") };
            var order = new ComboBox { Header = Loc.T("Sort.Order"), MinWidth = 130 };
            order.Items.Add(Loc.T("Sort.Order.Ascending"));
            order.Items.Add(Loc.T("Sort.Order.Descending"));
            order.SelectedIndex = 0;
            Fill(column, level > 0);
            column.SelectedIndex = level == 0 ? Math.Max(columns.FindIndex(c => c.GetProperty("column").GetInt32() == info.GetProperty("column").GetInt32()), 0) : 0;
            levels.Add((column, order));
            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            Grid.SetColumn(order, 1);
            row.Children.Add(column);
            row.Children.Add(order);
            rows.Add(row);
        }
        void Refill()
        {
            for (var level = 0; level < levels.Count; level++) Fill(levels[level].Column, level > 0);
        }
        hasHeader.Checked += (_, _) => Refill();
        hasHeader.Unchecked += (_, _) => Refill();

        if (await Ask(Heading("Sort.Custom"), Form(rows.ToArray()), Loc.T("Sort.Apply")) != ContentDialogResult.Primary) return;
        var keys = new JsonArray();
        for (var level = 0; level < levels.Count; level++)
        {
            var index = levels[level].Column.SelectedIndex - (level > 0 ? 1 : 0);
            if (index < 0) continue;
            keys.Add(new JsonObject { ["column"] = columns[index].GetProperty("column").GetInt32(), ["ascending"] = levels[level].Order.SelectedIndex == 0 });
        }
        var range = CellRange.Parse(info.GetProperty("range"));
        await Try("sortRange", new JsonObject
        {
            ["keys"] = keys, ["hasHeader"] = hasHeader.IsChecked == true,
            ["row"] = range.Top, ["column"] = range.Left, ["endRow"] = range.Bottom, ["endColumn"] = range.Right,
        });
    }

    // MARK: - Filtering

    static readonly (string Kind, string Key, string Comparison, string Shape)[] FilterConditions =
    [
        ("equals", "Filter.Condition.Equals", "equal", "plain"), ("doesNotEqual", "Filter.Condition.DoesNotEqual", "notEqual", "plain"),
        ("greaterThan", "Filter.Condition.GreaterThan", "greaterThan", ""), ("greaterThanOrEqual", "Filter.Condition.GreaterThanOrEqual", "greaterThanOrEqual", ""),
        ("lessThan", "Filter.Condition.LessThan", "lessThan", ""), ("lessThanOrEqual", "Filter.Condition.LessThanOrEqual", "lessThanOrEqual", ""),
        ("contains", "Filter.Condition.Contains", "equal", "inside"), ("doesNotContain", "Filter.Condition.DoesNotContain", "notEqual", "inside"),
        ("beginsWith", "Filter.Condition.BeginsWith", "equal", "start"), ("endsWith", "Filter.Condition.EndsWith", "equal", "end"),
        ("top", "Filter.Condition.Top", "top", ""), ("bottom", "Filter.Condition.Bottom", "bottom", ""),
        ("aboveAverage", "Filter.Condition.AboveAverage", "aboveAverage", "none"), ("belowAverage", "Filter.Condition.BelowAverage", "belowAverage", "none"),
        ("today", "Filter.Condition.Today", "today", "none"), ("yesterday", "Filter.Condition.Yesterday", "yesterday", "none"),
        ("tomorrow", "Filter.Condition.Tomorrow", "tomorrow", "none"), ("thisWeek", "Filter.Condition.ThisWeek", "thisWeek", "none"),
        ("lastWeek", "Filter.Condition.LastWeek", "lastWeek", "none"), ("nextWeek", "Filter.Condition.NextWeek", "nextWeek", "none"),
        ("thisMonth", "Filter.Condition.ThisMonth", "thisMonth", "none"), ("lastMonth", "Filter.Condition.LastMonth", "lastMonth", "none"),
        ("nextMonth", "Filter.Condition.NextMonth", "nextMonth", "none"), ("thisQuarter", "Filter.Condition.ThisQuarter", "thisQuarter", "none"),
        ("lastQuarter", "Filter.Condition.LastQuarter", "lastQuarter", "none"), ("nextQuarter", "Filter.Condition.NextQuarter", "nextQuarter", "none"),
        ("thisYear", "Filter.Condition.ThisYear", "thisYear", "none"), ("lastYear", "Filter.Condition.LastYear", "lastYear", "none"),
        ("nextYear", "Filter.Condition.NextYear", "nextYear", "none"), ("yearToDate", "Filter.Condition.YearToDate", "yearToDate", "none"),
    ];

    /// The condition the panel shows for one the filter holds: which kind, and the value without its wildcards.
    static (int Index, string Value) DescribeCondition(string comparison, string value)
    {
        var shape = "plain";
        if (comparison is "equal" or "notEqual")
        {
            if (value.Length > 2 && value.StartsWith('*') && value.EndsWith('*')) { shape = "inside"; value = value[1..^1]; }
            else if (comparison == "equal" && value.Length > 1 && value.EndsWith('*')) { shape = "start"; value = value[..^1]; }
            else if (comparison == "equal" && value.Length > 1 && value.StartsWith('*')) { shape = "end"; value = value[1..]; }
            value = value.Replace("~*", "*").Replace("~?", "?").Replace("~~", "~");
        }
        var index = Array.FindIndex(FilterConditions, c => c.Comparison == comparison && (c.Shape == shape || c.Shape is "" or "none"));
        return (Math.Max(index, 0), value);
    }

    async Task ShowFilter(int? column = null)
    {
        if (engine.State?.HasFilter != true)
        {
            await engine.Call("toggleFilter");
            if (engine.State?.HasFilter != true) return;
        }
        var arguments = new JsonObject();
        if (column != null) arguments["column"] = column;
        var result = await engine.Call("filterInfo", arguments, quiet: true);
        if (!result.Ok || result.Result.ValueKind != JsonValueKind.Object) return;
        var info = result.Result;
        var target = info.GetProperty("column").GetInt32();
        var values = info.GetProperty("values").EnumerateArray().Select(v => v.GetString() ?? "").ToList();
        HashSet<string>? shown = info.TryGetProperty("shown", out var kept) ? kept.EnumerateArray().Select(v => v.GetString() ?? "").ToHashSet() : null;
        var hasBlanks = Flag(info, "hasBlanks");
        var blanksShown = shown == null || Flag(info, "blanks");

        var search = new TextBox { PlaceholderText = Loc.T("Filter.Search") };
        var all = new CheckBox { Content = Loc.T("Filter.SelectAll"), IsChecked = shown == null };
        var list = new StackPanel();
        var boxes = new List<CheckBox>();
        foreach (var value in values)
        {
            var box = new CheckBox { Content = value, IsChecked = shown == null || shown.Contains(value), MinHeight = 28, Padding = new Thickness(8, 2, 0, 2) };
            boxes.Add(box);
            list.Children.Add(box);
        }
        CheckBox? blanks = null;
        if (hasBlanks)
        {
            blanks = new CheckBox { Content = Loc.T("Filter.Blanks"), IsChecked = blanksShown, MinHeight = 28, Padding = new Thickness(8, 2, 0, 2) };
            list.Children.Add(blanks);
        }
        all.Click += (_, _) =>
        {
            foreach (var box in boxes.Where(box => box.Visibility == Visibility.Visible)) box.IsChecked = all.IsChecked == true;
            if (blanks != null) blanks.IsChecked = all.IsChecked == true;
        };
        search.TextChanged += (_, _) =>
        {
            foreach (var box in boxes)
            {
                box.Visibility = ((string)box.Content).Contains(search.Text, StringComparison.CurrentCultureIgnoreCase) ? Visibility.Visible : Visibility.Collapsed;
            }
        };
        var scroll = new ScrollViewer { Content = list, MaxHeight = 220 };

        var kind = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch, Header = Loc.T("Filter.Condition.Kind") };
        foreach (var condition in FilterConditions) kind.Items.Add(Loc.T(condition.Key));
        var conditionValue = new TextBox { PlaceholderText = Loc.T("Filter.Condition.Value") };
        if (info.TryGetProperty("condition", out var existing))
        {
            var (index, value) = DescribeCondition(Text(existing, "comparison"), Text(existing, "value"));
            kind.SelectedIndex = index;
            conditionValue.Text = value;
        }
        var join = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch, Header = Loc.T("Filter.Condition.Join") };
        foreach (var key in new[] { "Single", "And", "Or" }) join.Items.Add(Loc.T("Filter.Condition." + key));
        join.SelectedIndex = 0;
        var secondKind = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch, Header = Loc.T("Filter.Condition.Kind") };
        foreach (var item in FilterConditions.TakeWhile(item => item.Kind != "top")) secondKind.Items.Add(Loc.T(item.Key));
        secondKind.SelectedIndex = 0;
        var secondValue = new TextBox { PlaceholderText = Loc.T("Filter.Condition.Value") };
        if (info.TryGetProperty("second", out var second))
        {
            var (index, value) = DescribeCondition(Text(second, "comparison"), Text(second, "value"));
            secondKind.SelectedIndex = index;
            secondValue.Text = value;
            join.SelectedIndex = info.GetProperty("matchesBoth").GetBoolean() ? 1 : 2;
        }
        var rows = new List<UIElement> { search, all, scroll };
        var more = info.GetProperty("more").GetInt32();
        if (more > 0) rows.Add(Note(Loc.T("Filter.MoreValues", more)));
        void ShowConditionValue()
        {
            conditionValue.Visibility = kind.SelectedIndex >= 0 && FilterConditions[kind.SelectedIndex].Shape == "none"
                ? Visibility.Collapsed : Visibility.Visible;
            var canCombine = kind.SelectedIndex >= 0 && kind.SelectedIndex < secondKind.Items.Count;
            join.Visibility = canCombine ? Visibility.Visible : Visibility.Collapsed;
            secondKind.Visibility = secondValue.Visibility = canCombine && join.SelectedIndex > 0 ? Visibility.Visible : Visibility.Collapsed;
        }
        join.SelectionChanged += (_, _) => ShowConditionValue();
        kind.SelectionChanged += (_, _) => ShowConditionValue();
        // Choosing values by hand takes the place of a condition that has no value to clear.
        void LeaveCondition(object sender, RoutedEventArgs e)
        {
            if (kind.SelectedIndex >= 0 && FilterConditions[kind.SelectedIndex].Shape == "none") kind.SelectedIndex = -1;
        }
        foreach (var box in boxes) box.Click += LeaveCondition;
        if (blanks != null) blanks.Click += LeaveCondition;
        all.Click += LeaveCondition;
        ShowConditionValue();
        if (!Flag(info, "valuesOnly"))
        {
            rows.Add(kind);
            rows.Add(conditionValue);
            rows.Add(join);
            rows.Add(secondKind);
            rows.Add(secondValue);
        }

        var title = $"{Heading("Filter.Show")} ({Text(info, "letter")})";
        bool ValidatePair()
        {
            if (secondKind.Visibility != Visibility.Visible) return true;
            if (string.IsNullOrWhiteSpace(conditionValue.Text)) conditionValue.Focus(FocusState.Programmatic);
            else if (string.IsNullOrWhiteSpace(secondValue.Text)) secondValue.Focus(FocusState.Programmatic);
            else return true;
            return false;
        }
        var choice = await Ask(title, Form(rows.ToArray()), Loc.T("Common.Apply"), Loc.T("Filter.ClearColumn"), validate: ValidatePair);
        if (choice == ContentDialogResult.None) return;
        var request = new JsonObject { ["column"] = target };
        if (choice == ContentDialogResult.Primary)
        {
            if (secondKind.Visibility == Visibility.Visible)
            {
                request["second"] = new JsonObject { ["condition"] = FilterConditions[secondKind.SelectedIndex].Kind, ["value"] = secondValue.Text };
                request["matchesBoth"] = join.SelectedIndex == 1;
            }
            if (kind.SelectedIndex >= 0 && FilterConditions[kind.SelectedIndex].Shape == "none")
            {
                request["condition"] = FilterConditions[kind.SelectedIndex].Kind;
            }
            else if (kind.SelectedIndex >= 0 && conditionValue.Text.Trim().Length > 0)
            {
                request["condition"] = FilterConditions[kind.SelectedIndex].Kind;
                request["value"] = conditionValue.Text;
            }
            else if (boxes.Any(box => box.IsChecked != true) || blanks is { IsChecked: false })
            {
                var chosen = new JsonArray();
                foreach (var box in boxes.Where(box => box.IsChecked == true)) chosen.Add((string)box.Content);
                request["values"] = chosen;
                request["blanks"] = blanks?.IsChecked == true;
            }
        }
        await Try("setFilter", request);
    }

    // MARK: - Links

    async Task EditLink()
    {
        var result = await engine.Call("linkInfo", quiet: true);
        if (!result.Ok) return;
        var exists = Flag(result.Result, "exists");
        var target = new TextBox { Header = Loc.T("Hyperlink.Target"), PlaceholderText = Loc.T("Hyperlink.Target.Placeholder"), Text = Text(result.Result, "target") };
        var display = new TextBox { Header = Loc.T("Hyperlink.Display"), PlaceholderText = Loc.T("Hyperlink.Display.Placeholder"), Text = Text(result.Result, "display") };
        var choice = await Ask(Loc.T(exists ? "Hyperlink.Edit.Title" : "Hyperlink.Add.Title"), Form(Note(Loc.T("Hyperlink.Message")), target, display),
            Loc.T("Common.OK"), exists ? Loc.T("Hyperlink.Remove") : null);
        if (choice == ContentDialogResult.Primary) await Try("setLink", new JsonObject { ["target"] = target.Text, ["display"] = display.Text });
        else if (choice == ContentDialogResult.Secondary) await engine.Call("removeLinks");
    }

    async Task FollowLink()
    {
        var result = await engine.Call("followLink");
        if (!result.Ok)
        {
            if (!string.IsNullOrEmpty(result.Error)) await ShowMessage(result.Error);
            return;
        }
        if (result.Result.ValueKind != JsonValueKind.Object) return;
        var address = Text(result.Result, "url");
        if (Uri.TryCreate(address, UriKind.Absolute, out var uri) && uri.Scheme.Length > 1) await Launcher.LaunchUriAsync(uri);
        else await ShowMessage(Loc.T("Hyperlink.CannotOpen"));
    }

    // MARK: - Comments

    async Task ShowComment(bool note)
    {
        var author = Environment.UserName;
        var result = await engine.Call("commentInfo", quiet: true);
        if (!result.Ok) return;
        var name = engine.State?.Name ?? "";
        if (result.Result.ValueKind != JsonValueKind.Object)
        {
            var text = new TextBox { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 90, PlaceholderText = Loc.T(note ? "Comment.NewNote.Placeholder" : "Comment.NewThread.Placeholder") };
            var added = await Ask(Loc.T("Comment.Cell.Header", name), Form(text), Loc.T(note ? "Comment.AddNote" : "Comment.Post"));
            if (added == ContentDialogResult.Primary) await engine.Call("addComment", new JsonObject { ["text"] = text.Text, ["note"] = note, ["author"] = author });
            return;
        }
        var comment = result.Result;
        var entries = comment.GetProperty("entries").EnumerateArray().ToList();
        if (Flag(comment, "note"))
        {
            var first = entries.FirstOrDefault();
            var text = new TextBox { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, MinHeight = 90, Text = entries.Count > 0 ? Text(first, "text") : "" };
            var title = Loc.T("Comment.Note.Header", name, entries.Count > 0 ? Text(first, "author") : "");
            var choice = await Ask(title, Form(text), Loc.T("Common.OK"), Loc.T("Comment.Delete"));
            if (choice == ContentDialogResult.Primary) await engine.Call("updateNote", new JsonObject { ["text"] = text.Text });
            else if (choice == ContentDialogResult.Secondary) await engine.Call("deleteComments");
            return;
        }
        var thread = new StackPanel { Spacing = 10 };
        foreach (var entry in entries)
        {
            var heading = new TextBlock { Text = $"{Text(entry, "author")}  {Text(entry, "date")}", Style = (Style)Application.Current.Resources["CaptionTextBlockStyle"] };
            thread.Children.Add(new StackPanel { Children = { heading, new TextBlock { Text = Text(entry, "text"), TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true } } });
        }
        var resolved = Flag(comment, "resolved");
        var reply = new TextBox { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, PlaceholderText = Loc.T("Comment.Reply.Placeholder") };
        var toggle = new Button { Content = Loc.T(resolved ? "Comment.Reopen" : "Comment.Resolve") };
        var delete = new Button { Content = Loc.T("Comment.Delete") };
        string? action = null;
        ContentDialog? open = null;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (Flag(info, "allowsNotes")) buttons.Children.Add(toggle);
        buttons.Children.Add(delete);
        var content = Form(new ScrollViewer { Content = thread, MaxHeight = 260 }, reply, buttons);
        if (resolved) content.Children.Insert(1, Note(Loc.T("Comment.Resolved.Footer")));
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("Comment.Cell.Header", name), Content = content,
            PrimaryButtonText = Loc.T("Comment.Reply"), CloseButtonText = Loc.T("Common.Close"), DefaultButton = ContentDialogButton.Primary,
        };
        open = dialog;
        toggle.Click += (_, _) => { action = "resolve"; open.Hide(); };
        delete.Click += (_, _) => { action = "delete"; open.Hide(); };
        if (prompting) return;
        prompting = true;
        ContentDialogResult answer;
        try { answer = await dialog.ShowAsync(); } catch { answer = ContentDialogResult.None; }
        prompting = false;
        if (action == "resolve") await engine.Call("resolveComment", new JsonObject { ["resolved"] = !resolved });
        else if (action == "delete") await engine.Call("deleteComments");
        else if (answer == ContentDialogResult.Primary) await engine.Call("replyComment", new JsonObject { ["text"] = reply.Text, ["author"] = author });
        grid.FocusGrid();
    }

    // MARK: - Names

    async Task ShowNames()
    {
        if (prompting) return;
        var list = new ListView { MaxHeight = 200, SelectionMode = ListViewSelectionMode.Single };
        var name = new TextBox { Header = Loc.T("Names.Field.Name"), PlaceholderText = Loc.T("Names.Field.Name.Prompt") };
        var formula = new TextBox { Header = Loc.T("Names.Field.RefersTo") };
        var scope = new ComboBox { Header = Loc.T("Names.Field.Scope"), HorizontalAlignment = HorizontalAlignment.Stretch };
        var error = new TextBlock { Foreground = new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.IndianRed), TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
        var add = new Button { Content = Loc.T("Names.Add") };
        var save = new Button { Content = Loc.T("Names.Save") };
        var delete = new Button { Content = Loc.T("Names.Delete") };
        var go = new Button { Content = Loc.T("Names.GoTo") };
        var empty = Note(Loc.T("Names.Empty"));
        var entries = new List<JsonElement>();
        var scopes = new List<string?> { null };
        scope.Items.Add(Loc.T("Names.Scope.Workbook"));
        foreach (var sheet in VisibleSheets())
        {
            scopes.Add(sheet.Id);
            scope.Items.Add(sheet.Name);
        }
        ContentDialog? dialog = null;

        JsonElement? Chosen() => list.SelectedIndex >= 0 && list.SelectedIndex < entries.Count ? entries[list.SelectedIndex] : null;
        void Enable()
        {
            var chosen = Chosen();
            save.IsEnabled = delete.IsEnabled = chosen != null;
            go.IsEnabled = chosen is { } entry && Flag(entry, "canGo");
            scope.IsEnabled = chosen == null;
        }
        async Task Load(bool suggest)
        {
            var result = await engine.Call("names", quiet: true);
            if (!result.Ok) return;
            entries = result.Result.GetProperty("names").EnumerateArray().ToList();
            list.Items.Clear();
            foreach (var entry in entries) list.Items.Add($"{Text(entry, "name")}    {Text(entry, "formula")}    ({Text(entry, "scopeLabel")})");
            empty.Visibility = entries.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
            list.Visibility = entries.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
            if (suggest)
            {
                name.Text = Text(result.Result, "suggestedName");
                formula.Text = Text(result.Result, "selectionFormula");
                scope.SelectedIndex = 0;
            }
            Enable();
        }
        async Task Edit(string command, JsonObject arguments)
        {
            var result = await engine.Call(command, arguments);
            error.Text = result.Ok ? "" : result.Error ?? "";
            error.Visibility = result.Ok ? Visibility.Collapsed : Visibility.Visible;
            if (result.Ok) await Load(false);
        }
        list.SelectionChanged += (_, _) =>
        {
            if (Chosen() is { } entry)
            {
                name.Text = Text(entry, "name");
                formula.Text = Text(entry, "formula");
                scope.SelectedIndex = Math.Max(scopes.IndexOf(entry.GetProperty("scope").ValueKind == JsonValueKind.String ? entry.GetProperty("scope").GetString() : null), 0);
            }
            Enable();
        };
        add.Click += (_, _) => _ = Edit("addName", new JsonObject { ["name"] = name.Text, ["formula"] = formula.Text, ["scope"] = scopes[Math.Max(scope.SelectedIndex, 0)] });
        save.Click += (_, _) =>
        {
            if (Chosen() is not { } entry) return;
            var request = new JsonObject { ["name"] = Text(entry, "name"), ["newName"] = name.Text, ["formula"] = formula.Text };
            if (entry.GetProperty("scope").ValueKind == JsonValueKind.String) request["scope"] = entry.GetProperty("scope").GetString();
            _ = Edit("updateName", request);
        };
        delete.Click += (_, _) =>
        {
            if (Chosen() is not { } entry) return;
            var request = new JsonObject { ["name"] = Text(entry, "name") };
            if (entry.GetProperty("scope").ValueKind == JsonValueKind.String) request["scope"] = entry.GetProperty("scope").GetString();
            _ = Edit("removeName", request);
        };
        go.Click += async (_, _) =>
        {
            if (Chosen() is not { } entry) return;
            dialog?.Hide();
            await engine.Call("goTo", new JsonObject { ["text"] = Text(entry, "name") });
        };

        await Load(true);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { add, save, delete, go } };
        dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("Toolbar.Names"), CloseButtonText = Loc.T("Names.Done"),
            Content = Form(empty, list, name, formula, Note(Loc.T("Names.Field.RefersTo.Footer")), scope, error, buttons),
        };
        prompting = true;
        try { await dialog.ShowAsync(); } catch { }
        prompting = false;
        grid.FocusGrid();
    }

    // MARK: - Protection

    async Task ToggleProtection(bool workbook)
    {
        var result = await engine.Call("protectionInfo", quiet: true);
        if (!result.Ok) return;
        var info = result.Result;
        var target = workbook ? "workbook" : "sheet";
        var isProtected = Flag(info, target);
        if (isProtected && !Flag(info, target + "Password"))
        {
            await Try("unprotect", new JsonObject { ["target"] = target, ["password"] = "" });
            return;
        }
        var password = new PasswordBox { PlaceholderText = Loc.T(isProtected ? "Protection.Password" : "Protection.Password.Optional") };
        var rows = new List<UIElement>();
        var boxes = new List<(string Id, CheckBox Box)>();
        if (isProtected)
        {
            rows.Add(Note(Loc.T("Protection.Unprotect.Message")));
            rows.Add(password);
        }
        else
        {
            rows.Add(Note(Loc.T(workbook ? "Protection.Protect.Workbook.Message" : "Protection.Protect.Sheet.Message")));
            rows.Add(password);
            if (!workbook)
            {
                rows.Add(Note(Loc.T("Protection.Allow.Title")));
                var allow = new StackPanel();
                foreach (var action in info.GetProperty("actions").EnumerateArray())
                {
                    var box = new CheckBox { Content = Loc.T(Text(action, "key")), MinHeight = 28 };
                    boxes.Add((Text(action, "id"), box));
                    allow.Children.Add(box);
                }
                rows.Add(allow);
            }
        }
        var key = (workbook, isProtected) switch
        {
            (false, false) => "Protection.ProtectSheet", (false, true) => "Protection.UnprotectSheet",
            (true, false) => "Protection.ProtectWorkbook", _ => "Protection.UnprotectWorkbook",
        };
        if (await Ask(Heading(key), Form(rows.ToArray()), Loc.T(isProtected ? "Protection.Unprotect" : "Protection.Protect")) != ContentDialogResult.Primary) return;
        var request = new JsonObject { ["target"] = target, ["password"] = password.Password };
        if (!isProtected)
        {
            var allowed = new JsonArray();
            foreach (var (id, box) in boxes.Where(entry => entry.Box.IsChecked == true)) allowed.Add(id);
            request["allow"] = allowed;
        }
        await Try(isProtected ? "unprotect" : "protect", request);
    }

    async Task SetPassword()
    {
        var password = new PasswordBox { PlaceholderText = Loc.T("Password.Set.Placeholder") };
        var again = new PasswordBox { PlaceholderText = Loc.T("Password.Set.Again") };
        if (await Ask(Heading("Password.Set.Title"), Form(Note(Loc.T("Password.Set.Message")), password, again), Loc.T("Common.OK")) != ContentDialogResult.Primary) return;
        if (password.Password != again.Password)
        {
            await ShowMessage(Loc.T("Password.Set.Mismatch"));
            return;
        }
        await Try("password", new JsonObject { ["password"] = password.Password });
    }

    // MARK: - Properties

    async Task ShowProperties()
    {
        var result = await engine.Call("properties", quiet: true);
        if (!result.Ok) return;
        var properties = result.Result;
        var fields = new (string Key, string Label)[]
        {
            ("title", "DocumentProperties.Field.Title"), ("author", "DocumentProperties.Field.Author"), ("subject", "DocumentProperties.Field.Subject"),
            ("keywords", "DocumentProperties.Field.Keywords"), ("category", "DocumentProperties.Field.Category"), ("comments", "DocumentProperties.Field.Comments"),
        };
        var boxes = fields.Select(field => new TextBox { Header = Loc.T(field.Label), Text = Text(properties, field.Key) }).ToList();
        var rows = new List<UIElement>(boxes);
        foreach (var (key, label) in new[]
        {
            ("lastModifiedBy", "DocumentProperties.LastModifiedBy"), ("created", "DocumentProperties.Created"), ("modified", "DocumentProperties.Modified"),
            ("application", "DocumentProperties.Application"), ("company", "DocumentProperties.Company"),
        })
        {
            var value = Text(properties, key);
            if (value.Length > 0) rows.Add(Note($"{Loc.T(label)}: {value}"));
        }
        rows.Add(Note(Loc.T("DocumentProperties.Footer")));
        var content = new ScrollViewer { Content = Form(rows.ToArray()), MaxHeight = 460 };
        if (await Ask(Loc.T("DocumentProperties.Title"), content, Loc.T("DocumentProperties.Done")) != ContentDialogResult.Primary) return;
        var request = new JsonObject();
        for (var index = 0; index < fields.Length; index++) request[fields[index].Key] = boxes[index].Text;
        await engine.Call("setProperties", request);
    }
}

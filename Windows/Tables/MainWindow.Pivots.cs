using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Tables;

public sealed partial class MainWindow
{
    async Task ShowPivotTable()
    {
        var response = await engine.Call("pivotBegin");
        if (!response.Ok)
        {
            if (!string.IsNullOrEmpty(response.Error)) await ShowMessage(response.Error);
            return;
        }
        var pivot = response.Result;
        if (pivot.ValueKind != JsonValueKind.Object) return;
        var fields = pivot.GetProperty("fields").EnumerateArray().ToArray();
        var areas = new[] { "none", "rows", "columns", "filters" };
        var areaNames = new[] { "Pivot.Area.None", "Pivot.Area.Rows", "Pivot.Area.Columns", "Pivot.Area.Filters" };
        var assignments = new List<ComboBox>();
        var filters = new Dictionary<int, List<(int Position, CheckBox Box)>>();
        var values = Form();
        var measures = new List<Func<JsonObject>>();
        var shares = pivot.GetProperty("shares").EnumerateArray().Select(x => (Text(x, "id"), Text(x, "label"))).ToList();
        shares.Insert(0, ("", Loc.T("Pivot.ShowAs.Value")));

        Action? updatePosition = null;
        void AddMeasure(int field, int? from = null, string kind = "", string share = "")
        {
            var formula = Text(fields[field], "formula");
            var kinds = new List<string> { "", "sum", "count", "average", "max", "min" };
            if (!kinds.Contains(kind)) kinds.Add(kind);
            var summary = new ComboBox { Header = Loc.T("Pivot.Summarize"), HorizontalAlignment = HorizontalAlignment.Stretch };
            foreach (var item in kinds)
            {
                var label = item == "" ? Loc.T("NumberFormat.Preset.Automatic")
                    : kinds.IndexOf(item) > 5 ? item : Loc.T("Pivot.Aggregation." + char.ToUpperInvariant(item[0]) + item[1..]);
                summary.Items.Add(label);
            }
            summary.SelectedIndex = kinds.IndexOf(kind);
            var show = new ComboBox { Header = Loc.T("Pivot.ShowAs"), HorizontalAlignment = HorizontalAlignment.Stretch };
            foreach (var option in shares) show.Items.Add(option.Item2);
            show.SelectedIndex = Math.Max(0, shares.FindIndex(x => x.Item1 == share));
            var remove = new Button { Content = Loc.T("Pivot.RemoveValue") };
            var panel = Form(new TextBlock { Text = Text(fields[field], "name") },
                formula.Length == 0 ? summary : Note(formula), show, remove);
            Func<JsonObject> read = () => new JsonObject
            {
                ["field"] = field, ["from"] = from, ["aggregation"] = kinds[summary.SelectedIndex],
                ["share"] = shares[show.SelectedIndex].Item1,
            };
            remove.Click += (_, _) => { values.Children.Remove(panel); measures.Remove(read); updatePosition?.Invoke(); };
            values.Children.Add(panel);
            measures.Add(read);
            updatePosition?.Invoke();
        }

        var content = Form(Note(Loc.T("Pivot.Fields")));
        for (int i = 0; i < fields.Length; i++)
        {
            var field = i;
            var entry = fields[field];
            var area = new ComboBox { Header = Text(entry, "name"), HorizontalAlignment = HorizontalAlignment.Stretch };
            foreach (var key in areaNames) area.Items.Add(Loc.T(key));
            area.SelectedIndex = Math.Max(0, Array.IndexOf(areas, Text(entry, "area")));
            area.IsEnabled = Text(entry, "formula").Length == 0;
            assignments.Add(area);
            content.Children.Add(area);
            var add = new Button { Content = Loc.T("Pivot.AddValue") };
            add.Click += (_, _) => AddMeasure(field);
            content.Children.Add(add);
            var items = entry.GetProperty("items").EnumerateArray().ToList();
            if (items.Count == 0) continue;
            var choices = Form();
            filters[field] = [];
            foreach (var item in items)
            {
                var box = new CheckBox { Content = Text(item, "label"), IsChecked = !Flag(item, "hidden") };
                choices.Children.Add(box);
                filters[field].Add((item.GetProperty("position").GetInt32(), box));
            }
            content.Children.Add(new Expander { Header = Loc.T("Pivot.Items"), Content = choices });
        }
        foreach (var item in pivot.GetProperty("values").EnumerateArray())
            AddMeasure(item.GetProperty("field").GetInt32(), measures.Count, Text(item, "aggregation"), Text(item, "share"));
        content.Children.Add(Note(Loc.T("Pivot.Area.Values")));
        content.Children.Add(values);
        CheckBox Toggle(string key, string property)
        {
            var box = new CheckBox { Content = Loc.T(key), IsChecked = Flag(pivot, property) };
            content.Children.Add(box);
            return box;
        }
        var onRows = Toggle("Pivot.ValuesOnRows", "valuesOnRows");
        int[] Ordered(string area)
        {
            var previous = pivot.GetProperty(area).EnumerateArray().Select(x => x.GetInt32());
            return previous.Concat(Enumerable.Range(0, fields.Length)).Distinct()
                .Where(i => i >= 0 && i < fields.Length && areas[assignments[i].SelectedIndex] == area).ToArray();
        }
        var position = new ComboBox { Header = Loc.T("Pivot.ValuesPosition"), HorizontalAlignment = HorizontalAlignment.Stretch };
        content.Children.Add(position);
        void DrawPosition(int selected)
        {
            var rows = onRows.IsChecked == true;
            var names = Ordered(rows ? "rows" : "columns").Select(i => Text(fields[i], "name")).ToList();
            position.Items.Clear();
            for (int i = 0; i <= names.Count; i++)
            {
                var order = names.ToList();
                order.Insert(i, Loc.T("Pivot.Area.Values"));
                position.Items.Add(string.Join(" → ", order));
            }
            position.SelectedIndex = Math.Clamp(selected, 0, names.Count);
            position.Visibility = names.Count > 0 && measures.Count >= (rows ? 1 : 2) ? Visibility.Visible : Visibility.Collapsed;
        }
        DrawPosition(pivot.GetProperty("valuesPosition").GetInt32());
        updatePosition = () => DrawPosition(position.SelectedIndex == position.Items.Count - 1 ? int.MaxValue : position.SelectedIndex);
        onRows.Click += (_, _) => DrawPosition(int.MaxValue);
        foreach (var assignment in assignments) assignment.SelectionChanged += (_, _) => updatePosition();
        var rowTotals = Toggle("Pivot.Totals.Rows", "rowTotals");
        var columnTotals = Toggle("Pivot.Totals.Columns", "columnTotals");
        var choice = await Ask(Loc.T("Pivot.Title"), new ScrollViewer { Content = content, MaxHeight = 480 },
            Loc.T("Common.OK"), Loc.T("Pivot.Refresh"));
        if (choice == ContentDialogResult.None) return;
        var args = new JsonObject { ["id"] = Text(pivot, "id") };
        if (choice == ContentDialogResult.Secondary) { await Try("pivotRefresh", args); return; }
        foreach (var area in areas.Skip(1))
            args[area] = JsonSerializer.SerializeToNode(Ordered(area));
        var hidden = new JsonObject();
        foreach (var (index, items) in filters)
            if (areas[assignments[index].SelectedIndex] == Text(fields[index], "area"))
                hidden[index.ToString()] = JsonSerializer.SerializeToNode(items.Where(x => x.Box.IsChecked != true).Select(x => x.Position).ToArray());
        args["hidden"] = hidden;
        args["values"] = new JsonArray(measures.Select(read => (JsonNode)read()).ToArray());
        args["valuesPosition"] = position.SelectedIndex;
        args["valuesOnRows"] = onRows.IsChecked == true;
        args["rowTotals"] = rowTotals.IsChecked == true;
        args["columnTotals"] = columnTotals.IsChecked == true;
        await Try("pivotApply", args);
    }
}

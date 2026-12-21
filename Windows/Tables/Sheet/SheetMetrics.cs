using System.Text.Json;
using Tables.Engine;
using Windows.Foundation;

namespace Tables.Sheet;

/// One axis of a sheet: arithmetic when every line is the same size, running totals otherwise.
public sealed class Axis
{
    public readonly int Count;
    readonly double size;
    readonly double[]? offsets;

    public Axis(int count, double size, JsonElement overrides)
    {
        Count = count;
        this.size = size;
        if (overrides.GetArrayLength() == 0) return;
        var sizes = new double[count];
        Array.Fill(sizes, size);
        var values = overrides.EnumerateArray().Select(v => v.GetDouble()).ToArray();
        for (var i = 0; i + 1 < values.Length; i += 2)
        {
            var index = (int)values[i];
            if (index < count) sizes[index] = values[i + 1];
        }
        offsets = new double[count + 1];
        for (var i = 0; i < count; i++) offsets[i + 1] = offsets[i] + sizes[i];
    }

    public double Total => offsets != null ? offsets[Count] : Count * size;

    public double Start(int index)
    {
        var i = Math.Clamp(index, 0, Count);
        return offsets != null ? offsets[i] : i * size;
    }

    public double Length(int index)
    {
        if (index < 0 || index >= Count) return 0;
        return offsets != null ? offsets[index + 1] - offsets[index] : size;
    }

    public int At(double position)
    {
        if (Count == 0) return 0;
        int index;
        if (offsets == null)
        {
            index = size > 0 && position > 0 ? (int)Math.Floor(position / size) : 0;
        }
        else
        {
            int low = 0, high = Count;
            while (low < high)
            {
                var middle = (low + high + 1) >> 1;
                if (offsets[middle] <= position) low = middle;
                else high = middle - 1;
            }
            index = low;
        }
        return Math.Clamp(index, 0, Count - 1);
    }

    /// The line whose trailing boundary is within `slop` of `position`, or -1.
    public int BoundaryNear(double position, double slop)
    {
        if (position < 0 || position > Total + slop) return -1;
        var index = At(position);
        if (Math.Abs(position - (Start(index) + Length(index))) <= slop) return index;
        if (index > 0 && Math.Abs(position - Start(index)) <= slop)
        {
            var previous = index - 1;
            while (previous > 0 && Length(previous) == 0) previous--;
            return previous;
        }
        return -1;
    }
}

public sealed class SheetMetrics
{
    public readonly string Sheet;
    public readonly Axis Columns, Rows;
    public readonly int FrozenRows, FrozenColumns;
    public readonly bool ShowsHeadings;
    public readonly List<CellRange> Merges = new();
    public readonly List<(int Row, int Column, bool Active)> FilterButtons = new();
    public readonly record struct OutlineGroup(int Start, int End, int Level, int Summary, bool Collapsed);
    public readonly List<OutlineGroup> RowGroups = new(), ColumnGroups = new();

    public SheetMetrics(JsonElement layout)
    {
        Sheet = layout.GetProperty("sheet").GetString() ?? "";
        Columns = new Axis(layout.GetProperty("columns").GetInt32(), layout.GetProperty("columnWidth").GetDouble(), layout.GetProperty("widths"));
        Rows = new Axis(layout.GetProperty("rows").GetInt32(), layout.GetProperty("rowHeight").GetDouble(), layout.GetProperty("heights"));
        FrozenRows = layout.GetProperty("frozenRows").GetInt32();
        FrozenColumns = layout.GetProperty("frozenColumns").GetInt32();
        ShowsHeadings = layout.GetProperty("showsHeadings").GetBoolean();
        foreach (var merge in layout.GetProperty("merges").EnumerateArray()) Merges.Add(CellRange.Parse(merge));
        foreach (var filter in layout.GetProperty("filters").EnumerateArray())
        {
            var row = CellRange.Parse(filter.GetProperty("range")).Top;
            var active = filter.GetProperty("active").EnumerateArray().Select(v => v.GetInt32()).ToHashSet();
            foreach (var value in filter.GetProperty("buttons").EnumerateArray())
            {
                var column = value.GetInt32();
                if (row >= 0 && row < Rows.Count && column >= 0 && column < Columns.Count &&
                    Columns.Length(column) > 0 && Rows.Length(row) > 0)
                    FilterButtons.Add((row, column, active.Contains(column)));
            }
        }
        if (layout.TryGetProperty("outline", out var outline))
        {
            foreach (var (key, groups) in new[] { ("rows", RowGroups), ("columns", ColumnGroups) })
            {
                foreach (var group in outline.GetProperty(key).EnumerateArray())
                {
                    groups.Add(new OutlineGroup(group.GetProperty("start").GetInt32(), group.GetProperty("end").GetInt32(),
                        group.GetProperty("level").GetInt32(), group.GetProperty("summary").GetInt32(), group.GetProperty("collapsed").GetBoolean()));
                }
            }
        }
    }

    public double FrozenWidth => Columns.Start(FrozenColumns);
    public double FrozenHeight => Rows.Start(FrozenRows);

    public Rect Frame(CellRange range)
    {
        double x = Columns.Start(range.Left), y = Rows.Start(range.Top);
        return new Rect(x, y, Columns.Start(range.Right) + Columns.Length(range.Right) - x, Rows.Start(range.Bottom) + Rows.Length(range.Bottom) - y);
    }

    public Rect CellFrame(int row, int column)
    {
        foreach (var merge in Merges)
        {
            if (row >= merge.Top && row <= merge.Bottom && column >= merge.Left && column <= merge.Right) return Frame(merge);
        }
        return Frame(new CellRange(row, column, row, column));
    }

    public static string ColumnName(int index)
    {
        var name = "";
        var n = index + 1;
        while (n > 0)
        {
            var remainder = (n - 1) % 26;
            name = (char)('A' + remainder) + name;
            n = (n - 1) / 26;
        }
        return name;
    }
}

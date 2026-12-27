using System.Globalization;
using System.Text.Json;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.UI;
using Windows.Foundation;
using Windows.UI;

namespace Tables.Sheet;

sealed class LineChart
{
    readonly record struct Series(string Name, Color Color, bool Line, bool Markers, double?[] Values);
    readonly record struct Mark(int Index, double Low, double High, Color Color, bool Bar, double Width, float[] Dash);
    readonly Series[] series;
    readonly Mark[] marks;
    readonly string[] categories;
    readonly double minimum, maximum;
    readonly bool legend, percent, reversed, area, bars, horizontal, stacked, reverseCategories;
    readonly Color background;
    public readonly Rect? Frame;
    public readonly string Id, Title;

    internal static Color ColorOf(JsonElement entry, string key, Color fallback)
    {
        if (!entry.TryGetProperty(key, out var value) || value.ValueKind != JsonValueKind.String) return fallback;
        var hex = value.GetString();
        return hex?.Length == 8 && uint.TryParse(hex, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var argb)
            ? Color.FromArgb((byte)(argb >> 24), (byte)(argb >> 16), (byte)(argb >> 8), (byte)argb) : fallback;
    }

    public static bool Supports(JsonElement chart) =>
        (chart.GetProperty("kind").GetString() is "line" or "stock" or "area" && chart.GetProperty("grouping").GetString() == "standard"
         || chart.GetProperty("kind").GetString() is "column" or "bar" && chart.GetProperty("grouping").GetString() is "standard" or "stacked")
        && chart.GetProperty("series").EnumerateArray().All(s => s.GetProperty("kind").GetString() == chart.GetProperty("kind").GetString());

    public LineChart(JsonElement chart)
    {
        Id = chart.GetProperty("id").GetString()!;
        Title = chart.GetProperty("title").GetString() ?? "";
        var frame = chart.GetProperty("frame");
        if (frame.ValueKind == JsonValueKind.Array)
            Frame = new Rect(frame[0].GetDouble(), frame[1].GetDouble(), Math.Max(0, frame[2].GetDouble()), Math.Max(0, frame[3].GetDouble()));
        var kind = chart.GetProperty("kind").GetString();
        area = kind == "area";
        horizontal = kind == "bar";
        bars = horizontal || kind == "column";
        stacked = chart.GetProperty("grouping").GetString() == "stacked";
        reverseCategories = chart.GetProperty("categoryAxis").GetProperty("reversed").GetBoolean();
        legend = chart.GetProperty("legend").GetString() != "";
        percent = chart.GetProperty("percent").GetBoolean();
        background = ColorOf(chart, "background", Colors.White);
        categories = chart.GetProperty("categories").EnumerateArray().Select(x => x.GetString() ?? "").ToArray();
        series = chart.GetProperty("series").EnumerateArray().Select(s => new Series(
            s.GetProperty("name").GetString() ?? "", ColorOf(s, "color", Colors.Blue),
            s.GetProperty("line").GetBoolean(), s.GetProperty("markers").GetBoolean(),
            s.GetProperty("values").EnumerateArray().Select(x => x.ValueKind == JsonValueKind.Number ? x.GetDouble() : (double?)null).ToArray()
        )).ToArray();
        marks = chart.GetProperty("verticalMarks").EnumerateArray().Select(m => new Mark(
            m.GetProperty("index").GetInt32(), m.GetProperty("low").GetDouble(), m.GetProperty("high").GetDouble(),
            ColorOf(m, "color", Colors.Gray), m.GetProperty("bar").GetBoolean(), m.GetProperty("width").GetDouble(),
            m.GetProperty("dash").EnumerateArray().Select(d => (float)d.GetDouble()).ToArray()
        )).ToArray();
        var axis = chart.GetProperty("valueAxis");
        reversed = axis.GetProperty("reversed").GetBoolean();
        var values = series.SelectMany(s => s.Values).OfType<double>().DefaultIfEmpty(0);
        var low = values.Min();
        var high = values.Max();
        if (stacked)
        {
            var negative = new double[categories.Length];
            var positive = new double[categories.Length];
            foreach (var item in series)
                for (int i = 0; i < Math.Min(categories.Length, item.Values.Length); i++)
                    if (item.Values[i] is double value)
                        (value < 0 ? negative : positive)[i] += value;
            low = negative.DefaultIfEmpty().Min();
            high = positive.DefaultIfEmpty().Max();
        }
        if (area || bars) { low = Math.Min(0, low); high = Math.Max(0, high); }
        minimum = axis.GetProperty("minimum").ValueKind == JsonValueKind.Number ? axis.GetProperty("minimum").GetDouble() : low;
        maximum = axis.GetProperty("maximum").ValueKind == JsonValueKind.Number ? axis.GetProperty("maximum").GetDouble() : high;
        if (maximum <= minimum) maximum = minimum + 1;
    }

    public void Draw(CanvasDrawingSession ds, Rect frame, double scale)
    {
        if (frame.Width < 1 || frame.Height < 1) return;
        using var clip = ds.CreateLayer(1, frame);
        ds.FillRectangle(frame, background);
        ds.DrawRectangle(frame, Colors.LightGray, 1);
        var ink = background.R + background.G + background.B < 350 ? Colors.White : Colors.Black;
        using var font = new CanvasTextFormat
        {
            FontSize = (float)(10 * scale), HorizontalAlignment = CanvasHorizontalAlignment.Center,
            VerticalAlignment = CanvasVerticalAlignment.Center, WordWrapping = CanvasWordWrapping.NoWrap,
        };
        void Label(string label, Rect rect)
        {
            using var bounds = ds.CreateLayer(1, rect);
            ds.DrawText(label, rect, ink, font);
        }
        double top = frame.Top + (Title.Length > 0 ? 28 : 8) * scale;
        double left = frame.Left + 54 * scale;
        double width = frame.Width - 64 * scale;
        double height = frame.Bottom - top - (legend ? 42 : 23) * scale;
        if (width <= 0 || height <= 0 || !double.IsFinite(maximum - minimum) || maximum <= minimum) return;
        if (Title.Length > 0)
        {
            font.FontSize = (float)(13 * scale);
            Label(Title, new Rect(frame.X, frame.Y, frame.Width, 25 * scale));
            font.FontSize = (float)(10 * scale);
        }
        if (bars)
        {
            DrawBars(ds, new Rect(left, top, width, height), scale, Label);
            DrawLegend(ds, frame, scale, Label);
            return;
        }
        double slot = width / Math.Max(categories.Length, 1);
        double X(int index) => left + (index + 0.5) * slot;
        double Y(double value)
        {
            var fraction = (Math.Clamp(value, minimum, maximum) - minimum) / (maximum - minimum);
            return top + height * (reversed ? fraction : 1 - fraction);
        }
        for (int i = 0; i <= 4; i++)
        {
            var value = minimum + (maximum - minimum) * (i / 4.0);
            var y = Y(value);
            ds.DrawLine((float)left, (float)y, (float)(left + width), (float)y, Colors.LightGray, 1);
            Label(value.ToString(percent ? "P0" : "G4"), new Rect(frame.Left, y - 7 * scale, 52 * scale, 14 * scale));
        }
        var step = Math.Max(1, (int)Math.Ceiling(44 * scale / slot));
        for (int i = 0; i < categories.Length; i += step)
            Label(categories[i], new Rect(X(i) - slot * step / 2, top + height, slot * step, 20 * scale));
        foreach (var mark in marks)
        {
            var x = X(mark.Index);
            var y = Y(mark.Low);
            var end = Y(mark.High);
            if (mark.Bar)
                ds.FillRectangle(new Rect(x - slot * mark.Width / 2, Math.Min(y, end), slot * mark.Width, Math.Max(1, Math.Abs(y - end))), mark.Color);
            else
            {
                using var stroke = new CanvasStrokeStyle();
                if (mark.Dash.Length != 0) stroke.CustomDashStyle = mark.Dash;
                ds.DrawLine((float)x, (float)y, (float)x, (float)end, mark.Color, (float)(mark.Width * scale), stroke);
            }
        }
        for (int n = 0; n < series.Length; n++)
        {
            var item = series[n];
            Point? last = null;
            for (int i = 0; i < item.Values.Length; i++)
            {
                if (item.Values[i] is not double value) { last = null; continue; }
                var point = new Point(X(i), Y(value));
                if (last is Point from)
                {
                    if (area)
                    {
                        var fill = item.Color;
                        fill.A = 140;
                        using var shape = CanvasGeometry.CreatePolygon(ds,
                            [new((float)from.X, (float)Y(0)), new((float)from.X, (float)from.Y),
                             new((float)point.X, (float)point.Y), new((float)point.X, (float)Y(0))]);
                        ds.FillGeometry(shape, fill);
                    }
                    if (item.Line) ds.DrawLine((float)from.X, (float)from.Y, (float)point.X, (float)point.Y, item.Color, (float)(2 * scale));
                }
                if (item.Markers) ds.FillCircle((float)point.X, (float)point.Y, (float)(3 * scale), item.Color);
                last = point;
            }
        }
        DrawLegend(ds, frame, scale, Label);
    }

    void DrawBars(CanvasDrawingSession ds, Rect plot, double scale, Action<string, Rect> label)
    {
        var count = categories.Length;
        if (count == 0 || series.Length == 0) return;
        var slot = (horizontal ? plot.Height : plot.Width) / count;
        var thickness = slot * 0.76 / (stacked ? 1 : series.Length);
        double Position(double value)
        {
            var fraction = (Math.Clamp(value, minimum, maximum) - minimum) / (maximum - minimum);
            if (reversed) fraction = 1 - fraction;
            return horizontal ? plot.Left + plot.Width * fraction : plot.Bottom - plot.Height * fraction;
        }
        for (int i = 0; i <= 4; i++)
        {
            var value = minimum + (maximum - minimum) * (i / 4.0);
            var p = (float)Position(value);
            if (horizontal) ds.DrawLine(p, (float)plot.Top, p, (float)plot.Bottom, Colors.LightGray, 1);
            else ds.DrawLine((float)plot.Left, p, (float)plot.Right, p, Colors.LightGray, 1);
            label(value.ToString(percent ? "P0" : "G4"), horizontal
                ? new Rect(p - 24 * scale, plot.Bottom, 48 * scale, 20 * scale)
                : new Rect(plot.Left - 54 * scale, p - 7 * scale, 52 * scale, 14 * scale));
        }
        int step = Math.Max(1, (int)Math.Ceiling((horizontal ? 16 : 44) * scale / slot));
        for (int i = 0; i < count; i++)
        {
            var center = (horizontal ? plot.Top : plot.Left) + ((horizontal != reverseCategories ? count - 1 - i : i) + 0.5) * slot;
            if (i % step == 0)
                label(categories[i], horizontal
                    ? new Rect(plot.Left - 54 * scale, center - 8 * scale, 52 * scale, 16 * scale)
                    : new Rect(center - step * slot / 2, plot.Bottom, step * slot, 20 * scale));
            double positive = 0, negative = 0;
            for (int j = 0; j < series.Length; j++)
            {
                var item = series[j];
                if (i >= item.Values.Length || item.Values[i] is not double value) continue;
                var start = !stacked ? 0 : value < 0 ? negative : positive;
                var end = start + value;
                if (value < 0) negative = end; else positive = end;
                var a = Position(start);
                var b = Position(end);
                if (a == b) continue;
                var corner = center - 0.38 * slot + (stacked ? 0 : j * thickness);
                ds.FillRectangle(horizontal
                    ? new Rect(Math.Min(a, b), corner, Math.Abs(b - a), thickness)
                    : new Rect(corner, Math.Min(a, b), thickness, Math.Abs(b - a)), item.Color);
            }
        }
    }

    void DrawLegend(CanvasDrawingSession ds, Rect frame, double scale, Action<string, Rect> Label)
    {
        if (!legend) return;
        for (int n = 0; n < series.Length; n++)
        {
            var item = series[n];
            var spacing = frame.Width / series.Length;
            if (spacing < 18 * scale) continue;
            var start = frame.Left + n * spacing;
            ds.FillRectangle(new Rect(start + 4 * scale, frame.Bottom - 14 * scale, 8 * scale, 8 * scale), item.Color);
            Label(item.Name, new Rect(start + 14 * scale, frame.Bottom - 20 * scale, spacing - 14 * scale, 20 * scale));
        }
    }
}

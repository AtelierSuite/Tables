using System.Numerics;
using System.Text.Json;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Brushes;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.UI;
using Microsoft.UI.Text;
using Windows.Foundation;
using Windows.UI;
using Windows.UI.Text;

namespace Tables.Sheet;

public sealed class Palette
{
    public Color Paper, Grid, Text, SecondaryText, Error, Accent, OnAccent, Header, HeaderLine, HeaderSelected;

    public static Palette For(bool dark, Color accent) => dark
        ? new Palette
        {
            Paper = Hex(0xFF1C1C1C), Grid = Hex(0xFF393939), Text = Hex(0xFFF4F4F4), SecondaryText = Hex(0xFFC6C6C6),
            Error = Hex(0xFFFA4D56), Accent = accent, OnAccent = Hex(0xFFFFFFFF), Header = Hex(0xFF262626),
            HeaderLine = Hex(0xFF393939), HeaderSelected = Color.FromArgb(0x52, accent.R, accent.G, accent.B),
        }
        : new Palette
        {
            Paper = Hex(0xFFFFFFFF), Grid = Hex(0xFFE0E0E0), Text = Hex(0xFF161616), SecondaryText = Hex(0xFF525252),
            Error = Hex(0xFFDA1E28), Accent = accent, OnAccent = Hex(0xFFFFFFFF), Header = Hex(0xFFF6F6F6),
            HeaderLine = Hex(0xFFE0E0E0), HeaderSelected = Color.FromArgb(0x38, accent.R, accent.G, accent.B),
        };

    static Color Hex(uint argb) => Color.FromArgb((byte)(argb >> 24), (byte)(argb >> 16), (byte)(argb >> 8), (byte)argb);
}

/// Draws the engine's drawing operations (Engine/TablesBridge/Renderer.swift),
/// measuring and laying out text as Web/app/paint.js does. All coordinates are
/// sheet points; the caller scales the session for zoom.
public sealed class OpPainter
{
    public const string DefaultFamily = "Segoe UI";

    public static Color? ParseColor(JsonElement op, string key)
    {
        if (!op.TryGetProperty(key, out var value) || value.ValueKind != JsonValueKind.String) return null;
        return ParseColor(value.GetString());
    }

    public static Color? ParseColor(string? argb)
    {
        if (argb == null || argb.Length != 8) return null;
        var v = Convert.ToUInt32(argb, 16);
        return Color.FromArgb((byte)(v >> 24), (byte)(v >> 16), (byte)(v >> 8), (byte)v);
    }

    static float[] Floats(JsonElement op, string key)
    {
        var array = op.GetProperty(key);
        var values = new float[array.GetArrayLength()];
        var i = 0;
        foreach (var value in array.EnumerateArray()) values[i++] = (float)value.GetDouble();
        return values;
    }

    static Rect RectOf(float[] r) => new(r[0], r[1], Math.Max(0, r[2]), Math.Max(0, r[3]));
    static bool Flag(JsonElement op, string key) => op.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.True;
    static string? Str(JsonElement op, string key) => op.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
    static double Num(JsonElement op, string key, double fallback = 0) => op.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : fallback;

    public void Paint(CanvasDrawingSession ds, JsonElement ops, Color paper, Palette palette)
    {
        CanvasActiveLayer? clip = null;
        foreach (var op in ops.EnumerateArray())
        {
            switch (op.GetProperty("k").GetString())
            {
                case "grid":
                    StrokeSegments(ds, Floats(op, "p"), palette.Grid, (float)Num(op, "w", 1), null);
                    break;
                case "fill":
                    ds.FillRectangle(RectOf(Floats(op, "r")), ParseColor(op, "c") ?? Colors.Transparent);
                    break;
                case "paper":
                    ds.FillRectangle(RectOf(Floats(op, "r")), paper);
                    break;
                case "lgrad":
                    LinearGradient(ds, op);
                    break;
                case "text":
                    DrawText(ds, op, palette);
                    break;
                case "check":
                    DrawCheckbox(ds, op, palette);
                    break;
                case "clip":
                    clip?.Dispose();
                    clip = ds.CreateLayer(1, RectOf(Floats(op, "r")));
                    break;
                case "unclip":
                    clip?.Dispose();
                    clip = null;
                    break;
                case "line":
                {
                    CanvasStrokeStyle? style = null;
                    if (op.TryGetProperty("d", out var dash) && dash.GetArrayLength() > 0)
                    {
                        var width = (float)Math.Max(Num(op, "w", 1), 0.01);
                        style = new CanvasStrokeStyle { CustomDashStyle = dash.EnumerateArray().Select(v => (float)v.GetDouble() / width).ToArray() };
                    }
                    StrokeSegments(ds, Floats(op, "p"), ParseColor(op, "c") ?? palette.Text, (float)Num(op, "w", 1), style);
                    style?.Dispose();
                    break;
                }
                case "poly":
                case "tri":
                {
                    var p = Floats(op, "p");
                    var points = new Vector2[p.Length / 2];
                    for (var i = 0; i < points.Length; i++) points[i] = new Vector2(p[i * 2], p[i * 2 + 1]);
                    using var geometry = CanvasGeometry.CreatePolygon(ds, points);
                    ds.FillGeometry(geometry, ParseColor(op, "c") ?? palette.Text);
                    break;
                }
                case "polyline":
                {
                    var p = Floats(op, "p");
                    if (p.Length < 4) break;
                    using var builder = new CanvasPathBuilder(ds);
                    builder.BeginFigure(p[0], p[1]);
                    for (var i = 2; i + 1 < p.Length; i += 2) builder.AddLine(p[i], p[i + 1]);
                    builder.EndFigure(CanvasFigureLoop.Open);
                    using var geometry = CanvasGeometry.CreatePath(builder);
                    using var style = new CanvasStrokeStyle { LineJoin = CanvasLineJoin.Round, StartCap = CanvasCapStyle.Round, EndCap = CanvasCapStyle.Round };
                    ds.DrawGeometry(geometry, ParseColor(op, "c") ?? palette.Text, (float)Num(op, "w", 1), style);
                    break;
                }
                case "dot":
                {
                    var p = Floats(op, "p");
                    ds.FillCircle(p[0], p[1], (float)Num(op, "w", 1), ParseColor(op, "c") ?? palette.Text);
                    break;
                }
            }
        }
        clip?.Dispose();
    }

    static void StrokeSegments(CanvasDrawingSession ds, float[] p, Color color, float width, CanvasStrokeStyle? style)
    {
        for (var i = 0; i + 3 < p.Length; i += 4)
        {
            if (style != null) ds.DrawLine(p[i], p[i + 1], p[i + 2], p[i + 3], color, width, style);
            else ds.DrawLine(p[i], p[i + 1], p[i + 2], p[i + 3], color, width);
        }
    }

    static void LinearGradient(CanvasDrawingSession ds, JsonElement op)
    {
        var ends = Floats(op, "p");
        var stops = op.GetProperty("s").EnumerateArray().Select(stop => new CanvasGradientStop
        {
            Position = (float)Math.Clamp(stop[0].GetDouble(), 0, 1),
            Color = ParseColor(stop[1].GetString()) ?? Colors.Transparent,
        }).ToArray();
        using var brush = new CanvasLinearGradientBrush(ds, stops)
        {
            StartPoint = new Vector2(ends[0], ends[1]),
            EndPoint = new Vector2(ends[2], ends[3]),
        };
        ds.FillRectangle(RectOf(Floats(op, "r")), brush);
    }

    static void DrawCheckbox(CanvasDrawingSession ds, JsonElement op, Palette palette)
    {
        var r = RectOf(Floats(op, "r"));
        if (!Flag(op, "on"))
        {
            var ink = ParseColor(op, "c") ?? palette.Text;
            ds.DrawRoundedRectangle(r, 2.5f, 2.5f, Color.FromArgb((byte)(ink.A * 0.6), ink.R, ink.G, ink.B), 1);
            return;
        }
        ds.FillRoundedRectangle(r, 2.5f, 2.5f, palette.Accent);
        var m = Floats(op, "m");
        using var builder = new CanvasPathBuilder(ds);
        builder.BeginFigure(m[0], m[1]);
        builder.AddLine(m[2], m[3]);
        builder.AddLine(m[4], m[5]);
        builder.EndFigure(CanvasFigureLoop.Open);
        using var geometry = CanvasGeometry.CreatePath(builder);
        using var style = new CanvasStrokeStyle { LineJoin = CanvasLineJoin.Round, StartCap = CanvasCapStyle.Round, EndCap = CanvasCapStyle.Round };
        ds.DrawGeometry(geometry, palette.OnAccent, 1.8f, style);
    }

    // MARK: - Text

    readonly record struct Run(int Start, int Length, string? Family, float Size, bool Bold, bool Italic, bool Underline, bool Strike, Color? Color);
    readonly record struct Line(string Text, int Offset);

    /// Measures and draws stretches of one cell's text, each in the font of its run.
    sealed class Typesetter
    {
        readonly ICanvasResourceCreator creator;
        readonly CanvasTextFormat format;
        readonly Run cell;
        readonly Run[]? runs;
        public readonly float Ascent, Descent;

        public Typesetter(ICanvasResourceCreator creator, JsonElement op, float scale, bool rightToLeft)
        {
            this.creator = creator;
            cell = RunOf(op, 0, scale);
            if (op.TryGetProperty("runs", out var list))
            {
                var start = 0;
                runs = list.EnumerateArray().Select(run =>
                {
                    var entry = RunOf(run, start, scale);
                    start += entry.Length;
                    return entry;
                }).ToArray();
            }
            format = new CanvasTextFormat
            {
                FontFamily = cell.Family ?? DefaultFamily,
                FontSize = cell.Size,
                FontWeight = cell.Bold ? FontWeights.Bold : FontWeights.Normal,
                FontStyle = cell.Italic ? FontStyle.Italic : FontStyle.Normal,
                WordWrapping = CanvasWordWrapping.NoWrap,
                Direction = rightToLeft ? CanvasTextDirection.RightToLeftThenTopToBottom : CanvasTextDirection.LeftToRightThenTopToBottom,
                HorizontalAlignment = CanvasHorizontalAlignment.Left,
            };
            using var sample = Layout("Hg", 0);
            var metrics = sample.LineMetrics[0];
            Ascent = metrics.Baseline;
            Descent = metrics.Height - metrics.Baseline;
        }

        static Run RunOf(JsonElement e, int start, float scale) => new(
            start, Str(e, "t")?.Length ?? 0, Str(e, "ff"), (float)Math.Max(Num(e, "fs", 11) * scale, 1),
            Flag(e, "b"), Flag(e, "i"), Flag(e, "u"), Flag(e, "s"), ParseColor(e, "c"));

        public CanvasTextLayout Layout(string text, int offset)
        {
            var layout = new CanvasTextLayout(creator, text, format, 0, 0);
            if (runs == null)
            {
                if (cell.Underline) layout.SetUnderline(0, text.Length, true);
                if (cell.Strike) layout.SetStrikethrough(0, text.Length, true);
                return layout;
            }
            foreach (var run in runs)
            {
                var from = Math.Max(run.Start - offset, 0);
                var to = Math.Min(run.Start + run.Length - offset, text.Length);
                if (to <= from) continue;
                var count = to - from;
                layout.SetFontFamily(from, count, run.Family ?? DefaultFamily);
                layout.SetFontSize(from, count, run.Size);
                layout.SetFontWeight(from, count, run.Bold ? FontWeights.Bold : FontWeights.Normal);
                layout.SetFontStyle(from, count, run.Italic ? FontStyle.Italic : FontStyle.Normal);
                if (run.Underline) layout.SetUnderline(from, count, true);
                if (run.Strike) layout.SetStrikethrough(from, count, true);
                if (run.Color is { } color) layout.SetColor(from, count, color);
            }
            return layout;
        }

        public float Width(string text, int offset)
        {
            if (text.Length == 0) return 0;
            using var layout = Layout(text, offset);
            return (float)layout.LayoutBoundsIncludingTrailingWhitespace.Width;
        }

        public void Draw(CanvasDrawingSession ds, string text, int offset, float x, float baseline, Color color)
        {
            if (text.Length == 0) return;
            using var layout = Layout(text, offset);
            // Laid out with no width, right-to-left text hangs left of the origin.
            var bounds = layout.LayoutBoundsIncludingTrailingWhitespace;
            ds.DrawTextLayout(layout, x - (float)bounds.X, baseline - layout.LineMetrics[0].Baseline, color);
        }
    }

    static List<Line> WrapLines(Typesetter set, string text, float width)
    {
        var lines = new List<Line>();
        var start = 0;
        foreach (var paragraph in text.Split('\n'))
        {
            if (paragraph.Length == 0)
            {
                lines.Add(new Line("", start));
                start += 1;
                continue;
            }
            var line = "";
            var lineOffset = start;
            var cursor = start;
            foreach (var word in SplitKeepingSpaces(paragraph))
            {
                var candidate = line + word;
                if (line.Length == 0 || set.Width(candidate, lineOffset) <= width)
                {
                    line = candidate;
                    cursor += word.Length;
                    continue;
                }
                lines.Add(new Line(line.TrimEnd(), lineOffset));
                line = word.TrimStart();
                lineOffset = cursor + word.Length - line.Length;
                cursor += word.Length;
                while (line.Length > 1 && set.Width(line, lineOffset) > width)
                {
                    var cut = line.Length - 1;
                    while (cut > 1 && set.Width(line[..cut], lineOffset) > width) cut--;
                    lines.Add(new Line(line[..cut], lineOffset));
                    line = line[cut..];
                    lineOffset += cut;
                }
            }
            lines.Add(new Line(line, lineOffset));
            start += paragraph.Length + 1;
        }
        return lines;
    }

    static IEnumerable<string> SplitKeepingSpaces(string text)
    {
        var start = 0;
        while (start < text.Length)
        {
            var space = char.IsWhiteSpace(text[start]);
            var end = start;
            while (end < text.Length && char.IsWhiteSpace(text[end]) == space) end++;
            yield return text[start..end];
            start = end;
        }
    }

    static float RunLength(float width, float height, double degrees, float lineHeight)
    {
        var angle = degrees * Math.PI / 180;
        static double Snapped(double value) => Math.Abs(value) < 1e-12 ? 0 : Math.Abs(value);
        double cosine = Snapped(Math.Cos(angle)), sine = Snapped(Math.Sin(angle));
        var length = double.PositiveInfinity;
        if (cosine > 0) length = Math.Min(length, (width - lineHeight * sine) / cosine);
        if (sine > 0) length = Math.Min(length, (height - lineHeight * cosine) / sine);
        return (float)Math.Max(length, 0);
    }

    static void DrawText(CanvasDrawingSession ds, JsonElement op, Palette palette)
    {
        var frame = Floats(op, "r");
        if (frame[2] <= 0 || frame[3] <= 0) return;
        var rightToLeft = Flag(op, "rtl");
        var set = new Typesetter(ds, op, 1, rightToLeft);
        var color = ParseColor(op, "c") ?? (Flag(op, "err") ? palette.Error : palette.Text);
        var text = Str(op, "t") ?? "";
        var h = Str(op, "h") ?? "l";
        var v = Str(op, "v") ?? "m";
        var rotation = Num(op, "rot");
        var number = Flag(op, "num");

        // The same padding the cell editor has, so opening it does not shift the text.
        float[] pad = op.TryGetProperty("pad", out _) ? Floats(op, "pad") : [6, 2];
        float[] box = [frame[0] + pad[0], frame[1] + pad[1], frame[2] - 2 * pad[0], frame[3] - 2 * pad[1]];
        var indent = (float)Num(op, "ind");
        var indentBoth = Flag(op, "indb");
        if (indent > 0)
        {
            if (h != "r" || indentBoth) box[0] += indent;
            box[2] -= indentBoth ? 2 * indent : indent;
        }
        if (box[2] <= 0 || box[3] <= 0) return;

        var wraps = Flag(op, "wrap");
        float[]? overflow = op.TryGetProperty("ov", out _) ? Floats(op, "ov") : null;
        var room = box[2];
        if (overflow != null && !wraps)
        {
            float reachX = overflow[0] + pad[0], reachMaxX = overflow[0] + overflow[2] - pad[0];
            var middle = box[0] + box[2] / 2;
            if (h == "r") room = box[0] + box[2] - reachX;
            else if (h == "c") room = 2 * Math.Min(middle - reachX, reachMaxX - middle);
            else room = reachMaxX - box[0];
            room = Math.Max(room, box[2]);
        }

        List<Line> lines;
        float measured;
        if (wraps)
        {
            lines = WrapLines(set, text, box[2]);
            measured = box[2];
        }
        else
        {
            lines = new List<Line>();
            var start = 0;
            foreach (var line in text.Split('\n'))
            {
                lines.Add(new Line(line, start));
                start += line.Length + 1;
            }
            float Widest() => lines.Max(line => set.Width(line.Text, line.Offset));
            measured = Widest();
            if (Flag(op, "shrink") && rotation == 0 && measured > box[2])
            {
                set = new Typesetter(ds, op, box[2] / measured, rightToLeft);
                measured = Widest();
                room = Math.Max(box[2], measured);
            }
            if (rotation != 0) room = RunLength(box[2], box[3], rotation, (set.Ascent + set.Descent) * lines.Count);
            // A number a hair too wide may take some of the cell's padding before it gives way to #s.
            if (number && rotation == 0 && measured > room && measured <= frame[2] - 2)
            {
                var spare = (frame[2] - 2 - box[2]) / 2;
                box = [box[0] - spare, box[1], box[2] + 2 * spare, box[3]];
                room = box[2];
            }
            if (number && measured > room)
            {
                var one = set.Width("#", 0);
                var hashes = one > 0 ? new string('#', Math.Max((int)Math.Floor(room / one), 1)) : "";
                lines = lines.Select(line => new Line(hashes, line.Offset)).ToList();
                measured = Widest();
            }
        }

        var lineHeight = set.Ascent + set.Descent;
        float[] size = [wraps ? box[2] : Math.Min(measured, room), lines.Count * lineHeight];
        var angle = rotation * Math.PI / 180;
        float[] extent =
        [
            (float)(Math.Abs(size[0] * Math.Cos(angle)) + Math.Abs(size[1] * Math.Sin(angle))),
            (float)(Math.Abs(size[0] * Math.Sin(angle)) + Math.Abs(size[1] * Math.Cos(angle))),
        ];
        var midX = h == "r" ? box[0] + box[2] - extent[0] / 2 : h == "c" ? box[0] + box[2] / 2 : box[0] + extent[0] / 2;
        var midY = v == "t" ? box[1] + extent[1] / 2 : v == "b" ? box[1] + box[3] - extent[1] / 2 : box[1] + box[3] / 2;
        float[] target = [midX - size[0] / 2, midY - size[1] / 2, size[0], size[1]];

        // A format's fill spreads the text across the cell: an accounting symbol at the left edge, the amount at the right.
        if (!wraps && rotation == 0 && op.TryGetProperty("parts", out var parts) && measured <= box[2])
        {
            using (ds.CreateLayer(1, RectOf(frame)))
            {
                var baseline = target[1] + set.Ascent;
                string leading = parts[0].GetString() ?? "", trailing = parts[1].GetString() ?? "";
                set.Draw(ds, leading, 0, box[0], baseline, color);
                set.Draw(ds, trailing, 0, box[0] + box[2] - set.Width(trailing, 0), baseline, color);
            }
            return;
        }

        var clip = RectOf(frame);
        if (overflow != null) clip.Union(RectOf(overflow));
        using (ds.CreateLayer(1, clip))
        {
            var saved = ds.Transform;
            if (rotation != 0)
            {
                var center = new Vector2(target[0] + target[2] / 2, target[1] + target[3] / 2);
                ds.Transform = Matrix3x2.CreateRotation((float)-angle, center) * saved;
            }
            for (var index = 0; index < lines.Count; index++)
            {
                var line = lines[index];
                var baseline = target[1] + index * lineHeight + set.Ascent;
                var width = set.Width(line.Text, line.Offset);
                var x = h == "r" ? target[0] + target[2] - width : h == "c" ? target[0] + target[2] / 2 - width / 2 : target[0];
                set.Draw(ds, line.Text, line.Offset, x, baseline, color);
            }
            ds.Transform = saved;
        }
    }
}

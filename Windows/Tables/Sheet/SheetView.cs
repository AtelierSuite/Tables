using System.Numerics;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.Graphics.Canvas.UI.Xaml;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Tables.Engine;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Windows.UI.Core;

namespace Tables.Sheet;

/// The sheet: engine-rendered tiles under headers, frozen panes, the selection
/// and the cell editor. The counterpart of Web/app/grid.js.
public sealed class SheetView : UserControl
{
    const double TileSize = 256;
    const double HeaderHeight = 24;
    const double ResizeSlop = 4;
    const double ExtraRoom = 64;
    const int TileLimit = 240;

    sealed class Tile
    {
        public CanvasRenderTarget? Bitmap;
        public int Version = -1;
        public double Zoom;
        public bool Pending;
        public long Used;
    }

    readonly record struct Pane(Rect Clip, double OriginX, double OriginY);

    readonly EngineClient engine;
    readonly CanvasControl canvas = new();
    readonly ScrollBar vertical = new() { Orientation = Orientation.Vertical, IndicatorMode = ScrollingIndicatorMode.MouseIndicator };
    readonly ScrollBar horizontal = new() { Orientation = Orientation.Horizontal, IndicatorMode = ScrollingIndicatorMode.MouseIndicator };
    readonly Canvas overlay = new();
    readonly Canvas accessibleCells = new() { IsHitTestVisible = false };
    int speechVersion;
    int chartRequest;
    LineChart[] charts = [];
    public event Action<string>? ChartRequested;
    readonly TextBox editor = new();
    readonly FormulaAssist assist;
    readonly OpPainter painter = new();
    readonly Dictionary<(int, int), Tile> tiles = new();

    SheetMetrics? metrics;
    EngineState? state;
    Palette palette = Palette.For(false, Color.FromArgb(255, 0x2E, 0xA6, 0x66));
    Color? sheetPaper;
    bool dark;
    double zoom = 1;
    double scrollX, scrollY;
    long frame;
    bool editing;
    bool syncingScroll;

    enum DragKind { None, Cells, Columns, Rows, ResizeColumn, ResizeRow, Fill, Move }
    DragKind drag;
    int dragIndex;
    double dragStart, dragSize, originalSize;
    (int Row, int Column) lastDragCell = (-1, -1);
    (int Row, int Column) grab;
    CellRange? preview;
    bool toggles;

    public event Action<string>? EditTextChanged;
    public event Action<double>? ZoomChanged;
    /// A shortcut the window carries out: "undo", "bold", "save" and so on.
    public event Action<string>? CommandRequested;
    /// A right-click on a "cell", "column" or "row", at a point of this view.
    public event Action<string, Point>? ContextMenuRequested;
    /// A click on the filter button of a column.
    public event Action<int>? FilterRequested;
    public event Action<Rect>? DropDownRequested;
    public bool IsEditing => editing;
    public double Zoom => zoom;

    public SheetView(EngineClient engine)
    {
        this.engine = engine;
        IsTabStop = false;

        var root = new Microsoft.UI.Xaml.Controls.Grid();
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.Children.Add(canvas);
        root.Children.Add(accessibleCells);
        root.Children.Add(overlay);
        AutomationProperties.SetLiveSetting(editor, AutomationLiveSetting.Polite);
        Microsoft.UI.Xaml.Controls.Grid.SetColumn(vertical, 1);
        Microsoft.UI.Xaml.Controls.Grid.SetRow(horizontal, 1);
        root.Children.Add(vertical);
        root.Children.Add(horizontal);
        Content = root;

        // Always focused, so typing (through an input method too) starts an edit; shown only while editing.
        editor.Style = (Style)Application.Current.Resources["CellEditorStyle"];
        editor.MinHeight = 0;
        editor.MinWidth = 0;
        editor.AcceptsReturn = false;
        editor.IsSpellCheckEnabled = false;
        editor.TextWrapping = TextWrapping.NoWrap;
        ShowEditor(false);
        editor.TextChanged += (_, _) =>
        {
            if (syncingEditor) return;
            if (!editing && editor.Text.Length > 0) BeginEditing(null);
            if (editing) EditTextChanged?.Invoke(editor.Text);
            PlaceEditor();
        };
        editor.TextCompositionStarted += (_, _) => { if (!editing) BeginEditing(null); };
        assist = new FormulaAssist(editor);
        editor.PreviewKeyDown += OnKeyDown;
        overlay.Children.Add(editor);

        canvas.Draw += OnDraw;
        canvas.CreateResources += (_, _) => DropTiles();
        canvas.SizeChanged += (_, _) => { UpdateScrollBars(); PlaceEditor(); canvas.Invalidate(); };
        canvas.PointerPressed += OnPointerPressed;
        canvas.PointerMoved += OnPointerMoved;
        canvas.PointerReleased += OnPointerReleased;
        canvas.PointerWheelChanged += OnWheel;
        canvas.RightTapped += OnRightTapped;
        canvas.DoubleTapped += (_, e) =>
        {
            var point = e.GetPosition(canvas);
            if (ChartAt(point) is string id) { ChartRequested?.Invoke(id); return; }
            if (point.X >= RowHeaderWidth && point.Y >= ColumnHeaderHeight) BeginEditing(state?.EditText ?? "");
        };
        vertical.ValueChanged += (_, e) => { if (!syncingScroll) { scrollY = e.NewValue; Scrolled(); } };
        horizontal.ValueChanged += (_, e) => { if (!syncingScroll) { scrollX = e.NewValue; Scrolled(); } };

        engine.StateChanged += OnState;
        Unloaded += (_, _) => DropTiles();
    }

    // MARK: - Geometry

    double RowHeaderWidth => metrics is { ShowsHeadings: false } ? 0 : Math.Max(40, 8 * (metrics?.Rows.Count ?? 1).ToString().Length + 18);
    double ColumnHeaderHeight => metrics is { ShowsHeadings: false } ? 0 : HeaderHeight;
    double ViewWidth => Math.Max(canvas.ActualWidth, 0);
    double ViewHeight => Math.Max(canvas.ActualHeight, 0);

    double Snap(double value)
    {
        var scale = canvas.Dpi / 96.0;
        return Math.Round(value * scale) / scale;
    }

    IEnumerable<Pane> Panes()
    {
        if (metrics == null) yield break;
        double ox = RowHeaderWidth, oy = ColumnHeaderHeight;
        double fw = Snap(metrics.FrozenWidth * zoom), fh = Snap(metrics.FrozenHeight * zoom);
        double w = Math.Max(ViewWidth - ox - fw, 0), h = Math.Max(ViewHeight - oy - fh, 0);
        double sx = metrics.FrozenWidth + scrollX, sy = metrics.FrozenHeight + scrollY;
        yield return new Pane(new Rect(ox + fw, oy + fh, w, h), sx, sy);
        if (fh > 0) yield return new Pane(new Rect(ox + fw, oy, w, fh), sx, 0);
        if (fw > 0) yield return new Pane(new Rect(ox, oy + fh, fw, h), 0, sy);
        if (fw > 0 && fh > 0) yield return new Pane(new Rect(ox, oy, fw, fh), 0, 0);
    }

    Rect ToScreen(Pane pane, Rect sheet) => new(
        Snap(pane.Clip.X + (sheet.X - pane.OriginX) * zoom), Snap(pane.Clip.Y + (sheet.Y - pane.OriginY) * zoom),
        sheet.Width * zoom, sheet.Height * zoom);

    /// The sheet point under a point of the view, through whichever pane it is over.
    (double X, double Y) ToSheet(Point point)
    {
        if (metrics == null) return (0, 0);
        double fw = metrics.FrozenWidth * zoom, fh = metrics.FrozenHeight * zoom;
        double x = point.X - RowHeaderWidth, y = point.Y - ColumnHeaderHeight;
        return (x < fw ? x / zoom : metrics.FrozenWidth + scrollX + (x - fw) / zoom,
                y < fh ? y / zoom : metrics.FrozenHeight + scrollY + (y - fh) / zoom);
    }

    (int Row, int Column) CellAt(Point point)
    {
        var (x, y) = ToSheet(point);
        return (metrics!.Rows.At(y), metrics.Columns.At(x));
    }

    // MARK: - State

    public void SetDark(bool dark, Color accent)
    {
        this.dark = dark;
        palette = Palette.For(dark, accent);
        editor.RequestedTheme = dark ? ElementTheme.Dark : ElementTheme.Light;
        DropTiles();
        canvas.Invalidate();
    }

    public void SetLayout(JsonElement layout)
    {
        var previous = metrics?.Sheet;
        metrics = new SheetMetrics(layout);
        if (previous != metrics.Sheet)
        {
            scrollX = scrollY = 0;
            sheetPaper = null;
        }
        DropTiles();
        UpdateScrollBars();
        Scrolled();
    }

    public void SetZoom(double value)
    {
        value = Math.Clamp(value, 0.5, 3);
        if (value == zoom) return;
        zoom = value;
        UpdateScrollBars();
        Scrolled();
        ZoomChanged?.Invoke(zoom);
    }

    void OnState(EngineState next)
    {
        var moved = state == null || next.ActiveRow != state.ActiveRow || next.ActiveColumn != state.ActiveColumn
            || next.Selection != state.Selection;
        var announce = moved || next.Sheet != state?.Sheet || next.ContentVersion != state?.ContentVersion;
        if (next.Sheet != state?.Sheet || next.ContentVersion != state?.ContentVersion)
        {
            if (next.Sheet != state?.Sheet) charts = [];
            LoadCharts(next.Sheet, ++chartRequest);
        }
        state = next;
        if (announce) DescribeCells(next, ++speechVersion);
        var all = metrics != null && next.Selection.Top == 0 && next.Selection.Left == 0 &&
            next.Selection.Bottom == metrics.Rows.Count - 1 && next.Selection.Right == metrics.Columns.Count - 1;
        if (moved && !all && drag == DragKind.None) Reveal(next.Selection.Row2, next.Selection.Column2);
        PlaceEditor();
        canvas.Invalidate();
    }

    async void LoadCharts(string sheet, int request)
    {
        var response = await engine.Call("charts", new JsonObject { ["id"] = sheet, ["chartsOnly"] = true }, quiet: true);
        if (request != chartRequest || !response.Ok) return;
        charts = response.Result.GetProperty("charts").EnumerateArray().Where(LineChart.Supports).Select(c => new LineChart(c)).ToArray();
        canvas.Invalidate();
    }

    Rect ChartFrame(LineChart chart, Pane pane) => chart.Frame is Rect frame ? ToScreen(pane, frame) : pane.Clip;

    string? ChartAt(Point point)
    {
        if (metrics == null || metrics.Sheet != state?.Sheet) return null;
        foreach (var pane in Panes())
            if (pane.Clip.Contains(point)) return charts.LastOrDefault(chart => ChartFrame(chart, pane).Contains(point))?.Id;
        return null;
    }

    async void DescribeCells(EngineState snapshot, int version)
    {
        accessibleCells.Children.Clear();
        await System.Threading.Tasks.Task.Delay(120);
        if (version != speechVersion || !IsLoaded || editing ||
            !AutomationPeer.ListenerExists(AutomationEvents.LiveRegionChanged)) return;
        var result = await engine.Call("cellTexts", quiet: true);
        if (!result.Ok || version != speechVersion || editing || !IsLoaded || metrics?.Sheet != snapshot.Sheet ||
            result.Result.ValueKind != JsonValueKind.Object) return;
        var grid = result.Result;
        foreach (var entry in grid.GetProperty("rows").EnumerateArray())
        {
            int row = entry.GetProperty("row").GetInt32();
            var texts = entry.GetProperty("texts");
            for (int i = 0; i < texts.GetArrayLength(); i++)
            {
                int column = grid.GetProperty("columns")[i].GetInt32();
                string address = grid.GetProperty("names")[i].GetString() + (row + 1);
                string text = texts[i].GetString() ?? "";
                string label = text.Length == 0 ? Loc.T("Grid.Cell.Accessibility.Empty", address)
                    : Loc.T("Grid.Cell.Accessibility.Value", address, text);
                string formula = entry.GetProperty("formulas")[i].GetString() ?? "";
                if (formula.Length > 0) label += ", " + Loc.T("Grid.Cell.Accessibility.Formula", formula);
                if (row == snapshot.ActiveRow && column == snapshot.ActiveColumn)
                {
                    if (snapshot.Selection.Top != snapshot.Selection.Bottom || snapshot.Selection.Left != snapshot.Selection.Right)
                        label = snapshot.Name + ", " + label;
                    AutomationProperties.SetName(editor, label);
                    FrameworkElementAutomationPeer.FromElement(editor)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
                }
                var frame = metrics.CellFrame(row, column);
                foreach (var pane in Panes())
                {
                    var rect = ToScreen(pane, frame);
                    if (rect.Left < pane.Clip.Left || rect.Top < pane.Clip.Top ||
                        rect.Left >= pane.Clip.Right || rect.Top >= pane.Clip.Bottom) continue;
                    var cell = new TextBlock { Width = rect.Width, Height = rect.Height, Text = label, Opacity = 0 };
                    AutomationProperties.SetName(cell, label);
                    Canvas.SetLeft(cell, rect.Left);
                    Canvas.SetTop(cell, rect.Top);
                    accessibleCells.Children.Add(cell);
                    break;
                }
            }
        }
    }

    void DropTiles()
    {
        foreach (var tile in tiles.Values) tile.Bitmap?.Dispose();
        tiles.Clear();
    }

    void Scrolled()
    {
        if (state != null) DescribeCells(state, ++speechVersion);
        PlaceEditor();
        canvas.Invalidate();
    }

    void UpdateScrollBars()
    {
        if (metrics == null) return;
        double pageWidth = Math.Max((ViewWidth - RowHeaderWidth) / zoom - metrics.FrozenWidth, 1);
        double pageHeight = Math.Max((ViewHeight - ColumnHeaderHeight) / zoom - metrics.FrozenHeight, 1);
        double maxX = Math.Max(metrics.Columns.Total + ExtraRoom / zoom - metrics.FrozenWidth - pageWidth, 0);
        double maxY = Math.Max(metrics.Rows.Total + ExtraRoom / zoom - metrics.FrozenHeight - pageHeight, 0);
        scrollX = Math.Clamp(scrollX, 0, maxX);
        scrollY = Math.Clamp(scrollY, 0, maxY);
        syncingScroll = true;
        horizontal.Maximum = maxX;
        horizontal.ViewportSize = pageWidth;
        horizontal.LargeChange = pageWidth;
        horizontal.SmallChange = 64;
        horizontal.Value = scrollX;
        horizontal.Visibility = maxX > 0 ? Visibility.Visible : Visibility.Collapsed;
        vertical.Maximum = maxY;
        vertical.ViewportSize = pageHeight;
        vertical.LargeChange = pageHeight;
        vertical.SmallChange = 40;
        vertical.Value = scrollY;
        vertical.Visibility = maxY > 0 ? Visibility.Visible : Visibility.Collapsed;
        syncingScroll = false;
    }

    void ScrollTo(double x, double y)
    {
        scrollX = x;
        scrollY = y;
        UpdateScrollBars();
        Scrolled();
    }

    void Reveal(int row, int column)
    {
        if (metrics == null) return;
        var cell = metrics.CellFrame(row, column);
        double pageWidth = (ViewWidth - RowHeaderWidth) / zoom - metrics.FrozenWidth;
        double pageHeight = (ViewHeight - ColumnHeaderHeight) / zoom - metrics.FrozenHeight;
        double x = scrollX, y = scrollY;
        if (column >= metrics.FrozenColumns)
        {
            var left = cell.X - metrics.FrozenWidth;
            if (left < x) x = left;
            else if (left + cell.Width > x + pageWidth) x = Math.Min(left, left + cell.Width - pageWidth);
        }
        if (row >= metrics.FrozenRows)
        {
            var top = cell.Y - metrics.FrozenHeight;
            if (top < y) y = top;
            else if (top + cell.Height > y + pageHeight) y = Math.Min(top, top + cell.Height - pageHeight);
        }
        if (x != scrollX || y != scrollY) ScrollTo(x, y);
    }

    // MARK: - Tiles

    Tile TileAt(int tx, int ty)
    {
        if (!tiles.TryGetValue((tx, ty), out var tile))
        {
            tile = new Tile();
            tiles[(tx, ty)] = tile;
        }
        tile.Used = frame;
        var version = state?.ContentVersion ?? 0;
        if (!tile.Pending && (tile.Bitmap == null || tile.Version != version || tile.Zoom != zoom)) Request(tile, tx, ty);
        return tile;
    }

    async void Request(Tile tile, int tx, int ty)
    {
        tile.Pending = true;
        var sheet = metrics!.Sheet;
        var requestedZoom = zoom;
        var result = await engine.Call("render", new JsonObject
        {
            ["x"] = tx * TileSize, ["y"] = ty * TileSize, ["w"] = TileSize, ["h"] = TileSize,
            ["dark"] = dark, ["scale"] = requestedZoom * canvas.Dpi / 96.0,
        }, quiet: true);
        tile.Pending = false;
        if (!result.Ok || metrics?.Sheet != sheet || !tiles.ContainsValue(tile) || !canvas.ReadyToDraw) return;
        var paper = OpPainter.ParseColor(result.Result, "paper");
        if (paper != sheetPaper) sheetPaper = paper;
        var size = (float)(TileSize * requestedZoom);
        var bitmap = new CanvasRenderTarget(canvas, size, size, canvas.Dpi);
        using (var ds = bitmap.CreateDrawingSession())
        {
            ds.Clear(paper ?? palette.Paper);
            ds.TextAntialiasing = CanvasTextAntialiasing.Grayscale;
            ds.Transform = Matrix3x2.CreateTranslation((float)(-tx * TileSize), (float)(-ty * TileSize)) * Matrix3x2.CreateScale((float)requestedZoom);
            painter.Paint(ds, result.Result.GetProperty("ops"), paper ?? palette.Paper, palette);
        }
        tile.Bitmap?.Dispose();
        tile.Bitmap = bitmap;
        tile.Version = result.State?.ContentVersion ?? 0;
        tile.Zoom = requestedZoom;
        canvas.Invalidate();
    }

    void TrimTiles()
    {
        if (tiles.Count <= TileLimit) return;
        foreach (var (key, tile) in tiles.OrderBy(entry => entry.Value.Used).Take(tiles.Count - TileLimit).ToList())
        {
            if (tile.Pending || tile.Used == frame) continue;
            tile.Bitmap?.Dispose();
            tiles.Remove(key);
        }
    }

    // MARK: - Drawing

    void OnDraw(CanvasControl sender, CanvasDrawEventArgs args)
    {
        var ds = args.DrawingSession;
        frame++;
        var paper = sheetPaper ?? palette.Paper;
        ds.Clear(paper);
        if (metrics == null) return;

        foreach (var pane in Panes())
        {
            if (pane.Clip.Width <= 0 || pane.Clip.Height <= 0) continue;
            using (ds.CreateLayer(1, pane.Clip))
            {
                double right = Math.Min(pane.OriginX + pane.Clip.Width / zoom, metrics.Columns.Total);
                double bottom = Math.Min(pane.OriginY + pane.Clip.Height / zoom, metrics.Rows.Total);
                for (var ty = (int)Math.Floor(pane.OriginY / TileSize); ty * TileSize < bottom; ty++)
                {
                    for (var tx = (int)Math.Floor(pane.OriginX / TileSize); tx * TileSize < right; tx++)
                    {
                        var tile = TileAt(tx, ty);
                        if (tile.Bitmap == null) continue;
                        var target = ToScreen(pane, new Rect(tx * TileSize, ty * TileSize, TileSize, TileSize));
                        ds.DrawImage(tile.Bitmap, target, tile.Bitmap.Bounds);
                    }
                }
                DrawFilterButtons(ds, pane);
                DrawSelection(ds, pane, paper);
                if (metrics.Sheet == state?.Sheet)
                    foreach (var chart in charts)
                    {
                        var bounds = ChartFrame(chart, pane);
                        if (bounds.Right > pane.Clip.Left && bounds.Left < pane.Clip.Right &&
                            bounds.Bottom > pane.Clip.Top && bounds.Top < pane.Clip.Bottom)
                            chart.Draw(ds, bounds, zoom);
                    }
            }
        }
        DrawFrozenLines(ds);
        DrawHeaders(ds);
        TrimTiles();
    }

    void DrawSelection(CanvasDrawingSession ds, Pane pane, Color paper)
    {
        if (state == null || metrics == null || state.Sheet != metrics.Sheet) return;
        var accent = palette.Accent;
        var wash = Color.FromArgb(0x24, accent.R, accent.G, accent.B);
        var active = ToScreen(pane, metrics.CellFrame(state.ActiveRow, state.ActiveColumn));
        foreach (var range in state.Ranges)
        {
            var rect = ToScreen(pane, metrics.Frame(range));
            using var whole = CanvasGeometry.CreateRectangle(ds, rect);
            using var hole = CanvasGeometry.CreateRectangle(ds, active);
            using var washed = whole.CombineWith(hole, Matrix3x2.Identity, CanvasGeometryCombine.Exclude);
            ds.FillGeometry(washed, wash);
            ds.DrawRectangle(new Rect(rect.X - 0.5, rect.Y - 0.5, rect.Width, rect.Height), accent, range == state.Selection ? 2 : 1);
        }
        if (editing) return;
        var selection = ToScreen(pane, metrics.Frame(state.Selection));
        var handle = new Rect(selection.Right - 4.5, selection.Bottom - 4.5, 7, 7);
        ds.FillRectangle(new Rect(handle.X - 1, handle.Y - 1, 9, 9), paper);
        ds.FillRectangle(handle, accent);
        if (state.DropDown)
        {
            var button = DropDownButton(pane);
            ds.FillRoundedRectangle(button, 3, 3, palette.Header);
            ds.DrawRoundedRectangle(button, 3, 3, palette.HeaderLine, 1);
            DrawArrow(ds, button, palette.SecondaryText);
        }
        if (preview is { } target)
        {
            var rect = ToScreen(pane, metrics.Frame(target));
            using var dashed = new CanvasStrokeStyle { DashStyle = CanvasDashStyle.Dash };
            ds.DrawRectangle(new Rect(rect.X - 0.5, rect.Y - 0.5, rect.Width, rect.Height), accent, 2, dashed);
        }
    }

    Rect DropDownButton(Pane pane)
    {
        var cell = ToScreen(pane, metrics!.Frame(state!.Selection));
        var size = Math.Min(15 * zoom, Math.Max(cell.Height - 4, 4));
        return new Rect(cell.Right - size - 3, cell.Y + (cell.Height - size) / 2, size, size);
    }

    bool DropDownVisible() => metrics != null && state is { DropDown: true } && state.Sheet == metrics.Sheet;

    bool DropDownAt(Point point)
    {
        if (!DropDownVisible()) return false;
        return Panes().Any(pane => pane.Clip.Contains(point) && DropDownButton(pane).Contains(point));
    }

    void DrawArrow(CanvasDrawingSession ds, Rect button, Color color)
    {
        var x = (float)(button.X + button.Width / 2);
        var y = (float)(button.Y + button.Height / 2);
        var size = (float)(3 * zoom);
        using var path = new CanvasPathBuilder(ds);
        path.BeginFigure(x - size, y - size / 2);
        path.AddLine(x + size, y - size / 2);
        path.AddLine(x, y + size * 0.8f);
        path.EndFigure(CanvasFigureLoop.Closed);
        using var arrow = CanvasGeometry.CreatePath(path);
        ds.FillGeometry(arrow, color);
    }

    const double OutlineButtonSize = 11;

    /// The fold buttons of the outline groups, each on its summary line's header.
    IEnumerable<(Rect Button, bool Rows, SheetMetrics.OutlineGroup Group)> OutlineButtons()
    {
        if (metrics == null || !metrics.ShowsHeadings) yield break;
        foreach (var rows in new[] { true, false })
        {
            var axis = rows ? metrics.Rows : metrics.Columns;
            var seen = new HashSet<int>();
            foreach (var group in rows ? metrics.RowGroups : metrics.ColumnGroups)
            {
                var line = Math.Clamp(group.Summary, 0, axis.Count - 1);
                if (axis.Length(line) <= 0 || !seen.Add(line)) continue;
                var frame = rows ? metrics.CellFrame(line, 0) : metrics.CellFrame(0, line);
                foreach (var pane in Panes())
                {
                    var cell = ToScreen(pane, frame);
                    if (rows)
                    {
                        if (pane.Clip.X > RowHeaderWidth + 1 || cell.Bottom < pane.Clip.Y || cell.Y > pane.Clip.Bottom) continue;
                        if (cell.Y + (cell.Height - OutlineButtonSize) / 2 < pane.Clip.Y) continue;
                        yield return (new Rect(2, cell.Y + (cell.Height - OutlineButtonSize) / 2, OutlineButtonSize, OutlineButtonSize), true, group);
                    }
                    else
                    {
                        if (pane.Clip.Y > ColumnHeaderHeight + 1 || cell.Right < pane.Clip.X || cell.X > pane.Clip.Right) continue;
                        if (cell.X + 2 < pane.Clip.X) continue;
                        yield return (new Rect(cell.X + 2, (ColumnHeaderHeight - OutlineButtonSize) / 2, OutlineButtonSize, OutlineButtonSize), false, group);
                    }
                    break;
                }
            }
        }
    }

    void DrawOutlineButtons(CanvasDrawingSession ds)
    {
        foreach (var (button, _, group) in OutlineButtons())
        {
            ds.FillRectangle(button, palette.Header);
            ds.DrawRectangle(new Rect(button.X + 0.5, button.Y + 0.5, button.Width - 1, button.Height - 1), palette.SecondaryText, 1);
            float x = (float)(button.X + button.Width / 2), y = (float)(button.Y + button.Height / 2);
            ds.DrawLine(x - 3, y, x + 3, y, palette.SecondaryText, 1);
            if (group.Collapsed) ds.DrawLine(x, y - 3, x, y + 3, palette.SecondaryText, 1);
        }
    }

    Rect FilterButton(Pane pane, int row, int column)
    {
        var cell = ToScreen(pane, metrics!.CellFrame(row, column));
        var size = Math.Min(15 * zoom, Math.Max(cell.Height - 4, 4));
        return new Rect(cell.Right - size - 3, cell.Y + (cell.Height - size) / 2, size, size);
    }

    void DrawFilterButtons(CanvasDrawingSession ds, Pane pane)
    {
        if (metrics == null) return;
        foreach (var (row, column, active) in metrics.FilterButtons)
        {
            var button = FilterButton(pane, row, column);
            ds.FillRoundedRectangle(button, 3, 3, active ? palette.Accent : palette.Header);
            ds.DrawRoundedRectangle(button, 3, 3, active ? palette.Accent : palette.HeaderLine, 1);
            DrawArrow(ds, button, active ? palette.OnAccent : palette.SecondaryText);
        }
    }

    (int Row, int Column)? FilterButtonAt(Point point)
    {
        if (metrics == null) return null;
        foreach (var pane in Panes())
        {
            if (!pane.Clip.Contains(point)) continue;
            foreach (var (row, column, _) in metrics.FilterButtons)
                if (FilterButton(pane, row, column).Contains(point)) return (row, column);
        }
        return null;
    }

    async void OpenFilter(int row, int column)
    {
        var selection = await engine.Call("select", new JsonObject { ["row"] = row, ["column"] = column });
        if (selection.Ok && selection.State?.HasFilter == true) FilterRequested?.Invoke(column);
    }

    void DrawFrozenLines(CanvasDrawingSession ds)
    {
        if (metrics == null) return;
        double fw = Snap(metrics.FrozenWidth * zoom), fh = Snap(metrics.FrozenHeight * zoom);
        var color = palette.SecondaryText;
        if (fw > 0) ds.DrawLine((float)(RowHeaderWidth + fw) - 0.5f, (float)ColumnHeaderHeight, (float)(RowHeaderWidth + fw) - 0.5f, (float)ViewHeight, color, 1);
        if (fh > 0) ds.DrawLine((float)RowHeaderWidth, (float)(ColumnHeaderHeight + fh) - 0.5f, (float)ViewWidth, (float)(ColumnHeaderHeight + fh) - 0.5f, color, 1);
    }

    void DrawHeaders(CanvasDrawingSession ds)
    {
        if (metrics == null || !metrics.ShowsHeadings) return;
        double headerWidth = RowHeaderWidth, headerHeight = ColumnHeaderHeight;
        using var format = new CanvasTextFormat
        {
            FontFamily = OpPainter.DefaultFamily, FontSize = 12,
            HorizontalAlignment = CanvasHorizontalAlignment.Center, VerticalAlignment = CanvasVerticalAlignment.Center,
            WordWrapping = CanvasWordWrapping.NoWrap,
        };
        using var selectedFormat = new CanvasTextFormat
        {
            FontFamily = OpPainter.DefaultFamily, FontSize = 12, FontWeight = FontWeights.SemiBold,
            HorizontalAlignment = CanvasHorizontalAlignment.Center, VerticalAlignment = CanvasVerticalAlignment.Center,
            WordWrapping = CanvasWordWrapping.NoWrap,
        };
        var ranges = state != null && state.Sheet == metrics.Sheet ? state.Ranges : new List<CellRange>();
        bool ColumnSelected(int column) => ranges.Any(range => column >= range.Left && column <= range.Right);
        bool RowSelected(int row) => ranges.Any(range => row >= range.Top && row <= range.Bottom);

        ds.FillRectangle(0, 0, (float)ViewWidth, (float)headerHeight, palette.Header);
        ds.FillRectangle(0, 0, (float)headerWidth, (float)ViewHeight, palette.Header);

        foreach (var pane in Panes())
        {
            // Column headers above the panes along the top; row headers beside the panes down the side.
            if (pane.Clip.Y <= headerHeight + Snap(metrics.FrozenHeight * zoom) && (pane.OriginY == 0 || metrics.FrozenRows == 0))
            {
                using (ds.CreateLayer(1, new Rect(pane.Clip.X, 0, pane.Clip.Width, headerHeight)))
                {
                    for (var column = metrics.Columns.At(pane.OriginX); column < metrics.Columns.Count; column++)
                    {
                        var width = metrics.Columns.Length(column) * zoom;
                        var x = Snap(pane.Clip.X + (metrics.Columns.Start(column) - pane.OriginX) * zoom);
                        if (x > pane.Clip.Right) break;
                        if (width <= 0) continue;
                        var selected = ColumnSelected(column);
                        var cell = new Rect(x, 0, width, headerHeight);
                        if (selected) ds.FillRectangle(cell, palette.HeaderSelected);
                        ds.DrawLine((float)(x + width) - 0.5f, 0, (float)(x + width) - 0.5f, (float)headerHeight, palette.HeaderLine, 1);
                        if (width > 14) ds.DrawText(SheetMetrics.ColumnName(column), cell, selected ? palette.Text : palette.SecondaryText, selected ? selectedFormat : format);
                    }
                }
            }
            if (pane.Clip.X <= headerWidth + Snap(metrics.FrozenWidth * zoom) && (pane.OriginX == 0 || metrics.FrozenColumns == 0))
            {
                using (ds.CreateLayer(1, new Rect(0, pane.Clip.Y, headerWidth, pane.Clip.Height)))
                {
                    for (var row = metrics.Rows.At(pane.OriginY); row < metrics.Rows.Count; row++)
                    {
                        var height = metrics.Rows.Length(row) * zoom;
                        var y = Snap(pane.Clip.Y + (metrics.Rows.Start(row) - pane.OriginY) * zoom);
                        if (y > pane.Clip.Bottom) break;
                        if (height <= 0) continue;
                        var selected = RowSelected(row);
                        var cell = new Rect(0, y, headerWidth, height);
                        if (selected) ds.FillRectangle(cell, palette.HeaderSelected);
                        ds.DrawLine(0, (float)(y + height) - 0.5f, (float)headerWidth, (float)(y + height) - 0.5f, palette.HeaderLine, 1);
                        if (height > 9) ds.DrawText((row + 1).ToString(), cell, selected ? palette.Text : palette.SecondaryText, selected ? selectedFormat : format);
                    }
                }
            }
        }
        DrawOutlineButtons(ds);
        ds.FillRectangle(0, 0, (float)headerWidth, (float)headerHeight, palette.Header);
        ds.DrawLine(0, (float)headerHeight - 0.5f, (float)ViewWidth, (float)headerHeight - 0.5f, palette.HeaderLine, 1);
        ds.DrawLine((float)headerWidth - 0.5f, 0, (float)headerWidth - 0.5f, (float)ViewHeight, palette.HeaderLine, 1);

        if (drag == DragKind.ResizeColumn)
        {
            var x = (float)Snap(dragStart + dragSize) - 0.5f;
            ds.DrawLine(x, 0, x, (float)ViewHeight, palette.Accent, 1);
        }
        if (drag == DragKind.ResizeRow)
        {
            var y = (float)Snap(dragStart + dragSize) - 0.5f;
            ds.DrawLine(0, y, (float)ViewWidth, y, palette.Accent, 1);
        }
    }

    // MARK: - Editing

    bool syncingEditor;

    public void FocusGrid() => editor.Focus(FocusState.Programmatic);

    /// Starts editing the active cell: with `text` in the editor, or, when null, whatever was just typed into it.
    public void BeginEditing(string? text, bool focus = true)
    {
        if (state == null || metrics == null) return;
        editing = true;
        if (text != null)
        {
            syncingEditor = true;
            editor.Text = text;
            editor.SelectionStart = text.Length;
            syncingEditor = false;
        }
        ShowEditor(true);
        // Set as the cell sets its text, so starting an edit doesn't move it.
        editor.FontFamily = new FontFamily(state.FontName ?? OpPainter.DefaultFamily);
        editor.FontSize = Math.Max(state.FontSize * zoom, 6);
        editor.FontWeight = state.Bold ? FontWeights.Bold : FontWeights.Normal;
        editor.FontStyle = state.Italic ? Windows.UI.Text.FontStyle.Italic : Windows.UI.Text.FontStyle.Normal;
        editor.VerticalContentAlignment = state.VerticalAlignment switch
        {
            "top" => VerticalAlignment.Top, "bottom" => VerticalAlignment.Bottom, _ => VerticalAlignment.Center,
        };
        editor.TextAlignment = state.HorizontalAlignment switch
        {
            "center" => TextAlignment.Center, "trailing" => TextAlignment.Right, _ => TextAlignment.Left,
        };
        var inset = Math.Max((state.TextInset ?? 6) * zoom - 0.5, 0);
        var insetY = Math.Max((state.TextInset ?? 2) - 0.5, 0) * zoom;
        editor.Padding = new Thickness(inset, insetY, inset, insetY);
        Reveal(state.ActiveRow, state.ActiveColumn);
        PlaceEditor();
        if (focus) FocusGrid();
        EditTextChanged?.Invoke(editor.Text);
        canvas.Invalidate();
    }

    /// The formula bar's text while it is the one being typed into.
    public void SetEditText(string text)
    {
        if (!editing) BeginEditing(text, focus: false);
        syncingEditor = true;
        editor.Text = text;
        syncingEditor = false;
        PlaceEditor();
    }

    public void CancelEditing()
    {
        if (!editing) { ClearEditor(); return; }
        editing = false;
        ClearEditor();
        EditTextChanged?.Invoke(state?.EditText ?? "");
        canvas.Invalidate();
    }

    public void CommitEditing(string? advance)
    {
        if (!editing || state == null) return;
        var text = editor.Text;
        editing = false;
        ClearEditor();
        var request = new JsonObject { ["text"] = text, ["row"] = state.ActiveRow, ["column"] = state.ActiveColumn };
        if (advance != null) request["advance"] = advance;
        _ = engine.Call("commit", request);
    }

    void ClearEditor()
    {
        syncingEditor = true;
        editor.Text = "";
        syncingEditor = false;
        ShowEditor(false);
        PlaceEditor();
    }

    /// Hidden, the editor stays focused at the cell's corner, a pixel across and
    /// drawing nothing: one that can't be hit-tested is given no text input.
    void ShowEditor(bool shown)
    {
        var clear = new SolidColorBrush(Colors.Transparent);
        editor.BorderThickness = new Thickness(shown ? 2 : 0);
        editor.Background = shown ? new SolidColorBrush(sheetPaper ?? palette.Paper) : clear;
        editor.BorderBrush = shown ? new SolidColorBrush(palette.Accent) : clear;
        editor.Foreground = shown ? new SolidColorBrush(palette.Text) : clear;
        editor.SelectionHighlightColor = shown ? new SolidColorBrush(palette.Accent) : clear;
    }

    void PlaceEditor()
    {
        if (state == null || metrics == null) return;
        var cell = metrics.CellFrame(state.ActiveRow, state.ActiveColumn);
        var pane = Panes().FirstOrDefault(pane =>
            (metrics.FrozenColumns == 0 || (pane.OriginX == 0) == (state.ActiveColumn < metrics.FrozenColumns)) &&
            (metrics.FrozenRows == 0 || (pane.OriginY == 0) == (state.ActiveRow < metrics.FrozenRows)));
        if (metrics.FrozenColumns == 0 && metrics.FrozenRows == 0) pane = Panes().First();
        var rect = ToScreen(pane, cell);
        var width = rect.Width;
        if (editing)
        {
            editor.Width = double.NaN;
            editor.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            width = Math.Min(Math.Max(width, editor.DesiredSize.Width), Math.Max(ViewWidth - rect.X - 4, width));
        }
        Canvas.SetLeft(editor, rect.X - 1.5);
        Canvas.SetTop(editor, rect.Y - 1.5);
        editor.Width = editing ? Math.Max(width + 2, 4) : 1;
        editor.Height = editing ? Math.Max(rect.Height + 2, 4) : 1;
        var visible = rect.X >= RowHeaderWidth - 1 && rect.Y >= ColumnHeaderHeight - 1 && rect.X < ViewWidth && rect.Y < ViewHeight;
        editor.Visibility = visible || !editing ? Visibility.Visible : Visibility.Collapsed;
    }

    // MARK: - Keyboard

    static bool IsDown(VirtualKey key) =>
        InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

    void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (state == null) return;
        bool control = IsDown(VirtualKey.Control), shift = IsDown(VirtualKey.Shift), alt = IsDown(VirtualKey.Menu);
        if (alt)
        {
            if (e.Key == VirtualKey.Down && !editing && DropDownVisible())
            {
                DropDownRequested?.Invoke(ToScreen(Panes().First(), metrics!.Frame(state.Selection)));
                e.Handled = true;
            }
            else if (shift && e.Key is VirtualKey.Right or VirtualKey.Left && metrics != null && !editing)
            {
                var columns = state.Selection.Top == 0 && state.Selection.Bottom >= metrics.Rows.Count - 1;
                _ = engine.Call(e.Key == VirtualKey.Right ? "group" : "ungroup", new JsonObject { ["axis"] = columns ? "column" : "row" });
                e.Handled = true;
            }
            return;
        }

        if (editing)
        {
            if (assist.HandleKey(e.Key))
            {
                e.Handled = true;
                return;
            }
            switch (e.Key)
            {
                case VirtualKey.Enter: CommitEditing(shift ? "up" : "down"); e.Handled = true; break;
                case VirtualKey.Tab: CommitEditing(shift ? "left" : "right"); e.Handled = true; break;
                case VirtualKey.Escape: CancelEditing(); e.Handled = true; break;
            }
            return;
        }

        string? direction = e.Key switch
        {
            VirtualKey.Up => "up", VirtualKey.Down => "down", VirtualKey.Left => "left", VirtualKey.Right => "right",
            VirtualKey.Enter => shift ? "up" : "down", VirtualKey.Tab => shift ? "left" : "right", _ => null,
        };
        if (direction != null)
        {
            var arrow = e.Key is VirtualKey.Up or VirtualKey.Down or VirtualKey.Left or VirtualKey.Right;
            _ = engine.Call("move", new JsonObject { ["dir"] = direction, ["extend"] = arrow && shift, ["edge"] = arrow && control });
            e.Handled = true;
            return;
        }
        switch (e.Key)
        {
            case VirtualKey.F2:
                BeginEditing(state.EditText);
                e.Handled = true;
                return;
            case VirtualKey.F3 when shift:
                CommandRequested?.Invoke("functions");
                e.Handled = true;
                return;
            case VirtualKey.Delete:
                _ = engine.Call("clear");
                e.Handled = true;
                return;
            case VirtualKey.Back:
                BeginEditing("");
                e.Handled = true;
                return;
            case VirtualKey.Space when shift && control:
                _ = engine.Call("selectAll");
                e.Handled = true;
                return;
            case VirtualKey.Space when shift || control:
                var range = state.Selection;
                _ = engine.Call(shift ? "selectRows" : "selectColumns", new JsonObject
                {
                    ["from"] = shift ? range.Top : range.Left, ["to"] = shift ? range.Bottom : range.Right
                });
                e.Handled = true;
                return;
            case VirtualKey.Space when state.Checkbox:
                _ = engine.Call("toggleCheckbox", new JsonObject { ["row"] = state.ActiveRow, ["column"] = state.ActiveColumn });
                e.Handled = true;
                return;
            case VirtualKey.PageDown when control:
            case VirtualKey.PageUp when control:
                CommandRequested?.Invoke(e.Key == VirtualKey.PageDown ? "nextSheet" : "previousSheet");
                e.Handled = true;
                return;
            case VirtualKey.PageDown:
            case VirtualKey.PageUp:
            {
                var page = Math.Max((ViewHeight - ColumnHeaderHeight) / zoom - (metrics?.FrozenHeight ?? 0), 40);
                ScrollTo(scrollX, scrollY + (e.Key == VirtualKey.PageDown ? page : -page));
                e.Handled = true;
                return;
            }
        }
        if (!control) return;
        switch (e.Key)
        {
            case VirtualKey.C: Copy(false); break;
            case VirtualKey.X: Copy(true); break;
            case VirtualKey.V: Paste(); break;
            case VirtualKey.A: _ = engine.Call("selectAll"); break;
            case VirtualKey.Z: CommandRequested?.Invoke(shift ? "redo" : "undo"); break;
            case VirtualKey.Y: CommandRequested?.Invoke("redo"); break;
            case VirtualKey.B: CommandRequested?.Invoke("bold"); break;
            case VirtualKey.I: CommandRequested?.Invoke("italic"); break;
            case VirtualKey.U: CommandRequested?.Invoke("underline"); break;
            case VirtualKey.S: CommandRequested?.Invoke(shift ? "saveAs" : "save"); break;
            case VirtualKey.O: CommandRequested?.Invoke("open"); break;
            case VirtualKey.P: CommandRequested?.Invoke("print"); break;
            case VirtualKey.N: CommandRequested?.Invoke(shift ? "newWindow" : "new"); break;
            case VirtualKey.F: CommandRequested?.Invoke("find"); break;
            case VirtualKey.H: CommandRequested?.Invoke("find"); break;
            case VirtualKey.K: CommandRequested?.Invoke("link"); break;
            default: return;
        }
        e.Handled = true;
    }

    const string CellsFormat = "Tables.Cells";

    public event Action<string>? ClipboardError;

    public async void Copy(bool cut)
    {
        try { await CopySelection(cut); }
        catch (Exception error) { ClipboardError?.Invoke(error.Message); }
    }

    async Task CopySelection(bool cut)
    {
        var result = await engine.Call("copy", new JsonObject { ["package"] = true });
        if (!result.Ok || !result.Result.TryGetProperty("text", out var text)) return;
        var package = new DataPackage();
        package.SetText(text.GetString() ?? "");
        if (result.Payload is { Length: > 0 } cells)
        {
            var stream = new Windows.Storage.Streams.InMemoryRandomAccessStream();
            await stream.WriteAsync(System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions.AsBuffer(cells));
            stream.Seek(0);
            package.SetData(CellsFormat, stream);
        }
        Clipboard.SetContent(package);
        Clipboard.Flush();
        if (cut && result.State is { } copied && engine.State is { } current &&
            copied.Sheet == current.Sheet && copied.ContentVersion == current.ContentVersion && copied.Selection == current.Selection)
            await engine.Call("cut");
    }

    public async void Paste()
    {
        try { await PasteSelection(); }
        catch (Exception error) { ClipboardError?.Invoke(error.Message); }
    }

    async Task PasteSelection()
    {
        var content = Clipboard.GetContent();
        if (!content.Contains(StandardDataFormats.Text)) return;
        var text = await content.GetTextAsync();
        byte[]? cells = null;
        if (content.Contains(CellsFormat) && await content.GetDataAsync(CellsFormat) is Windows.Storage.Streams.IRandomAccessStream stream)
        {
            cells = new byte[stream.Size];
            using var reader = new Windows.Storage.Streams.DataReader(stream.GetInputStreamAt(0));
            await reader.LoadAsync((uint)stream.Size);
            reader.ReadBytes(cells);
        }
        await engine.Call("paste", new JsonObject { ["text"] = text }, cells);
    }

    // MARK: - Pointer

    enum Hit { None, Corner, ColumnHeader, RowHeader, ColumnEdge, RowEdge, Cell }

    (Hit Kind, int Index) HitTest(Point point)
    {
        if (metrics == null) return (Hit.None, 0);
        var (x, y) = ToSheet(point);
        bool inColumns = point.Y < ColumnHeaderHeight, inRows = point.X < RowHeaderWidth;
        if (inColumns && inRows) return (Hit.Corner, 0);
        if (inColumns)
        {
            var edge = metrics.Columns.BoundaryNear(x, ResizeSlop / zoom);
            return edge >= 0 ? (Hit.ColumnEdge, edge) : (Hit.ColumnHeader, metrics.Columns.At(x));
        }
        if (inRows)
        {
            var edge = metrics.Rows.BoundaryNear(y, ResizeSlop / zoom);
            return edge >= 0 ? (Hit.RowEdge, edge) : (Hit.RowHeader, metrics.Rows.At(y));
        }
        return (Hit.Cell, 0);
    }

    enum SelectionPart { None, Handle, Border }

    /// The fill handle at the selection's corner, or its outline, which carries the cells elsewhere.
    SelectionPart SelectionHit(Point point)
    {
        if (state == null || metrics == null || state.Ranges.Count != 1 || state.Sheet != metrics.Sheet) return SelectionPart.None;
        var selection = state.Selection;
        foreach (var pane in Panes())
        {
            if (!pane.Clip.Contains(point)) continue;
            var rect = ToScreen(pane, metrics.Frame(selection));
            if (Math.Abs(point.X - rect.Right) <= 6 && Math.Abs(point.Y - rect.Bottom) <= 6) return SelectionPart.Handle;
            var whole = selection.Top == 0 && selection.Bottom >= metrics.Rows.Count - 1 || selection.Left == 0 && selection.Right >= metrics.Columns.Count - 1;
            if (whole) return SelectionPart.None;
            var outer = new Rect(rect.X - 3, rect.Y - 3, rect.Width + 6, rect.Height + 6);
            var inner = new Rect(rect.X + 3, rect.Y + 3, Math.Max(rect.Width - 6, 0), Math.Max(rect.Height - 6, 0));
            return outer.Contains(point) && !inner.Contains(point) ? SelectionPart.Border : SelectionPart.None;
        }
        return SelectionPart.None;
    }

    void OnPointerPressed(object sender, PointerRoutedEventArgs e)
    {
        if (metrics == null || state == null) return;
        var pointer = e.GetCurrentPoint(canvas);
        if (!pointer.Properties.IsLeftButtonPressed) return;
        if (editing) CommitEditing(null);
        FocusGrid();
        var point = pointer.Position;
        if (ChartAt(point) != null) return;
        var (kind, index) = HitTest(point);
        bool shift = IsDown(VirtualKey.Shift), control = IsDown(VirtualKey.Control);
        if (kind is Hit.RowHeader or Hit.ColumnHeader)
        {
            foreach (var (button, rows, group) in OutlineButtons())
            {
                if (!button.Contains(point)) continue;
                _ = engine.Call("toggleOutline", new JsonObject { ["axis"] = rows ? "row" : "column", ["summary"] = group.Summary, ["level"] = group.Level });
                e.Handled = true;
                return;
            }
        }
        switch (kind)
        {
            case Hit.Corner:
                _ = engine.Call("selectAll");
                return;
            case Hit.ColumnHeader:
                drag = DragKind.Columns;
                dragIndex = shift ? state.AnchorColumn : index;
                _ = engine.Call("selectColumns", new JsonObject { ["from"] = dragIndex, ["to"] = index });
                break;
            case Hit.RowHeader:
                drag = DragKind.Rows;
                dragIndex = shift ? state.AnchorRow : index;
                _ = engine.Call("selectRows", new JsonObject { ["from"] = dragIndex, ["to"] = index });
                break;
            case Hit.ColumnEdge:
                drag = DragKind.ResizeColumn;
                dragIndex = index;
                originalSize = dragSize = metrics.Columns.Length(index) * zoom;
                dragStart = point.X - dragSize;
                break;
            case Hit.RowEdge:
                drag = DragKind.ResizeRow;
                dragIndex = index;
                originalSize = dragSize = metrics.Rows.Length(index) * zoom;
                dragStart = point.Y - dragSize;
                break;
            case Hit.Cell:
            {
                if (FilterButtonAt(point) is { } filtered)
                {
                    OpenFilter(filtered.Row, filtered.Column);
                    e.Handled = true;
                    return;
                }
                if (DropDownAt(point))
                {
                    DropDownRequested?.Invoke(ToScreen(Panes().First(pane => pane.Clip.Contains(point)), metrics.Frame(state.Selection)));
                    e.Handled = true;
                    return;
                }
                var (row, column) = CellAt(point);
                var part = shift || control ? SelectionPart.None : SelectionHit(point);
                preview = null;
                lastDragCell = (-1, -1);
                if (part == SelectionPart.Handle)
                {
                    drag = DragKind.Fill;
                    break;
                }
                if (part == SelectionPart.Border)
                {
                    var selection = state.Selection;
                    drag = DragKind.Move;
                    grab = (Math.Clamp(row, selection.Top, selection.Bottom) - selection.Top, Math.Clamp(column, selection.Left, selection.Right) - selection.Left);
                    break;
                }
                drag = DragKind.Cells;
                lastDragCell = (row, column);
                toggles = state.Checkbox && !shift && !control && state.Ranges.Count == 1 && row == state.ActiveRow && column == state.ActiveColumn;
                _ = engine.Call("select", new JsonObject { ["row"] = row, ["column"] = column, ["extend"] = shift, ["add"] = control && !shift });
                break;
            }
            default:
                return;
        }
        canvas.CapturePointer(e.Pointer);
        e.Handled = true;
    }

    void OnPointerMoved(object sender, PointerRoutedEventArgs e)
    {
        if (metrics == null || state == null) return;
        var point = e.GetCurrentPoint(canvas).Position;
        switch (drag)
        {
            case DragKind.None:
            {
                var (kind, _) = HitTest(point);
                var part = kind == Hit.Cell ? SelectionHit(point) : SelectionPart.None;
                ProtectedCursor = InputSystemCursor.Create(kind switch
                {
                    Hit.ColumnEdge => InputSystemCursorShape.SizeWestEast,
                    Hit.RowEdge => InputSystemCursorShape.SizeNorthSouth,
                    _ when part == SelectionPart.Handle => InputSystemCursorShape.Cross,
                    _ when part == SelectionPart.Border => InputSystemCursorShape.SizeAll,
                    _ => InputSystemCursorShape.Arrow,
                });
                return;
            }
            case DragKind.Fill:
            {
                var cell = CellAt(new Point(Math.Max(point.X, RowHeaderWidth), Math.Max(point.Y, ColumnHeaderHeight)));
                if (cell == lastDragCell) return;
                lastDragCell = cell;
                ShowFillTarget(cell);
                return;
            }
            case DragKind.Move:
            {
                var cell = CellAt(new Point(Math.Max(point.X, RowHeaderWidth), Math.Max(point.Y, ColumnHeaderHeight)));
                if (cell == lastDragCell) return;
                lastDragCell = cell;
                var selection = state.Selection;
                int rows = selection.Bottom - selection.Top, columns = selection.Right - selection.Left;
                var row = Math.Clamp(cell.Row - grab.Row, 0, Math.Max(metrics.Rows.Count - 1 - rows, 0));
                var column = Math.Clamp(cell.Column - grab.Column, 0, Math.Max(metrics.Columns.Count - 1 - columns, 0));
                preview = new CellRange(row, column, row + rows, column + columns);
                canvas.Invalidate();
                return;
            }
            case DragKind.Cells:
            {
                var cell = CellAt(new Point(Math.Max(point.X, RowHeaderWidth), Math.Max(point.Y, ColumnHeaderHeight)));
                if (cell == lastDragCell) return;
                lastDragCell = cell;
                toggles = false;
                _ = engine.Call("selectRange", new JsonObject
                {
                    ["row"] = state.AnchorRow, ["column"] = state.AnchorColumn, ["endRow"] = cell.Row, ["endColumn"] = cell.Column,
                });
                return;
            }
            case DragKind.Columns:
            {
                var column = metrics.Columns.At(ToSheet(new Point(Math.Max(point.X, RowHeaderWidth), point.Y)).X);
                if (column == lastDragCell.Column) return;
                lastDragCell = (-1, column);
                _ = engine.Call("selectColumns", new JsonObject { ["from"] = dragIndex, ["to"] = column });
                return;
            }
            case DragKind.Rows:
            {
                var row = metrics.Rows.At(ToSheet(new Point(point.X, Math.Max(point.Y, ColumnHeaderHeight))).Y);
                if (row == lastDragCell.Row) return;
                lastDragCell = (row, -1);
                _ = engine.Call("selectRows", new JsonObject { ["from"] = dragIndex, ["to"] = row });
                return;
            }
            case DragKind.ResizeColumn:
                dragSize = Math.Max(point.X - dragStart, 0);
                canvas.Invalidate();
                return;
            case DragKind.ResizeRow:
                dragSize = Math.Max(point.Y - dragStart, 0);
                canvas.Invalidate();
                return;
        }
    }

    async void ShowFillTarget((int Row, int Column) cell)
    {
        var result = await engine.Call("fillTarget", new JsonObject { ["row"] = cell.Row, ["column"] = cell.Column }, quiet: true);
        if (drag != DragKind.Fill || lastDragCell != cell || !result.Ok || result.Result.ValueKind != JsonValueKind.Array) return;
        preview = CellRange.Parse(result.Result);
        canvas.Invalidate();
    }

    void OnPointerReleased(object sender, PointerRoutedEventArgs e)
    {
        var finished = drag;
        var target = preview;
        var toggle = toggles;
        drag = DragKind.None;
        preview = null;
        toggles = false;
        lastDragCell = (-1, -1);
        canvas.ReleasePointerCapture(e.Pointer);
        if (finished == DragKind.Fill && target is { } fill)
        {
            _ = engine.Call("fill", new JsonObject { ["row"] = fill.Top, ["column"] = fill.Left, ["endRow"] = fill.Bottom, ["endColumn"] = fill.Right });
        }
        else if (finished == DragKind.Move && target is { } moved && state != null && (moved.Top != state.Selection.Top || moved.Left != state.Selection.Left))
        {
            _ = engine.Call("moveCells", new JsonObject { ["row"] = moved.Top, ["column"] = moved.Left, ["copy"] = IsDown(VirtualKey.Control) });
        }
        else if (finished == DragKind.Cells && toggle && state != null)
        {
            _ = engine.Call("toggleCheckbox", new JsonObject { ["row"] = state.ActiveRow, ["column"] = state.ActiveColumn });
        }
        if (finished == DragKind.ResizeColumn && Math.Abs(dragSize - originalSize) > 0.5)
        {
            _ = engine.Call("resizeColumn", new JsonObject { ["column"] = dragIndex, ["width"] = Math.Max(dragSize / zoom, 0) });
        }
        else if (finished == DragKind.ResizeRow && Math.Abs(dragSize - originalSize) > 0.5)
        {
            _ = engine.Call("resizeRow", new JsonObject { ["row"] = dragIndex, ["height"] = Math.Max(dragSize / zoom, 0) });
        }
        canvas.Invalidate();
    }

    void OnRightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        if (metrics == null || state == null) return;
        if (editing) CommitEditing(null);
        FocusGrid();
        var point = e.GetPosition(canvas);
        var (kind, index) = HitTest(point);
        switch (kind)
        {
            case Hit.Cell:
            {
                var (row, column) = CellAt(point);
                var inside = state.Ranges.Any(range => row >= range.Top && row <= range.Bottom && column >= range.Left && column <= range.Right);
                if (!inside) _ = engine.Call("select", new JsonObject { ["row"] = row, ["column"] = column });
                ContextMenuRequested?.Invoke("cell", point);
                break;
            }
            case Hit.ColumnHeader:
            case Hit.ColumnEdge:
            {
                var column = metrics.Columns.At(ToSheet(point).X);
                // Only whole columns count: the menu's commands act on every row of them.
                if (!state.Ranges.Any(range => column >= range.Left && column <= range.Right && range.Top == 0 && range.Bottom >= metrics.Rows.Count - 1))
                {
                    _ = engine.Call("selectColumns", new JsonObject { ["from"] = column, ["to"] = column });
                }
                ContextMenuRequested?.Invoke("column", point);
                break;
            }
            case Hit.RowHeader:
            case Hit.RowEdge:
            {
                var row = metrics.Rows.At(ToSheet(point).Y);
                if (!state.Ranges.Any(range => row >= range.Top && row <= range.Bottom && range.Left == 0 && range.Right >= metrics.Columns.Count - 1))
                {
                    _ = engine.Call("selectRows", new JsonObject { ["from"] = row, ["to"] = row });
                }
                ContextMenuRequested?.Invoke("row", point);
                break;
            }
        }
        e.Handled = true;
    }

    void OnWheel(object sender, PointerRoutedEventArgs e)
    {
        var properties = e.GetCurrentPoint(canvas).Properties;
        var delta = properties.MouseWheelDelta;
        if (IsDown(VirtualKey.Control))
        {
            SetZoom(Math.Round((zoom + (delta > 0 ? 0.1 : -0.1)) * 10) / 10);
        }
        else
        {
            var distance = -delta / 120.0 * 60 / zoom;
            if (properties.IsHorizontalMouseWheel) ScrollTo(scrollX - distance, scrollY);
            else if (IsDown(VirtualKey.Shift)) ScrollTo(scrollX + distance, scrollY);
            else ScrollTo(scrollX, scrollY + distance);
        }
        e.Handled = true;
    }
}

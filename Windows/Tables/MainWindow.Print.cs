using System.Numerics;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Printing;
using Tables.Sheet;
using Windows.Foundation;
using Windows.Graphics.Printing;
using Microsoft.UI;

namespace Tables;

/// Printing: the page setup sheet, and the sheet's pages handed to the print dialog.
public sealed partial class MainWindow
{
    sealed class PrintJob
    {
        public Size Paper;
        public JsonElement Layout;
        public int Count;
        public readonly Dictionary<int, UIElement> Pages = [];
    }

    const double PointsToDips = 96.0 / 72.0;

    PrintDocument? printDocument;
    IPrintDocumentSource? printSource;
    Task<PrintJob?>? printJob;
    bool printsLandscape;
    readonly OpPainter printPainter = new();
    readonly Dictionary<string, CanvasBitmap> printImages = new();

    async Task<bool> PreparePrintDrawings()
    {
        foreach (var bitmap in printImages.Values) bitmap.Dispose();
        printImages.Clear();
        var drawings = await engine.Call("charts", quiet: true);
        if (!drawings.Ok) return false;
        var complete = drawings.Result.GetProperty("charts").EnumerateArray().All(LineChart.Supports);
        foreach (var item in drawings.Result.GetProperty("objects").EnumerateArray())
        {
            if (item.TryGetProperty("shape", out var shape))
            {
                complete &= Text(shape, "kind") is "rectangle" or "roundedRectangle" or "textBox" or "ellipse" or "line";
                continue;
            }
            var id = item.GetProperty("id").GetString()!;
            var result = await engine.Call("objectImage", new JsonObject { ["object"] = id }, quiet: true);
            if (!result.Ok) { complete = false; continue; }
            try
            {
                var bytes = Convert.FromBase64String(result.Result.GetProperty("data").GetString()!);
                using var stream = new Windows.Storage.Streams.InMemoryRandomAccessStream();
                await stream.WriteAsync(bytes.AsBuffer());
                stream.Seek(0);
                printImages[id] = await CanvasBitmap.LoadAsync(CanvasDevice.GetSharedDevice(), stream);
            }
            catch (Exception) { complete = false; }
        }
        return complete;
    }

    static void PrintShape(CanvasDrawingSession ds, JsonElement item, JsonElement shape)
    {
        var frame = item.GetProperty("frame");
        var rect = new Rect(frame[0].GetDouble(), frame[1].GetDouble(), frame[2].GetDouble(), frame[3].GetDouble());
        var center = new Vector2((float)(rect.X + rect.Width / 2), (float)(rect.Y + rect.Height / 2));
        var transform = ds.Transform;
        ds.Transform = Matrix3x2.CreateRotation(item.GetProperty("rotation").GetSingle() * MathF.PI / 180, center) * transform;
        var fill = LineChart.ColorOf(shape, "fill", Colors.Transparent);
        var stroke = LineChart.ColorOf(shape, "outline", Colors.Transparent);
        var width = shape.GetProperty("outlineWidth").GetSingle();
        switch (Text(shape, "kind"))
        {
            case "line":
                var dx = (float)rect.Width / 2 * (Flag(shape, "flipH") ? -1 : 1);
                var dy = (float)rect.Height / 2 * (Flag(shape, "flipV") ? -1 : 1);
                ds.DrawLine(center - new Vector2(dx, dy), center + new Vector2(dx, dy), stroke, width);
                break;
            case "rectangle":
            case "roundedRectangle":
            case "textBox":
                var radius = Text(shape, "kind") == "roundedRectangle" ? (float)Math.Min(rect.Width, rect.Height) / 6 : 0;
                ds.FillRoundedRectangle(rect, radius, radius, fill);
                ds.DrawRoundedRectangle(rect, radius, radius, stroke, width);
                break;
            case "ellipse":
                ds.FillEllipse(center, (float)rect.Width / 2, (float)rect.Height / 2, fill);
                ds.DrawEllipse(center, (float)rect.Width / 2, (float)rect.Height / 2, stroke, width);
                break;
        }
        if (Text(shape, "text") is { Length: > 0 } text)
        {
            using var format = new CanvasTextFormat
            {
                FontSize = shape.GetProperty("fontSize").GetSingle(),
                HorizontalAlignment = Text(shape, "align") switch
                {
                    "center" => CanvasHorizontalAlignment.Center, "trailing" => CanvasHorizontalAlignment.Right,
                    _ => CanvasHorizontalAlignment.Left,
                },
                VerticalAlignment = Text(shape, "anchor") switch
                {
                    "center" => CanvasVerticalAlignment.Center, "bottom" => CanvasVerticalAlignment.Bottom,
                    _ => CanvasVerticalAlignment.Top,
                },
            };
            ds.DrawText(text, rect, LineChart.ColorOf(shape, "textColor", Colors.Black), format);
        }
        ds.Transform = transform;
    }

    async Task Print()
    {
        var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
        if (printDocument == null)
        {
            printDocument = new PrintDocument();
            printSource = printDocument.DocumentSource;
            printDocument.Paginate += Paginate;
            printDocument.GetPreviewPage += PreviewPage;
            printDocument.AddPages += AddPages;
            PrintManagerInterop.GetForWindow(hwnd).PrintTaskRequested += (_, args) =>
            {
                var task = args.Request.CreatePrintTask(fileName, request => request.SetSource(printSource));
                task.Options.Orientation = printsLandscape ? PrintOrientation.Landscape : PrintOrientation.Portrait;
            };
        }
        printJob = null;
        var setup = await engine.Call("pageSetup", quiet: true);
        if (!setup.Ok) return;
        printsLandscape = Flag(setup.Result, "landscape");
        try
        {
            if (!await PreparePrintDrawings() &&
                await Ask(Heading("Mac.Menu.Print"), Loc.T("Windows.Print.MissingDrawings"), Heading("Mac.Menu.Print"))
                    != ContentDialogResult.Primary) return;
            await PrintManagerInterop.ShowPrintUIForWindowAsync(hwnd);
        }
        catch (Exception error)
        {
            await Ask(Loc.T("Mac.Menu.Print").TrimEnd('…'), error.Message, null, close: Loc.T("PageSetup.Done"));
        }
    }

    async Task<PrintJob?> LayOut(Size paper)
    {
        var result = await engine.Call("printLayout", new JsonObject
        {
            ["paperWidth"] = paper.Width / PointsToDips, ["paperHeight"] = paper.Height / PointsToDips,
        }, quiet: true);
        if (!result.Ok) return null;
        return new PrintJob { Paper = paper, Layout = result.Result.Clone(), Count = result.Result.GetProperty("pages").GetArrayLength() };
    }

    async void Paginate(object sender, PaginateEventArgs e)
    {
        var paper = e.PrintTaskOptions.GetPageDescription(0).PageSize;
        var current = printJob is { IsCompletedSuccessfully: true } ? printJob.Result : null;
        if (current == null || current.Paper != paper) printJob = LayOut(paper);
        var pending = printJob!;
        var job = await pending;
        if (job == null || pending != printJob) return;
        printDocument!.SetPreviewPageCount(job.Count, PreviewPageCountType.Final);
    }

    async void PreviewPage(object sender, GetPreviewPageEventArgs e)
    {
        if (printJob == null) return;
        var pending = printJob;
        var job = await pending;
        if (job == null || pending != printJob || e.PageNumber > job.Count) return;
        var page = await Page(job, e.PageNumber - 1);
        if (pending == printJob) printDocument!.SetPreviewPage(e.PageNumber, page);
    }

    async void AddPages(object sender, AddPagesEventArgs e)
    {
        var job = printJob == null ? null : await printJob;
        if (job != null)
        {
            for (var index = 0; index < job.Count; index++) printDocument!.AddPage(await Page(job, index));
        }
        printDocument!.AddPagesComplete();
    }

    async Task<UIElement> Page(PrintJob job, int index)
    {
        if (job.Pages.TryGetValue(index, out var made)) return made;
        var layout = job.Layout;
        var page = layout.GetProperty("pages")[index];
        var scale = layout.GetProperty("scale").GetDouble();
        var dpi = job.Count <= 12 ? 220f : 144f;
        var k = (float)(scale * PointsToDips);
        var palette = Palette.For(false, Accent);

        var parts = new List<(JsonElement Part, JsonElement Ops)>();
        foreach (var part in page.GetProperty("parts").EnumerateArray())
        {
            var result = await engine.Call("render", new JsonObject
            {
                ["x"] = part.GetProperty("x").GetDouble(), ["y"] = part.GetProperty("y").GetDouble(),
                ["w"] = part.GetProperty("w").GetDouble(), ["h"] = part.GetProperty("h").GetDouble(),
                ["print"] = true, ["scale"] = k * dpi / 96.0,
            }, quiet: true);
            if (result.Ok) parts.Add((part, result.Result.GetProperty("ops").Clone()));
        }

        using var target = new CanvasRenderTarget(CanvasDevice.GetSharedDevice(), (float)job.Paper.Width, (float)job.Paper.Height, dpi);
        using (var ds = target.CreateDrawingSession())
        {
            ds.Clear(Colors.White);
            ds.TextAntialiasing = CanvasTextAntialiasing.Grayscale;
            foreach (var (part, ops) in parts)
            {
                float Value(string key) => (float)part.GetProperty(key).GetDouble();
                var left = Value("px") * (float)PointsToDips;
                var top = Value("py") * (float)PointsToDips;
                ds.Transform = Matrix3x2.Identity;
                using var layer = ds.CreateLayer(1, new Rect(left, top, Value("w") * k, Value("h") * k));
                ds.Transform = Matrix3x2.CreateTranslation(-Value("x"), -Value("y")) * Matrix3x2.CreateScale(k) * Matrix3x2.CreateTranslation(left, top);
                printPainter.Paint(ds, ops, Colors.White, palette);
                foreach (var item in layout.GetProperty("drawings").EnumerateArray())
                {
                    if (item.TryGetProperty("picture", out var picture))
                    {
                        if (!printImages.TryGetValue(item.GetProperty("id").GetString()!, out var pictureBitmap)) continue;
                        var frame = item.GetProperty("frame");
                        var bounds = new Rect(frame[0].GetDouble(), frame[1].GetDouble(), frame[2].GetDouble(), frame[3].GetDouble());
                        var crop = picture.GetProperty("crop");
                        var pictureSize = pictureBitmap.Size;
                        var source = new Rect(pictureSize.Width * crop[0].GetDouble(), pictureSize.Height * crop[1].GetDouble(),
                            Math.Max(1, pictureSize.Width * (1 - crop[0].GetDouble() - crop[2].GetDouble())),
                            Math.Max(1, pictureSize.Height * (1 - crop[1].GetDouble() - crop[3].GetDouble())));
                        var transform = ds.Transform;
                        var angle = (float)item.GetProperty("rotation").GetDouble();
                        var center = new Vector2((float)(bounds.X + bounds.Width / 2), (float)(bounds.Y + bounds.Height / 2));
                        ds.Transform = Matrix3x2.CreateRotation(angle * MathF.PI / 180, center) * transform;
                        ds.DrawImage(pictureBitmap, bounds, source);
                        ds.Transform = transform;
                    }
                    else if (item.TryGetProperty("shape", out var shape)) PrintShape(ds, item, shape);
                    else if (item.TryGetProperty("kind", out _) && LineChart.Supports(item))
                    {
                        var chart = new LineChart(item);
                        chart.Draw(ds, chart.Frame ?? new Rect(Value("x"), Value("y"), Value("w"), Value("h")), 1);
                    }
                }
            }
            ds.Transform = Matrix3x2.Identity;
            var x = (float)(layout.GetProperty("contentX").GetDouble() * PointsToDips);
            var width = (float)(layout.GetProperty("contentWidth").GetDouble() * PointsToDips);
            var size = (float)(10 * PointsToDips);
            foreach (var line in page.GetProperty("lines").EnumerateArray())
            {
                using var format = new CanvasTextFormat
                {
                    FontFamily = OpPainter.DefaultFamily, FontSize = size, WordWrapping = CanvasWordWrapping.NoWrap,
                    HorizontalAlignment = Text(line, "align") switch
                    {
                        "center" => CanvasHorizontalAlignment.Center, "right" => CanvasHorizontalAlignment.Right, _ => CanvasHorizontalAlignment.Left,
                    },
                };
                var y = Flag(line, "header")
                    ? (float)(layout.GetProperty("headerY").GetDouble() * PointsToDips)
                    : (float)(job.Paper.Height - layout.GetProperty("footerY").GetDouble() * PointsToDips) - size * 1.3f;
                ds.DrawText(Text(line, "text"), new Rect(x, y, width, size * 1.4), Colors.Black, format);
            }
        }

        var pixels = target.SizeInPixels;
        var bitmap = new WriteableBitmap((int)pixels.Width, (int)pixels.Height);
        using (var stream = bitmap.PixelBuffer.AsStream()) stream.Write(target.GetPixelBytes());
        var image = new Image { Source = bitmap, Width = job.Paper.Width, Height = job.Paper.Height, Stretch = Stretch.Fill };
        job.Pages[index] = image;
        return image;
    }

    async Task ShowPageSetup()
    {
        var result = await engine.Call("pageSetup", quiet: true);
        if (!result.Ok) return;
        var setup = result.Result;
        var margins = setup.GetProperty("margins");
        var selection = Text(setup, "selection");

        var orientation = Choice(
            [("portrait", "PageSetup.Orientation.Portrait"), ("landscape", "PageSetup.Orientation.Landscape")],
            Flag(setup, "landscape") ? "landscape" : "portrait", "PageSetup.Orientation");
        var scaling = Choice(
            [("percent", "PageSetup.Scaling.Percent"), ("fit", "PageSetup.Scaling.Fit")],
            Flag(setup, "fits") ? "fit" : "percent", "PageSetup.Scaling");
        NumberBox Number(string key, double value, double minimum, double maximum, double step = 1) => new()
        {
            Header = Loc.T(key), Value = value, Minimum = minimum, Maximum = maximum, SmallChange = step,
            SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact, HorizontalAlignment = HorizontalAlignment.Stretch,
        };
        var percent = Number("PageSetup.Scale", setup.GetProperty("scale").GetDouble(), 10, 400, 5);
        var wide = Number("PageSetup.FitWide", setup.GetProperty("fitWide").GetDouble(), 0, 100);
        var tall = Number("PageSetup.FitTall", setup.GetProperty("fitTall").GetDouble(), 0, 100);
        void Arrange()
        {
            var fits = scaling.SelectedIndex == 1;
            percent.Visibility = fits ? Visibility.Collapsed : Visibility.Visible;
            wide.Visibility = tall.Visibility = fits ? Visibility.Visible : Visibility.Collapsed;
        }
        scaling.SelectionChanged += (_, _) => Arrange();
        Arrange();

        string[] edges = ["top", "bottom", "left", "right", "header", "footer"];
        var boxes = edges.ToDictionary(edge => edge, edge => Number(
            "PageSetup.Margin." + char.ToUpperInvariant(edge[0]) + edge[1..], Math.Round(margins.GetProperty(edge).GetDouble(), 2), 0, 10, 0.05));
        static Grid Pair(FrameworkElement first, FrameworkElement second)
        {
            var grid = new Grid { ColumnSpacing = 8 };
            grid.ColumnDefinitions.Add(new ColumnDefinition());
            grid.ColumnDefinitions.Add(new ColumnDefinition());
            Grid.SetColumn(second, 1);
            grid.Children.Add(first);
            grid.Children.Add(second);
            return grid;
        }

        var gridlines = new CheckBox { Content = Loc.T("PageSetup.Gridlines"), IsChecked = Flag(setup, "gridlines") };
        var centerH = new CheckBox { Content = Loc.T("PageSetup.CenterHorizontally"), IsChecked = Flag(setup, "centerH") };
        var centerV = new CheckBox { Content = Loc.T("PageSetup.CenterVertically"), IsChecked = Flag(setup, "centerV") };

        var areas = new TextBox { Header = Loc.T("PageSetup.PrintArea"), Text = Text(setup, "areas"), HorizontalAlignment = HorizontalAlignment.Stretch };
        var useSelection = new Button { Content = Loc.T("PageSetup.PrintArea.UseSelection"), VerticalAlignment = VerticalAlignment.Bottom };
        useSelection.Click += (_, _) => areas.Text = selection;
        var areaRow = new Grid { ColumnSpacing = 8 };
        areaRow.ColumnDefinitions.Add(new ColumnDefinition());
        areaRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(useSelection, 1);
        areaRow.Children.Add(areas);
        areaRow.Children.Add(useSelection);
        var titleRows = new TextBox { Header = Loc.T("PageSetup.TitleRows"), Text = Text(setup, "titleRows"), PlaceholderText = "1:2" };
        var titleColumns = new TextBox { Header = Loc.T("PageSetup.TitleColumns"), Text = Text(setup, "titleColumns"), PlaceholderText = "A:B" };

        string[] sides = ["left", "center", "right"];
        string[] sideKeys = ["PageSetup.Left", "PageSetup.Center", "PageSetup.Right"];
        TextBox[] Sides(string key) => sides.Select((side, index) => new TextBox
        {
            Text = Text(setup.GetProperty(key), side), PlaceholderText = Loc.T(sideKeys[index]),
        }).ToArray();
        var header = Sides("header");
        var footer = Sides("footer");
        static Grid Three(TextBox[] fields)
        {
            var grid = new Grid { ColumnSpacing = 8 };
            for (var index = 0; index < fields.Length; index++)
            {
                grid.ColumnDefinitions.Add(new ColumnDefinition());
                Grid.SetColumn(fields[index], index);
                grid.Children.Add(fields[index]);
            }
            return grid;
        }

        static TextBlock Section(string key) => new() { Text = Loc.T(key), FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Margin = new Thickness(0, 6, 0, 0) };
        var form = Form(
            orientation, scaling, percent, Pair(wide, tall),
            Section("PageSetup.Section.Margins.Inches"),
            Pair(boxes["top"], boxes["bottom"]), Pair(boxes["left"], boxes["right"]), Pair(boxes["header"], boxes["footer"]),
            Section("PageSetup.Section.Options"), gridlines, centerH, centerV,
            Section("PageSetup.Section.PrintArea"), areaRow, Note(Loc.T("PageSetup.PrintArea.Footer")),
            Section("PageSetup.Section.Titles"), titleRows, titleColumns, Note(Loc.T("PageSetup.Titles.Footer")),
            Section("PageSetup.Section.Header"), Three(header),
            Section("PageSetup.Section.Footer"), Three(footer), Note(Loc.T("PageSetup.Codes.Footer")));
        form.Margin = new Thickness(0, 0, 14, 0);
        form.MinWidth = 380;
        var choice = await Ask(Loc.T("PageSetup.Title"), new ScrollViewer { Content = form, MaxHeight = 460 }, Loc.T("PageSetup.Done"));
        if (choice != ContentDialogResult.Primary) return;

        static double Entered(NumberBox box, double fallback) => double.IsNaN(box.Value) ? fallback : box.Value;
        JsonObject Texts(TextBox[] fields) => new() { ["left"] = fields[0].Text, ["center"] = fields[1].Text, ["right"] = fields[2].Text };
        var edited = new JsonObject();
        foreach (var edge in edges) edited[edge] = Entered(boxes[edge], margins.GetProperty(edge).GetDouble());
        var saved = await engine.Call("setPageSetup", new JsonObject
        {
            ["landscape"] = orientation.SelectedIndex == 1, ["fits"] = scaling.SelectedIndex == 1,
            ["scale"] = Entered(percent, 100), ["fitWide"] = Entered(wide, 1), ["fitTall"] = Entered(tall, 1),
            ["margins"] = edited, ["gridlines"] = gridlines.IsChecked == true,
            ["centerH"] = centerH.IsChecked == true, ["centerV"] = centerV.IsChecked == true,
            ["areas"] = areas.Text.Trim(), ["titleRows"] = titleRows.Text.Trim(), ["titleColumns"] = titleColumns.Text.Trim(),
            ["header"] = Texts(header), ["footer"] = Texts(footer),
        });
        if (!saved.Ok) await ShowMessage(saved.Error ?? "");
    }
}

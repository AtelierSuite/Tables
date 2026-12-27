using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Tables.Engine;
using Tables.Sheet;
using Windows.Storage.Pickers;
using Windows.System;
using Windows.UI;

namespace Tables;

public sealed partial class MainWindow : Window
{
    static readonly int[] ZoomLevels = [50, 75, 100, 125, 150, 200, 300];
    static readonly string[] Aggregates = ["SUM", "AVERAGE", "COUNT", "MIN", "MAX"];
    static readonly Color Accent = Color.FromArgb(255, 0x2E, 0xA6, 0x66);

    readonly EngineClient engine;
    readonly SheetView grid;
    readonly Inspector inspector;
    JsonElement info;
    string? documentPath;
    string fileName = "";
    int layoutVersion = -1;
    string layoutSheet = "";
    bool syncing;
    bool prompting, closeConfirmed;

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern uint GetDpiForWindow(IntPtr window);

    public MainWindow(string? openPath)
    {
        InitializeComponent();
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(DragRegion);
        AppWindow.TitleBar.PreferredHeightOption = Microsoft.UI.Windowing.TitleBarHeightOption.Tall;
        var scale = GetDpiForWindow(WinRT.Interop.WindowNative.GetWindowHandle(this)) / 96.0;
        AppWindow.Resize(new Windows.Graphics.SizeInt32((int)(1180 * scale), (int)(760 * scale)));

        engine = new EngineClient(DispatcherQueue);
        grid = new SheetView(engine);
        GridHost.Child = grid;
        grid.ChartRequested += id => _ = EditLineChart(id);
        Root.AllowDrop = true;
        Root.DragOver += (_, args) =>
        {
            if (args.DataView.Contains(Windows.ApplicationModel.DataTransfer.StandardDataFormats.StorageItems))
                args.AcceptedOperation = Windows.ApplicationModel.DataTransfer.DataPackageOperation.Copy;
        };
        Root.Drop += async (_, args) =>
        {
            if (!args.DataView.Contains(Windows.ApplicationModel.DataTransfer.StandardDataFormats.StorageItems)) return;
            var deferral = args.GetDeferral();
            try
            {
                var items = await args.DataView.GetStorageItemsAsync();
                if (items.Count == 1 && items[0] is Windows.Storage.StorageFolder folder
                    && folder.Path.EndsWith(".numbers", StringComparison.OrdinalIgnoreCase))
                    await Replacing(() => Open(folder.Path));
                else if (items.Count == 1 && items[0] is Windows.Storage.StorageFile file &&
                         FileTypes.Any(type => file.FileType.Equals("." + type.Format, StringComparison.OrdinalIgnoreCase)))
                    await Replacing(() => Open(file.Path));
            }
            catch (Exception error) { await ShowMessage(error.Message); }
            finally { deferral.Complete(); }
        };
        inspector = new Inspector(engine, grid.FocusGrid);
        InspectorHost.Child = inspector;
        grid.SetDark(Root.ActualTheme == ElementTheme.Dark, Accent);
        Root.ActualThemeChanged += (_, _) => grid.SetDark(Root.ActualTheme == ElementTheme.Dark, Accent);

        TitleBarArea.SizeChanged += (_, _) => PlaceTitle();
        TitleStack.SizeChanged += (_, _) => PlaceTitle();
        BordersIcon.Data = Icons.Geometry(Icons.BorderAll);
        BuildMenus();
        BuildToolbar();
        BuildFormulaBar();
        BuildFindBar();

        engine.StateChanged += OnState;
        grid.CommandRequested += Run;
        grid.ClipboardError += message => _ = ShowMessage(message);
        grid.ContextMenuRequested += ShowContextMenu;
        grid.FilterRequested += column => _ = ShowFilter(column);
        grid.DropDownRequested += cell => _ = ShowDropDown(cell);
        grid.EditTextChanged += text =>
        {
            if (FormulaBox.FocusState != FocusState.Unfocused) return;
            syncing = true;
            FormulaBox.Text = text;
            syncing = false;
        };
        grid.ZoomChanged += ShowZoom;
        SheetTabs.SelectionChanged += (_, _) =>
        {
            if (syncing || SheetTabs.SelectedItem?.Tag is not string id) return;
            _ = engine.Call("selectSheet", new JsonObject { ["id"] = id });
            grid.FocusGrid();
        };
        AppWindow.Closing += (_, e) =>
        {
            if (closeConfirmed) return;
            e.Cancel = true;
            RequestClose();
        };
        _ = Start(openPath);
    }

    async Task Start(string? openPath)
    {
        var strings = new JsonObject();
        foreach (var (key, value) in Loc.Table) strings[key] = value;
        await engine.Call("init", new JsonObject { ["strings"] = strings, ["locale"] = CultureInfo.CurrentCulture.Name });
        if (openPath != null && File.Exists(openPath)) await Open(openPath);
        else await NewDocument();
        grid.FocusGrid();
    }

    // MARK: - Building

    static MenuFlyoutItem Item(string label, Action action, string? shortcut = null)
    {
        var item = new MenuFlyoutItem { Text = label };
        if (shortcut != null) item.KeyboardAcceleratorTextOverride = shortcut;
        item.Click += (_, _) => action();
        return item;
    }

    MenuFlyoutItem Command(string key, string command, string? shortcut = null) => Item(Loc.T(key), () => Run(command), shortcut);

    readonly MenuFlyoutSubItem numberFormatsItem = new(), hiddenSheetsItem = new(), insertChartItem = new();
    readonly ToggleMenuFlyoutItem gridLinesItem = new(), headingsItem = new(), zerosItem = new(), formulasItem = new(), filterItem = new();
    readonly MenuFlyoutItem refreshQueriesItem = new();
    readonly MenuFlyoutItem refreshLinkItem = new();
    readonly MenuFlyoutItem numbersWorkbookItem = new(), numbersSheetItem = new(), pivotEditorItem = new(), chartItem = new();
    readonly MenuFlyoutItem protectSheetItem = new(), protectWorkbookItem = new(), pivotsItem = new(), passwordItem = new();
    readonly List<MenuFlyoutItem> linkItems = new(), commentItems = new(), filterItems = new();

    void BuildMenus()
    {
        static MenuFlyoutSeparator Line() => new();
        MenuFlyoutSubItem Sub(string key, params MenuFlyoutItemBase[] items)
        {
            var sub = new MenuFlyoutSubItem { Text = Loc.T(key) };
            foreach (var item in items) sub.Items.Add(item);
            return sub;
        }
        MenuBarItem Bar(string key, params MenuFlyoutItemBase[] items)
        {
            var bar = new MenuBarItem { Title = Loc.T(key) };
            foreach (var item in items) bar.Items.Add(item);
            return bar;
        }

        ShowRecents();
        var file = Bar("Mac.Menu.File",
            Command("Mac.Menu.New", "new", "Ctrl+N"), Command("Windows.Menu.NewWindow", "newWindow", "Ctrl+Shift+N"), Command("Mac.Menu.Open", "open", "Ctrl+O"), recentItem, Line(),
            Command("Web.Menu.Save", "save", "Ctrl+S"), Command("Web.Menu.SaveAs", "saveAs", "Ctrl+Shift+S"),
            Sub("Mac.Menu.ExportTo", Command("Mac.Menu.Export.Workbook", "export:xlsx"),
                Configure(numbersWorkbookItem, "Mac.Menu.Export.NumbersWorkbook", "exportNumbersWorkbook"),
                Configure(numbersSheetItem, "Mac.Menu.Export.NumbersSheet", "export:numbers"), Command("Mac.Menu.Export.CSV", "export:csv"), Command("Mac.Menu.Export.TSV", "export:tsv")),
            Line(), Command("Mac.Menu.PageSetup", "pageSetup"), Command("Mac.Menu.Print", "print", "Ctrl+P"),
            Line(), Configure(passwordItem, "Mac.Menu.SetPassword", "setPassword"), Command("Mac.Menu.Properties", "properties"),
            Line(), Command("Mac.Menu.Close", "close", "Alt+F4"));

        var edit = Bar("Mac.Menu.Edit",
            Command("Toolbar.Undo", "undo", "Ctrl+Z"), Command("Toolbar.Redo", "redo", "Ctrl+Y"), Line(),
            Command("CellMenu.Cut", "cut", "Ctrl+X"), Command("CellMenu.Copy", "copy", "Ctrl+C"), Command("CellMenu.Paste", "paste", "Ctrl+V"), Line(),
            Command("Mac.Menu.SelectAll", "selectAll", "Ctrl+A"), Command("Mac.Menu.ClearContents", "clear", "Del"), Line(),
            Command("Mac.Menu.Find", "find", "Ctrl+F"));

        var functions = Sub("Toolbar.InsertFunction");
        foreach (var name in Aggregates) functions.Items.Add(Item(name, () => Aggregate(name)));
        functions.Items.Add(new MenuFlyoutSeparator());
        functions.Items.Add(Item(Loc.T("FunctionReference.Title") + "…", () => _ = ShowFunctions(), "Shift+F3"));
        insertChartItem.Text = Loc.T("Toolbar.InsertChart");
        foreach (var kind in new[] { "Column", "Bar", "Line", "Area" })
            insertChartItem.Items.Add(Item(Loc.T("Chart.Kind." + kind), () => _ = Try("addChart", new JsonObject { ["kind"] = kind.ToLowerInvariant() })));
        var insert = Bar("Mac.Menu.Insert",
            Command("HeaderMenu.Row.InsertAbove", "insertRowAbove"), Command("HeaderMenu.Row.InsertBelow", "insertRowBelow"), Command("HeaderMenu.Row.AddAtEnd", "addRow"), Line(),
            Command("HeaderMenu.Column.InsertBefore", "insertColumnBefore"), Command("HeaderMenu.Column.InsertAfter", "insertColumnAfter"), Command("HeaderMenu.Column.AddAtEnd", "addColumn"), Line(),
            Command("Mac.Menu.NewSheet", "addSheet"), functions, Command("Mac.Menu.Names", "names"),
            insertChartItem, Configure(chartItem, "Chart.Menu.Edit", "editNumbersChart"), Configure(pivotEditorItem, "Pivot.Menu", "pivotBegin"), Line(),
            Tracked(commentItems, Command("CellMenu.NewComment", "comment")), Tracked(commentItems, Command("CellMenu.NewNote", "note")), Line(),
            Tracked(linkItems, Command("Hyperlink.Menu.Edit", "link", "Ctrl+K")), Tracked(linkItems, Command("Hyperlink.Menu.Open", "followLink")),
            Tracked(linkItems, Command("Hyperlink.Remove", "removeLinks")));

        var borders = Sub("Mac.Menu.Borders");
        foreach (var (preset, key) in BorderPresets) borders.Items.Add(Item(Loc.T(key), () => Border(preset)));
        numberFormatsItem.Text = Loc.T("Toolbar.NumberFormat");
        BuildRulesMenu();
        var format = Bar("Mac.Menu.Format",
            Command("Toolbar.Bold", "bold", "Ctrl+B"), Command("Toolbar.Italic", "italic", "Ctrl+I"), Command("Toolbar.Underline", "underline", "Ctrl+U"),
            Command("Toolbar.Strikethrough", "strike"), Line(),
            Command("Mac.Menu.Bigger", "bigger"), Command("Mac.Menu.Smaller", "smaller"), Line(),
            Sub("Mac.Menu.Alignment",
                Command("Alignment.Horizontal.Left", "align:leading"), Command("Alignment.Horizontal.Center", "align:center"),
                Command("Alignment.Horizontal.Right", "align:trailing"), Command("Alignment.Horizontal.Automatic", "align:automatic"), Line(),
                Command("Alignment.Vertical.Top", "valign:top"), Command("Alignment.Vertical.Middle", "valign:middle"), Command("Alignment.Vertical.Bottom", "valign:bottom"), Line(),
                Command("Format.Alignment.WrapText", "wrap"), Command("Mac.Menu.IncreaseIndent", "indent"), Command("Mac.Menu.DecreaseIndent", "outdent")),
            numberFormatsItem, borders, Command("Mac.Menu.NoFill", "noFill"), rulesItem, Line(),
            Command("Format.Merge.Merge", "merge"), Command("Format.Merge.Unmerge", "unmerge"), Line(),
            Command("CellMenu.ResetFormatting", "clearFormatting"));

        hiddenSheetsItem.Text = Loc.T("SheetTabBar.ShowHiddenSheet");
        var table = Bar("Mac.Menu.Table",
            Command("HeaderMenu.Row.Delete", "deleteRows"), Command("HeaderMenu.Column.Delete", "deleteColumns"), Line(),
            Command("HeaderMenu.Row.Hide", "hideRows"), Command("HeaderMenu.Column.Hide", "hideColumns"), Command("Mac.Menu.UnhideAll", "unhideAll"), Line(),
            Sub("CellMenu.SortAndFilter",
                Command("Sort.Ascending", "sortAscending"), Command("Sort.Descending", "sortDescending"), Command("Sort.Custom", "sort"), Line(),
                Toggle(filterItem, "Mac.Menu.Filter", isOn => { if (isOn != (engine.State?.HasFilter ?? false)) Run("toggleFilter"); }),
                Tracked(filterItems, Command("Filter.Show", "filter")), Tracked(filterItems, Command("Filter.ClearAll", "clearFilters"))),
            Sub("Windows.Menu.Group",
                Command("Outline.GroupRows", "group:row"), Command("Outline.UngroupRows", "ungroup:row"), Line(),
                Command("Outline.GroupColumns", "group:column"), Command("Outline.UngroupColumns", "ungroup:column"), Line(),
                Command("Outline.Collapse", "fold:true"), Command("Outline.Expand", "fold:false")),
            Command("HeaderMenu.Column.FitToContents", "fitColumns"), Command("HeaderMenu.Row.FitToContents", "fitRows"), Line(),
            Sub("Windows.Menu.Sheet",
                Command("SheetTabBar.Menu.Rename", "renameSheet"), Command("SheetTabBar.Menu.Duplicate", "duplicateSheet"),
                Command("SheetTabBar.Menu.Hide", "hideSheet"), Command("SheetTabBar.Menu.Delete", "deleteSheet"), hiddenSheetsItem),
            Command("Mac.Menu.PreviousSheet", "previousSheet", "Ctrl+PgUp"), Command("Mac.Menu.NextSheet", "nextSheet", "Ctrl+PgDn"));

        var tools = Bar("Mac.Menu.Tools",
            Configure(validationItem, "DataValidation.Title", "validation"), Line(),
            Configure(refreshQueriesItem, "Query.Refresh", "refreshQueries"),
            Configure(refreshLinkItem, "LinkRefresh.Choose", "refreshLink"),
            Configure(pivotsItem, "Mac.Menu.RefreshPivotTables", "refreshPivots"), Line(),
            Configure(protectSheetItem, "Protection.ProtectSheet", "protectSheet"), Configure(protectWorkbookItem, "Protection.ProtectWorkbook", "protectWorkbook"));

        var appearance = Sub("Web.Menu.Appearance");
        foreach (var (key, theme) in new[] { ("Web.Appearance.System", ElementTheme.Default), ("Web.Appearance.Light", ElementTheme.Light), ("Web.Appearance.Dark", ElementTheme.Dark) })
        {
            appearance.Items.Add(Item(Loc.T(key), () => Root.RequestedTheme = theme));
        }
        var view = Bar("Mac.Menu.View",
            Command("Mac.Menu.ZoomIn", "zoomIn", "Ctrl++"), Command("Mac.Menu.ZoomOut", "zoomOut", "Ctrl+-"), Command("Mac.Menu.ActualSize", "actualSize"), Line(),
            Sub("Mac.Menu.FreezePanes",
                Command("Mac.Menu.FreezeTopRow", "freezeTopRow"), Command("Mac.Menu.FreezeFirstColumn", "freezeFirstColumn"),
                Command("Mac.Menu.FreezeAtSelection", "freezeSelection"), Command("Mac.Menu.Unfreeze", "unfreeze")),
            Line(), Toggle(gridLinesItem, "View.GridLines", isOn => ToggleView("gridLines", isOn)), Toggle(headingsItem, "View.Headings", isOn => ToggleView("headings", isOn)),
            Toggle(zerosItem, "View.ShowZeros", isOn => ToggleView("zeros", isOn)), Toggle(formulasItem, "View.ShowFormulas", isOn => ToggleView("formulas", isOn)), Line(),
            Command("Mac.Menu.ShowInspector", "toggleInspector"), appearance);

        foreach (var item in new[] { file, edit, insert, format, table, tools, view }) Menu.Items.Add(item);
    }

    static MenuFlyoutItem Tracked(List<MenuFlyoutItem> group, MenuFlyoutItem item)
    {
        group.Add(item);
        return item;
    }

    MenuFlyoutItem Configure(MenuFlyoutItem item, string key, string command)
    {
        item.Text = Loc.T(key);
        item.Click += (_, _) => Run(command);
        return item;
    }

    ToggleMenuFlyoutItem Toggle(ToggleMenuFlyoutItem item, string key, Action<bool> changed)
    {
        item.Text = Loc.T(key);
        item.Click += (_, _) =>
        {
            changed(item.IsChecked);
            grid.FocusGrid();
        };
        return item;
    }

    /// Ticks and titles that follow the sheet in front and the selected cell.
    void ShowMenuState(EngineState state)
    {
        gridLinesItem.IsChecked = state.GridLines;
        headingsItem.IsChecked = state.Headings;
        zerosItem.IsChecked = state.Zeros;
        formulasItem.IsChecked = state.Formulas;
        filterItem.IsChecked = state.HasFilter;
        protectSheetItem.Text = Loc.T(state.SheetProtected ? "Protection.UnprotectSheet" : "Protection.ProtectSheet");
        protectWorkbookItem.Text = Loc.T(state.WorkbookLocked ? "Protection.UnprotectWorkbook" : "Protection.ProtectWorkbook");
        if (info.ValueKind != JsonValueKind.Object) return;
        bool Allows(string key) => info.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.True;
        var comments = Allows("allowsComments");
        foreach (var item in commentItems) item.IsEnabled = comments;
        commentItems[1].IsEnabled = Allows("allowsNotes");
        linkItems[0].IsEnabled = Allows("allowsViewOptions");
        linkItems[1].IsEnabled = state.IsLinked;
        linkItems[2].IsEnabled = state.HasLink;
        filterItem.IsEnabled = Allows("allowsFiltering");
        foreach (var item in filterItems) item.IsEnabled = state.HasFilter;
        foreach (var item in new[] { gridLinesItem, headingsItem, zerosItem, formulasItem }) item.IsEnabled = Allows("allowsViewOptions");
        refreshQueriesItem.IsEnabled = Allows("hasQueries");
        refreshLinkItem.IsEnabled = Allows("hasLinks");
        pivotsItem.IsEnabled = Allows("hasPivots");
        chartItem.Visibility = Allows("hasNumbersCharts") ? Visibility.Visible : Visibility.Collapsed;
        insertChartItem.Visibility = Allows("hasNumbersCharts") ? Visibility.Collapsed : Visibility.Visible;
        insertChartItem.IsEnabled = Allows("allowsCharts") && !info.GetProperty("sheets").EnumerateArray().Any(s => Text(s, "id") == state.Sheet && Flag(s, "chart"));
        pivotEditorItem.IsEnabled = Allows("allowsPassword");
        validationItem.IsEnabled = Allows("allowsValidation");
        rulesItem.IsEnabled = Allows("allowsConditionalRules");
        protectSheetItem.IsEnabled = protectWorkbookItem.IsEnabled = Allows("allowsViewOptions");
        passwordItem.IsEnabled = Allows("allowsPassword");
        numbersWorkbookItem.IsEnabled = Allows("allowsNumbersWorkbookExport");
        numbersSheetItem.IsEnabled = !Allows("hasPassword");
    }

    static readonly (string Preset, string Key)[] BorderPresets =
    [
        ("all", "Mac.Border.All"), ("outside", "Mac.Border.Outline"), ("top", "Mac.Border.Top"), ("bottom", "Mac.Border.Bottom"),
        ("left", "Mac.Border.Left"), ("right", "Mac.Border.Right"), ("none", "Mac.Border.None"),
    ];

    void Border(string preset)
    {
        _ = engine.Call("border", new JsonObject { ["preset"] = preset });
        grid.FocusGrid();
    }

    void BuildToolbar()
    {
        void Label(Control control, string key)
        {
            var text = Loc.T(key);
            ToolTipService.SetToolTip(control, text);
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(control, text);
        }
        Label(UndoButton, "Toolbar.Undo");
        Label(RedoButton, "Toolbar.Redo");
        Label(BoldButton, "Toolbar.Bold");
        Label(ItalicButton, "Toolbar.Italic");
        Label(UnderlineButton, "Toolbar.Underline");
        Label(StrikeButton, "Toolbar.Strikethrough");
        Label(AlignLeftButton, "Alignment.Horizontal.Left");
        Label(AlignCenterButton, "Alignment.Horizontal.Center");
        Label(AlignRightButton, "Alignment.Horizontal.Right");
        Label(SumButton, "Toolbar.Sum");
        Label(FillButton, "Format.Section.Fill");
        Label(TextColorButton, "Mac.Menu.TextColor");
        Label(NumberFormatButton, "Toolbar.NumberFormat");
        Label(BordersButton, "Format.Section.Borders");
        Label(UnsupportedButton, "Toolbar.UnsupportedFeatures.Label");
        Label(InspectorButton, "Mac.Inspector.Title");
        FillButton.Flyout = ColorWell.Flyout(Loc.T("Mac.Menu.NoFill"), () => engine.State?.Fill, hex => Style("fill", hex));
        TextColorButton.Flyout = ColorWell.Flyout(Loc.T("Mac.Inspector.Color.None"), () => engine.State?.TextColor, hex => Style("textColor", hex));
        foreach (var (preset, key) in BorderPresets)
        {
            if (preset == "none") BordersMenu.Items.Add(new MenuFlyoutSeparator());
            BordersMenu.Items.Add(Item(Loc.T(key), () => Border(preset)));
        }
        Label(FunctionButton, "Toolbar.InsertFunction");
        Label(AddSheetButton, "Mac.Menu.NewSheet");
        foreach (var name in Aggregates)
        {
            SumMenu.Items.Add(Item(name, () => Aggregate(name)));
            FunctionMenu.Items.Add(Item(name, () => Aggregate(name)));
        }
        foreach (var level in ZoomLevels) ZoomBox.Items.Add($"{level}%");
        ZoomBox.SelectedIndex = Array.IndexOf(ZoomLevels, 100);
        ZoomBox.SelectionChanged += (_, _) =>
        {
            if (syncing || ZoomBox.SelectedIndex < 0) return;
            grid.SetZoom(ZoomLevels[ZoomBox.SelectedIndex] / 100.0);
            grid.FocusGrid();
        };
    }

    void BuildFormulaBar()
    {
        FormulaBox.PlaceholderText = Loc.T("FormulaBar.Field.Placeholder");
        ToolTipService.SetToolTip(NameBox, Loc.T("Mac.FormulaBar.CellName"));
        FormulaBox.TextChanged += (_, _) =>
        {
            if (syncing || FormulaBox.FocusState == FocusState.Unfocused) return;
            grid.SetEditText(FormulaBox.Text);
        };
        var assist = new FormulaAssist(FormulaBox);
        FormulaBox.PreviewKeyDown += (_, e) =>
        {
            if (assist.HandleKey(e.Key))
            {
                e.Handled = true;
            }
            else if (e.Key == VirtualKey.Enter || e.Key == VirtualKey.Tab)
            {
                grid.CommitEditing(e.Key == VirtualKey.Enter ? "down" : "right");
                grid.FocusGrid();
                e.Handled = true;
            }
            else if (e.Key == VirtualKey.Escape)
            {
                grid.CancelEditing();
                grid.FocusGrid();
                e.Handled = true;
            }
        };
        NameBox.GotFocus += (_, _) => NameBox.SelectAll();
        NameBox.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter)
            {
                _ = GoTo(NameBox.Text);
                grid.FocusGrid();
                e.Handled = true;
            }
            else if (e.Key == VirtualKey.Escape)
            {
                NameBox.Text = engine.State?.Name ?? "";
                grid.FocusGrid();
                e.Handled = true;
            }
        };
    }

    // MARK: - State

    void Style(string key, JsonNode? value)
    {
        _ = engine.Call("style", new JsonObject { [key] = value });
        grid.FocusGrid();
    }

    void OnState(EngineState state)
    {
        inspector.Update(state);
        ShowMenuState(state);
        syncing = true;
        UndoButton.IsEnabled = state.CanUndo;
        RedoButton.IsEnabled = state.CanRedo;
        BoldButton.IsChecked = state.Bold;
        ItalicButton.IsChecked = state.Italic;
        UnderlineButton.IsChecked = state.Underline;
        StrikeButton.IsChecked = state.Strike;
        AlignLeftButton.IsChecked = state.HorizontalAlignment == "leading";
        AlignCenterButton.IsChecked = state.HorizontalAlignment == "center";
        AlignRightButton.IsChecked = state.HorizontalAlignment == "trailing";
        if (NameBox.FocusState == FocusState.Unfocused) NameBox.Text = state.Name;
        if (!grid.IsEditing) FormulaBox.Text = state.EditText;
        syncing = false;

        var parts = new List<string>();
        if (state.Numbers > 1)
        {
            parts.Add(Loc.T("Web.Status.Sum", Number(state.Sum)));
            parts.Add(Loc.T("Web.Status.Average", Number(state.Average)));
        }
        if (state.Count > 1) parts.Add(Loc.T("Web.Status.Count", Number(state.Count)));
        StatusText.Text = string.Join("      ", parts);
        ShowTitle(state.Dirty);

        if (state.LayoutVersion != layoutVersion || state.Sheet != layoutSheet)
        {
            layoutVersion = state.LayoutVersion;
            layoutSheet = state.Sheet;
            _ = RefreshLayout();
        }
        else
        {
            SelectTab(state.Sheet);
        }
        if (state.Message != null) _ = ShowMessage(state.Message);
    }

    static string Number(double value) => value.ToString("#,0.####", CultureInfo.CurrentCulture);

    void ShowTitle(bool dirty)
    {
        TitleText.Text = (dirty ? "● " : "") + fileName;
        SubtitleText.Text = "Tables";
        Title = $"{fileName} - Tables";
    }

    /// Centred in the window, or, when that would run into the menus, in the room beside them.
    void PlaceTitle()
    {
        var centred = (TitleBarArea.ActualWidth - TitleStack.ActualWidth) / 2;
        var menusEnd = Menu.TransformToVisual(TitleBarArea).TransformPoint(new Windows.Foundation.Point(Menu.ActualWidth, 0)).X;
        var fits = centred >= menusEnd + 12 && centred + TitleStack.ActualWidth <= TitleBarArea.ActualWidth - 152;
        Grid.SetColumn(TitleStack, fits ? 0 : 2);
        Grid.SetColumnSpan(TitleStack, fits ? 4 : 1);
    }

    async Task RefreshLayout()
    {
        var layout = await engine.Call("layout", quiet: true);
        if (layout.Ok) grid.SetLayout(layout.Result);
        await RefreshInfo();
    }

    async Task RefreshInfo()
    {
        var result = await engine.Call("info", quiet: true);
        if (!result.Ok) return;
        info = result.Result;
        fileName = info.GetProperty("fileName").GetString() ?? "";
        ShowTitle(engine.State?.Dirty ?? false);
        ShowFormatting();
        if (engine.State is { } current) ShowMenuState(current);
        syncing = true;
        SheetTabs.Items.Clear();
        hiddenSheetsItem.Items.Clear();
        foreach (var sheet in info.GetProperty("sheets").EnumerateArray())
        {
            var id = sheet.GetProperty("id").GetString() ?? "";
            var name = sheet.GetProperty("name").GetString() ?? "";
            if (sheet.GetProperty("hidden").GetBoolean())
            {
                hiddenSheetsItem.Items.Add(Item(name, () => _ = ShowSheet(id)));
                continue;
            }
            SheetTabs.Items.Add(new SelectorBarItem { Text = name, Tag = id, ContextFlyout = SheetMenu(id, name) });
        }
        hiddenSheetsItem.IsEnabled = hiddenSheetsItem.Items.Count > 0;
        syncing = false;
        SelectTab(engine.State?.Sheet ?? "");
    }

    async Task ShowSheet(string id)
    {
        await engine.Call("hideSheet", new JsonObject { ["id"] = id, ["hidden"] = false });
        await RefreshInfo();
        grid.FocusGrid();
    }

    /// The sheets with tabs, in order, as (id, name, place among all the workbook's sheets).
    List<(string Id, string Name, int Index)> VisibleSheets()
    {
        var sheets = new List<(string, string, int)>();
        if (info.ValueKind != JsonValueKind.Object) return sheets;
        var index = 0;
        foreach (var sheet in info.GetProperty("sheets").EnumerateArray())
        {
            if (!sheet.GetProperty("hidden").GetBoolean()) sheets.Add((sheet.GetProperty("id").GetString() ?? "", sheet.GetProperty("name").GetString() ?? "", index));
            index++;
        }
        return sheets;
    }

    async Task MoveSheet(string id, int by)
    {
        var sheets = VisibleSheets();
        var at = sheets.FindIndex(sheet => sheet.Id == id) + by;
        if (at < 0 || at >= sheets.Count) return;
        await engine.Call("moveSheet", new JsonObject { ["id"] = id, ["index"] = sheets[at].Index });
        await RefreshInfo();
        grid.FocusGrid();
    }

    async Task SheetCommand(string command, JsonObject? arguments = null)
    {
        if (engine.State is not { } current) return;
        var request = arguments ?? new JsonObject();
        request["id"] = current.Sheet;
        await engine.Call(command, request);
        await RefreshInfo();
    }

    void FitColumns()
    {
        if (engine.State is not { } current) return;
        for (var column = current.Selection.Left; column <= current.Selection.Right; column++)
        {
            _ = engine.Call("fitColumn", new JsonObject { ["column"] = column });
        }
    }

    /// Tools for formatting the document has nowhere to keep are left out, as on the Mac.
    void ShowFormatting()
    {
        inspector.SetInfo(info);
        var formatting = info.GetProperty("formatting");
        Visibility Shown(string key) => formatting.GetProperty(key).GetBoolean() ? Visibility.Visible : Visibility.Collapsed;
        foreach (var control in new Control[] { BoldButton, ItalicButton, UnderlineButton, StrikeButton, AlignLeftButton, AlignCenterButton, AlignRightButton, FillButton, TextColorButton })
        {
            control.Visibility = Shown("styles");
        }
        NumberFormatButton.Visibility = Shown("numberFormats");
        BordersButton.Visibility = Shown("borders");
        NumberFormatMenu.Items.Clear();
        numberFormatsItem.Items.Clear();
        foreach (var preset in info.GetProperty("numberFormats").EnumerateArray())
        {
            var code = preset.GetProperty("code").GetString();
            var label = preset.GetProperty("label").GetString() ?? "";
            NumberFormatMenu.Items.Add(Item(label, () => Style("numberFormat", code)));
            numberFormatsItem.Items.Add(Item(label, () => Style("numberFormat", code)));
        }
        numberFormatsItem.IsEnabled = formatting.GetProperty("numberFormats").GetBoolean();
        var unsupported = info.GetProperty("unsupported");
        var any = unsupported.GetProperty("preserved").GetArrayLength() + unsupported.GetProperty("lost").GetArrayLength() > 0;
        UnsupportedButton.Visibility = any ? Visibility.Visible : Visibility.Collapsed;
    }

    async Task ShowUnsupported()
    {
        var unsupported = info.GetProperty("unsupported");
        var panel = new StackPanel { Spacing = 8, MaxWidth = 420 };
        foreach (var (kind, key) in new[] { ("lost", "Web.Unsupported.Lost"), ("preserved", "Web.Unsupported.Preserved") })
        {
            var labels = unsupported.GetProperty(kind).EnumerateArray().Select(label => label.GetString()).ToList();
            if (labels.Count == 0) continue;
            panel.Children.Add(new TextBlock { Text = Loc.T(key), TextWrapping = TextWrapping.Wrap });
            panel.Children.Add(new TextBlock { Text = string.Join("\n", labels.Select(label => "• " + label)), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8) });
        }
        var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, Title = Loc.T("Toolbar.UnsupportedFeatures.Label"), Content = panel, CloseButtonText = "OK" };
        try { await dialog.ShowAsync(); } catch { }
    }

    void SelectTab(string id)
    {
        // Once the bar has laid its tabs out, or the selection mark doesn't show.
        DispatcherQueue.TryEnqueue(() =>
        {
            var tab = SheetTabs.Items.FirstOrDefault(item => (string?)item.Tag == id);
            if (tab == null || SheetTabs.SelectedItem == tab) return;
            syncing = true;
            SheetTabs.SelectedItem = tab;
            syncing = false;
        });
    }

    void ShowZoom(double zoom)
    {
        syncing = true;
        var percent = (int)Math.Round(zoom * 100);
        ZoomBox.SelectedIndex = Array.IndexOf(ZoomLevels, percent);
        ZoomBox.PlaceholderText = $"{percent}%";
        syncing = false;
    }

    async Task ShowMessage(string message)
    {
        var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, Title = "Tables", Content = message, CloseButtonText = "OK" };
        try { await dialog.ShowAsync(); } catch { }
    }

    // MARK: - Context menus

    void ShowContextMenu(string kind, Windows.Foundation.Point point)
    {
        if (info.ValueKind != JsonValueKind.Object) return;
        var state = engine.State;
        var structure = info.GetProperty("allowsInsertDelete").GetBoolean();
        var menu = new MenuFlyout();
        void Add(string key, Action action, bool enabled = true, string? shortcut = null)
        {
            var item = Item(Loc.T(key), () => { action(); grid.FocusGrid(); }, shortcut);
            item.IsEnabled = enabled;
            menu.Items.Add(item);
        }
        void Call(string key, string command, JsonObject? arguments = null, bool enabled = true) =>
            Add(key, () => _ = engine.Call(command, arguments), enabled);
        void Separator() => menu.Items.Add(new MenuFlyoutSeparator());

        Add("CellMenu.Cut", () => grid.Copy(true), shortcut: "Ctrl+X");
        Add("CellMenu.Copy", () => grid.Copy(false), shortcut: "Ctrl+C");
        Add("CellMenu.Paste", grid.Paste, shortcut: "Ctrl+V");
        Separator();
        if (kind != "column")
        {
            Call("HeaderMenu.Row.InsertAbove", "insertRows", new JsonObject { ["above"] = true }, structure);
            Call("HeaderMenu.Row.InsertBelow", "insertRows", new JsonObject { ["above"] = false }, structure);
        }
        if (kind != "row")
        {
            Call("HeaderMenu.Column.InsertBefore", "insertColumns", new JsonObject { ["before"] = true }, structure);
            Call("HeaderMenu.Column.InsertAfter", "insertColumns", new JsonObject { ["before"] = false }, structure);
        }
        if (kind == "cell")
        {
            Call("CellMenu.ShiftRight", "insertCells", new JsonObject { ["shift"] = "horizontal" }, structure);
            Call("CellMenu.ShiftDown", "insertCells", new JsonObject { ["shift"] = "vertical" }, structure);
            Separator();
        }
        if (kind != "column") Call("HeaderMenu.Row.Delete", "deleteRows", enabled: structure);
        if (kind != "row") Call("HeaderMenu.Column.Delete", "deleteColumns", enabled: structure);
        if (kind == "cell")
        {
            Call("CellMenu.ShiftLeft", "deleteCells", new JsonObject { ["shift"] = "horizontal" }, structure);
            Call("CellMenu.ShiftUp", "deleteCells", new JsonObject { ["shift"] = "vertical" }, structure);
        }
        Separator();
        switch (kind)
        {
            case "cell":
                Call("Mac.Menu.ClearContents", "clear");
                Call("CellMenu.ResetFormatting", "clearFormatting");
                if (state?.CanMerge == true) Call("Format.Merge.Merge", "merge");
                if (state?.CanUnmerge == true) Call("Format.Merge.Unmerge", "unmerge");
                Separator();
                Add("Sort.Ascending", () => Run("sortAscending"));
                Add("Sort.Descending", () => Run("sortDescending"));
                if (info.GetProperty("allowsComments").GetBoolean())
                {
                    Separator();
                    if (state?.Comment == null)
                    {
                        Add("CellMenu.NewComment", () => Run("comment"));
                        if (Flag(info, "allowsNotes")) Add("CellMenu.NewNote", () => Run("note"));
                    }
                    else
                    {
                        Add("CellMenu.ShowComment", () => Run("comment"));
                        Add("CellMenu.DeleteComment", () => Run("deleteComments"));
                    }
                }
                if (Flag(info, "allowsViewOptions"))
                {
                    Add(state?.HasLink == true ? "Hyperlink.Menu.EditExisting" : "Hyperlink.Menu.Add", () => Run("link"));
                    if (state?.IsLinked == true) Add("Hyperlink.Menu.Open", () => Run("followLink"));
                    if (state?.HasLink == true) Add("Hyperlink.Remove", () => Run("removeLinks"));
                }
                break;
            case "column":
                Call("HeaderMenu.Column.Hide", "hideColumns", new JsonObject { ["hidden"] = true });
                Call("HeaderMenu.Column.Unhide", "hideColumns", new JsonObject { ["hidden"] = false });
                Call("Mac.Menu.UnhideAll", "unhideAll");
                Separator();
                Add("HeaderMenu.Column.FitToContents", FitColumns);
                break;
            default:
                Call("HeaderMenu.Row.Hide", "hideRows", new JsonObject { ["hidden"] = true });
                Call("HeaderMenu.Row.Unhide", "hideRows", new JsonObject { ["hidden"] = false });
                Call("Mac.Menu.UnhideAll", "unhideAll");
                Separator();
                Call("HeaderMenu.Row.FitToContents", "fitRows");
                break;
        }
        menu.ShowAt(grid, new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions { Position = point });
    }

    static readonly (string Key, string Color)[] TabColors =
    [
        ("Color.Red", "#da1e28"), ("Color.Orange", "#ff832b"), ("Color.Yellow", "#f1c21b"), ("Color.Green", "#24a148"),
        ("Color.Blue", "#1192e8"), ("Color.Purple", "#8a3ffc"), ("Color.Pink", "#ee5396"),
    ];

    MenuFlyout SheetMenu(string id, string name)
    {
        var menu = new MenuFlyout();
        async Task Execute(string command, JsonObject? arguments = null)
        {
            var request = arguments ?? new JsonObject();
            request["id"] = id;
            await engine.Call("selectSheet", new JsonObject { ["id"] = id });
            await engine.Call(command, request);
            await RefreshInfo();
            grid.FocusGrid();
        }
        void Add(string key, string command, JsonObject? arguments = null) =>
            menu.Items.Add(Item(Loc.T(key), () => _ = Execute(command, arguments)));
        menu.Items.Add(Item(Loc.T("SheetTabBar.Menu.Rename"), () => _ = RenameSheet(id, name)));
        var current = CanvasFor(id);
        if (current.ValueKind == JsonValueKind.Object && Flag(info, "allowsLayingOutTables"))
        {
            var table = current.GetProperty("tables").EnumerateArray().First(t => t.GetProperty("id").GetString() == id);
            var shown = table.GetProperty("showsName").GetBoolean();
            menu.Items.Add(Item(Loc.T("Canvas.RenameTable"), () => _ = RenameSheet(id, table.GetProperty("name").GetString() ?? "", true)));
            var toggle = new ToggleMenuFlyoutItem { Text = Loc.T("Canvas.ShowTableName"), IsChecked = shown };
            toggle.Click += async (_, _) => await Execute("showTableName", new JsonObject { ["shown"] = toggle.IsChecked });
            menu.Items.Add(toggle);
        }
        var sheets = info.GetProperty("sheets").EnumerateArray();
        if (Flag(info, "allowsArrangingCanvases") && sheets.Any(s => s.GetProperty("id").GetString() == id && !Flag(s, "chart")))
        {
            menu.Items.Add(new MenuFlyoutSeparator());
            Add("Canvas.NewTable", "addTable");
            var targets = new MenuFlyoutSubItem { Text = Loc.T("Canvas.MoveToSheet") };
            var members = new HashSet<string>();
            foreach (var canvas in info.GetProperty("canvases").EnumerateArray())
            {
                var group = canvas.GetProperty("tables").EnumerateArray().Select(t => t.GetProperty("id").GetString() ?? "").ToArray();
                members.UnionWith(group);
                if (group.Contains(id)) Add("Canvas.MoveToOwnSheet", "removeFromCanvas");
                else if (group.Length > 0) Target(group[0], canvas.GetProperty("name").GetString() ?? "");
            }
            foreach (var sheet in sheets)
            {
                var target = sheet.GetProperty("id").GetString() ?? "";
                if (target != id && !members.Contains(target) && !Flag(sheet, "hidden") && !Flag(sheet, "chart"))
                    Target(target, sheet.GetProperty("name").GetString() ?? "");
            }
            if (targets.Items.Count > 0) menu.Items.Add(targets);
            void Target(string target, string label) => targets.Items.Add(Item(label, () =>
                _ = Execute("placeSheet", new JsonObject { ["target"] = target })));
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        Add("SheetTabBar.Menu.Duplicate", "duplicateSheet");
        Add("SheetTabBar.Menu.Hide", "hideSheet", new JsonObject { ["hidden"] = true });
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Item(Loc.T("Windows.Sheet.MoveLeft"), () => _ = MoveSheet(id, -1)));
        menu.Items.Add(Item(Loc.T("Windows.Sheet.MoveRight"), () => _ = MoveSheet(id, 1)));
        var colors = new MenuFlyoutSubItem { Text = Loc.T("Web.Inspector.TabColour") };
        colors.Items.Add(Item(Loc.T("Mac.Inspector.Color.None"), () => _ = SheetColor(id, null)));
        colors.Items.Add(new MenuFlyoutSeparator());
        foreach (var (key, color) in TabColors) colors.Items.Add(Item(Loc.T(key), () => _ = SheetColor(id, color)));
        menu.Items.Add(colors);
        menu.Items.Add(new MenuFlyoutSeparator());
        Add("SheetTabBar.Menu.Delete", "deleteSheet");
        return menu;
    }

    async Task SheetColor(string id, string? color)
    {
        await engine.Call("sheetColor", new JsonObject { ["id"] = id, ["color"] = color });
        await RefreshInfo();
    }

    JsonElement CanvasFor(string id) => info.GetProperty("canvases").EnumerateArray().FirstOrDefault(canvas =>
        canvas.GetProperty("tables").EnumerateArray().Any(table => table.GetProperty("id").GetString() == id));

    async Task RenameSheet(string id, string name, bool table = false)
    {
        var canvas = CanvasFor(id);
        var grouped = canvas.ValueKind == JsonValueKind.Object;
        if (grouped && !table) name = canvas.GetProperty("name").GetString() ?? name;
        var field = new TextBox { Text = name, PlaceholderText = Loc.T("SheetTabBar.RenameField.Placeholder") };
        field.SelectAll();
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T(table ? "Canvas.RenameTable.Title" : "SheetTabBar.Menu.Rename").TrimEnd('…'), Content = field,
            PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"), DefaultButton = ContentDialogButton.Primary,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        var result = await engine.Call(table ? "renameTable" : grouped ? "renameCanvas" : "renameSheet", new JsonObject { ["id"] = id, ["name"] = field.Text });
        if (!result.Ok) await ShowMessage(result.Error ?? "");
        await RefreshInfo();
        grid.FocusGrid();
    }

    // MARK: - Commands

    void OnCommand(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: string command }) Run(command);
    }

    void Run(string command)
    {
        var state = engine.State;
        if (grid.IsEditing && command is not ("zoomIn" or "zoomOut" or "actualSize")) grid.CommitEditing(null);
        switch (command)
        {
            case "new": _ = Replacing(NewDocument); break;
            case "newWindow":
                if (Environment.ProcessPath is { } program) System.Diagnostics.Process.Start(program);
                return;
            case "open": _ = Replacing(PickAndOpen); break;
            case "print": _ = Print(); return;
            case "pageSetup": _ = ShowPageSetup(); return;
            case "save": _ = Save(false); break;
            case "exportNumbersWorkbook": _ = Export("numbers", allSheets: true); break;
            case "saveAs": _ = Save(true); break;
            case "close": RequestClose(); return;
            case "unsupported": _ = ShowUnsupported(); return;
            case "toggleInspector":
                InspectorHost.Visibility = InspectorHost.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
                InspectorButton.IsChecked = InspectorHost.Visibility == Visibility.Visible;
                break;
            case "undo": case "redo": case "selectAll": case "clear": case "addSheet": case "freezeSelection":
            case "merge": case "unmerge": case "clearFormatting": case "deleteRows": case "deleteColumns": case "unhideAll":
            case "toggleFilter": case "clearFilters": case "removeLinks": case "deleteComments":
                _ = engine.Call(command);
                break;
            case "editNumbersChart": _ = EditNumbersChart(); return;
            case "pivotBegin": _ = ShowPivotTable(); return;
            case "refreshLink": _ = RefreshLink(); break;
            case "refreshQueries":
            case "refreshPivots": _ = Try(command); break;
            case "sortAscending": _ = engine.Call("sort", new JsonObject { ["ascending"] = true }); break;
            case "sortDescending": _ = engine.Call("sort", new JsonObject { ["ascending"] = false }); break;
            case "sort": _ = ShowSort(); return;
            case "filter": _ = ShowFilter(); return;
            case "validation": _ = ShowValidation(); return;
            case "fold:true": case "fold:false":
                foreach (var axis in new[] { "row", "column" }) _ = engine.Call("foldOutline", new JsonObject { ["axis"] = axis, ["collapse"] = command == "fold:true" });
                break;
            case "find": ShowFind(); return;
            case "link": _ = EditLink(); return;
            case "followLink": _ = FollowLink(); break;
            case "comment": _ = ShowComment(false); return;
            case "note": _ = ShowComment(true); return;
            case "names": _ = ShowNames(); return;
            case "functions": _ = ShowFunctions(); return;
            case "protectSheet": _ = ToggleProtection(false); return;
            case "protectWorkbook": _ = ToggleProtection(true); return;
            case "setPassword": _ = SetPassword(); return;
            case "properties": _ = ShowProperties(); return;
            case "cut": grid.Copy(true); break;
            case "copy": grid.Copy(false); break;
            case "paste": grid.Paste(); break;
            case "insertRowAbove": _ = engine.Call("insertRows", new JsonObject { ["above"] = true }); break;
            case "insertRowBelow": _ = engine.Call("insertRows", new JsonObject { ["above"] = false }); break;
            case "insertColumnBefore": _ = engine.Call("insertColumns", new JsonObject { ["before"] = true }); break;
            case "insertColumnAfter": _ = engine.Call("insertColumns", new JsonObject { ["before"] = false }); break;
            case "addRow": _ = engine.Call("addRows"); break;
            case "addColumn": _ = engine.Call("addColumns"); break;
            case "hideRows": _ = engine.Call("hideRows", new JsonObject { ["hidden"] = true }); break;
            case "hideColumns": _ = engine.Call("hideColumns", new JsonObject { ["hidden"] = true }); break;
            case "fitColumns": FitColumns(); break;
            case "fitRows": _ = engine.Call("fitRows"); break;
            case "wrap": _ = engine.Call("style", new JsonObject { ["toggle"] = "wrap" }); break;
            case "indent": _ = engine.Call("style", new JsonObject { ["indentDelta"] = 1 }); break;
            case "outdent": _ = engine.Call("style", new JsonObject { ["indentDelta"] = -1 }); break;
            case "noFill": _ = engine.Call("style", new JsonObject { ["fill"] = null }); break;
            case "renameSheet":
            {
                var sheet = VisibleSheets().FirstOrDefault(entry => entry.Id == state?.Sheet);
                if (sheet.Id != null) _ = RenameSheet(sheet.Id, sheet.Name);
                return;
            }
            case "duplicateSheet": case "deleteSheet": _ = SheetCommand(command); break;
            case "hideSheet": _ = SheetCommand(command, new JsonObject { ["hidden"] = true }); break;
            case "previousSheet": case "nextSheet":
            {
                var sheets = VisibleSheets();
                var at = sheets.FindIndex(sheet => sheet.Id == state?.Sheet) + (command == "nextSheet" ? 1 : -1);
                if (sheets.Count > 0) _ = engine.Call("selectSheet", new JsonObject { ["id"] = sheets[(at + sheets.Count) % sheets.Count].Id });
                break;
            }
            case "bold": case "italic": case "underline": case "strike":
                _ = engine.Call("style", new JsonObject { ["toggle"] = command });
                break;
            case "bigger": _ = engine.Call("style", new JsonObject { ["fontSizeDelta"] = 1 }); break;
            case "smaller": _ = engine.Call("style", new JsonObject { ["fontSizeDelta"] = -1 }); break;
            case "zoomIn": grid.SetZoom(ZoomLevels.Select(l => l / 100.0).FirstOrDefault(l => l > grid.Zoom + 0.001, 3)); break;
            case "zoomOut": grid.SetZoom(ZoomLevels.Select(l => l / 100.0).LastOrDefault(l => l < grid.Zoom - 0.001, 0.5)); break;
            case "actualSize": grid.SetZoom(1); break;
            case "freezeTopRow": _ = engine.Call("freeze", new JsonObject { ["rows"] = 1, ["columns"] = 0 }); break;
            case "freezeFirstColumn": _ = engine.Call("freeze", new JsonObject { ["rows"] = 0, ["columns"] = 1 }); break;
            case "unfreeze": _ = engine.Call("freeze", new JsonObject { ["rows"] = 0, ["columns"] = 0 }); break;
            default:
                if (command.StartsWith("align:"))
                {
                    var alignment = command["align:".Length..];
                    _ = engine.Call("style", new JsonObject { ["h"] = state?.HorizontalAlignment == alignment ? "automatic" : alignment });
                }
                else if (command.StartsWith("valign:"))
                {
                    _ = engine.Call("style", new JsonObject { ["v"] = command["valign:".Length..] });
                }
                else if (command.StartsWith("group:") || command.StartsWith("ungroup:"))
                {
                    var parts = command.Split(':');
                    _ = engine.Call(parts[0], new JsonObject { ["axis"] = parts[1] });
                }
                else if (command.StartsWith("export:"))
                {
                    _ = Export(command["export:".Length..]);
                    return;
                }
                break;
        }
        grid.FocusGrid();
    }

    async void Aggregate(string function)
    {
        var result = await engine.Call("aggregate", new JsonObject { ["function"] = function });
        if (result.Ok && result.Result.ValueKind == JsonValueKind.Object && result.Result.TryGetProperty("editText", out var text))
        {
            grid.BeginEditing(text.GetString() ?? "");
        }
        else
        {
            grid.FocusGrid();
        }
    }

    /// Goes to a cell, a range, a place on another sheet or a name.
    async Task GoTo(string reference)
    {
        var result = await engine.Call("goTo", new JsonObject { ["text"] = reference });
        if (!result.Ok) NameBox.Text = engine.State?.Name ?? "";
    }

    // MARK: - Documents

    static readonly (string Format, string Key)[] FileTypes =
    [
        ("xlsx", "Web.FileType.Workbook"), ("xlsm", "Web.FileType.MacroWorkbook"), ("numbers", "Web.FileType.Numbers"),
        ("csv", "Web.FileType.CSV"), ("tsv", "Web.FileType.TSV"),
    ];

    /// Kinds that are read but never written: one opens as a new workbook.
    static readonly string[] ImportedTypes = ["xltx", "xltm", "ods", "xls", "xlsb"];

    /// Asks for the password a locked workbook opens with; null when given up on.
    async Task<string?> AskPassword(string name, bool wasWrong)
    {
        var field = new PasswordBox { PlaceholderText = Loc.T("Protection.Password") };
        var panel = new StackPanel { Spacing = 12 };
        panel.Children.Add(new TextBlock
        {
            Text = Loc.T(wasWrong ? "Password.Open.Wrong" : "Password.Open.Message"), TextWrapping = TextWrapping.Wrap,
        });
        panel.Children.Add(field);
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("Password.Open.Title", name), Content = panel,
            PrimaryButtonText = Loc.T("Password.Open.Confirm"), CloseButtonText = Loc.T("Common.Cancel"),
            DefaultButton = ContentDialogButton.Primary,
        };
        try
        {
            return await dialog.ShowAsync() == ContentDialogResult.Primary ? field.Password : null;
        }
        catch
        {
            return null;
        }
    }

    /// Whether the document can go: it has no changes, they were saved, or the user chose to lose them.
    async Task<bool> ConfirmDiscard()
    {
        if (prompting || saving) return false;
        if (grid.IsEditing) grid.CommitEditing(null);
        await engine.Call("state");
        if (engine.State?.Dirty != true) return true;
        prompting = true;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot, Title = Loc.T("Windows.Unsaved.Title", fileName), Content = Loc.T("Windows.Unsaved.Message"),
                PrimaryButtonText = Loc.T("Web.Menu.Save"), SecondaryButtonText = Loc.T("Windows.Unsaved.DontSave"),
                CloseButtonText = Loc.T("Common.Cancel"), DefaultButton = ContentDialogButton.Primary,
            };
            return await dialog.ShowAsync() switch
            {
                ContentDialogResult.Primary => await Save(false),
                ContentDialogResult.Secondary => true,
                _ => false,
            };
        }
        catch
        {
            return false;
        }
        finally
        {
            prompting = false;
        }
    }

    async Task Replacing(Func<Task> action)
    {
        if (await ConfirmDiscard()) await action();
    }

    async void RequestClose()
    {
        if (!await ConfirmDiscard()) return;
        closeConfirmed = true;
        Close();
    }

    async Task NewDocument()
    {
        findVersion = -1;
        documentPath = null;
        await engine.Call("new", new JsonObject { ["name"] = "Untitled" });
        await RefreshLayout();
    }

    async Task RefreshLink()
    {
        var picker = new FileOpenPicker();
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        foreach (var ext in new[] { ".xlsx", ".xlsm", ".xlsb", ".xls" }) picker.FileTypeFilter.Add(ext);
        try
        {
            var file = await picker.PickSingleFileAsync();
            if (file == null) return;
            var bytes = await File.ReadAllBytesAsync(file.Path);
            var result = await engine.Call("refreshLink", new JsonObject { ["name"] = file.Name }, bytes);
            if (!result.Ok) await ShowMessage(result.Error ?? "");
        }
        catch (Exception error) { await ShowMessage(error.Message); }
        finally { grid.FocusGrid(); }
    }

    async Task PickAndOpen()
    {
        var picker = new FileOpenPicker();
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        foreach (var (format, _) in FileTypes) picker.FileTypeFilter.Add("." + format);
        foreach (var format in ImportedTypes) picker.FileTypeFilter.Add("." + format);
        var file = await picker.PickSingleFileAsync();
        if (file != null) await Open(file.Path);
        grid.FocusGrid();
    }

    async Task Open(string path)
    {
        byte[] bytes;
        JsonArray? parts = null;
        try
        {
            if (Directory.Exists(path) && path.EndsWith(".numbers", StringComparison.OrdinalIgnoreCase))
            {
                parts = new JsonArray();
                using var buffer = new MemoryStream();
                var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = false,
                    AttributesToSkip = FileAttributes.ReparsePoint };
                foreach (var file in Directory.EnumerateFiles(path, "*", options))
                {
                    var content = await File.ReadAllBytesAsync(file);
                    parts.Add(new JsonObject { ["path"] = Path.GetRelativePath(path, file).Replace('\\', '/'), ["size"] = content.Length });
                    buffer.Write(content);
                }
                bytes = buffer.ToArray();
            }
            else bytes = await File.ReadAllBytesAsync(path);
        }
        catch (Exception error)
        {
            await ShowMessage(error.Message);
            return;
        }
        string? password = null;
        EngineResult result;
        while (true)
        {
            result = await engine.Call("open", new JsonObject { ["name"] = Path.GetFileName(path), ["password"] = password, ["parts"] = parts }, bytes);
            if (!result.Ok)
            {
                await ShowMessage(result.Error ?? "");
                return;
            }
            if (result.Result.ValueKind != JsonValueKind.Object || !result.Result.TryGetProperty("locked", out var locked)
                || !locked.GetBoolean()) break;
            password = await AskPassword(Path.GetFileName(path), result.Result.GetProperty("wrong").GetBoolean());
            if (password == null) return;
        }
        findVersion = -1;
        documentPath = parts == null ? path : null;
        if (parts == null) NoteRecent(path);
        await RefreshLayout();
    }

    /// Writes a copy in another format, leaving the document and what it is saved as alone.
    async Task Export(string format, bool allSheets = false)
    {
        var picker = new FileSavePicker { SuggestedFileName = Path.GetFileNameWithoutExtension(fileName) };
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        picker.FileTypeChoices.Add(Loc.T(FileTypes.First(type => type.Format == format).Key), new List<string> { "." + format });
        var file = await picker.PickSaveFileAsync();
        grid.FocusGrid();
        if (file == null) return;
        var command = allSheets ? "exportNumbersWorkbook" : format == "numbers" ? "exportNumbersSheet" : "save";
        var result = await engine.Call(command, new JsonObject { ["format"] = format, ["keep"] = true });
        if (!result.Ok || result.Payload == null)
        {
            await ShowMessage(result.Error ?? "");
            return;
        }
        try
        {
            await File.WriteAllBytesAsync(file.Path, result.Payload);
        }
        catch (Exception error)
        {
            await ShowMessage(error.Message);
        }
    }

    bool saving;

    async Task<bool> Save(bool choose)
    {
        if (saving) return false;
        saving = true;
        try
        {
            if (grid.IsEditing) grid.CommitEditing(null);
            return await WriteWorkbook(choose);
        }
        finally { saving = false; }
    }

    async Task<bool> WriteWorkbook(bool choose)
    {
        if (info.ValueKind != JsonValueKind.Object) return false;
        var format = info.GetProperty("defaultSaveFormat").GetString() ?? "xlsx";
        var path = documentPath;
        if (choose || path == null || !path.EndsWith("." + format, StringComparison.OrdinalIgnoreCase))
        {
            var picker = new FileSavePicker { SuggestedFileName = Path.GetFileNameWithoutExtension(fileName) };
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
            var formats = info.GetProperty("saveFormats").EnumerateArray().Select(f => f.GetString()!).ToList();
            foreach (var entry in formats.OrderBy(f => f == format ? 0 : 1))
            {
                var key = FileTypes.FirstOrDefault(type => type.Format == entry).Key ?? entry;
                picker.FileTypeChoices.Add(Loc.T(key), new List<string> { "." + entry });
            }
            var file = await picker.PickSaveFileAsync();
            if (file == null) return false;
            path = file.Path;
            format = Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
        }
        var result = await engine.Call("save", new JsonObject { ["format"] = format, ["keep"] = true });
        if (!result.Ok || result.Payload == null)
        {
            await ShowMessage(result.Error ?? "");
            return false;
        }
        try
        {
            var staging = Path.Combine(Path.GetDirectoryName(path)!, Path.GetRandomFileName());
            var created = false;
            try
            {
                await using (var stream = new FileStream(staging, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    created = true;
                    await stream.WriteAsync(result.Payload);
                }
                if (File.Exists(path)) File.Replace(staging, path, null);
                else File.Move(staging, path);
                created = false;
            }
            finally { if (created) File.Delete(staging); }
        }
        catch (Exception error)
        {
            await ShowMessage(error.Message);
            return false;
        }
        var acknowledgment = await engine.Call("markSaved", new JsonObject
        {
            ["session"] = result.Result.GetProperty("session").GetString(),
            ["version"] = result.Result.GetProperty("version").GetInt32()
        });
        if (!acknowledgment.Ok || acknowledgment.Result.ValueKind != JsonValueKind.True) return false;
        documentPath = path;
        NoteRecent(path);
        await engine.Call("rename", new JsonObject { ["name"] = Path.GetFileName(path) });
        await RefreshInfo();
        return true;
    }
}

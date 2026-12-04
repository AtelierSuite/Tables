using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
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

        engine.StateChanged += OnState;
        grid.CommandRequested += Run;
        grid.ContextMenuRequested += ShowContextMenu;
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

    void BuildMenus()
    {
        var file = new MenuBarItem { Title = Loc.T("Mac.Menu.File") };
        file.Items.Add(Command("Mac.Menu.New", "new", "Ctrl+N"));
        file.Items.Add(Command("Mac.Menu.Open", "open", "Ctrl+O"));
        file.Items.Add(new MenuFlyoutSeparator());
        file.Items.Add(Command("Web.Menu.Save", "save", "Ctrl+S"));
        file.Items.Add(Command("Web.Menu.SaveAs", "saveAs", "Ctrl+Shift+S"));
        file.Items.Add(new MenuFlyoutSeparator());
        file.Items.Add(Command("Mac.Menu.Close", "close", "Alt+F4"));

        var edit = new MenuBarItem { Title = Loc.T("Mac.Menu.Edit") };
        edit.Items.Add(Command("Toolbar.Undo", "undo", "Ctrl+Z"));
        edit.Items.Add(Command("Toolbar.Redo", "redo", "Ctrl+Y"));
        edit.Items.Add(new MenuFlyoutSeparator());
        edit.Items.Add(Command("Mac.Menu.SelectAll", "selectAll", "Ctrl+A"));
        edit.Items.Add(Command("Mac.Menu.ClearContents", "clear", "Del"));

        var insert = new MenuBarItem { Title = Loc.T("Mac.Menu.Insert") };
        insert.Items.Add(Command("Mac.Menu.NewSheet", "addSheet"));

        var format = new MenuBarItem { Title = Loc.T("Mac.Menu.Format") };
        format.Items.Add(Command("Toolbar.Bold", "bold", "Ctrl+B"));
        format.Items.Add(Command("Toolbar.Italic", "italic", "Ctrl+I"));
        format.Items.Add(Command("Toolbar.Underline", "underline", "Ctrl+U"));
        format.Items.Add(Command("Toolbar.Strikethrough", "strike"));
        format.Items.Add(new MenuFlyoutSeparator());
        format.Items.Add(Command("Mac.Menu.Bigger", "bigger"));
        format.Items.Add(Command("Mac.Menu.Smaller", "smaller"));

        var view = new MenuBarItem { Title = Loc.T("Mac.Menu.View") };
        view.Items.Add(Command("Mac.Menu.ZoomIn", "zoomIn", "Ctrl++"));
        view.Items.Add(Command("Mac.Menu.ZoomOut", "zoomOut", "Ctrl+-"));
        view.Items.Add(Command("Mac.Menu.ActualSize", "actualSize"));
        view.Items.Add(new MenuFlyoutSeparator());
        var freeze = new MenuFlyoutSubItem { Text = Loc.T("Mac.Menu.FreezePanes") };
        freeze.Items.Add(Command("Mac.Menu.FreezeTopRow", "freezeTopRow"));
        freeze.Items.Add(Command("Mac.Menu.FreezeFirstColumn", "freezeFirstColumn"));
        freeze.Items.Add(Command("Mac.Menu.FreezeAtSelection", "freezeSelection"));
        freeze.Items.Add(Command("Mac.Menu.Unfreeze", "unfreeze"));
        view.Items.Add(freeze);
        view.Items.Add(Command("Mac.Menu.ShowInspector", "toggleInspector"));
        var appearance = new MenuFlyoutSubItem { Text = Loc.T("Web.Menu.Appearance") };
        foreach (var (key, theme) in new[] { ("Web.Appearance.System", ElementTheme.Default), ("Web.Appearance.Light", ElementTheme.Light), ("Web.Appearance.Dark", ElementTheme.Dark) })
        {
            appearance.Items.Add(Item(Loc.T(key), () => Root.RequestedTheme = theme));
        }
        view.Items.Add(appearance);

        foreach (var item in new[] { file, edit, insert, format, view }) Menu.Items.Add(item);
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
        foreach (var (preset, key) in new[]
        {
            ("all", "Mac.Border.All"), ("outside", "Mac.Border.Outline"), ("top", "Mac.Border.Top"), ("bottom", "Mac.Border.Bottom"),
            ("left", "Mac.Border.Left"), ("right", "Mac.Border.Right"), ("none", "Mac.Border.None"),
        })
        {
            if (preset == "none") BordersMenu.Items.Add(new MenuFlyoutSeparator());
            BordersMenu.Items.Add(Item(Loc.T(key), () =>
            {
                _ = engine.Call("border", new JsonObject { ["preset"] = preset });
                grid.FocusGrid();
            }));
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
        FormulaBox.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Enter || e.Key == VirtualKey.Tab)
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
                GoTo(NameBox.Text);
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
        syncing = true;
        SheetTabs.Items.Clear();
        foreach (var sheet in info.GetProperty("sheets").EnumerateArray())
        {
            if (sheet.GetProperty("hidden").GetBoolean()) continue;
            var id = sheet.GetProperty("id").GetString() ?? "";
            var name = sheet.GetProperty("name").GetString() ?? "";
            SheetTabs.Items.Add(new SelectorBarItem { Text = name, Tag = id, ContextFlyout = SheetMenu(id, name) });
        }
        syncing = false;
        SelectTab(engine.State?.Sheet ?? "");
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
        foreach (var preset in info.GetProperty("numberFormats").EnumerateArray())
        {
            var code = preset.GetProperty("code").GetString();
            NumberFormatMenu.Items.Add(Item(preset.GetProperty("label").GetString() ?? "", () => Style("numberFormat", code)));
        }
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
        if (kind == "cell") Separator();
        if (kind != "column") Call("HeaderMenu.Row.Delete", "deleteRows", enabled: structure);
        if (kind != "row") Call("HeaderMenu.Column.Delete", "deleteColumns", enabled: structure);
        Separator();
        switch (kind)
        {
            case "cell":
                Call("Mac.Menu.ClearContents", "clear");
                Call("CellMenu.ResetFormatting", "clearFormatting");
                if (state?.CanMerge == true) Call("Format.Merge.Merge", "merge");
                if (state?.CanUnmerge == true) Call("Format.Merge.Unmerge", "unmerge");
                break;
            case "column":
                Call("HeaderMenu.Column.Hide", "hideColumns", new JsonObject { ["hidden"] = true });
                Call("Mac.Menu.UnhideAll", "unhideAll");
                Separator();
                Add("HeaderMenu.Column.FitToContents", () =>
                {
                    if (engine.State is not { } current) return;
                    for (var column = current.Selection.Left; column <= current.Selection.Right; column++)
                    {
                        _ = engine.Call("fitColumn", new JsonObject { ["column"] = column });
                    }
                });
                break;
            default:
                Call("HeaderMenu.Row.Hide", "hideRows", new JsonObject { ["hidden"] = true });
                Call("Mac.Menu.UnhideAll", "unhideAll");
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
        void Add(string key, string command, JsonObject? arguments = null) => menu.Items.Add(Item(Loc.T(key), async () =>
        {
            var request = arguments ?? new JsonObject();
            request["id"] = id;
            await engine.Call("selectSheet", new JsonObject { ["id"] = id });
            await engine.Call(command, request);
            await RefreshInfo();
            grid.FocusGrid();
        }));
        menu.Items.Add(Item(Loc.T("SheetTabBar.Menu.Rename"), () => _ = RenameSheet(id, name)));
        menu.Items.Add(new MenuFlyoutSeparator());
        Add("SheetTabBar.Menu.Duplicate", "duplicateSheet");
        Add("SheetTabBar.Menu.Hide", "hideSheet", new JsonObject { ["hidden"] = true });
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

    async Task RenameSheet(string id, string name)
    {
        var field = new TextBox { Text = name, PlaceholderText = Loc.T("SheetTabBar.RenameField.Placeholder") };
        field.SelectAll();
        var dialog = new ContentDialog
        {
            XamlRoot = Root.XamlRoot, Title = Loc.T("SheetTabBar.Menu.Rename").TrimEnd('…'), Content = field,
            PrimaryButtonText = Loc.T("Common.OK"), CloseButtonText = Loc.T("Common.Cancel"), DefaultButton = ContentDialogButton.Primary,
        };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        var result = await engine.Call("renameSheet", new JsonObject { ["id"] = id, ["name"] = field.Text });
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
            case "open": _ = Replacing(PickAndOpen); break;
            case "save": _ = Save(false); break;
            case "saveAs": _ = Save(true); break;
            case "close": RequestClose(); return;
            case "unsupported": _ = ShowUnsupported(); return;
            case "toggleInspector":
                InspectorHost.Visibility = InspectorHost.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
                InspectorButton.IsChecked = InspectorHost.Visibility == Visibility.Visible;
                break;
            case "undo": case "redo": case "selectAll": case "clear": case "addSheet": case "freezeSelection":
                _ = engine.Call(command);
                break;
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

    void GoTo(string reference)
    {
        var match = Regex.Match(reference.Trim().ToUpperInvariant(), @"^([A-Z]{1,3})(\d{1,7})(?::([A-Z]{1,3})(\d{1,7}))?$");
        if (!match.Success)
        {
            NameBox.Text = engine.State?.Name ?? "";
            return;
        }
        static int Column(string letters) => letters.Aggregate(0, (sum, letter) => sum * 26 + (letter - 'A' + 1)) - 1;
        int row = int.Parse(match.Groups[2].Value) - 1, column = Column(match.Groups[1].Value);
        int endRow = match.Groups[3].Success ? int.Parse(match.Groups[4].Value) - 1 : row;
        int endColumn = match.Groups[3].Success ? Column(match.Groups[3].Value) : column;
        _ = engine.Call("selectRange", new JsonObject { ["row"] = row, ["column"] = column, ["endRow"] = endRow, ["endColumn"] = endColumn });
    }

    // MARK: - Documents

    static readonly (string Format, string Key)[] FileTypes =
    [
        ("xlsx", "Web.FileType.Workbook"), ("xlsm", "Web.FileType.MacroWorkbook"), ("numbers", "Web.FileType.Numbers"),
        ("csv", "Web.FileType.CSV"), ("tsv", "Web.FileType.TSV"),
    ];

    /// Whether the document can go: it has no changes, they were saved, or the user chose to lose them.
    async Task<bool> ConfirmDiscard()
    {
        if (prompting) return false;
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
        documentPath = null;
        await engine.Call("new", new JsonObject { ["name"] = "Untitled" });
        await RefreshLayout();
    }

    async Task PickAndOpen()
    {
        var picker = new FileOpenPicker();
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        foreach (var (format, _) in FileTypes) picker.FileTypeFilter.Add("." + format);
        var file = await picker.PickSingleFileAsync();
        if (file != null) await Open(file.Path);
        grid.FocusGrid();
    }

    async Task Open(string path)
    {
        byte[] bytes;
        try
        {
            bytes = await File.ReadAllBytesAsync(path);
        }
        catch (Exception error)
        {
            await ShowMessage(error.Message);
            return;
        }
        var result = await engine.Call("open", new JsonObject { ["name"] = Path.GetFileName(path) }, bytes);
        if (!result.Ok)
        {
            await ShowMessage(result.Error ?? "");
            return;
        }
        documentPath = path;
        await RefreshLayout();
    }

    async Task<bool> Save(bool choose)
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
        var result = await engine.Call("save", new JsonObject { ["format"] = format });
        if (!result.Ok || result.Payload == null)
        {
            await ShowMessage(result.Error ?? "");
            return false;
        }
        try
        {
            await File.WriteAllBytesAsync(path, result.Payload);
        }
        catch (Exception error)
        {
            await ShowMessage(error.Message);
            return false;
        }
        documentPath = path;
        await engine.Call("rename", new JsonObject { ["name"] = Path.GetFileName(path) });
        await RefreshInfo();
        return true;
    }
}

using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Tables.Engine;

namespace Tables;

/// The inspector at the window's trailing edge, laid out as the Mac's is
/// (Apple/TablesMac/Panels): how the selected cells look, and how their numbers read.
public sealed class Inspector : UserControl
{
    const double ControlWidth = 150;
    static readonly string[] LineStyles = ["thin", "medium", "thick", "double", "dotted", "dashed", "hair"];
    static readonly (string Key, int Value)[] Rotations =
    [
        ("Format.Rotation.None", 0), ("Format.Rotation.Up45", 45), ("Format.Rotation.Up90", 90),
        ("Format.Rotation.Down45", 135), ("Format.Rotation.Down90", 180), ("Format.Rotation.Stacked", 255),
    ];

    readonly EngineClient engine;
    readonly Action focusSheet;
    readonly SelectorBar tabs = new() { HorizontalAlignment = HorizontalAlignment.Center };
    readonly ScrollViewer cellPanel = new(), numberPanel = new();
    readonly StackPanel empty = new() { VerticalAlignment = VerticalAlignment.Center, Spacing = 6, Padding = new Thickness(24) };

    readonly ToggleButton bold, italic, underline, strike;
    readonly ComboBox font = new(), rotation = new(), lineStyle = new(), numberFormat = new();
    readonly NumberBox size = new();
    readonly Action<string?> showTextColor, showFill, showBorderColor;
    readonly Dictionary<string, ToggleButton> horizontal = new(), vertical = new();
    readonly ToggleSwitch wrap = new();
    readonly TextBlock indent = new() { VerticalAlignment = VerticalAlignment.Center };
    readonly Button merge = new(), unmerge = new();
    readonly TextBox customCode = new();
    readonly FrameworkElement fontRow, indentRow, rotationRow, bordersSection, mergeSection;
    string? borderColor;
    bool syncing;
    bool keepsStyles = true, keepsNumbers = true;

    public Inspector(EngineClient engine, Action focusSheet)
    {
        this.engine = engine;
        this.focusSheet = focusSheet;
        Width = 280;

        // Text
        bold = Segment("", "Toolbar.Bold", () => Apply("toggle", "bold"));
        italic = Segment("", "Toolbar.Italic", () => Apply("toggle", "italic"));
        underline = Segment("", "Toolbar.Underline", () => Apply("toggle", "underline"));
        strike = Segment("", "Toolbar.Strikethrough", () => Apply("toggle", "strike"));

        font.Items.Add(Loc.T("Format.Text.Font.System"));
        foreach (var family in CanvasTextFormat.GetSystemFontFamilies().OrderBy(name => name, StringComparer.CurrentCultureIgnoreCase)) font.Items.Add(family);
        font.SelectionChanged += (_, _) =>
        {
            if (syncing || font.SelectedIndex < 0) return;
            Apply("fontName", font.SelectedIndex == 0 ? null : JsonValue.Create((string)font.SelectedItem));
        };
        fontRow = Row("Format.Text.Font", font);

        size.Minimum = 6;
        size.Maximum = 96;
        size.SmallChange = 1;
        size.SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline;
        size.ValueChanged += (_, e) =>
        {
            if (syncing || double.IsNaN(e.NewValue)) return;
            Apply("fontSize", e.NewValue);
        };

        var (textColor, showText) = ColorWell.Well(Loc.T("Mac.Inspector.Color.None"), hex => Apply("textColor", hex));
        showTextColor = showText;
        var (fill, showFillColor) = ColorWell.Well(Loc.T("Mac.Menu.NoFill"), hex => Apply("fill", hex));
        showFill = showFillColor;

        // Alignment
        var horizontalSegments = new List<ToggleButton>();
        foreach (var (value, glyph, key) in new[]
        {
            ("automatic", null, "Alignment.Horizontal.Automatic"), ("leading", "", "Alignment.Horizontal.Left"),
            ("center", "", "Alignment.Horizontal.Center"), ("trailing", "", "Alignment.Horizontal.Right"),
        })
        {
            var segment = Segment(glyph, key, () => Apply("h", value));
            horizontal[value] = segment;
            horizontalSegments.Add(segment);
        }
        var verticalSegments = new List<ToggleButton>();
        foreach (var (value, glyph, key) in new[]
        {
            ("top", Icons.AlignTop, "Alignment.Vertical.Top"), ("middle", Icons.AlignMiddle, "Alignment.Vertical.Middle"),
            ("bottom", Icons.AlignBottom, "Alignment.Vertical.Bottom"),
        })
        {
            var segment = Segment(glyph, key, () => Apply("v", value));
            vertical[value] = segment;
            verticalSegments.Add(segment);
        }
        wrap.OnContent = wrap.OffContent = null;
        wrap.MinWidth = 0;
        wrap.Toggled += (_, _) => { if (!syncing) Apply("wrap", wrap.IsOn); };
        var indentButtons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        indentButtons.Children.Add(indent);
        indentButtons.Children.Add(IconButton("", "Mac.Menu.DecreaseIndent", () => Apply("indentDelta", -1)));
        indentButtons.Children.Add(IconButton("", "Mac.Menu.IncreaseIndent", () => Apply("indentDelta", 1)));
        indentRow = Row("Format.Alignment.Indent", indentButtons);
        foreach (var (key, _) in Rotations) rotation.Items.Add(Loc.T(key));
        rotation.SelectionChanged += (_, _) =>
        {
            if (syncing || rotation.SelectedIndex < 0) return;
            Apply("rotation", Rotations[rotation.SelectedIndex].Value);
        };
        rotationRow = Row("Format.Alignment.Rotation", rotation);

        // Borders
        var presets = new Grid { ColumnSpacing = 2 };
        var column = 0;
        foreach (var (preset, glyph, key) in new[]
        {
            ("all", Icons.BorderAll, "Mac.Border.All"), ("outside", Icons.BorderOutside, "Mac.Border.Outline"), ("top", Icons.BorderTop, "Mac.Border.Top"),
            ("bottom", Icons.BorderBottom, "Mac.Border.Bottom"), ("left", Icons.BorderLeft, "Mac.Border.Left"), ("right", Icons.BorderRight, "Mac.Border.Right"),
            ("none", Icons.BorderNone, "Mac.Border.None"),
        })
        {
            presets.ColumnDefinitions.Add(new ColumnDefinition());
            var button = IconButton(glyph, key, () => Border(preset));
            button.HorizontalAlignment = HorizontalAlignment.Stretch;
            Grid.SetColumn(button, column++);
            presets.Children.Add(button);
        }
        foreach (var style in LineStyles)
        {
            lineStyle.Items.Add(Loc.T("BorderLineStyle." + (style == "hair" ? "Hairline" : char.ToUpper(style[0]) + style[1..])));
        }
        lineStyle.SelectedIndex = 0;
        var (borderWell, showBorder) = ColorWell.Well(Loc.T("Mac.Inspector.Color.None"), hex => { borderColor = hex; showBorderColor!(hex); });
        showBorderColor = showBorder;
        bordersSection = Section("Format.Section.Borders", presets, Row("Mac.Inspector.LineStyle", lineStyle), Row("Mac.Inspector.Color", borderWell));

        // Merge
        merge.Content = Loc.T("Format.Merge.Merge");
        unmerge.Content = Loc.T("Format.Merge.Unmerge");
        merge.HorizontalAlignment = unmerge.HorizontalAlignment = HorizontalAlignment.Stretch;
        merge.Click += (_, _) => Call("merge");
        unmerge.Click += (_, _) => Call("unmerge");
        var mergeButtons = new Grid { ColumnSpacing = 8 };
        mergeButtons.ColumnDefinitions.Add(new ColumnDefinition());
        mergeButtons.ColumnDefinitions.Add(new ColumnDefinition());
        Grid.SetColumn(unmerge, 1);
        mergeButtons.Children.Add(merge);
        mergeButtons.Children.Add(unmerge);
        mergeSection = Section("Format.Section.Merge", mergeButtons);

        var clear = new Button { Content = Loc.T("Format.ClearAll"), HorizontalAlignment = HorizontalAlignment.Stretch };
        clear.Click += (_, _) => Call("clearFormatting");

        var cell = new StackPanel();
        cell.Children.Add(Section("Format.Section.Text", Segments(bold, italic, underline, strike), fontRow, Row("Format.Text.Size", size), Row("Mac.Inspector.Color", textColor)));
        cell.Children.Add(Section("Format.Section.Fill", Row("Mac.Inspector.Color", fill)));
        cell.Children.Add(Section("Format.Section.Alignment", Segments(horizontalSegments.ToArray()), Segments(verticalSegments.ToArray()),
            Row("Format.Alignment.WrapText", wrap), indentRow, rotationRow));
        cell.Children.Add(bordersSection);
        cell.Children.Add(mergeSection);
        cell.Children.Add(Section(null, clear));
        cellPanel.Content = cell;

        // Number format
        numberFormat.SelectionChanged += (_, _) =>
        {
            if (syncing || numberFormat.SelectedItem is not ComboBoxItem { Tag: string code }) return;
            Apply("numberFormat", code);
        };
        customCode.PlaceholderText = Loc.T("NumberFormat.CustomCode.Placeholder");
        customCode.IsSpellCheckEnabled = false;
        var apply = new Button { Content = Loc.T("Common.Apply") };
        void ApplyCustomCode()
        {
            var code = customCode.Text.Trim();
            if (code.Length > 0) Apply("numberFormat", code);
        }
        apply.Click += (_, _) => ApplyCustomCode();
        customCode.KeyDown += (_, e) => { if (e.Key == Windows.System.VirtualKey.Enter) ApplyCustomCode(); };
        var custom = new Grid { ColumnSpacing = 8 };
        custom.ColumnDefinitions.Add(new ColumnDefinition());
        custom.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(apply, 1);
        custom.Children.Add(customCode);
        custom.Children.Add(apply);
        var number = new StackPanel();
        number.Children.Add(Section("Panel.NumberFormat.Title", Row("Mac.Inspector.NumberFormat.Format", numberFormat)));
        number.Children.Add(Section("NumberFormat.Section.CustomCode", custom));
        numberPanel.Content = number;

        empty.Children.Add(new TextBlock { Text = Loc.T("Mac.Inspector.NoFormatting.Title"), HorizontalAlignment = HorizontalAlignment.Center, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        empty.Children.Add(new TextBlock
        {
            Text = Loc.T("Mac.Inspector.NoFormatting.Message"), TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center,
            Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"], FontSize = 12,
        });

        tabs.Items.Add(new SelectorBarItem { Text = Loc.T("Mac.Inspector.Cell"), Tag = "cell" });
        tabs.Items.Add(new SelectorBarItem { Text = Loc.T("Panel.NumberFormat.Title"), Tag = "number" });
        tabs.SelectedItem = tabs.Items[0];
        tabs.SelectionChanged += (_, _) => ShowPanels();

        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition());
        root.Children.Add(tabs);
        foreach (var panel in new FrameworkElement[] { cellPanel, numberPanel, empty })
        {
            Grid.SetRow(panel, 1);
            root.Children.Add(panel);
        }
        Content = root;
        ShowPanels();
    }

    // MARK: - Building blocks

    static FrameworkElement Section(string? title, params UIElement[] rows)
    {
        var body = new StackPanel { Spacing = 10, Padding = new Thickness(16, 12, 16, 12) };
        if (title != null)
        {
            body.Children.Add(new TextBlock
            {
                Text = Loc.T(title), FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
            });
        }
        foreach (var row in rows) body.Children.Add(row);
        var section = new StackPanel();
        section.Children.Add(body);
        if (title != null)
        {
            section.Children.Add(new Border
            {
                Height = 1, Margin = new Thickness(16, 0, 16, 0),
                Background = (Brush)Application.Current.Resources["DividerStrokeColorDefaultBrush"],
            });
        }
        return section;
    }

    static FrameworkElement Row(string label, FrameworkElement control)
    {
        var row = new Grid { ColumnSpacing = 8, MinHeight = 32 };
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(new TextBlock { Text = Loc.T(label), VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis });
        if (control is ComboBox or NumberBox or DropDownButton) control.Width = ControlWidth;
        control.HorizontalAlignment = HorizontalAlignment.Right;
        control.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(control, 1);
        row.Children.Add(control);
        return row;
    }

    static Grid Segments(params ToggleButton[] segments)
    {
        var grid = new Grid { ColumnSpacing = 2 };
        for (var index = 0; index < segments.Length; index++)
        {
            // A segment of words takes the room its words need.
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = segments[index].Content is string ? GridLength.Auto : new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(segments[index], index);
            grid.Children.Add(segments[index]);
        }
        return grid;
    }

    ToggleButton Segment(string? glyph, string label, Action action)
    {
        var text = Loc.T(label);
        var segment = new ToggleButton
        {
            Content = glyph != null ? Icons.Element(glyph, 14) : text,
            HorizontalAlignment = HorizontalAlignment.Stretch, Height = 30, Padding = new Thickness(10, 0, 10, 0),
        };
        ToolTipService.SetToolTip(segment, text);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(segment, text);
        segment.Click += (_, _) => action();
        return segment;
    }

    Button IconButton(string glyph, string label, Action action)
    {
        var text = Loc.T(label);
        var button = new Button { Content = Icons.Element(glyph, 14), Height = 30, MinWidth = 32, Padding = new Thickness(0) };
        ToolTipService.SetToolTip(button, text);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, text);
        button.Click += (_, _) => action();
        return button;
    }

    // MARK: - Commands

    void Apply(string key, JsonNode? value)
    {
        _ = engine.Call("style", new JsonObject { [key] = value });
        focusSheet();
    }

    void Border(string preset)
    {
        var request = new JsonObject { ["preset"] = preset, ["style"] = LineStyles[Math.Max(lineStyle.SelectedIndex, 0)] };
        if (borderColor != null) request["color"] = borderColor;
        _ = engine.Call("border", request);
        focusSheet();
    }

    void Call(string command)
    {
        _ = engine.Call(command);
        focusSheet();
    }

    // MARK: - State

    /// The document's kind decides which settings it has anywhere to keep.
    public void SetInfo(JsonElement info)
    {
        var formatting = info.GetProperty("formatting");
        bool Keeps(string key) => formatting.GetProperty(key).GetBoolean();
        keepsStyles = Keeps("styles") || Keeps("borders");
        keepsNumbers = Keeps("numberFormats");
        fontRow.Visibility = Keeps("fonts") ? Visibility.Visible : Visibility.Collapsed;
        indentRow.Visibility = Keeps("indents") ? Visibility.Visible : Visibility.Collapsed;
        rotationRow.Visibility = Keeps("rotation") ? Visibility.Visible : Visibility.Collapsed;
        bordersSection.Visibility = Keeps("borders") ? Visibility.Visible : Visibility.Collapsed;
        mergeSection.Visibility = Keeps("merging") ? Visibility.Visible : Visibility.Collapsed;

        syncing = true;
        numberFormat.Items.Clear();
        foreach (var preset in info.GetProperty("numberFormats").EnumerateArray())
        {
            numberFormat.Items.Add(new ComboBoxItem { Content = preset.GetProperty("label").GetString(), Tag = preset.GetProperty("code").GetString() });
        }
        syncing = false;
        ShowPanels();
        if (engine.State != null) Update(engine.State);
    }

    void ShowPanels()
    {
        var number = (string?)tabs.SelectedItem?.Tag == "number";
        var nothing = !keepsStyles && !keepsNumbers;
        tabs.Visibility = keepsStyles && keepsNumbers ? Visibility.Visible : Visibility.Collapsed;
        empty.Visibility = nothing ? Visibility.Visible : Visibility.Collapsed;
        cellPanel.Visibility = !nothing && keepsStyles && !(number && keepsNumbers) ? Visibility.Visible : Visibility.Collapsed;
        numberPanel.Visibility = !nothing && keepsNumbers && (number || !keepsStyles) ? Visibility.Visible : Visibility.Collapsed;
    }

    public void Update(EngineState state)
    {
        syncing = true;
        bold.IsChecked = state.Bold;
        italic.IsChecked = state.Italic;
        underline.IsChecked = state.Underline;
        strike.IsChecked = state.Strike;
        font.SelectedIndex = state.FontName == null ? 0 : Math.Max(font.Items.IndexOf(state.FontName), -1);
        if (font.SelectedIndex < 0) font.PlaceholderText = state.FontName;
        size.Value = state.FontSize;
        showTextColor(state.TextColor);
        showFill(state.Fill);
        foreach (var (value, segment) in horizontal) segment.IsChecked = state.HorizontalAlignment == value;
        foreach (var (value, segment) in vertical) segment.IsChecked = state.VerticalAlignment == value;
        wrap.IsOn = state.Wrap;
        indent.Text = state.Indent.ToString();
        rotation.SelectedIndex = Array.FindIndex(Rotations, entry => entry.Value == state.Rotation);
        merge.IsEnabled = state.CanMerge;
        unmerge.IsEnabled = state.CanUnmerge;
        var preset = numberFormat.Items.OfType<ComboBoxItem>().FirstOrDefault(item => (string?)item.Tag == state.NumberFormat);
        numberFormat.SelectedItem = preset;
        numberFormat.PlaceholderText = preset == null ? Loc.T("Mac.Inspector.NumberFormat.Custom") : "";
        if (customCode.FocusState == FocusState.Unfocused) customCode.Text = state.NumberFormat;
        syncing = false;
    }
}

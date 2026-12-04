using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;

namespace Tables;

/// The colours a cell can be given: a grid of swatches, none, and a picker for any other.
public static class ColorWell
{
    static readonly string[] Swatches =
    [
        "#000000", "#525252", "#8D8D8D", "#C6C6C6", "#E0E0E0", "#FFFFFF", "#DA1E28", "#FF832B", "#F1C21B", "#24A148",
        "#1192E8", "#8A3FFC", "#EE5396", "#FFD7D9", "#FFE2CC", "#FCF4D6", "#DEFBE6", "#D0E2FF", "#E8DAFF", "#FFD6E8",
    ];

    public static Color Parse(string hex) => Color.FromArgb(
        255, Convert.ToByte(hex.Substring(1, 2), 16), Convert.ToByte(hex.Substring(3, 2), 16), Convert.ToByte(hex.Substring(5, 2), 16));

    public static string Hex(Color color) => $"#{color.R:X2}{color.G:X2}{color.B:X2}";

    /// `pick` is handed "#RRGGBB", or null for none.
    public static Flyout Flyout(string noneLabel, Func<string?> current, Action<string?> pick)
    {
        var flyout = new Flyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Bottom };
        var panel = new StackPanel { Spacing = 10, Width = 252 };
        var grid = new VariableSizedWrapGrid { Orientation = Orientation.Horizontal, MaximumRowsOrColumns = 10, ItemWidth = 25, ItemHeight = 25 };
        foreach (var hex in Swatches)
        {
            var swatch = new Button
            {
                Width = 22, Height = 22, Padding = new Thickness(0), CornerRadius = new CornerRadius(4),
                Background = new SolidColorBrush(Parse(hex)), BorderThickness = new Thickness(1),
            };
            swatch.Resources["ButtonBackgroundPointerOver"] = new SolidColorBrush(Parse(hex));
            swatch.Resources["ButtonBackgroundPressed"] = new SolidColorBrush(Parse(hex));
            swatch.Click += (_, _) => { flyout.Hide(); pick(hex); };
            grid.Children.Add(swatch);
        }
        panel.Children.Add(grid);

        var picker = new ColorPicker
        {
            IsAlphaEnabled = false, IsColorPreviewVisible = false, IsColorChannelTextInputVisible = false,
            IsHexInputVisible = true, IsColorSliderVisible = true, ColorSpectrumShape = ColorSpectrumShape.Box,
            Visibility = Visibility.Collapsed, Margin = new Thickness(0, 0, 0, -8),
        };
        var picked = false;
        picker.ColorChanged += (_, _) => picked = true;
        panel.Children.Add(picker);

        var buttons = new Grid { ColumnSpacing = 8 };
        buttons.ColumnDefinitions.Add(new ColumnDefinition());
        buttons.ColumnDefinitions.Add(new ColumnDefinition());
        var none = new Button { Content = noneLabel, HorizontalAlignment = HorizontalAlignment.Stretch };
        none.Click += (_, _) => { flyout.Hide(); pick(null); };
        var more = new Button { Content = Loc.T("ColorSwatches.MoreColours"), HorizontalAlignment = HorizontalAlignment.Stretch };
        Grid.SetColumn(more, 1);
        more.Click += (_, _) =>
        {
            if (picker.Visibility == Visibility.Visible)
            {
                flyout.Hide();
                if (picked) pick(Hex(picker.Color));
                return;
            }
            picker.Color = current() is { } hex ? Parse(hex) : Colors.White;
            picked = false;
            picker.Visibility = Visibility.Visible;
            more.Content = Loc.T("Common.Apply");
        };
        buttons.Children.Add(none);
        buttons.Children.Add(more);
        panel.Children.Add(buttons);
        flyout.Closed += (_, _) =>
        {
            picker.Visibility = Visibility.Collapsed;
            more.Content = Loc.T("ColorSwatches.MoreColours");
        };
        flyout.Content = panel;
        return flyout;
    }

    /// A button showing a colour, or a struck-through box for none, that opens the swatches.
    public static (DropDownButton Button, Action<string?> Show) Well(string noneLabel, Action<string?> pick)
    {
        string? shown = null;
        var swatch = new Rectangle { Width = 44, Height = 16, RadiusX = 3, RadiusY = 3, StrokeThickness = 1 };
        swatch.Stroke = (Brush)Application.Current.Resources["ControlStrokeColorDefaultBrush"];
        var slash = new Line { X1 = 0, Y1 = 16, X2 = 44, Y2 = 0, StrokeThickness = 1, Stroke = new SolidColorBrush(Parse("#DA1E28")) };
        var content = new Grid();
        content.Children.Add(swatch);
        content.Children.Add(slash);
        var button = new DropDownButton { Content = content, Padding = new Thickness(8, 5, 6, 5) };
        button.Flyout = Flyout(noneLabel, () => shown, pick);
        void Show(string? hex)
        {
            shown = hex;
            swatch.Fill = hex != null ? new SolidColorBrush(Parse(hex)) : null;
            slash.Visibility = hex == null ? Visibility.Visible : Visibility.Collapsed;
        }
        Show(null);
        return (button, Show);
    }
}

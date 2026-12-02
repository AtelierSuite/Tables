using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;

namespace Tables;

/// Icons the system's icon font has none for, as filled paths on a 16 by 16 grid.
public static class Icons
{
    const string Frame = "M2 2h12v12H2zM2.8 2.8v10.4h10.4V2.8z";

    public const string AlignTop = "M2 2h12v1.5H2zM8 5l3.5 3.5H8.75V14h-1.5V8.5H4.5z";
    public const string AlignMiddle = "M2 7.25h12v1.5H2zM8 6L5.25 3.25h2V1h1.5v2.25h2zM8 10l2.75 2.75h-2V15h-1.5v-2.25h-2z";
    public const string AlignBottom = "M2 12.5h12V14H2zM8 11L4.5 7.5h2.75V2h1.5v5.5h2.75z";
    public const string BorderAll = "M2 2h12v12H2zM3.5 3.5v3.75h3.75V3.5zM8.75 3.5v3.75h3.75V3.5zM3.5 8.75v3.75h3.75V8.75zM8.75 8.75v3.75h3.75V8.75z";
    public const string BorderOutside = "M2 2h12v12H2zM3.75 3.75v8.5h8.5v-8.5z";
    public const string BorderTop = Frame + "M2 2h12v3H2z";
    public const string BorderBottom = Frame + "M2 11h12v3H2z";
    public const string BorderLeft = Frame + "M2 2h3v12H2z";
    public const string BorderRight = Frame + "M11 2h3v12h-3z";
    public const string BorderNone = Frame + "M12.6 2.8l.6.6-9.8 9.8-.6-.6z";

    public static Geometry Geometry(string data) => (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), data);

    /// An icon from the system's font, for a single character, or one of the paths above.
    public static UIElement Element(string icon, double size)
    {
        if (icon.Length == 1) return new FontIcon { Glyph = icon, FontSize = size };
        return new Viewbox { Width = size, Height = size, Child = new PathIcon { Data = Geometry(icon) } };
    }
}

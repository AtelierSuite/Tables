using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.System;

namespace Tables;

public sealed record FunctionEntry(string Name, string Category, string Syntax, string Example)
{
    public string Summary => FunctionCatalog.Summary(Name);
}

/// The function reference: every function's syntax and example, and its summary in the app's language.
public static class FunctionCatalog
{
    static readonly Dictionary<string, string> summaries = Read<Dictionary<string, string>>(Path.Combine("Strings", $"functions-{Loc.Language}.json"))
        ?? Read<Dictionary<string, string>>(Path.Combine("Strings", "functions-en.json")) ?? new();

    public static readonly IReadOnlyList<FunctionEntry> All =
        Read<List<FunctionEntry>>("FunctionReference.json", new JsonSerializerOptions { PropertyNameCaseInsensitive = true }) ?? new();

    static readonly Dictionary<string, FunctionEntry> byName = All.ToDictionary(entry => entry.Name);

    static T? Read<T>(string path, JsonSerializerOptions? options = null) where T : class
    {
        try
        {
            return JsonSerializer.Deserialize<T>(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, path)), options);
        }
        catch
        {
            return null;
        }
    }

    public static string Summary(string name) => summaries.GetValueOrDefault(name, "");

    public static FunctionEntry? Find(string name) => byName.GetValueOrDefault(name.ToUpperInvariant());

    public static List<FunctionEntry> Matching(string query, string? category = null)
    {
        var text = query.Trim();
        return All.Where(entry => (category == null || entry.Category == category)
                && (text.Length == 0 || entry.Name.Contains(text, StringComparison.OrdinalIgnoreCase)
                    || entry.Summary.Contains(text, StringComparison.CurrentCultureIgnoreCase)))
            .OrderByDescending(entry => entry.Name.StartsWith(text, StringComparison.OrdinalIgnoreCase))
            .ThenBy(entry => entry.Name, StringComparer.Ordinal).ToList();
    }
}

/// Completes function names as a formula is typed into a text box, and shows the syntax of the call being written.
public sealed class FormulaAssist
{
    const int Limit = 8;
    readonly TextBox box;
    readonly Popup popup = new() { IsLightDismissEnabled = false };
    readonly StackPanel list = new();
    readonly Border frame;
    List<FunctionEntry> matches = new();
    int selected;
    int tokenStart;
    bool dismissed;

    public FormulaAssist(TextBox box)
    {
        this.box = box;
        frame = new Border
        {
            Child = list, Padding = new Thickness(4), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), MinWidth = 260, MaxWidth = 460,
            Background = (Brush)Application.Current.Resources["AcrylicBackgroundFillColorDefaultBrush"],
            BorderBrush = (Brush)Application.Current.Resources["SurfaceStrokeColorFlyoutBrush"],
        };
        popup.Child = frame;
        box.TextChanged += (_, _) => { dismissed = false; Update(); };
        box.SelectionChanged += (_, _) => Update();
        box.LostFocus += (_, _) => Hide();
        box.ActualThemeChanged += (_, _) => Hide();
    }

    public bool IsOpen => popup.IsOpen && matches.Count > 0;

    public void Hide()
    {
        popup.IsOpen = false;
        matches = new();
    }

    /// True when the key was the list's: the arrows through it, Tab to take a name, Escape to put it away.
    public bool HandleKey(VirtualKey key)
    {
        if (!IsOpen) return false;
        switch (key)
        {
            case VirtualKey.Down: selected = (selected + 1) % matches.Count; Show(); return true;
            case VirtualKey.Up: selected = (selected + matches.Count - 1) % matches.Count; Show(); return true;
            case VirtualKey.Tab: Accept(matches[selected]); return true;
            case VirtualKey.Escape: dismissed = true; Hide(); return true;
            default: return false;
        }
    }

    void Accept(FunctionEntry entry)
    {
        var caret = box.SelectionStart;
        var text = box.Text;
        var insert = entry.Name + "(";
        box.Text = text[..tokenStart] + insert + text[Math.Min(caret, text.Length)..];
        box.SelectionStart = tokenStart + insert.Length;
    }

    void Update()
    {
        var text = box.Text;
        var caret = Math.Min(box.SelectionStart, text.Length);
        if (dismissed || box.FocusState == FocusState.Unfocused || box.SelectionLength > 0 || !text.StartsWith('=') || InsideText(text, caret))
        {
            Hide();
            return;
        }
        var start = caret;
        while (start > 1 && (char.IsLetterOrDigit(text[start - 1]) || text[start - 1] is '.' or '_')) start--;
        var token = text[start..caret];
        var ends = caret == text.Length || !(char.IsLetterOrDigit(text[caret]) || text[caret] is '(' or '.' or '_');
        if (token.Length > 0 && char.IsLetter(token[0]) && ends && text[start - 1] is not ('!' or '$' or ':' or '\''))
        {
            var found = FunctionCatalog.All.Where(entry => entry.Name.StartsWith(token, StringComparison.OrdinalIgnoreCase)).Take(Limit).ToList();
            if (found.Count > 0)
            {
                if (!found.Select(entry => entry.Name).SequenceEqual(matches.Select(entry => entry.Name))) selected = 0;
                matches = found;
                tokenStart = start;
                Show();
                return;
            }
        }
        matches = new();
        if (Call(text, caret) is { } call && FunctionCatalog.Find(call) is { } entry)
        {
            list.Children.Clear();
            list.Children.Add(Row(entry.Syntax, entry.Summary, false));
            Place();
        }
        else
        {
            popup.IsOpen = false;
        }
    }

    static bool InsideText(string text, int caret) => text.Take(caret).Count(character => character == '"') % 2 == 1;

    /// The name of the innermost call the caret stands inside.
    static string? Call(string text, int caret)
    {
        var depth = 0;
        var quoted = false;
        for (var index = caret - 1; index > 0; index--)
        {
            var character = text[index];
            if (character == '"') quoted = !quoted;
            if (quoted) continue;
            if (character == ')') depth++;
            if (character != '(') continue;
            if (depth > 0) { depth--; continue; }
            var start = index;
            while (start > 1 && (char.IsLetterOrDigit(text[start - 1]) || text[start - 1] is '.' or '_')) start--;
            return start < index ? text[start..index] : null;
        }
        return null;
    }

    Border Row(string title, string detail, bool chosen)
    {
        var panel = new StackPanel { Spacing = 1 };
        panel.Children.Add(new TextBlock { Text = title, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
        if (detail.Length > 0)
        {
            panel.Children.Add(new TextBlock
            {
                Text = detail, FontSize = 12, TextWrapping = TextWrapping.Wrap, MaxLines = 2, TextTrimming = TextTrimming.CharacterEllipsis,
                Foreground = (Brush)Application.Current.Resources["TextFillColorSecondaryBrush"],
            });
        }
        return new Border
        {
            Child = panel, Padding = new Thickness(8, 5, 8, 5), CornerRadius = new CornerRadius(5),
            Background = chosen ? (Brush)Application.Current.Resources["SubtleFillColorSecondaryBrush"] : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
        };
    }

    void Show()
    {
        list.Children.Clear();
        for (var index = 0; index < matches.Count; index++)
        {
            var entry = matches[index];
            var row = Row(entry.Name, index == selected ? entry.Summary : "", index == selected);
            row.PointerPressed += (_, e) => { Accept(entry); e.Handled = true; };
            list.Children.Add(row);
        }
        Place();
    }

    void Place()
    {
        if (box.XamlRoot == null) return;
        popup.XamlRoot = box.XamlRoot;
        frame.RequestedTheme = box.ActualTheme;
        var origin = box.TransformToVisual(null).TransformPoint(new Point(0, box.ActualHeight + 4));
        frame.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        var size = box.XamlRoot.Size;
        var height = frame.DesiredSize.Height;
        popup.HorizontalOffset = Math.Max(Math.Min(origin.X, size.Width - frame.DesiredSize.Width - 8), 4);
        popup.VerticalOffset = origin.Y + height > size.Height - 4 && origin.Y - box.ActualHeight - 8 - height > 0 ? origin.Y - box.ActualHeight - 8 - height : origin.Y;
        popup.IsOpen = true;
    }
}

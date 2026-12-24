using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.UI.Dispatching;

namespace Tables.Engine;

public sealed class EngineResult
{
    public bool Ok;
    public string? Error;
    public JsonElement Result;
    public byte[]? Payload;
    public EngineState? State;
}

/// The Swift engine (TablesCore.dll, built from Engine/TablesBridge), driven with
/// the same JSON requests the web app sends its worker.
public sealed unsafe class EngineClient
{
    const string Library = "TablesCore";

    [DllImport(Library)] static extern int tables_call(byte* request, int requestLength, byte* input, int inputLength);
    [DllImport(Library)] static extern IntPtr tables_response_pointer();
    [DllImport(Library)] static extern int tables_response_length();
    [DllImport(Library)] static extern IntPtr tables_payload_pointer();
    [DllImport(Library)] static extern int tables_payload_length();

    readonly BlockingCollection<Action> queue = new();
    readonly DispatcherQueue ui;

    public EngineState? State { get; private set; }
    public event Action<EngineState>? StateChanged;

    public EngineClient(DispatcherQueue ui)
    {
        this.ui = ui;
        // Formula evaluation recurses once per cell in a chain of references.
        var thread = new Thread(Run, 256 * 1024 * 1024) { IsBackground = true, Name = "Tables engine" };
        thread.Start();
    }

    void Run()
    {
        foreach (var work in queue.GetConsumingEnumerable()) work();
    }

    public Task<EngineResult> Call(string command, JsonObject? arguments = null, byte[]? payload = null, bool quiet = false)
    {
        var request = arguments ?? new JsonObject();
        request["cmd"] = command;
        var json = Encoding.UTF8.GetBytes(request.ToJsonString());
        var completion = new TaskCompletionSource<EngineResult>();
        queue.Add(() =>
        {
            EngineResult result;
            try
            {
                result = Invoke(json, payload);
            }
            catch (Exception error)
            {
                result = new EngineResult { Ok = false, Error = error.Message };
            }
            ui.TryEnqueue(() =>
            {
                if (result.State != null && !quiet)
                {
                    State = result.State;
                    StateChanged?.Invoke(result.State);
                }
                completion.SetResult(result);
            });
        });
        return completion.Task;
    }

    static EngineResult Invoke(byte[] request, byte[]? payload)
    {
        fixed (byte* requestPointer = request)
        fixed (byte* payloadPointer = payload)
        {
            tables_call(requestPointer, request.Length, payloadPointer, payload?.Length ?? 0);
        }
        var response = new byte[tables_response_length()];
        Marshal.Copy(tables_response_pointer(), response, 0, response.Length);
        using var document = JsonDocument.Parse(response);
        var root = document.RootElement;
        var result = new EngineResult { Ok = root.GetProperty("ok").GetBoolean() };
        if (root.TryGetProperty("error", out var error)) result.Error = error.GetString();
        if (root.TryGetProperty("result", out var value)) result.Result = value.Clone();
        if (root.TryGetProperty("state", out var state)) result.State = EngineState.Parse(state);
        var payloadLength = tables_payload_length();
        if (payloadLength > 0)
        {
            result.Payload = new byte[payloadLength];
            Marshal.Copy(tables_payload_pointer(), result.Payload, 0, payloadLength);
        }
        return result;
    }
}

public readonly record struct CellRange(int Row1, int Column1, int Row2, int Column2)
{
    public int Top => Math.Min(Row1, Row2);
    public int Bottom => Math.Max(Row1, Row2);
    public int Left => Math.Min(Column1, Column2);
    public int Right => Math.Max(Column1, Column2);

    public static CellRange Parse(JsonElement array) =>
        new(array[0].GetInt32(), array[1].GetInt32(), array[2].GetInt32(), array[3].GetInt32());
}

public sealed class EngineState
{
    public string Sheet = "";
    public CellRange Selection;
    public List<CellRange> Ranges = new();
    public int ActiveRow, ActiveColumn;
    public int AnchorRow, AnchorColumn;
    public string Name = "";
    public string EditText = "";
    public bool Bold, Italic, Underline, Strike, Wrap, Checkbox;
    public string HorizontalAlignment = "automatic";
    public string VerticalAlignment = "bottom";
    public string? TextColor, Fill;
    public int Indent, Rotation;
    public double FontSize = 11;
    public double? TextInset;
    public string? FontName;
    public string NumberFormat = "";
    public int Count, Numbers;
    public double Sum, Average;
    public bool CanUndo, CanRedo, CanMerge, CanUnmerge, Dirty;
    public int ContentVersion, LayoutVersion;
    public string? Message;
    public bool HasLink, IsLinked, SheetProtected, WorkbookLocked, HasFilter, Filtering, DropDown, HasValidation, GridLines = true, Headings = true, Zeros = true, Formulas;
    public string? Comment;

    public static EngineState Parse(JsonElement e)
    {
        var state = new EngineState
        {
            Sheet = e.GetProperty("sheet").GetString() ?? "",
            Selection = CellRange.Parse(e.GetProperty("selection")),
            Name = e.GetProperty("name").GetString() ?? "",
            EditText = e.GetProperty("editText").GetString() ?? "",
            CanUndo = e.GetProperty("canUndo").GetBoolean(),
            CanRedo = e.GetProperty("canRedo").GetBoolean(),
            CanMerge = e.GetProperty("canMerge").GetBoolean(),
            CanUnmerge = e.GetProperty("canUnmerge").GetBoolean(),
            Dirty = e.GetProperty("dirty").GetBoolean(),
        };
        foreach (var range in e.GetProperty("ranges").EnumerateArray()) state.Ranges.Add(CellRange.Parse(range));
        var active = e.GetProperty("active");
        state.ActiveRow = active[0].GetInt32();
        state.ActiveColumn = active[1].GetInt32();
        var anchor = e.GetProperty("anchor");
        state.AnchorRow = anchor[0].GetInt32();
        state.AnchorColumn = anchor[1].GetInt32();
        var style = e.GetProperty("style");
        state.Bold = style.GetProperty("bold").GetBoolean();
        state.Italic = style.GetProperty("italic").GetBoolean();
        state.Underline = style.GetProperty("underline").GetBoolean();
        state.Strike = style.GetProperty("strike").GetBoolean();
        state.Wrap = style.GetProperty("wrap").GetBoolean();
        state.HorizontalAlignment = style.GetProperty("h").GetString() ?? "automatic";
        state.VerticalAlignment = style.GetProperty("v").GetString() ?? "bottom";
        state.Indent = style.GetProperty("indent").GetInt32();
        if (style.TryGetProperty("inset", out var textInset) && textInset.ValueKind == JsonValueKind.Number) state.TextInset = textInset.GetDouble();
        if (style.TryGetProperty("checkbox", out var checkbox)) state.Checkbox = checkbox.ValueKind == JsonValueKind.True;
        if (style.TryGetProperty("rotation", out var rotation)) state.Rotation = rotation.GetInt32();
        if (style.TryGetProperty("textColor", out var textColor) && textColor.ValueKind == JsonValueKind.String) state.TextColor = textColor.GetString();
        if (style.TryGetProperty("fill", out var fill) && fill.ValueKind == JsonValueKind.String) state.Fill = fill.GetString();
        state.FontSize = style.GetProperty("fontSize").GetDouble();
        state.NumberFormat = style.GetProperty("numberFormat").GetString() ?? "";
        if (style.TryGetProperty("fontName", out var font) && font.ValueKind == JsonValueKind.String) state.FontName = font.GetString();
        var status = e.GetProperty("status");
        state.Count = status.GetProperty("count").GetInt32();
        state.Numbers = status.GetProperty("numbers").GetInt32();
        state.Sum = status.GetProperty("sum").GetDouble();
        state.Average = status.GetProperty("average").GetDouble();
        var versions = e.GetProperty("versions");
        state.ContentVersion = versions.GetProperty("content").GetInt32();
        state.LayoutVersion = versions.GetProperty("layout").GetInt32();
        if (e.TryGetProperty("message", out var message)) state.Message = message.GetString();
        if (e.TryGetProperty("flags", out var flags))
        {
            bool On(string key) => flags.TryGetProperty(key, out var flag) && flag.ValueKind == JsonValueKind.True;
            state.HasLink = On("link");
            state.IsLinked = On("linked");
            state.SheetProtected = On("sheetProtected");
            state.WorkbookLocked = On("workbookLocked");
            state.HasFilter = On("filter");
            state.Filtering = On("filtering");
            state.DropDown = On("dropDown");
            state.HasValidation = On("validation");
            state.GridLines = On("gridLines");
            state.Headings = On("headings");
            state.Zeros = On("zeros");
            state.Formulas = On("formulas");
            if (flags.TryGetProperty("comment", out var comment) && comment.ValueKind == JsonValueKind.String) state.Comment = comment.GetString();
        }
        return state;
    }
}

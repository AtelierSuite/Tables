// Smoke tests for the WebAssembly engine, run with Node's built-ins only:
//
//   node Web/engine/tests/smoke.mjs [file.xlsx|file.numbers|file.csv ...]
//
// Loads build/tables-engine.wasm through the same engine.js the app uses,
// edits a workbook, saves and reopens it, and opens any files given.

import { readFile } from "node:fs/promises";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { strict as assert } from "node:assert";
import { Engine } from "../engine.js";

const web = new URL("../../", import.meta.url);
const engine = await Engine.load(readFile(fileURLToPath(new URL("build/tables-engine.wasm", web))));
const strings = JSON.parse(await readFile(fileURLToPath(new URL("build/strings/app-en.json", web)), "utf8"));

let failures = 0;
function test(name, body) {
  try {
    body();
    console.log(`✔ ${name}`);
  } catch (error) {
    failures++;
    console.log(`✘ ${name}\n  ${error.message}`);
  }
}

function call(cmd, args = {}, payload) {
  const { response, payload: output } = engine.call({ cmd, ...args }, payload);
  assert.ok(response.ok, `${cmd} failed: ${response.error}`);
  return { result: response.result, state: response.state, payload: output };
}

const texts = () => call("render", { x: 0, y: 0, w: 2000, h: 2000 }).result.ops.filter((op) => op.k === "text");

test("starts with the strings loaded", () => {
  call("init", { strings });
  const { result } = call("new", { name: "Smoke" });
  assert.deepEqual(result.sheets.map((sheet) => sheet.name), ["Sheet 1"]);
});

test("rejects a malformed Numbers folder before replacing the active workbook", () => {
  for (const part of [{ path: "../Index.zip", size: 1 }, { path: "Index.zip", size: 2 }]) {
    const { response } = engine.call({ cmd: "open", name: "Bad.numbers", parts: [part] }, new Uint8Array([1]));
    assert.equal(response.ok, false);
    assert.equal(call("info").result.fileName, "Smoke");
  }
});

test("calculates formulas as cells are entered", () => {
  call("commit", { row: 0, column: 0, text: "10" });
  call("commit", { row: 1, column: 0, text: "32" });
  call("commit", { row: 2, column: 0, text: "=SUM(A1:A2)" });
  call("commit", { row: 3, column: 0, text: "=A3/0" });
  const shown = texts().map((op) => op.t);
  assert.ok(shown.includes("42"), `expected 42 in ${shown}`);
  assert.ok(shown.includes("#DIV/0!"), `expected #DIV/0! in ${shown}`);
});

test("undoes and redoes", () => {
  call("commit", { row: 0, column: 0, text: "11" });
  assert.ok(texts().some((op) => op.t === "43"));
  call("undo");
  assert.ok(texts().some((op) => op.t === "42"));
  call("redo");
  assert.ok(texts().some((op) => op.t === "43"));
});

test("formats the selection", () => {
  call("selectRange", { row: 0, column: 0, endRow: 2, endColumn: 0 });
  call("style", { toggle: "bold" });
  call("border", { preset: "outside" });
  const { state } = call("state");
  assert.equal(state.style.bold, true);
  assert.equal(state.status.sum, 11 + 32 + 43);
  assert.ok(call("render", { x: 0, y: 0, w: 500, h: 500 }).result.ops.some((op) => op.k === "line"));
});

test("pastes plain text into the formatting already there", () => {
  call("selectRange", { row: 1, column: 0, endRow: 1, endColumn: 0 });
  call("paste", { text: "32" });
  const { state } = call("state");
  assert.equal(state.style.bold, true);
  assert.equal(state.editText, "32");
});

test("snaps gridlines and borders to device pixels at a fractional zoom", () => {
  // 80% on a 2× screen: a sheet point is 1.6 pixels, and a 72-point column 115.2.
  const scale = 1.6;
  const ops = call("render", { x: 0, y: 0, w: 500, h: 500, scale }).result.ops;
  const whole = (value) => Math.abs(value * scale - Math.round(value * scale)) < 1e-6;
  const lines = ops.filter((op) => op.k === "grid" || op.k === "line");
  assert.ok(lines.some((op) => op.k === "line"), "expected the borders drawn earlier");
  for (const op of lines) {
    const width = op.w * scale;
    assert.ok(width >= 1 && whole(op.w), `a ${width}-pixel-wide line`);
    for (let i = 0; i + 3 < op.p.length; i += 4) {
      // Across the line, its sides fall on pixel boundaries.
      const across = op.p[i] === op.p[i + 2] ? op.p[i] : op.p[i + 1];
      assert.ok(whole(across - op.w / 2), `a line's side at ${(across - op.w / 2) * scale} pixels`);
    }
  }
  for (const op of ops.filter((op) => op.k === "fill")) {
    assert.ok(op.r.every(whole), `a fill at ${op.r.map((v) => v * scale)} pixels`);
  }
});

test("inserts rows and keeps formulas pointing at their cells", () => {
  call("select", { row: 0, column: 0 });
  call("insertRows", { above: true });
  call("select", { row: 3, column: 0 });
  assert.equal(call("state").state.editText, "=SUM(A2:A3)");
});

test("inserts and deletes cells, shifting their neighbours", () => {
  call("select", { row: 1, column: 0 });
  const before = texts().map((op) => op.t).join("|");
  call("insertCells", { shift: "vertical" });
  assert.equal(call("state").state.editText, "");
  call("select", { row: 2, column: 0 });
  assert.equal(call("state").state.editText, "11");
  call("select", { row: 1, column: 0 });
  call("deleteCells", { shift: "vertical" });
  assert.equal(texts().map((op) => op.t).join("|"), before);
});

test("turns the reference at the caret absolute", () => {
  assert.deepEqual(call("cycleReference", { text: "=A1+B2", caret: 3 }).result, { text: "=$A$1+B2", caret: 5 });
  assert.equal(call("cycleReference", { text: "total", caret: 2 }).result, undefined);
});

test("saves as XLSX and reopens", () => {
  const { payload, result } = call("save", { format: "xlsx" });
  assert.equal(result.fileName, "Smoke.xlsx");
  assert.ok(payload.length > 1000);
  call("open", { name: "Smoke.xlsx" }, payload);
  assert.ok(texts().some((op) => op.t === "43" && op.b), "bold total survives the round trip");
});

test("keeps recovered and newer edits dirty until their own write succeeds", () => {
  const { payload } = call("save", { keep: true });
  call("open", { name: "Draft.xlsx", draft: true }, payload);
  assert.equal(call("state").state.dirty, true);
  const first = call("save", { keep: true }).result;
  call("commit", { row: 10, column: 0, text: "new" });
  assert.equal(call("markSaved", first).state.dirty, true);
  const latest = call("save", { keep: true }).result;
  assert.equal(call("markSaved", latest).state.dirty, false);
});

test("saves and reads CSV", () => {
  const { payload } = call("save", { format: "csv", keep: true });
  const csv = new TextDecoder().decode(payload);
  assert.match(csv, /11,*\r?\n32,*\r?\n43/);
  call("open", { name: "data.csv" }, new TextEncoder().encode("a,b\n1,2\n"));
  assert.deepEqual(texts().map((op) => op.t), ["a", "b", "1", "2"]);
});

test("reorders sheets", () => {
  call("new", { name: "Order" });
  call("addSheet");
  call("addSheet");
  const before = call("info").result.sheets.map((sheet) => sheet.id);
  call("moveSheet", { id: before[2], index: 0 });
  assert.deepEqual(call("info").result.sheets.map((sheet) => sheet.id), [before[2], before[0], before[1]]);
});

test("jumps to the edge of the data", () => {
  call("new", { name: "Edge" });
  for (const row of [0, 1, 2, 6]) call("commit", { row, column: 0, text: String(row) });
  call("select", { row: 0, column: 0 });
  call("move", { dir: "down", edge: true });
  assert.equal(call("state").state.selection[0], 2);
  call("move", { dir: "down", edge: true });
  assert.equal(call("state").state.selection[0], 6);
});

test("lays tables out together on a canvas", () => {
  const { result: opened } = call("new", { name: "Canvas" });
  const first = opened.sheets[0].id;
  call("commit", { row: 0, column: 0, text: "first" });
  call("addTable");
  call("commit", { row: 0, column: 0, text: "second" });
  let { result: info } = call("info");
  assert.equal(info.canvases.length, 1);
  const [canvas] = info.canvases;
  assert.equal(canvas.tables[0].id, first);
  const second = canvas.tables[1].id;
  assert.ok(canvas.tables[1].y > canvas.tables[0].y, "the new table goes below");
  // Any table draws, not just the active one.
  const drawn = (id) => call("render", { id, x: 0, y: 0, w: 500, h: 200 }).result.ops.filter((op) => op.k === "text").map((op) => op.t);
  assert.deepEqual(drawn(first), ["first"]);
  assert.deepEqual(drawn(second), ["second"]);
  assert.equal(call("layout", { id: first }).result.sheet, first);
  call("moveTable", { id: second, x: 400, y: 66 });
  call("showTableName", { id: first, shown: false });
  call("renameTable", { id: second, name: "Totals" });
  call("renameCanvas", { id: first, name: "Summary" });
  info = call("info").result;
  assert.equal(info.canvases[0].name, "Summary");
  assert.deepEqual([info.canvases[0].tables[1].x, info.canvases[0].tables[1].y], [400, 66]);
  assert.equal(info.canvases[0].tables[0].showsName, false);
  assert.equal(info.canvases[0].tables[1].name, "Totals");
  // The layout survives a save, and moving a table can be undone.
  const { payload } = call("save", { format: "xlsx" });
  info = call("open", { name: "Canvas.xlsx" }, payload).result;
  assert.equal(info.canvases[0].name, "Summary");
  assert.equal(info.canvases[0].tables[1].x, 400);
  const id = info.canvases[0].tables[1].id;
  call("moveTable", { id, x: 40, y: 400 });
  call("undo");
  assert.equal(call("info").result.canvases[0].tables[1].x, 400);
  call("removeFromCanvas", { id });
  assert.equal(call("info").result.canvases.length, 0);
});

test("pastes an HTML table with its formatting, and values or formatting alone", () => {
  call("new", { name: "Paste" });
  call("selectRange", { row: 0, column: 0, endRow: 0, endColumn: 0 });
  call("paste", { text: "7\tx", html: '<table><tr><td style="font-weight:bold">7</td><td>x</td></tr></table>' });
  call("selectRange", { row: 0, column: 0, endRow: 0, endColumn: 0 });
  let { state } = call("state");
  assert.equal(state.style.bold, true);
  assert.equal(state.editText, "7");
  call("commit", { row: 1, column: 0, text: "=A1*2" });
  call("selectRange", { row: 0, column: 0, endRow: 1, endColumn: 0 });
  const copied = call("copy").result;
  assert.ok(copied.html.startsWith("<table>"), copied.html);
  call("selectRange", { row: 0, column: 2, endRow: 0, endColumn: 2 });
  call("paste", { text: copied.text, part: "values" });
  call("selectRange", { row: 1, column: 2, endRow: 1, endColumn: 2 });
  state = call("state").state;
  assert.equal(state.editText, "14");
  call("selectRange", { row: 0, column: 2, endRow: 0, endColumn: 2 });
  assert.equal(call("state").state.style.bold, false);
  call("selectRange", { row: 0, column: 0, endRow: 0, endColumn: 0 });
  call("copyFormat");
  call("selectRange", { row: 0, column: 2, endRow: 1, endColumn: 2 });
  call("pasteFormat");
  assert.equal(call("state").state.style.bold, true);
});

test("finishes typing from the column and flash fills from an example", () => {
  call("new", { name: "Fill" });
  call("commit", { row: 0, column: 0, text: "Mori Aiko" });
  call("commit", { row: 1, column: 0, text: "Sato Ken" });
  assert.equal(call("completion", { row: 2, column: 0, text: "Mo" }).result.suffix, "ri Aiko");
  assert.equal(call("completion", { row: 2, column: 0, text: "x" }).result, undefined);
  call("commit", { row: 0, column: 1, text: "Mori" });
  call("selectRange", { row: 1, column: 1, endRow: 1, endColumn: 1 });
  call("flashFill");
  assert.equal(call("state").state.editText, "Sato");
  call("selectRange", { row: 0, column: 3, endRow: 0, endColumn: 3 });
  const { response } = engine.call({ cmd: "flashFill" });
  assert.equal(response.ok, false);
});

test("describes the cells around the active one for the accessible grid", () => {
  call("new", { name: "Read" });
  call("commit", { row: 0, column: 0, text: "Total" });
  call("commit", { row: 1, column: 0, text: "=1+2" });
  call("selectRange", { row: 1, column: 0, endRow: 1, endColumn: 0 });
  const { result } = call("cellTexts");
  assert.equal(result.row, 0);
  assert.equal(result.names[0], "A");
  assert.equal(result.rows[0].texts[0], "Total");
  assert.equal(result.rows[1].texts[0], "3");
  assert.equal(result.formula, "=1+2");
  assert.equal(result.columns[0], 0);
  assert.equal(result.rows[1].formulas[0], "=1+2");
  assert.equal(result.rows[0].formulas[0], "");
});

test("cuts only the cells copied to the clipboard", () => {
  call("new", { name: "Cut" });
  call("commit", { row: 0, column: 0, text: "first" });
  call("commit", { row: 1, column: 0, text: "second" });
  call("select", { row: 0, column: 0 });
  const { origin } = call("copy").result;
  call("select", { row: 1, column: 0 });
  assert.equal(call("cut", { origin }).result, false);
  assert.equal(call("state").state.editText, "second");
  call("select", { row: 0, column: 0 });
  call("cut", { origin });
  assert.equal(call("state").state.editText, "");
});

test("prints shapes past the last populated cell", () => {
  call("new", { name: "Drawing" });
  const layout = () => call("printLayout", { paperWidth: 500, paperHeight: 500 }).result;
  const before = layout().pages.length;
  const { object } = call("addShape", { kind: "ellipse", x: 20, y: 850, w: 100, h: 80 }).result;
  const printed = layout();
  assert.ok(printed.pages.length > before);
  assert.equal(printed.drawings[0].id, object);
  assert.deepEqual(printed.drawings[0].frame, [20, 850, 100, 80]);
});

test("charts the selection, reads the chart's data back and keeps it through a save", () => {
  call("new", { name: "Chart" });
  const rows = [["Month", "North", "South"], ["Jan", "12", "7"], ["Feb", "15", "9"], ["Mar", "9", "14"]];
  rows.forEach((row, r) => row.forEach((text, c) => call("commit", { row: r, column: c, text })));
  call("selectRange", { row: 0, column: 0, endRow: 3, endColumn: 2 });
  const { result: added } = call("addChart", { kind: "column" });
  let chart = call("charts").result.charts[0];
  assert.equal(chart.id, added.chart);
  const printed = call("printLayout", { paperWidth: 612, paperHeight: 792 }).result;
  assert.equal(printed.drawings[0].id, chart.id);
  assert.deepEqual(printed.drawings[0].frame, chart.frame);
  assert.deepEqual(chart.categories, ["Jan", "Feb", "Mar"]);
  assert.deepEqual(chart.series.map((series) => series.name), ["North", "South"]);
  assert.deepEqual(chart.series[1].values, [7, 9, 14]);
  call("commit", { row: 1, column: 1, text: "20" });
  call("updateChart", { chart: chart.id, kind: "line", title: "Sales", legend: "r" });
  call("placeChart", { chart: chart.id, x: 400, y: 20, w: 300, h: 200 });
  chart = call("charts").result.charts[0];
  assert.equal(chart.kind, "line");
  assert.equal(chart.title, "Sales");
  assert.equal(chart.legend, "r");
  assert.equal(chart.series[0].values[0], 20);
  assert.deepEqual(chart.frame.map(Math.round), [400, 20, 300, 200]);
  const { payload } = call("save", { format: "xlsx", keep: true });
  call("open", { name: "Chart.xlsx" }, payload);
  assert.equal(call("charts").result.charts[0].title, "Sales");
  call("deleteChart", { chart: call("charts").result.charts[0].id });
  assert.equal(call("charts").result.charts.length, 0);
  call("select", { row: 10, column: 0 });
  assert.equal(engine.call({ cmd: "addChart", kind: "pie" }).response.ok, false);
});

test("keeps PivotTable values on rows through layout edits and a save", () => {
  call("new", { name: "Pivot.xlsx" });
  const rows = [["Region", "Amount"], ["East", "10"], ["West", "5"], ["East", "7"]];
  rows.forEach((pair, row) => pair.forEach((text, column) => call("commit", { row, column, text })));
  call("select", { row: 0, column: 0 });
  const { result: pivot } = call("pivotBegin");
  const values = [{ field: 1, aggregation: "sum" }, { field: 1, aggregation: "count" }];
  const layout = { id: pivot.id, rows: [0], columns: [], filters: [], values };
  call("pivotApply", { ...layout, valuesOnRows: true });
  call("pivotApply", { ...layout, rowTotals: false });
  const { payload } = call("save", { format: "xlsx" });
  const { result } = call("open", { name: "Pivot.xlsx" }, payload);
  call("selectSheet", { id: result.sheets[1].id });
  call("select", { row: 2, column: 0 });
  const again = call("pivotBegin").result;
  assert.equal(again.valuesOnRows, true);
  assert.equal(again.rowTotals, false);
  const cells = call("cellTexts").result.rows;
  assert.deepEqual(cells.slice(3, 7).map((r) => r.texts[2]), ["17", "2", "5", "1"]);
});

test("keeps the Values field above other row and column fields when editing a PivotTable", () => {
  call("new", { name: "Measures.xlsx" });
  const rows = [["Region", "Amount"], ["East", "10"], ["West", "5"], ["East", "7"]];
  rows.forEach((pair, row) => pair.forEach((text, column) => call("commit", { row, column, text })));
  call("select", { row: 0, column: 0 });
  const { id } = call("pivotBegin").result;
  const values = [{ field: 1, aggregation: "sum" }, { field: 1, aggregation: "count" }];
  for (const onRows of [true, false]) {
    const layout = { id, rows: onRows ? [0] : [], columns: onRows ? [] : [0], filters: [], values };
    call("pivotApply", { ...layout, valuesOnRows: onRows, valuesPosition: 0 });
    call("pivotApply", { ...layout, rowTotals: false });
    call("pivotRefresh", { id });
    const pivot = call("pivotBegin").result;
    assert.equal(pivot.valuesPosition, 0);
    assert.deepEqual(onRows ? pivot.rows : pivot.columns, [-2, 0]);
    const cells = call("cellTexts").result.rows;
    if (onRows) {
      assert.deepEqual(cells[2].texts.slice(0, 2), ["Values", "Row Labels"]);
      assert.equal(cells[7].texts[1], "Grand Total");
    }
    const numbers = onRows ? cells.slice(3, 7).map((r) => r.texts[2]) : cells[5].texts.slice(1, 5);
    assert.deepEqual(numbers, ["17", "5", "2", "1"]);
  }
});

test("keeps Numbers comments and replies on the right cell through moves and saves", () => {
  call("new", { name: "Thread.xlsx" });
  call("select", { row: 3, column: 1 });
  call("addComment", { text: "Question", author: "Sam", note: true });
  const { result, payload } = call("exportNumbersSheet");
  const open = (bytes) => call("open", { name: result.fileName }, bytes).result;
  const info = open(payload);
  assert.equal(info.allowsComments, true);
  assert.equal(info.allowsNotes, false);
  const messages = () => call("commentInfo").result?.entries.map((entry) => entry.text);
  call("select", { row: 3, column: 1 });
  assert.deepEqual(messages(), ["Question"]);
  call("replyComment", { author: "Kai", text: "回答" });
  call("insertRows", { above: true });
  open(call("save").payload);
  call("select", { row: 4, column: 1 });
  assert.deepEqual(messages(), ["Question", "回答"]);
  call("deleteComments");
  assert.equal(messages(), undefined);
  call("undo");
  assert.deepEqual(messages(), ["Question", "回答"]);
  call("redo");
  call("select", { row: 0, column: 0 });
  call("addComment", { text: "Next", author: "Sam", note: false });
  open(call("save").payload);
  call("select", { row: 0, column: 0 });
  assert.deepEqual(messages(), ["Next"]);
  call("select", { row: 4, column: 1 });
  assert.equal(messages(), undefined);
});

test("adds editable Numbers sheets, undoes additions and saves references in both directions", () => {
  call("new", { name: "Base.xlsx" });
  call("commit", { row: 0, column: 0, text: "4" });
  const { result, payload } = call("exportNumbersSheet");
  const open = bytes => call("open", { name: result.fileName }, bytes).result;
  const base = open(payload).sheets[0];
  call("renameSheet", { id: base.id, name: "Base" });
  call("addSheet");
  assert.equal(call("info").result.sheets.length, 2);
  call("undo");
  assert.equal(call("info").result.sheets.length, 1);
  call("redo");
  const added = call("info").result.sheets[1];
  call("renameSheet", { id: added.id, name: "More" });
  call("selectSheet", { id: added.id });
  assert.equal(call("info").result.allowsComments, true);
  call("commit", { row: 0, column: 0, text: "=Base!A1*3" });
  call("select", { row: 0, column: 0 });
  call("addComment", { text: "Tripled", author: "Pat", note: false });
  call("selectSheet", { id: base.id });
  call("commit", { row: 1, column: 0, text: "=More!A1+1" });
  const saved = open(call("save").payload);
  assert.deepEqual(saved.sheets.map(s => s.name), ["Base", "More"]);
  call("selectSheet", { id: saved.sheets[0].id });
  assert.equal(call("cellTexts").result.rows[1].texts[0], "13");
  call("commit", { row: 0, column: 0, text: "6" });
  const reopened = open(call("save").payload);
  call("selectSheet", { id: reopened.sheets[1].id });
  assert.equal(call("cellTexts").result.rows[0].texts[0], "18");
  call("select", { row: 0, column: 0 });
  assert.equal(call("commentInfo").result.entries[0].text, "Tripled");
  call("moveSheet", { id: reopened.sheets[1].id, index: 0 });
  const moved = open(call("save").payload);
  assert.deepEqual(moved.sheets.map(s => s.name), ["More", "Base"]);
  call("selectSheet", { id: moved.sheets[1].id });
  assert.equal(call("cellTexts").result.rows[1].texts[0], "19");
});

test("saves linked Numbers tables together and separates a middle table", () => {
  const first = call("new", { name: "Tables.xlsx" }).result.sheets[0];
  call("renameSheet", { id: first.id, name: "Budget" });
  call("commit", { row: 0, column: 0, text: "4" });
  call("addTable");
  call("commit", { row: 0, column: 0, text: "=Budget!A1*3" });
  const { result, payload } = call("exportNumbersWorkbook");
  const open = data => call("open", { name: result.fileName }, data).result;
  const saved = () => open(call("save").payload);
  const opened = open(payload);
  assert.ok(opened.allowsArrangingCanvases);
  assert.equal(opened.canvases[0].tables.length, 2);
  call("addTable");
  call("undo");
  assert.equal(call("info").result.sheets.length, 2);
  call("redo");
  const third = call("info").result.sheets[2];
  call("renameTable", { id: third.id, name: "Tax" });
  call("moveTable", { id: third.id, x: 80, y: 900 });
  const together = saved();
  assert.equal(together.canvases[0].tables[2].name, "Tax");
  assert.equal(together.canvases[0].tables[2].y, 900);
  call("removeFromCanvas", { id: together.sheets[1].id });
  const split = saved();
  assert.equal(split.canvases[0].tables.length, 2);
  call("selectSheet", { id: split.sheets[0].id });
  call("commit", { row: 0, column: 0, text: "7" });
  call("renameSheet", { id: split.sheets[2].id, name: "Totals" });
  call("placeSheet", { id: split.sheets[2].id, target: split.sheets[0].id });
  const joined = saved();
  assert.equal(joined.canvases[0].tables.length, 3);
  assert.equal(joined.canvases[0].tables[2].name, "Totals");
  call("selectSheet", { id: joined.sheets[2].id });
  assert.equal(call("cellTexts").result.rows[0].texts[0], "21");
  call("deleteSheet", { id: joined.sheets[0].id });
  assert.equal(call("info").result.sheets.length, 3);
  call("deleteSheet", { id: joined.sheets[1].id });
  const reduced = saved();
  assert.equal(reduced.canvases[0].tables.length, 2);
  call("selectSheet", { id: reduced.sheets[1].id });
  assert.equal(call("cellTexts").result.rows[0].texts[0], "21");
});

test("deletes independent Numbers sheets and protects sheets used by formulas", () => {
  call("new", { name: "Summary.xlsx" });
  call("addSheet");
  call("addSheet");
  const sheets = call("info").result.sheets;
  sheets.forEach(({ id }, index) => call("renameSheet", { id, name: ["Remove", "Input", "Total"][index] }));
  call("selectSheet", { id: sheets[1].id });
  call("commit", { row: 0, column: 0, text: "8" });
  call("selectSheet", { id: sheets[2].id });
  call("commit", { row: 0, column: 0, text: "=Input!A1*3" });
  const { result, payload } = call("exportNumbersWorkbook");
  const open = data => call("open", { name: result.fileName }, data).result.sheets;
  const original = open(payload);
  const names = () => call("info").result.sheets.map(s => s.name);
  call("selectSheet", { id: original[1].id });
  call("deleteSheet", { id: original[1].id });
  assert.deepEqual(names(), ["Remove", "Input", "Total"]);
  call("deleteSheet", { id: original[0].id });
  assert.deepEqual(names(), ["Input", "Total"]);
  call("undo");
  assert.deepEqual(names(), ["Remove", "Input", "Total"]);
  call("redo");
  assert.deepEqual(names(), ["Input", "Total"]);
  const saved = open(call("save").payload);
  assert.deepEqual(names(), ["Input", "Total"]);
  call("selectSheet", { id: saved[0].id });
  call("commit", { row: 0, column: 0, text: "9" });
  const reopened = open(call("save").payload);
  call("selectSheet", { id: reopened[1].id });
  assert.equal(call("cellTexts").result.rows[0].texts[0], "27");
});

test("exports all workbook sheets and keeps cross-sheet calculations live", () => {
  call("new", { name: "Rates.xlsx" });
  call("addSheet");
  call("addSheet");
  const original = call("info").result;
  const names = ["Summary", "Source Data", "Rates"];
  original.sheets.forEach(({ id }, i) => call("renameSheet", { id, name: names[i] }));
  const set = (sheet, text) => {
    call("selectSheet", { id: original.sheets[sheet].id });
    call("commit", { row: 0, column: 0, text });
  };
  set(2, "6");
  set(1, "7");
  set(0, "='Source Data'!A1*Rates!A1");
  const excel = call("save", { format: "xlsx" }).payload;
  call("open", { name: "Rates.xlsx" }, excel);
  const { result, payload } = call("exportNumbersWorkbook");
  assert.equal(call("info").result.fileName, "Rates.xlsx");
  assert.equal(result.fileName, "Rates.numbers");
  const opened = call("open", { name: result.fileName }, payload).result;
  assert.deepEqual(opened.sheets.map((s) => s.name), names);
  call("selectSheet", { id: opened.sheets[2].id });
  call("commit", { row: 0, column: 0, text: "10" });
  const saved = call("save").payload;
  const reopened = call("open", { name: result.fileName }, saved).result;
  call("selectSheet", { id: reopened.sheets[0].id });
  assert.equal(call("cellTexts").result.rows[0].texts[0], "70");
  const source = call("open", { name: "Rates.xlsx" }, excel).result;
  call("hideSheet", { id: source.sheets[2].id });
  assert.equal(call("info").result.allowsNumbersWorkbookExport, false);
  assert.equal(engine.call({ cmd: "exportNumbersWorkbook" }).response.ok, false);
});

test("exports editable Numbers cells without replacing the open workbook", () => {
  call("new", { name: "Cost.xlsx" });
  call("commit", { row: 0, column: 0, text: "21" });
  call("commit", { row: 1, column: 0, text: "=A1*2" });
  const { result, payload } = call("exportNumbersSheet");
  assert.equal(result.fileName, "Cost.numbers");
  assert.equal(call("info").result.fileName, "Cost.xlsx");
  call("open", { name: result.fileName }, payload);
  assert.ok(texts().some((op) => op.t === "42"));
  call("commit", { row: 0, column: 0, text: "17" });
  const saved = call("save").payload;
  call("open", { name: result.fileName }, saved);
  assert.ok(texts().some((op) => op.t === "34"));
});

test("edits and clears Numbers pop-up menus while retaining the selected value", () => {
  call("new", { name: "Choices.xlsx" });
  const { result, payload } = call("exportNumbersSheet");
  const open = (bytes) => call("open", { name: result.fileName }, bytes).result;
  const info = open(payload);
  assert.ok(info.allowsValidation && !info.allowsConditionalRules);
  assert.ok(call("validationInfo").result.listsOnly);
  call("setValidation", { kind: "list", value1: "East,東京,100" });
  call("enter", { text: "東京" });
  open(call("save").payload);
  assert.deepEqual(call("validationItems").result.items, ["East", "東京", "100"]);
  call("enter", { text: "Invalid" });
  assert.equal(call("cellTexts").result.rows[0].texts[0], "東京");
  call("clearValidation");
  open(call("save").payload);
  assert.deepEqual(call("validationItems").result.items, []);
  assert.equal(call("cellTexts").result.rows[0].texts[0], "東京");
});

test("edits paired Excel filter conditions and retains both through saves", () => {
  call("new", { name: "Scores" });
  ["Score", "10", "20", "30"].forEach((text, row) => call("commit", { row, column: 0, text }));
  call("selectRange", { row: 0, column: 0, endRow: 3, endColumn: 0 });
  call("toggleFilter");
  for (const matchesBoth of [true, false]) {
    const condition = matchesBoth ? "greaterThan" : "lessThan";
    const second = { condition: matchesBoth ? "lessThan" : "greaterThan", value: "30" };
    call("setFilter", { column: 0, condition, value: "10", second, matchesBoth });
    call("open", { name: "Scores.xlsx" }, call("save").payload);
    const info = call("filterInfo", { column: 0 }).result;
    assert.deepEqual(info.condition, { comparison: condition, value: "10" });
    assert.deepEqual(info.second, { comparison: second.condition, value: "30" });
    assert.equal(info.matchesBoth, matchesBoth);
  }
  call("setFilter", { column: 0, condition: "equals", value: "20" });
  assert.equal(call("filterInfo", { column: 0 }).result.second, undefined);
});

for (const path of process.argv.slice(2)) {
  const name = path.split("/").pop();
  test(`opens ${name}`, () => {
    const started = performance.now();
    const { result } = call("open", { name }, new Uint8Array(readFileSync(path)));
    const ops = call("render", { x: 0, y: 0, w: 1200, h: 900 }).result.ops;
    console.log(`  ${result.sheets.length} sheets, ${ops.length} drawing operations, ${Math.round(performance.now() - started)} ms`);
  });
}

if (failures) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nAll passed");

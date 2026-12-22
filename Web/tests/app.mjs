// Tests for the app's own logic that needs no browser, run with Node's built-ins only:
//
//   node Web/tests/app.mjs

import { strict as assert } from "node:assert";
import { onDroppedFiles } from "../app/files.js";
import { drawChart } from "../app/charts.js";
import { callAround } from "../app/formula-assist.js";
import { SheetMetrics, paneAt, shownIn } from "../app/metrics.js";
import { selectAllState, wellColor } from "../app/tools.js";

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

test("gives a colour well six hex digits whatever a shape's colour holds", () => {
  assert.equal(wellColor("4472C4"), "#4472c4");
  assert.equal(wellColor("FF4472C4"), "#4472c4");
  assert.equal(wellColor(null), "#4472c4");
  assert.equal(wellColor(undefined, "2F528F"), "#2f528f");
  assert.equal(wellColor('000000" onfocus="alert(1)" autofocus x="'), "#4472c4");
  assert.equal(wellColor("12345"), "#4472c4");
});

test("finds what a pane shows where the pointer is, not what has scrolled under a frozen one", () => {
  // Two frozen columns 200 wide beside a 40 wide row header, the rest scrolled 300 along.
  const panes = [
    { screen: { x: 240, y: 24, width: 760, height: 600 }, sheetX: 500, sheetY: 0 },
    { screen: { x: 40, y: 24, width: 200, height: 600 }, sheetX: 0, sheetY: 0 },
  ];
  const chart = { x: 250, y: 10, width: 300, height: 200 };
  const inside = (pane, point) => {
    const shown = shownIn(pane, chart, 1);
    return point.x >= shown.x && point.x <= shown.x + shown.width && point.y >= shown.y && point.y <= shown.y + shown.height;
  };
  const frozen = { x: 100, y: 100 }, scrolling = { x: 260, y: 100 };
  assert.equal(paneAt(panes, frozen), panes[1]);
  assert.equal(inside(paneAt(panes, frozen), frozen), false);
  assert.equal(paneAt(panes, scrolling), panes[0]);
  assert.equal(inside(paneAt(panes, scrolling), scrolling), true);
  assert.equal(paneAt(panes, { x: 10, y: 100 }), null);
  assert.deepEqual(shownIn(panes[0], chart, 2), { x: -260, y: 44, width: 600, height: 400 });
});

/** A canvas context that draws nothing and keeps every number it is handed. */
function recordingContext() {
  const numbers = [];
  const gradient = { addColorStop() {} };
  const context = new Proxy({}, {
    get(target, name) {
      if (name in target) return target[name];
      if (name === "measureText") return (text) => ({ width: String(text).length * 5 });
      if (name === "createLinearGradient" || name === "createRadialGradient") return () => gradient;
      return (...args) => { numbers.push(...args.filter((arg) => typeof arg === "number")); };
    },
    set(target, name, value) {
      target[name] = value;
      return true;
    },
  });
  return { context, numbers };
}

function chartOf(kind, values, extra = {}) {
  return {
    kind, grouping: "standard", title: "", legend: "none", categories: values.map((_, index) => String(index + 1)),
    series: [{ name: "A", kind, color: "4472C4", values, x: values.map(() => null), sizes: [] }], ...extra,
  };
}
const theme = { paper: "#ffffff", text: "#000000", grid: "#cccccc", secondary: "#666666", emptyText: "" };

test("draws a chart whose axis bounds are the wrong way round within its frame", () => {
  for (const valueAxis of [{ minimum: 10, maximum: 2 }, { maximum: -5 }, { minimum: 3, maximum: 3 }]) {
    const { context, numbers } = recordingContext();
    drawChart(context, chartOf("column", [1, 2, 3], { valueAxis }), 400, 300, theme);
    assert.ok(numbers.length > 0);
    assert.ok(numbers.every(Number.isFinite), `drew at ${numbers.filter((number) => !Number.isFinite(number))}`);
  }
});

test("draws high-low strokes and up-down bars without inventing markers", () => {
  const { context } = recordingContext();
  const lines = [], bars = [], dots = [], dashes = [];
  context.setLineDash = (pattern) => dashes.push(pattern);
  context.stroke = () => lines.push([context.strokeStyle, context.lineWidth]);
  context.fillRect = (...args) => bars.push([context.fillStyle, ...args]);
  context.arc = (...args) => dots.push(args);
  const chart = chartOf("line", [2, 7], {
    legend: "",
    verticalMarks: [
      { index: 0, low: 2, high: 7, color: "FFA80022", width: 2, dash: [4, 3], bar: false },
      { index: 1, low: 3, high: 6, color: "FF2D0099", width: 0.5, bar: true },
    ],
  });
  chart.series[0].line = false;
  chart.series[0].markers = false;
  drawChart(context, chart, 400, 300, theme);
  assert.ok(lines.some(([color, width]) => color === "#A80022" && width === 2));
  assert.ok(bars.some(([color, x, y, w, h]) => color === "#2D0099" && x > 200 && y > 0 && w > 0 && h > 0));
  assert.equal(dots.length, 0);
  assert.deepEqual(dashes, [[8, 6]]);
});

test("draws a series too long to spread into one call", () => {
  const values = Array.from({ length: 300_000 }, (_, index) => index % 100);
  for (const kind of ["line", "column", "scatter", "radar"]) {
    const { context, numbers } = recordingContext();
    drawChart(context, chartOf(kind, values), 400, 300, theme);
    assert.ok(numbers.every(Number.isFinite), kind);
  }
});

test("stands a filter's Select All box by how many values are ticked", () => {
  assert.deepEqual(selectAllState(4, 4), { checked: true, indeterminate: false });
  assert.deepEqual(selectAllState(4, 1), { checked: false, indeterminate: true });
  assert.deepEqual(selectAllState(4, 0), { checked: false, indeterminate: false });
});

test("counts a call's arguments past the commas and brackets of a table reference", () => {
  const at = (text) => callAround(text, text.length);
  assert.deepEqual(at("=SUM(Sales[[#Headers],[Amount]],"), { name: "SUM", argument: 1 });
  assert.deepEqual(at("=SUM(Sales[[#Data],[Net, '] total]],1,"), { name: "SUM", argument: 2 });
  assert.deepEqual(at('=IF(A1="a,b",'), { name: "IF", argument: 1 });
  assert.equal(at("Sales"), null);
});

const events = {};
let dropped;
onDroppedFiles({ addEventListener(type, handler) { events[type] = handler; } }, (file) => { dropped = file; });
const folder = (name, children) => ({ name, kind: "directory", values: () => children.values() });
const part = (name, text) => ({ name, kind: "file", getFile: async () => new Blob([text]) });
const item = {
  kind: "file", getAsFile: () => null,
  getAsFileSystemHandle: async () => folder("Budget.numbers", [part("Index.zip", "abc"), folder("Data", [part("image", "de")])]),
};
await events.drop({ preventDefault() {}, dataTransfer: { items: [item] } });
test("drops a Numbers folder as a copy with nested attachments", () => {
  assert.equal(dropped.name, "Budget.numbers");
  assert.equal(dropped.handle, undefined);
  assert.deepEqual(dropped.parts, [{ path: "Index.zip", size: 3 }, { path: "Data/image", size: 2 }]);
  assert.equal(new TextDecoder().decode(dropped.bytes), "abcde");
});

test("Table filter buttons follow their pane, zoom and hidden headers", () => {
  const metrics = new SheetMetrics({
    columns: 5, rows: 10, columnWidth: 80, rowHeight: 24, widths: [], heights: [5, 0], merges: [],
  });
  const pane = { screen: { x: 30, y: 20 }, sheetX: 80, sheetY: 24 };
  assert.deepEqual(metrics.filterButton(pane, 1, 1, 1), { x: 92, y: 26, size: 16 });
  assert.deepEqual(metrics.filterButton(pane, 3, 1, 2), { x: 156, y: 130, size: 32 });
  assert.equal(metrics.filterButton(pane, 5, 1, 1), null);
});

if (failures) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nAll passed");

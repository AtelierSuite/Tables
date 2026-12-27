// Draws a chart, as the engine reads it out of the workbook, onto a canvas.

import { language } from "./i18n.js";

const FONT = "system-ui, -apple-system, BlinkMacSystemFont, sans-serif";
const PAD = 12;

/** "FF4472C4" or "4472C4" as a CSS colour. */
function css(hex, fallback = "#888888") {
  if (typeof hex !== "string") return fallback;
  if (/^[0-9a-f]{8}$/i.test(hex)) return `#${hex.slice(2)}`;
  if (/^[0-9a-f]{6}$/i.test(hex)) return `#${hex}`;
  return fallback;
}

/** The colour of the nth point where each has its own: the accents in turn, paler each time round. */
function pointColor(chart, series, index) {
  const own = series.pointColors?.[String(index)];
  if (own) return css(own);
  const accents = chart.accents?.length ? chart.accents : [series.color];
  const round = Math.floor(index / accents.length);
  const base = css(accents[index % accents.length]);
  return round === 0 ? base : `color-mix(in srgb, ${base} ${Math.max(35, 100 - round * 22)}%, white)`;
}

/** The smallest and the largest of any number of values, which spreading into Math.min would not take. */
function least(values, from = Infinity) {
  let found = from;
  for (const value of values) if (value < found) found = value;
  return found;
}

function most(values, from = -Infinity) {
  let found = from;
  for (const value of values) if (value > found) found = value;
  return found;
}

/** Tick values covering a range in steps of 1, 2 or 5 times a power of ten. */
function ticks(low, high, wanted = 5) {
  if (!(high > low)) high = low + 1;
  const rough = (high - low) / wanted;
  const power = 10 ** Math.floor(Math.log10(rough));
  const step = [1, 2, 5, 10].map((m) => m * power).find((s) => s >= rough) ?? rough;
  const first = Math.floor(low / step) * step, last = Math.ceil(high / step) * step;
  const values = [];
  for (let value = first; value <= last + step / 2; value += step) values.push(Math.abs(value) < step / 1e6 ? 0 : value);
  return values;
}

function labelText(chart, value) {
  return new Intl.NumberFormat(language, {
    style: chart.percent ? "percent" : "decimal", maximumSignificantDigits: 15,
  }).format(value);
}

function formatter(chart, values, percent = chart.percent) {
  const largest = most(values.map(Math.abs), 0);
  const step = values.length > 1 ? Math.abs(values[1] - values[0]) : 1;
  const digits = percent ? Math.max(0, Math.min(2, -Math.floor(Math.log10(step)) - 2)) : Math.max(0, Math.min(4, -Math.floor(Math.log10(step))));
  return new Intl.NumberFormat(language, {
    style: percent ? "percent" : "decimal", minimumFractionDigits: digits, maximumFractionDigits: digits,
    notation: !percent && largest >= 1e6 ? "compact" : "standard",
  });
}

function fit(ctx, text, width) {
  if (ctx.measureText(text).width <= width) return text;
  let cut = text;
  while (cut.length > 1 && ctx.measureText(`${cut}…`).width > width) cut = cut.slice(0, -1);
  return `${cut}…`;
}

/** The names and colours a legend lists: the points of a chart that colours each its own, else the series. */
function legendEntries(chart) {
  const radial = chart.kind === "pie" || chart.kind === "doughnut";
  const first = chart.series[0];
  if (first && (radial || (chart.varies && chart.series.length === 1))) {
    return first.values.map((_, index) => ({ name: chart.categories[index] ?? String(index + 1), color: pointColor(chart, first, index) }));
  }
  return chart.series.map((series) => ({ name: series.name, color: css(series.color) }));
}

/**
 * @param {CanvasRenderingContext2D} ctx scaled so one unit is one point
 * @param {object} chart one entry of the engine's `charts`
 * @param {{ paper: string, text: string, secondary: string, grid: string, emptyText: string }} theme
 */
export function drawChart(ctx, chart, width, height, theme) {
  ctx.save();
  ctx.beginPath();
  ctx.rect(0, 0, width, height);
  ctx.clip();
  ctx.fillStyle = chart.background ? css(chart.background, theme.paper) : theme.paper;
  ctx.fillRect(0, 0, width, height);
  if (chart.border) {
    ctx.strokeStyle = theme.grid;
    ctx.lineWidth = 1;
    ctx.strokeRect(0.5, 0.5, width - 1, height - 1);
  }
  const area = { x: PAD, y: PAD, width: width - PAD * 2, height: height - PAD * 2 };
  ctx.textBaseline = "middle";

  if (chart.title) {
    ctx.font = `600 13px ${FONT}`;
    ctx.fillStyle = theme.text;
    ctx.textAlign = "center";
    ctx.fillText(fit(ctx, chart.title, area.width), width / 2, area.y + 9);
    area.y += 26;
    area.height -= 26;
  }

  const plotted = chart.series.filter((series) => series.values.some((value) => value != null));
  if (!plotted.length || area.width < 40 || area.height < 30) {
    ctx.font = `12px ${FONT}`;
    ctx.fillStyle = theme.secondary;
    ctx.textAlign = "center";
    ctx.fillText(fit(ctx, theme.emptyText, area.width), width / 2, area.y + area.height / 2);
    ctx.restore();
    return;
  }

  if (chart.legend) drawLegend(ctx, chart, area, theme);
  if (area.width >= 40 && area.height >= 30) {
    if (chart.kind === "pie" || chart.kind === "doughnut") drawRadial(ctx, chart, area, theme);
    else if (chart.kind === "radar") drawRadar(ctx, chart, area, theme);
    else drawCartesian(ctx, chart, area, theme);
  }
  ctx.restore();
}

/** Draws the legend along its side of `area`, and takes its room out of it. */
function drawLegend(ctx, chart, area, theme) {
  const entries = legendEntries(chart);
  if (!entries.length) return;
  ctx.font = `11px ${FONT}`;
  ctx.textAlign = "left";
  const swatch = 9, gap = 5, line = 16;
  const widths = entries.map((entry) => swatch + gap + ctx.measureText(entry.name).width);
  const draw = (entry, x, y, room) => {
    ctx.fillStyle = entry.color;
    ctx.fillRect(x, y - swatch / 2, swatch, swatch);
    ctx.fillStyle = theme.text;
    ctx.fillText(fit(ctx, entry.name, room - swatch - gap), x + swatch + gap, y);
  };
  const side = chart.legend[0];
  if (side === "t" || side === "b") {
    const rows = [[]];
    let used = 0;
    entries.forEach((entry, index) => {
      const w = Math.min(widths[index], area.width);
      if (used + w > area.width && rows.at(-1).length) {
        rows.push([]);
        used = 0;
      }
      rows.at(-1).push({ entry, w });
      used += w + 14;
    });
    const shown = rows.slice(0, Math.max(1, Math.floor(area.height / 3 / line)));
    const tall = shown.length * line + 6;
    let y = (side === "t" ? area.y : area.y + area.height - tall + 6) + line / 2;
    for (const row of shown) {
      const total = row.reduce((sum, item) => sum + item.w, 0) + 14 * (row.length - 1);
      let x = area.x + (area.width - total) / 2;
      for (const item of row) {
        draw(item.entry, x, y, item.w);
        x += item.w + 14;
      }
      y += line;
    }
    if (side === "t") area.y += tall;
    area.height -= tall;
  } else {
    const wide = Math.min(most(widths, 0), area.width * 0.35);
    const count = Math.min(entries.length, Math.floor(area.height / line));
    const x = side === "l" ? area.x : area.x + area.width - wide;
    let y = area.y + (area.height - count * line) / 2 + line / 2;
    for (const entry of entries.slice(0, count)) {
      draw(entry, x, y, wide);
      y += line;
    }
    if (side === "l") area.x += wide + 10;
    area.width -= wide + 10;
  }
}

function drawRadial(ctx, chart, area, theme) {
  const rings = chart.kind === "doughnut" ? chart.series : chart.series.slice(0, 1);
  const cx = area.x + area.width / 2, cy = area.y + area.height / 2;
  const radius = Math.max(4, Math.min(area.width, area.height) / 2 - 2);
  const hole = chart.kind === "doughnut" ? radius * Math.min(Math.max(chart.hole ?? 50, 10), 90) / 100 : 0;
  const band = (radius - hole) / rings.length;
  rings.forEach((series, ring) => {
    const values = series.values.map((value) => Math.max(0, value ?? 0));
    const total = values.reduce((sum, value) => sum + value, 0);
    if (!(total > 0)) return;
    const outer = radius - band * (rings.length - 1 - ring), inner = chart.kind === "doughnut" ? outer - band : 0;
    let angle = -Math.PI / 2 + ((chart.angle ?? 0) * Math.PI) / 180;
    values.forEach((value, index) => {
      if (!(value > 0)) return;
      const sweep = (value / total) * Math.PI * 2;
      ctx.beginPath();
      ctx.arc(cx, cy, outer, angle, angle + sweep);
      if (inner > 0) ctx.arc(cx, cy, inner, angle + sweep, angle, true);
      else ctx.lineTo(cx, cy);
      ctx.closePath();
      ctx.fillStyle = pointColor(chart, series, index);
      ctx.fill();
      ctx.strokeStyle = theme.paper;
      ctx.lineWidth = 1;
      ctx.stroke();
      if (series.labels && sweep > 0.25) {
        const middle = angle + sweep / 2, at = inner + (outer - inner) * (inner > 0 ? 0.5 : 0.65);
        ctx.font = `11px ${FONT}`;
        ctx.fillStyle = "white";
        ctx.textAlign = "center";
        ctx.fillText(labelText(chart, value), cx + Math.cos(middle) * at, cy + Math.sin(middle) * at);
      }
      angle += sweep;
    });
  });
}

function drawRadar(ctx, chart, area, theme) {
  const count = most(chart.series.map((series) => series.values.length), 3);
  const all = chart.series.flatMap((series) => series.values.filter((value) => value != null));
  const marks = ticks(least(all, 0), all.length ? most(all) : 1, 4);
  const low = marks[0], high = marks.at(-1);
  const cx = area.x + area.width / 2, cy = area.y + area.height / 2;
  const radius = Math.max(4, Math.min(area.width, area.height) / 2 - 16);
  const point = (index, value) => {
    const angle = -Math.PI / 2 + (index / count) * Math.PI * 2, r = radius * ((value - low) / (high - low));
    return [cx + Math.cos(angle) * r, cy + Math.sin(angle) * r];
  };
  ctx.strokeStyle = theme.grid;
  ctx.lineWidth = 1;
  for (const mark of marks.slice(1)) {
    ctx.beginPath();
    for (let index = 0; index <= count; index += 1) ctx.lineTo(...point(index % count, mark));
    ctx.stroke();
  }
  ctx.font = `10px ${FONT}`;
  ctx.fillStyle = theme.secondary;
  ctx.textAlign = "center";
  for (let index = 0; index < count; index += 1) {
    ctx.beginPath();
    ctx.moveTo(cx, cy);
    ctx.lineTo(...point(index, high));
    ctx.stroke();
    const [x, y] = point(index, high + (high - low) * 0.12);
    ctx.fillText(fit(ctx, chart.categories[index] ?? "", 60), x, y);
  }
  for (const series of chart.series) {
    ctx.beginPath();
    series.values.forEach((value, index) => {
      if (value != null) ctx.lineTo(...point(index, value));
    });
    ctx.closePath();
    ctx.strokeStyle = css(series.color);
    ctx.lineWidth = 2;
    ctx.stroke();
  }
}

function drawCartesian(ctx, chart, area, theme) {
  const xy = chart.kind === "scatter" || chart.kind === "bubble";
  const sideways = chart.kind === "bar";
  const stacked = chart.grouping !== "standard" && !xy;
  const percentStacked = chart.grouping === "percentStacked" && !xy;
  const count = most(chart.series.map((series) => series.values.length), 1);
  const kindOf = (series) => (series.kind === "stock" ? "line" : series.kind === "bar" && !sideways ? "column" : series.kind);
  const bars = chart.series.filter((series) => ["column", "bar"].includes(kindOf(series)));

  // Where each value starts and ends once stacked.
  const spans = chart.series.map(() => []);
  for (let index = 0; index < count; index += 1) {
    let up = 0, down = 0;
    const total = chart.series.reduce((sum, series) => sum + Math.abs(series.values[index] ?? 0), 0) || 1;
    chart.series.forEach((series, at) => {
      const raw = series.values[index];
      if (raw == null) return spans[at].push(null);
      const value = percentStacked ? raw / total : raw;
      if (!stacked) return spans[at].push([0, value]);
      if (value >= 0) {
        spans[at].push([up, up + value]);
        up += value;
      } else {
        spans[at].push([down, down + value]);
        down += value;
      }
      return null;
    });
  }
  const ends = spans.flat().filter(Boolean).flat();
  const needsZero = bars.length > 0 || chart.series.some((series) => kindOf(series) === "area") || stacked;
  let low = least(ends.filter((_, index) => needsZero || index % 2 === 1)), high = most(ends);
  if (!ends.length) [low, high] = [0, 1];
  if (needsZero) low = Math.min(low, 0);
  if (low === high) high = low + 1;
  const axis = chart.valueAxis ?? {};
  if (typeof axis.minimum === "number") low = axis.minimum;
  if (typeof axis.maximum === "number") high = axis.maximum;
  // Bounds the wrong way round leave no axis to draw: the one asked for keeps its place.
  if (!(high > low)) {
    if (typeof axis.minimum === "number") high = low + 1;
    else low = high - 1;
  }
  let marks = ticks(low, high);
  if (typeof axis.minimum === "number") marks = marks.filter((mark) => mark >= axis.minimum);
  if (typeof axis.maximum === "number") marks = marks.filter((mark) => mark <= axis.maximum);
  if (percentStacked) marks = marks.filter((mark) => mark >= -1 && mark <= 1);
  if (!marks.length) marks = [low, high];
  low = typeof axis.minimum === "number" && axis.minimum < high ? axis.minimum : marks[0];
  high = typeof axis.maximum === "number" && axis.maximum > low ? axis.maximum : marks.at(-1);
  if (!(high > low)) high = low + 1;
  const valueText = formatter(chart, marks, chart.percent || percentStacked);

  // The numbers along the other axis of a scatter chart: points without any are counted from 1, as Excel does.
  const explicitX = new Set(xy ? chart.series.filter((series) => series.x?.some((value) => value != null)) : []);
  const xOf = (series, index) => (explicitX.has(series) ? series.x[index] : index + 1);
  let xLow = 0, xHigh = 1, xMarks = [], xText = null;
  if (xy) {
    const xs = chart.series.flatMap((series) => series.values.map((value, index) => (value == null ? null : xOf(series, index))).filter((value) => value != null));
    xMarks = ticks(least(xs, 0), most(xs, 1));
    xLow = xMarks[0];
    xHigh = xMarks.at(-1);
    xText = formatter(chart, xMarks, false);
  }

  ctx.font = `10px ${FONT}`;
  const valueLabels = marks.map((mark) => valueText.format(mark));
  const valueRoom = axis.visible === false ? 0 : most(valueLabels.map((label) => ctx.measureText(label).width), 0) + 6;
  const categoryVisible = chart.categoryAxis?.visible !== false;
  const categoryLabels = xy ? xMarks.map((mark) => xText.format(mark)) : chart.categories.slice(0, count);
  const categoryRoom = !categoryVisible ? 0 : sideways
    ? Math.min(most(categoryLabels.map((label) => ctx.measureText(label).width), 0), area.width * 0.3) + 6 : 16;
  const titleRoom = (text) => (text ? 16 : 0);
  const valueTitle = axis.title ?? "", categoryTitle = chart.categoryAxis?.title ?? "";
  const left = area.x + (sideways ? categoryRoom + titleRoom(categoryTitle) : valueRoom + titleRoom(valueTitle));
  const bottom = area.y + area.height - (sideways ? (axis.visible === false ? 0 : 16) + titleRoom(valueTitle) : categoryRoom + titleRoom(categoryTitle));
  const plot = { x: left, y: area.y + 6, width: area.x + area.width - left - 8, height: bottom - area.y - 6 };
  if (plot.width < 20 || plot.height < 20) return;

  const along = (value) => (sideways ? plot.x + ((value - low) / (high - low)) * plot.width : plot.y + plot.height - ((value - low) / (high - low)) * plot.height);
  const slot = (sideways ? plot.height : plot.width) / count;
  // A bar chart counts its categories up from the bottom, as Excel does, unless its axis is reversed.
  const fromTop = Boolean(chart.categoryAxis?.reversed);
  const across = (index) => (sideways ? (fromTop ? plot.y + slot * (index + 0.5) : plot.y + plot.height - slot * (index + 0.5)) : plot.x + slot * (index + 0.5));
  const xAt = (value) => plot.x + ((value - xLow) / (xHigh - xLow)) * plot.width;

  // Axis titles.
  ctx.fillStyle = theme.secondary;
  ctx.textAlign = "center";
  const upright = (text, x) => {
    ctx.save();
    ctx.translate(x, plot.y + plot.height / 2);
    ctx.rotate(-Math.PI / 2);
    ctx.fillText(fit(ctx, text, plot.height), 0, 0);
    ctx.restore();
  };
  const flat = (text) => ctx.fillText(fit(ctx, text, plot.width), plot.x + plot.width / 2, area.y + area.height - 7);
  if (sideways) {
    if (categoryTitle) upright(categoryTitle, area.x + 7);
    if (valueTitle) flat(valueTitle);
  } else {
    if (valueTitle) upright(valueTitle, area.x + 7);
    if (categoryTitle) flat(categoryTitle);
  }

  // Value gridlines and labels.
  ctx.lineWidth = 1;
  marks.forEach((mark, index) => {
    const at = Math.round(along(mark)) + 0.5;
    if (axis.gridlines !== false || mark === 0) {
      ctx.strokeStyle = theme.grid;
      ctx.beginPath();
      if (sideways) {
        ctx.moveTo(at, plot.y);
        ctx.lineTo(at, plot.y + plot.height);
      } else {
        ctx.moveTo(plot.x, at);
        ctx.lineTo(plot.x + plot.width, at);
      }
      ctx.stroke();
    }
    if (axis.visible === false) return;
    ctx.fillStyle = theme.secondary;
    if (sideways) {
      ctx.textAlign = "center";
      ctx.fillText(valueLabels[index], at, plot.y + plot.height + 9);
    } else {
      ctx.textAlign = "right";
      ctx.fillText(valueLabels[index], plot.x - 6, at);
    }
  });

  // Category labels, thinned until they stop running into each other.
  if (categoryVisible) {
    ctx.fillStyle = theme.secondary;
    if (xy) {
      ctx.textAlign = "center";
      xMarks.forEach((mark, index) => ctx.fillText(categoryLabels[index], xAt(mark), plot.y + plot.height + 9));
    } else if (sideways) {
      ctx.textAlign = "right";
      const step = Math.max(1, Math.ceil(13 / slot));
      categoryLabels.forEach((label, index) => {
        if (index % step === 0) ctx.fillText(fit(ctx, label, categoryRoom - 6), plot.x - 6, across(index));
      });
    } else {
      ctx.textAlign = "center";
      const widest = most(categoryLabels.map((label) => ctx.measureText(label).width), 1);
      const step = Math.max(1, Math.ceil((Math.min(widest, 80) + 8) / slot));
      categoryLabels.forEach((label, index) => {
        if (index % step === 0) ctx.fillText(fit(ctx, label, Math.max(slot * step - 4, 20)), across(index), plot.y + plot.height + 9);
      });
    }
  }

  ctx.save();
  ctx.beginPath();
  ctx.rect(plot.x - 4, plot.y - 4, plot.width + 8, plot.height + 8);
  ctx.clip();
  const labelValue = (series, index, x, y) => {
    if (!series.labels || series.values[index] == null) return;
    ctx.font = `10px ${FONT}`;
    ctx.fillStyle = theme.text;
    ctx.textAlign = "center";
    ctx.fillText(labelText(chart, series.values[index]), x, y);
  };

  for (const mark of chart.verticalMarks ?? []) {
    const x = across(mark.index);
    const a = along(Math.min(high, Math.max(low, mark.low)));
    const b = along(Math.min(high, Math.max(low, mark.high)));
    if (mark.bar) {
      const width = slot * mark.width;
      ctx.fillStyle = css(mark.color);
      ctx.fillRect(x - width / 2, Math.min(a, b), width, Math.max(1, Math.abs(a - b)));
    } else {
      ctx.save();
      ctx.setLineDash((mark.dash ?? []).map((length) => length * mark.width));
      ctx.lineWidth = mark.width;
      ctx.strokeStyle = css(mark.color);
      ctx.beginPath();
      ctx.moveTo(x, a);
      ctx.lineTo(x, b);
      ctx.stroke();
      ctx.restore();
    }
  }

  // Areas first, then bars, then lines and points over them.
  chart.series.forEach((series, at) => {
    if (kindOf(series) !== "area") return;
    const points = spans[at].map((span, index) => (span ? [across(index), along(span[1]), along(span[0])] : null)).filter(Boolean);
    if (points.length < 2) return;
    ctx.beginPath();
    points.forEach(([x, y]) => ctx.lineTo(x, y));
    [...points].reverse().forEach(([x, , base]) => ctx.lineTo(x, base));
    ctx.closePath();
    ctx.globalAlpha = stacked ? 0.9 : 0.6;
    ctx.fillStyle = css(series.color);
    ctx.fill();
    ctx.globalAlpha = 1;
  });

  const groups = stacked ? 1 : Math.max(bars.length, 1);
  const thick = Math.max(1, (slot * 0.7) / groups);
  bars.forEach((series, order) => {
    const at = chart.series.indexOf(series);
    spans[at].forEach((span, index) => {
      if (!span) return;
      const start = across(index) - (thick * groups) / 2 + (stacked ? 0 : order * thick);
      const a = along(span[0]), b = along(span[1]);
      ctx.fillStyle = chart.varies && chart.series.length === 1 ? pointColor(chart, series, index) : css(series.pointColors?.[String(index)] ?? series.color);
      if (sideways) ctx.fillRect(Math.min(a, b), start, Math.abs(b - a), thick - (stacked ? 0 : 1));
      else ctx.fillRect(start, Math.min(a, b), thick - (stacked ? 0 : 1), Math.abs(b - a));
      if (sideways) labelValue(series, index, Math.max(a, b) + 14, start + thick / 2);
      else labelValue(series, index, start + thick / 2, Math.min(a, b) - 7);
    });
  });

  chart.series.forEach((series, at) => {
    const kind = kindOf(series);
    if (!["line", "scatter", "bubble"].includes(kind)) return;
    const points = [];
    spans[at].forEach((span, index) => {
      if (!span) return points.push(null);
      if (xy) return points.push(xOf(series, index) == null ? null : [xAt(xOf(series, index)), along(span[1]), index]);
      return points.push([across(index), along(span[1]), index]);
    });
    ctx.strokeStyle = ctx.fillStyle = css(series.color);
    if (kind === "bubble") {
      const sizes = series.sizes ?? [];
      const largest = most(sizes.filter((size) => size != null), 1);
      ctx.globalAlpha = 0.7;
      for (const point of points.filter(Boolean)) {
        const size = sizes[point[2]];
        ctx.beginPath();
        ctx.arc(point[0], point[1], size == null ? 6 : 3 + 15 * Math.sqrt(Math.max(size, 0) / largest), 0, Math.PI * 2);
        ctx.fill();
      }
      ctx.globalAlpha = 1;
      return;
    }
    if (series.line !== false) {
      ctx.lineWidth = 2;
      ctx.lineJoin = "round";
      ctx.beginPath();
      let pen = false;
      for (const point of points) {
        if (!point) {
          pen = false;
        } else if (pen) {
          ctx.lineTo(point[0], point[1]);
        } else {
          ctx.moveTo(point[0], point[1]);
          pen = true;
        }
      }
      ctx.stroke();
    }
    const dots = series.markers !== false && (kind !== "line" || points.length <= 60);
    for (const point of points.filter(Boolean)) {
      if (dots || (series.line === false && series.markers !== false)) {
        ctx.fillStyle = css(series.color);
        ctx.beginPath();
        ctx.arc(point[0], point[1], 3, 0, Math.PI * 2);
        ctx.fill();
      }
      labelValue(series, point[2], point[0], point[1] - 9);
    }
  });
  ctx.restore();
}

function wrapped(ctx, text, width) {
  const lines = [];
  for (const paragraph of text.split("\n")) {
    let line = "";
    for (const word of paragraph.split(/(?<=\s)/)) {
      if (line && ctx.measureText((line + word).trimEnd()).width > width) {
        lines.push(line.trimEnd());
        line = "";
      }
      line += word;
    }
    lines.push(line.trimEnd());
  }
  return lines;
}

function drawShape(ctx, shape, width, height) {
  const stroke = shape.outline ? css(shape.outline) : null;
  ctx.lineWidth = Math.max(0.5, shape.outlineWidth);
  if (shape.kind === "line" || shape.kind === "arrow") {
    if (!stroke) return;
    let start = { x: 0, y: 0 }, end = { x: width, y: height };
    if (shape.flipH) [start.x, end.x] = [end.x, start.x];
    if (shape.flipV) [start.y, end.y] = [end.y, start.y];
    ctx.strokeStyle = ctx.fillStyle = stroke;
    ctx.lineCap = "round";
    ctx.beginPath();
    ctx.moveTo(start.x, start.y);
    ctx.lineTo(end.x, end.y);
    ctx.stroke();
    const head = (tip, from) => {
      const angle = Math.atan2(tip.y - from.y, tip.x - from.x), size = Math.max(6, ctx.lineWidth * 4);
      ctx.beginPath();
      ctx.moveTo(tip.x, tip.y);
      ctx.lineTo(tip.x - size * Math.cos(angle - 0.45), tip.y - size * Math.sin(angle - 0.45));
      ctx.lineTo(tip.x - size * Math.cos(angle + 0.45), tip.y - size * Math.sin(angle + 0.45));
      ctx.closePath();
      ctx.fill();
    };
    if (shape.arrowStart) head(start, end);
    if (shape.arrowEnd) head(end, start);
    return;
  }
  ctx.beginPath();
  if (shape.kind === "ellipse") ctx.ellipse(width / 2, height / 2, width / 2, height / 2, 0, 0, Math.PI * 2);
  else if (shape.kind === "roundedRectangle") ctx.roundRect(0, 0, width, height, Math.min(width, height) / 6);
  else ctx.rect(0, 0, width, height);
  if (shape.fill) {
    ctx.fillStyle = css(shape.fill);
    ctx.fill();
  }
  if (stroke) {
    ctx.strokeStyle = stroke;
    ctx.stroke();
  }
  if (!shape.text) return;
  const insetX = 7.2, insetY = 3.6, lineHeight = shape.fontSize * 1.2;
  ctx.save();
  ctx.clip();
  ctx.font = `${shape.fontSize}px ${FONT}`;
  ctx.fillStyle = css(shape.textColor, "#000000");
  ctx.textBaseline = "middle";
  ctx.textAlign = shape.align === "center" ? "center" : shape.align === "trailing" ? "right" : "left";
  const lines = wrapped(ctx, shape.text, Math.max(1, width - insetX * 2));
  const block = lines.length * lineHeight;
  const top = shape.anchor === "center" ? (height - block) / 2 : shape.anchor === "bottom" ? height - insetY - block : insetY;
  const x = shape.align === "center" ? width / 2 : shape.align === "trailing" ? width - insetX : insetX;
  lines.forEach((line, index) => ctx.fillText(line, x, top + lineHeight * (index + 0.5)));
  ctx.restore();
}

/** A picture or shape in a width × height box at the origin, turned about its middle. `image` is a picture's, once it has loaded. */
export function drawObject(ctx, object, width, height, image, theme) {
  ctx.save();
  if (object.rotation) {
    ctx.translate(width / 2, height / 2);
    ctx.rotate(object.rotation * Math.PI / 180);
    ctx.translate(-width / 2, -height / 2);
  }
  if (object.shape) {
    drawShape(ctx, object.shape, width, height);
  } else if (image) {
    const [left, top, right, bottom] = object.picture.crop;
    const w = image.naturalWidth, h = image.naturalHeight;
    ctx.drawImage(image, w * left, h * top, Math.max(1, w * (1 - left - right)), Math.max(1, h * (1 - top - bottom)), 0, 0, width, height);
  } else {
    ctx.fillStyle = theme.grid;
    ctx.fillRect(0, 0, width, height);
  }
  ctx.restore();
}

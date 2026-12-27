// Printing: the page setup sheet, the sheet's pages drawn for the browser's
// print dialog, and the same pages written out as a PDF.

import { drawChart, drawObject } from "./charts.js";
import { t } from "./i18n.js";
import { paint, readPalette } from "./paint.js";
import { openSheet, html, escapeHTML } from "./tools.js";

/** Paper sizes in points, upright. */
const PAPERS = { a4: [595.28, 841.89], letter: [612, 792], legal: [612, 1008], a3: [841.89, 1190.55] };
const PAPER_KEYS = { a4: "A4", letter: "Letter", legal: "Legal", a3: "A3" };

function paperSetting() {
  let saved = null;
  try {
    saved = localStorage.getItem("tables.paper");
  } catch {
    // The region decides.
  }
  if (saved && PAPERS[saved]) return saved;
  return /-(US|CA|MX|PH|CL|CO)\b/i.test(navigator.language ?? "") ? "letter" : "a4";
}

function keepPaper(paper) {
  try {
    localStorage.setItem("tables.paper", paper);
  } catch {
    // Chosen again next time.
  }
}

// MARK: - Page setup

export async function showPageSetup(app) {
  const setup = await app.engine.call("pageSetup");
  const number = (name, label, value, attributes) => `<input class="ds-text-input app__tool-number" type="number" name="${name}" value="${value}" aria-label="${escapeHTML(label)}" ${attributes}>`;
  const group = (title, body) => `<fieldset class="ds-group-box"><legend class="ds-group-box__title">${escapeHTML(title)}</legend><div class="ds-form">${body}</div></fieldset>`;
  const edges = ["top", "bottom", "left", "right", "header", "footer"];
  const edgeKey = (edge) => `PageSetup.Margin.${edge[0].toUpperCase()}${edge.slice(1)}`;
  const texts = (name, value) => ["left", "center", "right"].map((side) =>
    html.row(t(`PageSetup.${side === "center" ? "Center" : side === "left" ? "Left" : "Right"}`), html.input(`${name}-${side}`, t(`PageSetup.Section.${name === "header" ? "Header" : "Footer"}`), value[side]))).join("");
  const { backdrop, form, close, field } = openSheet(app, {
    title: t("PageSetup.Title"),
    wide: true,
    body: `
      <div class="app__tool-stack">
        ${group(t("PageSetup.Section.Page"),
          html.row(t("PageSetup.PaperSize"), html.popup("paper", t("PageSetup.PaperSize"), Object.keys(PAPERS).map((id) => [id, t(`Web.PageSetup.Paper.${PAPER_KEYS[id]}`)]), paperSetting()))
          + html.row(t("PageSetup.Orientation"), html.popup("orientation", t("PageSetup.Orientation"),
            [["portrait", t("PageSetup.Orientation.Portrait")], ["landscape", t("PageSetup.Orientation.Landscape")]], setup.landscape ? "landscape" : "portrait"))
          + html.row(t("PageSetup.Scaling"), html.popup("scaling", t("PageSetup.Scaling"),
            [["percent", t("PageSetup.Scaling.Percent")], ["fit", t("PageSetup.Scaling.Fit")]], setup.fits ? "fit" : "percent"))
          + `<span class="ds-form__label" data-part="percent">${escapeHTML(t("PageSetup.Scale"))}</span>
             <span class="ds-form__control" data-part="percent">${number("scale", t("PageSetup.Scale"), setup.scale, 'min="10" max="400" step="5"')}</span>
             <span class="ds-form__label" data-part="fit">${escapeHTML(t("PageSetup.FitWide"))}</span>
             <span class="ds-form__control" data-part="fit">${number("fitWide", t("PageSetup.FitWide"), setup.fitWide, 'min="0" max="100"')}</span>
             <span class="ds-form__label" data-part="fit">${escapeHTML(t("PageSetup.FitTall"))}</span>
             <span class="ds-form__control" data-part="fit">${number("fitTall", t("PageSetup.FitTall"), setup.fitTall, 'min="0" max="100"')}</span>`)}
        ${group(t("PageSetup.Section.Margins.Inches"),
          edges.map((edge) => html.row(t(edgeKey(edge)), number(`margin-${edge}`, t(edgeKey(edge)), Math.round(setup.margins[edge] * 100) / 100, 'min="0" max="10" step="0.05"'))).join(""))}
        ${group(t("PageSetup.Section.Options"),
          html.row("", html.check("gridlines", t("PageSetup.Gridlines"), setup.gridlines))
          + html.row("", html.check("centerH", t("PageSetup.CenterHorizontally"), setup.centerH))
          + html.row("", html.check("centerV", t("PageSetup.CenterVertically"), setup.centerV)))}
        ${group(t("PageSetup.Section.PrintArea"),
          html.row(t("PageSetup.PrintArea"), html.input("areas", t("PageSetup.PrintArea"), setup.areas) + html.button(t("PageSetup.PrintArea.UseSelection"), "data-use-selection", "ds-button--bordered"))
          + html.row("", `<span class="ds-caption">${escapeHTML(t("PageSetup.PrintArea.Footer"))}</span>`))}
        ${group(t("PageSetup.Section.Titles"),
          html.row(t("PageSetup.TitleRows"), html.input("titleRows", t("PageSetup.TitleRows"), setup.titleRows))
          + html.row(t("PageSetup.TitleColumns"), html.input("titleColumns", t("PageSetup.TitleColumns"), setup.titleColumns))
          + html.row("", `<span class="ds-caption">${escapeHTML(t("PageSetup.Titles.Footer"))}</span>`))}
        ${group(t("PageSetup.Section.Header"), texts("header", setup.header))}
        ${group(t("PageSetup.Section.Footer"), texts("footer", setup.footer) + html.row("", `<span class="ds-caption">${escapeHTML(t("PageSetup.Codes.Footer"))}</span>`))}
      </div>`,
    buttons: `${html.button(t("Common.Cancel"), "data-close")}${html.primary(t("PageSetup.Done"))}`,
  });
  const arrange = () => {
    const fits = field("scaling").value === "fit";
    for (const part of backdrop.querySelectorAll('[data-part="percent"]')) part.hidden = fits;
    for (const part of backdrop.querySelectorAll('[data-part="fit"]')) part.hidden = !fits;
  };
  arrange();
  field("scaling").addEventListener("change", arrange);
  backdrop.querySelector("[data-use-selection]").addEventListener("click", () => {
    field("areas").value = setup.selection;
  });
  form.addEventListener("submit", async () => {
    const sides = (name) => ({ left: field(`${name}-left`).value, center: field(`${name}-center`).value, right: field(`${name}-right`).value });
    const margins = {};
    for (const edge of edges) margins[edge] = Number(field(`margin-${edge}`).value) || 0;
    try {
      await app.engine.call("setPageSetup", {
        landscape: field("orientation").value === "landscape", fits: field("scaling").value === "fit",
        scale: Number(field("scale").value) || 100, fitWide: Number(field("fitWide").value) || 0, fitTall: Number(field("fitTall").value) || 0,
        margins, gridlines: field("gridlines").checked, centerH: field("centerH").checked, centerV: field("centerV").checked,
        areas: field("areas").value, titleRows: field("titleRows").value, titleColumns: field("titleColumns").value,
        header: sides("header"), footer: sides("footer"),
      });
      keepPaper(field("paper").value);
      close();
    } catch (error) {
      app.showMessage(error.message, "error");
    }
  });
}

// MARK: - Pages

/** The colours of a printed page: the light theme's, whatever the window shows. */
function printPalette() {
  const root = document.documentElement;
  const theme = root.dataset.theme;
  root.dataset.theme = "light";
  const palette = readPalette(root);
  if (theme === undefined) delete root.dataset.theme;
  else root.dataset.theme = theme;
  return { ...palette, paper: "white" };
}

/**
 * The active sheet's pages, each drawn on a canvas `density` pixels to the point.
 * @returns {Promise<{ width: number, height: number, canvases: HTMLCanvasElement[] }>} the paper in points and its pages
 */
async function renderPages(app, density) {
  await app.grid.commitIfEditing();
  const setup = await app.engine.call("pageSetup");
  const [short, long] = PAPERS[paperSetting()];
  const [width, height] = setup.landscape ? [long, short] : [short, long];
  const layout = await app.engine.call("printLayout", { paperWidth: width, paperHeight: height });
  const palette = printPalette();
  const drawings = layout.drawings ?? [];
  const images = new Map();
  for (const item of drawings) {
    if (!item.picture || images.has(item.picture.key)) continue;
    const result = await app.engine.call("objectImage", { object: item.id });
    const image = new Image();
    image.src = `data:${result.type};base64,${result.data}`;
    await image.decode();
    images.set(item.picture.key, image);
  }
  const canvases = [];
  for (const page of layout.pages) {
    const canvas = document.createElement("canvas");
    canvas.width = Math.round(width * density);
    canvas.height = Math.round(height * density);
    const ctx = canvas.getContext("2d");
    ctx.fillStyle = "white";
    ctx.fillRect(0, 0, canvas.width, canvas.height);
    ctx.scale(density, density);
    for (const part of page.parts) {
      const list = await app.engine.render({ x: part.x, y: part.y, w: part.w, h: part.h, scale: layout.scale * density, print: true }, false);
      ctx.save();
      ctx.beginPath();
      ctx.rect(part.px, part.py, part.w * layout.scale, part.h * layout.scale);
      ctx.clip();
      ctx.translate(part.px, part.py);
      ctx.scale(layout.scale, layout.scale);
      ctx.translate(-part.x, -part.y);
      paint(ctx, list, palette);
      for (const item of drawings) {
        const [x, y, w, h] = item.frame ?? [part.x, part.y, part.w, part.h];
        if (x >= part.x + part.w || y >= part.y + part.h || x + w <= part.x || y + h <= part.y) continue;
        ctx.save();
        ctx.translate(x, y);
        if (item.object) drawObject(ctx, item, w, h, images.get(item.picture?.key), palette);
        else drawChart(ctx, item, w, h, { ...palette, secondary: palette.text, emptyText: t("Chart.Empty") });
        ctx.restore();
      }
      ctx.restore();
    }
    ctx.fillStyle = "black";
    ctx.font = "10px system-ui, -apple-system, BlinkMacSystemFont, sans-serif";
    ctx.textBaseline = "top";
    for (const line of page.lines) {
      ctx.textAlign = line.align;
      const x = line.align === "center" ? layout.contentX + layout.contentWidth / 2 : line.align === "right" ? layout.contentX + layout.contentWidth : layout.contentX;
      ctx.fillText(line.text, x, line.header ? layout.headerY : height - layout.footerY - 13);
    }
    canvases.push(canvas);
  }
  return { width, height, canvases };
}

/** Hands the sheet's pages to the browser's print dialog. */
export async function printSheet(app) {
  const { width, height, canvases } = await renderPages(app, 3);
  const holder = document.createElement("div");
  holder.className = "app__print";
  const style = document.createElement("style");
  style.textContent = `@page { size: ${width}pt ${height}pt; margin: 0; }`;
  holder.append(style);
  for (const canvas of canvases) {
    canvas.style.width = `${width}pt`;
    canvas.style.height = `${height}pt`;
    holder.append(canvas);
  }
  document.body.append(holder);
  const done = () => holder.remove();
  window.addEventListener("afterprint", done, { once: true });
  window.print();
}

// MARK: - PDF

const encoder = new TextEncoder();

function jpegBytes(canvas) {
  return new Promise((resolve, reject) => {
    canvas.toBlob((blob) => (blob ? blob.arrayBuffer().then((buffer) => resolve(new Uint8Array(buffer)), reject) : reject(new Error("canvas"))), "image/jpeg", 0.92);
  });
}

/** A PDF of one image a page. */
async function pdfBytes({ width, height, canvases }) {
  const chunks = [];
  const offsets = [];
  let length = 0;
  const push = (data) => {
    const bytes = typeof data === "string" ? encoder.encode(data) : data;
    chunks.push(bytes);
    length += bytes.length;
  };
  const object = (number, body, stream) => {
    offsets[number] = length;
    push(`${number} 0 obj\n${body}\n`);
    if (stream) {
      push("stream\n");
      push(stream);
      push("\nendstream\n");
    }
    push("endobj\n");
  };
  const count = canvases.length;
  const w = width.toFixed(2), h = height.toFixed(2);
  push("%PDF-1.4\n%âãÏÓ\n");
  object(1, "<< /Type /Catalog /Pages 2 0 R >>");
  object(2, `<< /Type /Pages /Count ${count} /Kids [${canvases.map((_, index) => `${3 + index * 3} 0 R`).join(" ")}] >>`);
  for (let index = 0; index < count; index += 1) {
    const page = 3 + index * 3, content = page + 1, image = page + 2;
    const jpeg = await jpegBytes(canvases[index]);
    const draw = encoder.encode(`q ${w} 0 0 ${h} 0 0 cm /Im0 Do Q`);
    object(page, `<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${w} ${h}] /Resources << /XObject << /Im0 ${image} 0 R >> >> /Contents ${content} 0 R >>`);
    object(content, `<< /Length ${draw.length} >>`, draw);
    object(image, `<< /Type /XObject /Subtype /Image /Width ${canvases[index].width} /Height ${canvases[index].height} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ${jpeg.length} >>`, jpeg);
  }
  const start = length;
  const total = 3 + count * 3;
  push(`xref\n0 ${total}\n0000000000 65535 f \n`);
  for (let number = 1; number < total; number += 1) push(`${String(offsets[number]).padStart(10, "0")} 00000 n \n`);
  push(`trailer\n<< /Size ${total} /Root 1 0 R >>\nstartxref\n${start}\n%%EOF\n`);
  const bytes = new Uint8Array(length);
  let at = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, at);
    at += chunk.length;
  }
  return bytes;
}

/** The active sheet's pages as a PDF file's bytes. */
export async function sheetPDF(app) {
  return pdfBytes(await renderPages(app, 2.5));
}

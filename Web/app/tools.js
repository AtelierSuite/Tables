// The tools that work on a sheet's data from a form under the toolbar.

import { t } from "./i18n.js";
import { dismissSheet } from "../design/sheets.js";
import { columnName } from "./metrics.js";

const CHEVRON = '<svg class="ds-icon ds-popup__chevron" viewBox="0 0 16 16" aria-hidden="true"><path d="M3.5 6 8 10.5 12.5 6" fill="none" stroke="currentColor" stroke-width="1.5"/></svg>';

let sheetCount = 0;

export function escapeHTML(text) {
  return String(text ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
}

export const html = {
  button: (label, attributes = "", kind = "") => `<button class="ds-button ${kind}" type="button" ${attributes}>${escapeHTML(label)}</button>`,
  primary: (label, attributes = "") => `<button class="ds-button ds-button--primary" type="submit" ${attributes}>${escapeHTML(label)}</button>`,
  input: (name, label, value = "", attributes = "") =>
    `<input class="ds-text-input" name="${name}" value="${escapeHTML(value)}" aria-label="${escapeHTML(label)}" spellcheck="false" autocomplete="off" ${attributes}>`,
  check: (name, label, checked = false, attributes = "") =>
    `<label class="ds-check"><input type="checkbox" name="${name}" ${checked ? "checked" : ""} ${attributes}>${escapeHTML(label)}</label>`,
  popup: (name, label, options, selected = null) => `<span class="ds-popup app__tool-popup"><select class="ds-popup__select" name="${name}" aria-label="${escapeHTML(label)}">${
    options.map(([value, text]) => `<option value="${escapeHTML(value)}" ${String(value) === String(selected) ? "selected" : ""}>${escapeHTML(text)}</option>`).join("")
  }</select>${CHEVRON}</span>`,
  row: (label, control) => `<span class="ds-form__label">${escapeHTML(label)}</span><span class="ds-form__control">${control}</span>`,
};

/**
 * Opens a form as a sheet. Escape and any [data-close] button close it.
 * @returns {{ backdrop: HTMLElement, form: HTMLFormElement, close: () => void, field: (name: string) => HTMLInputElement }}
 */
export function openSheet(app, { title, body, buttons, wide = false }) {
  const id = `tool-title-${++sheetCount}`;
  const backdrop = document.createElement("div");
  backdrop.className = "ds-sheet-backdrop app__sheet-backdrop";
  backdrop.innerHTML = `
    <form class="ds-sheet ds-on-layer app__tool ${wide ? "app__tool--wide" : ""}" role="dialog" aria-labelledby="${id}" novalidate>
      <div class="ds-sheet__body">
        <h2 class="ds-sheet__title" id="${id}">${escapeHTML(title)}</h2>
        ${body}
      </div>
      <div class="ds-sheet__buttons">${buttons}</div>
    </form>`;
  const form = backdrop.querySelector("form");
  const close = () => {
    dismissSheet(backdrop);
    app.grid.focus();
  };
  form.addEventListener("submit", (event) => event.preventDefault());
  backdrop.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return;
    event.stopPropagation();
    close();
  });
  for (const button of backdrop.querySelectorAll("[data-close]")) button.addEventListener("click", close);
  app.root.append(backdrop);
  (form.querySelector("[data-first]") ?? form.querySelector("input, select, textarea, button"))?.focus();
  return { backdrop, form, close, field: (name) => form.elements[name] };
}

const fail = (app) => (error) => app.showMessage(error.message, "error");

// MARK: - Find and replace

export function showFind(app) {
  const remembered = app.findOptions ?? { query: "", replacement: "", lookIn: "formulasAndValues", matchCase: false, wholeCell: false };
  const { backdrop, form, field } = openSheet(app, {
    title: t("Panel.Find.Title"),
    body: `
      <div class="app__tool-stack">
        ${html.input("query", t("Find.Placeholder"), remembered.query, `placeholder="${escapeHTML(t("Find.Placeholder"))}" data-first`)}
        ${html.input("replacement", t("Find.ReplacePlaceholder"), remembered.replacement, `placeholder="${escapeHTML(t("Find.ReplacePlaceholder"))}"`)}
        <div class="ds-form">
          ${html.row(t("Find.LookIn"), html.popup("lookIn", t("Find.LookIn"), [
            ["formulasAndValues", t("Find.LookIn.FormulasAndValues")], ["formulas", t("Find.LookIn.Formulas")], ["values", t("Find.LookIn.Values")],
          ], remembered.lookIn))}
          ${html.row("", html.check("matchCase", t("Find.MatchCase"), remembered.matchCase))}
          ${html.row("", html.check("wholeCell", t("Find.MatchWholeCell"), remembered.wholeCell))}
        </div>
        <p class="ds-caption app__tool-status" role="status"></p>
        <div class="app__tool-list" role="listbox" aria-label="${escapeHTML(t("Panel.Find.Title"))}" hidden></div>
      </div>`,
    buttons: `
      ${html.button(t("Find.ReplaceAll"), "data-replace-all")}
      ${html.button(t("Find.Replace"), "data-replace")}
      ${html.button(t("Mac.Find.Done"), "data-close")}
      ${html.primary(t("Mac.Menu.FindNext"))}`,
  });
  const status = backdrop.querySelector(".app__tool-status");
  const list = backdrop.querySelector(".app__tool-list");
  let matches = [];
  let current = -1;
  let ticket = 0;

  const options = () => ({
    query: field("query").value, replacement: field("replacement").value, lookIn: field("lookIn").value,
    matchCase: field("matchCase").checked, wholeCell: field("wholeCell").checked,
  });

  const mark = () => {
    for (const row of list.children) row.setAttribute("aria-selected", String(Number(row.dataset.index) === current));
    list.querySelector('[aria-selected="true"]')?.scrollIntoView({ block: "nearest" });
    const usable = current >= 0;
    backdrop.querySelector("[data-replace]").disabled = !usable;
    backdrop.querySelector("[data-replace-all]").disabled = matches.length === 0;
  };

  const search = async (keep = -1) => {
    const mine = ++ticket;
    app.findOptions = options();
    const result = app.findOptions.query ? await app.engine.call("find", app.findOptions) : { count: 0, matches: [] };
    if (mine !== ticket) return;
    matches = result.matches;
    current = Math.min(keep, matches.length - 1);
    status.textContent = app.findOptions.query ? t("Find.Count", result.count) : "";
    list.hidden = matches.length === 0;
    list.innerHTML = matches.map((match, index) => `
      <button class="ds-source-list__item" type="button" role="option" data-index="${index}" aria-selected="false">
        <span class="ds-numeric">${escapeHTML(match.sheetName)}!${escapeHTML(match.name)}</span><span class="app__tool-list-text">${escapeHTML(match.text)}</span>
      </button>`).join("");
    mark();
  };

  const go = async (index) => {
    const match = matches[index];
    if (!match) return;
    current = index;
    mark();
    if (match.sheet !== app.engine.state?.sheet) await app.engine.call("selectSheet", { id: match.sheet });
    await app.engine.call("select", { row: match.row, column: match.column });
    app.grid.reveal(match.row, match.column);
  };

  const summary = (result) => [
    t("Find.Replaced", result.replaced),
    result.invalidFormula ? t("Find.Skipped.InvalidFormula", result.invalidFormula) : "",
    result.formulaResult ? t("Find.Skipped.FormulaResult", result.formulaResult) : "",
    result.notANumber ? t("Find.Skipped.NotANumber", result.notANumber) : "",
  ].filter(Boolean).join(" · ");

  let timer = 0;
  const later = () => {
    clearTimeout(timer);
    timer = setTimeout(() => search().catch(fail(app)), 150);
  };
  field("query").addEventListener("input", later);
  for (const name of ["lookIn", "matchCase", "wholeCell"]) field(name).addEventListener("change", later);
  list.addEventListener("click", (event) => {
    const row = event.target.closest("[data-index]");
    if (row) go(Number(row.dataset.index)).catch(fail(app));
  });
  form.addEventListener("submit", async () => {
    clearTimeout(timer);
    if (app.findOptions?.query !== field("query").value) await search().catch(fail(app));
    if (matches.length) go((current + 1) % matches.length).catch(fail(app));
  });
  backdrop.querySelector("[data-replace]").addEventListener("click", async () => {
    const match = matches[current];
    if (!match) return;
    try {
      const result = await app.engine.call("replace", { ...options(), sheet: match.sheet, row: match.row, column: match.column });
      await search(current - (result.replaced ? 1 : 0));
      status.textContent = summary(result);
      if (matches.length) await go((current + 1) % matches.length);
    } catch (error) {
      fail(app)(error);
    }
  });
  backdrop.querySelector("[data-replace-all]").addEventListener("click", async () => {
    try {
      const result = await app.engine.call("replace", { ...options(), all: true });
      await search();
      status.textContent = summary(result);
    } catch (error) {
      fail(app)(error);
    }
  });
  search().catch(fail(app));
}

// MARK: - Sort

export async function showSort(app) {
  const info = await app.engine.call("sortInfo");
  const columnLabel = (entry) => entry.header ? `${entry.letter} · ${entry.header}` : t("Sort.ColumnName", entry.letter);
  const { backdrop, form, close, field } = openSheet(app, {
    title: t("Panel.Sort.Title"),
    body: `
      <div class="app__tool-stack">
        <p class="ds-sheet__message">${escapeHTML(t("Sort.Range"))}: <span class="ds-numeric">${escapeHTML(info.name)}</span></p>
        ${html.check("hasHeader", t("Sort.HasHeader"), info.hasHeader)}
        <div class="ds-form app__tool-levels"></div>
        <div>${html.button(t("Sort.AddLevel"), "data-add", "ds-button--bordered")}</div>
      </div>`,
    buttons: `${html.button(t("Common.Cancel"), "data-close")}${html.primary(t("Sort.Apply"))}`,
  });
  const levels = backdrop.querySelector(".app__tool-levels");
  let keys = [{ column: info.column, ascending: true }];
  const read = () => {
    keys = [...levels.querySelectorAll("[data-level]")].map((level) => ({
      column: Number(level.querySelector('[name="column"]').value), ascending: level.querySelector('[name="order"]').value === "up",
    }));
  };
  const draw = () => {
    const columns = info.columns.map((entry) => [entry.column, field("hasHeader").checked ? columnLabel(entry) : t("Sort.ColumnName", entry.letter)]);
    levels.innerHTML = keys.map((key, index) => html.row(t(index ? "Sort.ThenBy" : "Sort.SortBy"), `
      <span class="app__tool-level" data-level>
        ${html.popup("column", t("Sort.Column"), columns, key.column)}
        ${html.popup("order", t("Sort.Order"), [["up", t("Sort.Order.Ascending")], ["down", t("Sort.Order.Descending")]], key.ascending ? "up" : "down")}
        ${keys.length > 1 ? html.button(t("Sort.RemoveLevel"), `data-remove="${index}"`, "ds-button--ghost") : ""}
      </span>`)).join("");
  };
  draw();
  field("hasHeader").addEventListener("change", () => {
    read();
    draw();
  });
  backdrop.querySelector("[data-add]").addEventListener("click", () => {
    read();
    const unused = info.columns.find((entry) => !keys.some((key) => key.column === entry.column));
    keys.push({ column: (unused ?? info.columns[0]).column, ascending: true });
    draw();
  });
  levels.addEventListener("click", (event) => {
    const remove = event.target.closest("[data-remove]");
    if (!remove) return;
    read();
    keys.splice(Number(remove.dataset.remove), 1);
    draw();
  });
  form.addEventListener("submit", async () => {
    read();
    const [row, column, endRow, endColumn] = info.range;
    try {
      await app.engine.call("sortRange", { row, column, endRow, endColumn, keys, hasHeader: field("hasHeader").checked });
      close();
    } catch (error) {
      fail(app)(error);
    }
  });
}

// MARK: - Filter

const FILTER_CONDITIONS = [
  ["equals", "Equals"], ["doesNotEqual", "DoesNotEqual"], ["greaterThan", "GreaterThan"], ["greaterThanOrEqual", "GreaterThanOrEqual"],
  ["lessThan", "LessThan"], ["lessThanOrEqual", "LessThanOrEqual"], ["contains", "Contains"], ["doesNotContain", "DoesNotContain"],
  ["beginsWith", "BeginsWith"], ["endsWith", "EndsWith"], ["top", "Top"], ["bottom", "Bottom"],
  ["aboveAverage", "AboveAverage"], ["belowAverage", "BelowAverage"],
  ["today", "Today"], ["yesterday", "Yesterday"], ["tomorrow", "Tomorrow"], ["thisWeek", "ThisWeek"], ["lastWeek", "LastWeek"], ["nextWeek", "NextWeek"],
  ["thisMonth", "ThisMonth"], ["lastMonth", "LastMonth"], ["nextMonth", "NextMonth"], ["thisQuarter", "ThisQuarter"], ["lastQuarter", "LastQuarter"],
  ["nextQuarter", "NextQuarter"], ["thisYear", "ThisYear"], ["lastYear", "LastYear"], ["nextYear", "NextYear"], ["yearToDate", "YearToDate"],
];
const VALUE_CONDITIONS = new Set(FILTER_CONDITIONS.slice(0, 12).map(([id]) => id));

/** The condition the panel offers for one the file holds: Excel writes "contains" as an equality with wildcards. */
function shownCondition(condition) {
  if (!condition) return { kind: "equals", value: "" };
  const { comparison, value } = condition;
  const plain = (text) => text.replace(/~([*?~])/g, "$1");
  const wild = (text) => /(^|[^~])(~~)*[*?]/.test(text);
  if (comparison === "equal" || comparison === "notEqual") {
    const negative = comparison === "notEqual";
    const starts = value.startsWith("*"), ends = /(^|[^~])(~~)*\*$/.test(value);
    const inner = value.slice(starts ? 1 : 0, ends ? -1 : undefined);
    if (!wild(inner)) {
      if (starts && ends && inner) return { kind: negative ? "doesNotContain" : "contains", value: plain(inner) };
      if (!negative && ends && !starts && inner) return { kind: "beginsWith", value: plain(inner) };
      if (!negative && starts && !ends && inner) return { kind: "endsWith", value: plain(inner) };
    }
    return { kind: negative ? "doesNotEqual" : "equals", value };
  }
  return { kind: comparison, value };
}

export async function showFilter(app) {
  if (!app.engine.layout?.filter) await app.engine.call("toggleFilter");
  const box = app.engine.layout?.filter?.range;
  if (!box) return;
  let info = await app.engine.call("filterInfo", {});
  const columns = [];
  for (let column = box[1]; column <= box[3]; column += 1) columns.push([column, t("Sort.ColumnName", columnName(column))]);
  const { backdrop, form, close, field } = openSheet(app, {
    title: t("Panel.Filter.Title"),
    body: `
      <div class="app__tool-stack">
        <div class="ds-form">
          ${html.row(t("Filter.Column"), html.popup("column", t("Filter.Column"), columns, info.column))}
          ${html.row(t("Filter.Condition.Kind"), html.popup("kind", t("Filter.Condition"), [["", t("Filter.Values")], ...FILTER_CONDITIONS.map(([id, key]) => [id, t(`Filter.Condition.${key}`)])]))}
          <span class="ds-form__label" data-value-row>${escapeHTML(t("Filter.Condition.Value"))}</span>
          <span class="ds-form__control" data-value-row>${html.input("value", t("Filter.Condition.Value"))}</span>
        </div>
        <div class="app__tool-stack" data-values>
          ${html.input("search", t("Filter.Search"), "", `type="search" placeholder="${escapeHTML(t("Filter.Search"))}"`)}
          ${html.check("all", t("Filter.SelectAll"), true)}
          <div class="app__tool-list app__tool-checks"></div>
          <p class="ds-caption app__tool-status"></p>
        </div>
      </div>`,
    buttons: `
      ${html.button(t("Filter.ClearColumn"), "data-clear")}
      ${html.button(t("Common.Cancel"), "data-close")}
      ${html.primary(t("Common.Apply"))}`,
  });
  const checks = backdrop.querySelector(".app__tool-checks");
  const valuesPart = backdrop.querySelector("[data-values]");
  let checked = new Set();
  let blanks = true;

  const drawValues = () => {
    const query = field("search").value.trim().toLowerCase();
    const shown = info.values.filter((value) => !query || value.toLowerCase().includes(query));
    checks.innerHTML = shown.map((value) => `<label class="ds-check"><input type="checkbox" data-value="${escapeHTML(value)}" ${checked.has(value) ? "checked" : ""}>${escapeHTML(value)}</label>`).join("")
      + (info.hasBlanks && !query ? `<label class="ds-check"><input type="checkbox" data-blanks ${blanks ? "checked" : ""}>${escapeHTML(t("Filter.Blanks"))}</label>` : "");
    const total = info.values.length + (info.hasBlanks ? 1 : 0), on = checked.size + (info.hasBlanks && blanks ? 1 : 0);
    field("all").checked = on === total;
    field("all").indeterminate = on > 0 && on < total;
    backdrop.querySelector("[data-values] .app__tool-status").textContent = info.more ? t("Filter.MoreValues", info.more) : "";
  };
  const drawKind = () => {
    const kind = field("kind").value;
    valuesPart.hidden = kind !== "";
    for (const part of backdrop.querySelectorAll("[data-value-row]")) part.hidden = !VALUE_CONDITIONS.has(kind);
  };
  const load = () => {
    const filtersValues = Array.isArray(info.shown);
    checked = new Set(filtersValues ? info.shown : info.values);
    blanks = filtersValues ? Boolean(info.blanks) : true;
    const condition = info.condition ? shownCondition(info.condition) : null;
    field("kind").value = condition?.kind ?? "";
    if (field("kind").value !== (condition?.kind ?? "")) field("kind").value = "";
    field("value").value = condition?.value ?? "";
    field("search").value = "";
    drawKind();
    drawValues();
  };
  load();

  field("column").addEventListener("change", async () => {
    info = await app.engine.call("filterInfo", { column: Number(field("column").value) });
    load();
  });
  field("kind").addEventListener("change", drawKind);
  field("search").addEventListener("input", drawValues);
  field("all").addEventListener("change", () => {
    checked = new Set(field("all").checked ? info.values : []);
    blanks = field("all").checked;
    drawValues();
  });
  checks.addEventListener("change", (event) => {
    const box = event.target;
    if (box.dataset.blanks !== undefined) blanks = box.checked;
    else if (box.checked) checked.add(box.dataset.value);
    else checked.delete(box.dataset.value);
    drawValues();
  });
  const apply = async (args) => {
    try {
      await app.engine.call("setFilter", { column: info.column, ...args });
      close();
    } catch (error) {
      fail(app)(error);
    }
  };
  backdrop.querySelector("[data-clear]").addEventListener("click", () => apply({}));
  form.addEventListener("submit", () => {
    const kind = field("kind").value;
    if (kind) return apply({ condition: kind, value: field("value").value });
    const everything = checked.size === info.values.length && (blanks || !info.hasBlanks) && !info.more;
    return apply(everything ? {} : { values: [...checked], blanks: blanks && info.hasBlanks });
  });
}

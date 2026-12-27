// The tools that work on a sheet's data from a form under the toolbar.

import { t } from "./i18n.js";
import { drawChart } from "./charts.js";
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
      const at = current;
      await search();
      status.textContent = summary(result);
      const remains = matches[at]?.sheet === match.sheet && matches[at].name === match.name;
      if (matches.length) await go((at + (remains ? 1 : 0)) % matches.length);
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
const PAIR_CONDITIONS = FILTER_CONDITIONS.slice(0, 10);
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

/** How a Select All box stands over `total` boxes with `on` of them ticked. */
export function selectAllState(total, on) {
  return { checked: on === total, indeterminate: on > 0 && on < total };
}

export async function showFilter(app) {
  let info = await app.engine.call("filterInfo", {});
  if (!info) {
    await app.engine.call("toggleFilter");
    info = await app.engine.call("filterInfo", {});
  }
  const box = info?.range;
  if (!box) return;
  const columns = [];
  for (let column = box[1]; column <= box[3]; column += 1) columns.push([column, t("Sort.ColumnName", columnName(column))]);
  const { backdrop, form, close, field } = openSheet(app, {
    title: t("Panel.Filter.Title"),
    body: `
      <div class="app__tool-stack">
        <div class="ds-form">
          ${html.row(t("Filter.Column"), html.popup("column", t("Filter.Column"), columns, info.column))}
          ${html.row(t("Filter.Condition.Kind"), html.popup("kind", t("Filter.Condition"), [["", t("Filter.Values")], ...(info.valuesOnly ? [] : FILTER_CONDITIONS).map(([id, key]) => [id, t(`Filter.Condition.${key}`)])]))}
          <span class="ds-form__label" data-value-row>${escapeHTML(t("Filter.Condition.Value"))}</span>
          <span class="ds-form__control" data-value-row>${html.input("value", t("Filter.Condition.Value"))}</span>
          <span class="ds-form__label" data-join>${escapeHTML(t("Filter.Condition.Join"))}</span>
          <span class="ds-form__control" data-join>${html.popup("join", t("Filter.Condition.Join"), ["Single", "And", "Or"].map(id => [id, t(`Filter.Condition.${id}`)]))}</span>
          <span class="ds-form__label" data-second>${escapeHTML(t("Filter.Condition.Kind"))}</span>
          <span class="ds-form__control" data-second>${html.popup("secondKind", t("Filter.Condition.Kind"), PAIR_CONDITIONS.map(([id, key]) => [id, t(`Filter.Condition.${key}`)]))}</span>
          <span class="ds-form__label" data-second>${escapeHTML(t("Filter.Condition.Value"))}</span>
          <span class="ds-form__control" data-second>${html.input("secondValue", t("Filter.Condition.Value"))}</span>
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

  const drawAll = () => {
    Object.assign(field("all"), selectAllState(info.values.length + (info.hasBlanks ? 1 : 0), checked.size + (info.hasBlanks && blanks ? 1 : 0)));
  };
  const drawValues = () => {
    const query = field("search").value.trim().toLowerCase();
    const shown = info.values.filter((value) => !query || value.toLowerCase().includes(query));
    checks.innerHTML = shown.map((value) => `<label class="ds-check"><input type="checkbox" data-value="${escapeHTML(value)}" ${checked.has(value) ? "checked" : ""}>${escapeHTML(value)}</label>`).join("")
      + (info.hasBlanks && !query ? `<label class="ds-check"><input type="checkbox" data-blanks ${blanks ? "checked" : ""}>${escapeHTML(t("Filter.Blanks"))}</label>` : "");
    backdrop.querySelector("[data-values] .app__tool-status").textContent = info.more ? t("Filter.MoreValues", info.more) : "";
    drawAll();
  };
  const drawKind = () => {
    const kind = field("kind").value;
    valuesPart.hidden = kind !== "";
    const canCombine = PAIR_CONDITIONS.some(([id]) => id === kind);
    const paired = canCombine && field("join").value !== "Single";
    for (const part of backdrop.querySelectorAll("[data-join]")) part.hidden = !canCombine;
    for (const part of backdrop.querySelectorAll("[data-second]")) part.hidden = !paired;
    field("secondValue").required = paired;
    field("value").required = VALUE_CONDITIONS.has(kind);
    for (const name of ["value", "secondValue"]) {
      field(name).disabled = !field(name).required;
      field(name).pattern = ".*\\S.*";
    }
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
    const second = shownCondition(info.second);
    field("join").value = info.second ? (info.matchesBoth ? "And" : "Or") : "Single";
    field("secondKind").value = second.kind;
    field("secondValue").value = second.value;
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
  field("join").addEventListener("change", drawKind);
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
    // Only the Select All box changes: redrawing the list would lose its place and the box's focus.
    drawAll();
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
    if (kind) {
      const args = { condition: kind, value: field("value").value };
      if (field("secondValue").required) {
        args.second = { condition: field("secondKind").value, value: field("secondValue").value };
        args.matchesBoth = field("join").value === "And";
      }
      return apply(args);
    }
    const everything = checked.size === info.values.length && (blanks || !info.hasBlanks) && !info.more;
    return apply(everything ? {} : { values: [...checked], blanks: blanks && info.hasBlanks });
  });
}

// MARK: - Data validation

const COMPARISONS = [
  ["between", "Between"], ["notBetween", "NotBetween"], ["equal", "Equal"], ["notEqual", "NotEqual"],
  ["greaterThan", "GreaterThan"], ["lessThan", "LessThan"], ["greaterThanOrEqual", "GreaterThanOrEqual"], ["lessThanOrEqual", "LessThanOrEqual"],
];
const VALIDATION_KINDS = [
  ["none", "Any"], ["whole", "Whole"], ["decimal", "Decimal"], ["list", "List"], ["date", "Date"], ["time", "Time"], ["textLength", "TextLength"], ["custom", "Custom"],
];

export async function showValidation(app) {
  const info = await app.engine.call("validationInfo");
  if (!info.allowed) return;
  const rule = info.rule ?? {
    kind: "none", comparison: "between", value1: "", value2: "", allowsBlank: true, showsDropDown: true,
    showsInput: true, promptTitle: "", promptMessage: "", showsError: true, style: "stop", errorTitle: "", errorMessage: "",
  };
  const group = (title, body) => `<fieldset class="ds-group-box"><legend class="ds-group-box__title">${escapeHTML(title)}</legend><div class="ds-form">${body}</div></fieldset>`;
  const { backdrop, form, close, field } = openSheet(app, {
    title: t("DataValidation.Title"),
    body: info.listsOnly ? `<div class="ds-form">${html.row(t("DataValidation.Source"), html.input("value1", t("DataValidation.Source"), rule.value1))}</div><p class="ds-caption">${escapeHTML(t("DataValidation.Menu.Footer"))}</p>` : `
      <div class="app__tool-stack">
        <div class="ds-form">
          ${html.row(t("DataValidation.Allow"), html.popup("kind", t("DataValidation.Allow"), VALIDATION_KINDS.map(([id, key]) => [id, t(`DataValidation.Kind.${key}`)]), rule.kind))}
          <span class="ds-form__label" data-part="comparison">${escapeHTML(t("DataValidation.Condition"))}</span>
          <span class="ds-form__control" data-part="comparison">${html.popup("comparison", t("DataValidation.Condition"), COMPARISONS.map(([id, key]) => [id, t(`DataValidation.Comparison.${key}`)]), rule.comparison)}</span>
          <span class="ds-form__label" data-part="value1" data-label="value1"></span>
          <span class="ds-form__control" data-part="value1">${html.input("value1", t("DataValidation.Value"), rule.value1)}</span>
          <span class="ds-form__label" data-part="value2">${escapeHTML(t("DataValidation.Maximum"))}</span>
          <span class="ds-form__control" data-part="value2">${html.input("value2", t("DataValidation.Maximum"), rule.value2)}</span>
          <span class="ds-form__label" data-part="value1"></span>
          <span class="ds-form__control ds-caption" data-part="value1" data-footer></span>
          ${html.row("", html.check("allowsBlank", t("DataValidation.IgnoreBlank"), rule.allowsBlank))}
          <span class="ds-form__label" data-part="dropDown"></span>
          <span class="ds-form__control" data-part="dropDown">${html.check("showsDropDown", t("DataValidation.ShowDropDown"), rule.showsDropDown)}</span>
        </div>
        ${group(t("DataValidation.Input.Section"),
          html.row("", html.check("showsInput", t("DataValidation.Input.Show"), rule.showsInput))
          + html.row(t("DataValidation.Field.Title"), html.input("promptTitle", t("DataValidation.Field.Title"), rule.promptTitle))
          + html.row(t("DataValidation.Field.Message"), html.input("promptMessage", t("DataValidation.Field.Message"), rule.promptMessage)))}
        ${group(t("DataValidation.Error.Section"),
          html.row("", html.check("showsError", t("DataValidation.Error.Show"), rule.showsError))
          + html.row(t("DataValidation.Error.Style"), html.popup("style", t("DataValidation.Error.Style"),
            [["stop", t("DataValidation.Style.Stop")], ["warning", t("DataValidation.Style.Warning")], ["information", t("DataValidation.Style.Information")]], rule.style))
          + html.row(t("DataValidation.Field.Title"), html.input("errorTitle", t("DataValidation.Field.Title"), rule.errorTitle))
          + html.row(t("DataValidation.Field.Message"), html.input("errorMessage", t("DataValidation.Field.Message"), rule.errorMessage)))}
      </div>`,
    buttons: `
      ${info.rule ? html.button(t("DataValidation.Clear"), "data-clear") : ""}
      ${html.button(t("Common.Cancel"), "data-close")}
      ${html.primary(t("DataValidation.Done"))}`,
  });
  if (info.listsOnly) {
    backdrop.querySelector("[data-clear]")?.addEventListener("click", () => app.engine.call("clearValidation").then(close, fail(app)));
    form.addEventListener("submit", () => app.engine.call("setValidation", { kind: "list", value1: field("value1").value }).then(close, fail(app)));
    return;
  }
  const show = (part, visible) => {
    for (const element of backdrop.querySelectorAll(`[data-part="${part}"]`)) element.hidden = !visible;
  };
  const draw = () => {
    const kind = field("kind").value;
    const compares = ["whole", "decimal", "date", "time", "textLength"].includes(kind);
    const ranged = compares && ["between", "notBetween"].includes(field("comparison").value);
    show("comparison", compares);
    show("value1", kind !== "none");
    show("value2", ranged);
    show("dropDown", kind === "list");
    const label = kind === "list" ? "DataValidation.Source" : kind === "custom" ? "DataValidation.Formula" : ranged ? "DataValidation.Minimum" : "DataValidation.Value";
    backdrop.querySelector('[data-label="value1"]').textContent = t(label);
    field("value1").setAttribute("aria-label", t(label));
    backdrop.querySelector("[data-footer]").textContent = kind === "list" ? t("DataValidation.Source.Footer") : kind === "custom" ? "" : t("DataValidation.Value.Footer");
  };
  draw();
  field("kind").addEventListener("change", draw);
  field("comparison").addEventListener("change", draw);
  backdrop.querySelector("[data-clear]")?.addEventListener("click", () => app.engine.call("clearValidation").then(close, fail(app)));
  form.addEventListener("submit", () => {
    const args = {};
    for (const name of ["kind", "comparison", "value1", "value2", "style", "promptTitle", "promptMessage", "errorTitle", "errorMessage"]) args[name] = field(name).value;
    for (const name of ["allowsBlank", "showsDropDown", "showsInput", "showsError"]) args[name] = field(name).checked;
    app.engine.call("setValidation", args).then(close, fail(app));
  });
}

// MARK: - Conditional formatting

const RULE_PRESETS = [
  ["CellRules.Add.Highlight", [
    ["greaterThan", "CellRules.Preset.GreaterThan"], ["lessThan", "CellRules.Preset.LessThan"], ["equalTo", "CellRules.Preset.EqualTo"],
    ["between", "CellRules.Preset.Between"], ["textContains", "CellRules.Preset.TextContains"], ["duplicates", "CellRules.Kind.Duplicates"],
    ["unique", "CellRules.Kind.Unique"], ["formula", "CellRules.Kind.Formula"],
  ]],
  ["CellRules.Add.Ranking", [
    ["top", "CellRules.Preset.Top10"], ["bottom", "CellRules.Preset.Bottom10"], ["aboveAverage", "CellRules.Kind.AboveAverage"], ["belowAverage", "CellRules.Kind.BelowAverage"],
  ]],
  ["CellRules.Add.Visual", [["dataBar", "CellRules.Kind.DataBar"], ["colorScale", "CellRules.Kind.ColorScale"], ["iconSet", "CellRules.Kind.IconSet"]]],
];
const RULE_STYLES = [["lightRed", "LightRed"], ["yellow", "Yellow"], ["green", "Green"], ["lightRedFill", "LightRedFill"], ["redText", "RedText"], ["bold", "Bold"]];

function ruleSummary(rule) {
  const symbol = { lessThan: "<", lessThanOrEqual: "≤", equal: "=", notEqual: "≠", greaterThanOrEqual: "≥", greaterThan: ">" };
  switch (rule.category) {
    case "cellValue": {
      const [first = "", second = ""] = rule.values;
      const condition = rule.comparison === "between" ? t("CellRules.Summary.Between", first, second)
        : rule.comparison === "notBetween" ? t("CellRules.Summary.NotBetween", first, second) : `${symbol[rule.comparison] ?? ""} ${first}`;
      return t("CellRules.Summary.CellValue", condition);
    }
    case "formula": return `=${rule.formula}`;
    case "topBottom": return t(rule.bottom ? "CellRules.Summary.Bottom" : "CellRules.Summary.Top", `${rule.count}${rule.percent ? "%" : ""}`);
    case "average": return t(rule.above ? "CellRules.Kind.AboveAverage" : "CellRules.Kind.BelowAverage");
    case "duplicates": return t("CellRules.Kind.Duplicates");
    case "unique": return t("CellRules.Kind.Unique");
    case "colorScale": return t(rule.stops > 2 ? "CellRules.Summary.ThreeColorScale" : "CellRules.Summary.TwoColorScale");
    case "dataBar": return t("CellRules.Kind.DataBar");
    default: return t("CellRules.Kind.IconSet");
  }
}

const cssHex = (argb) => /^[0-9a-f]{8}$/i.test(argb ?? "") ? `#${argb.slice(2)}` : null;

export async function showRules(app) {
  const first = await app.engine.call("rules");
  if (!first.allowed) return;
  const presets = RULE_PRESETS.map(([groupKey, entries]) =>
    `<optgroup label="${escapeHTML(t(groupKey))}">${entries.map(([id, key]) => `<option value="${id}">${escapeHTML(t(key).replace(/…$/, ""))}</option>`).join("")}</optgroup>`).join("");
  const { backdrop, form, field } = openSheet(app, {
    title: t("CellRules.Formatting"),
    wide: true,
    body: `
      <div class="app__tool-stack">
        <div class="ds-form">
          ${html.row(t("CellRules.Formatting.Scope"), html.popup("scope", t("CellRules.Formatting.Scope"),
            [["selection", t("CellRules.Formatting.Selection")], ["sheet", t("CellRules.Formatting.Sheet")]], "selection"))}
        </div>
        <div class="app__tool-list app__tool-rules"></div>
        <p class="ds-caption app__tool-status">${escapeHTML(t("CellRules.Formatting.Footer"))}</p>
        <fieldset class="ds-group-box"><legend class="ds-group-box__title">${escapeHTML(t("CellRules.Add"))}</legend><div class="ds-form">
          <span class="ds-form__label">${escapeHTML(t("CellRules.Kind"))}</span>
          <span class="ds-form__control"><span class="ds-popup app__tool-popup"><select class="ds-popup__select" name="preset" aria-label="${escapeHTML(t("CellRules.Kind"))}">${presets}</select>${CHEVRON}</span></span>
          <span class="ds-form__label" data-part="value1" data-label="value1"></span>
          <span class="ds-form__control" data-part="value1">${html.input("value1", t("CellRules.Value"))}</span>
          <span class="ds-form__label" data-part="value2">${escapeHTML(t("DataValidation.Maximum"))}</span>
          <span class="ds-form__control" data-part="value2">${html.input("value2", t("DataValidation.Maximum"))}</span>
          <span class="ds-form__label" data-part="count">${escapeHTML(t("CellRules.Rank.Count"))}</span>
          <span class="ds-form__control" data-part="count">${html.input("count", t("CellRules.Rank.Count"), "10", 'type="number" min="1"')}${html.check("percent", t("CellRules.Rank.Percent"))}</span>
          <span class="ds-form__label" data-part="style">${escapeHTML(t("CellRules.Style"))}</span>
          <span class="ds-form__control" data-part="style">${html.popup("style", t("CellRules.Style"), RULE_STYLES.map(([id, key]) => [id, t(`CellRules.Style.${key}`)]), "lightRed")}</span>
        </div></fieldset>
      </div>`,
    buttons: `${html.button(t("CellRules.Add"), "data-add")}${html.primary(t("DataValidation.Done"), "data-close")}`,
  });
  const list = backdrop.querySelector(".app__tool-rules");
  const show = (part, visible) => {
    for (const element of backdrop.querySelectorAll(`[data-part="${part}"]`)) element.hidden = !visible;
  };
  const drawForm = () => {
    const preset = field("preset").value;
    const valued = ["greaterThan", "lessThan", "equalTo", "between", "textContains", "formula"].includes(preset);
    show("value1", valued);
    show("value2", preset === "between");
    show("count", preset === "top" || preset === "bottom");
    show("style", !["dataBar", "colorScale", "iconSet"].includes(preset));
    const label = preset === "formula" ? "CellRules.Formula" : preset === "between" ? "DataValidation.Minimum" : "CellRules.Value";
    backdrop.querySelector('[data-label="value1"]').textContent = t(label);
    field("value1").setAttribute("aria-label", t(label));
  };
  const drawList = (rules) => {
    const shown = rules.filter((rule) => field("scope").value === "sheet" || rule.touches);
    list.innerHTML = shown.length ? shown.map((rule) => {
      const fill = cssHex(rule.fill) ?? cssHex(rule.colors?.at(-1)) ?? "transparent";
      const text = cssHex(rule.text);
      return `
        <div class="app__tool-rule">
          <span class="app__tool-sample" style="background: ${fill}; ${text ? `color: ${text};` : ""} ${rule.bold ? "font-weight: 600;" : ""}" aria-hidden="true">Aa</span>
          <span class="app__tool-rule-text"><span>${escapeHTML(ruleSummary(rule))}</span><span class="ds-caption ds-numeric">${escapeHTML(rule.ranges)}</span></span>
          ${html.button(t("CellRules.MoveUp"), `data-move="-1" data-index="${rule.index}" ${rule.index === 0 ? "disabled" : ""}`, "ds-button--ghost ds-button--xs")}
          ${html.button(t("CellRules.MoveDown"), `data-move="1" data-index="${rule.index}" ${rule.index === rules.length - 1 ? "disabled" : ""}`, "ds-button--ghost ds-button--xs")}
          ${html.button(t("CellRules.DeleteRule"), `data-remove data-index="${rule.index}"`, "ds-button--ghost ds-button--xs")}
        </div>`;
    }).join("") : `<p class="ds-sheet__message app__tool-empty">${escapeHTML(t("CellRules.Formatting.Empty"))}</p>`;
  };
  const refresh = async () => drawList((await app.engine.call("rules")).rules);
  drawForm();
  drawList(first.rules);
  field("preset").addEventListener("change", drawForm);
  field("scope").addEventListener("change", () => refresh().catch(fail(app)));
  list.addEventListener("click", async (event) => {
    const button = event.target.closest("[data-index]");
    if (!button) return;
    const index = Number(button.dataset.index);
    try {
      if (button.dataset.move) await app.engine.call("moveRule", { index, by: Number(button.dataset.move) });
      else await app.engine.call("removeRule", { index });
      await refresh();
    } catch (error) {
      fail(app)(error);
    }
  });
  const add = async () => {
    try {
      await app.engine.call("addRule", {
        preset: field("preset").value, value1: field("value1").value, value2: field("value2").value,
        count: Math.max(1, Math.round(Number(field("count").value) || 10)), percent: field("percent").checked, style: field("style").value,
      });
      await refresh();
    } catch (error) {
      fail(app)(error);
    }
  };
  backdrop.querySelector("[data-add]").addEventListener("click", add);
  form.addEventListener("submit", () => {});
}

// MARK: - Comments

function readName() {
  try {
    return localStorage.getItem("tables.author") ?? "";
  } catch {
    return "";
  }
}

function keepName(name) {
  try {
    localStorage.setItem("tables.author", name);
  } catch {
    // Asked for again next time.
  }
}

/** The comment on the active cell: a note to edit, a conversation to reply to, or a new one of either. */
export async function showComment(app, { note = true } = {}) {
  const allowsNotes = !!app.engine.info?.allowsNotes;
  if (!allowsNotes) note = false;
  const info = await app.engine.call("commentInfo");
  const cell = app.engine.state?.name ?? "";
  const area = (name, placeholder, value = "") =>
    `<textarea class="ds-text-input" name="${name}" aria-label="${escapeHTML(placeholder)}" placeholder="${escapeHTML(placeholder)}" data-first>${escapeHTML(value)}</textarea>`;
  const author = `<div class="ds-form">${html.row(t("Comment.Author.Title"), html.input("author", t("Comment.Author.Title"), readName(), `placeholder="${escapeHTML(t("Comment.Author.Placeholder"))}"`))}</div>`;
  const cancel = html.button(t("Common.Cancel"), "data-close");
  let body, buttons;
  if (!info) {
    body = `
      ${allowsNotes ? html.row(t("Comment.Kind"), html.popup("kind", t("Comment.Kind"), [["note", t("Comment.Kind.Note")], ["thread", t("Comment.Kind.Thread")]], note ? "note" : "thread")) : ""}
      ${area("text", t(note ? "Comment.NewNote.Placeholder" : "Comment.NewThread.Placeholder"))}
      ${author}`;
    buttons = `${cancel}${html.primary(t("Comment.Post"))}`;
  } else if (info.note) {
    body = area("text", t("Comment.NewNote.Placeholder"), info.entries[0]?.text ?? "");
    buttons = `${html.button(t("Comment.Delete"), "data-delete", "ds-button--danger")}${cancel}${html.primary(t("Names.Save"))}`;
  } else {
    body = `
      <div class="app__tool-list app__tool-thread">${info.entries.map((entry) => `
        <div class="app__tool-entry">
          <span class="app__tool-entry-author">${escapeHTML(entry.author)}</span><span class="ds-caption">${escapeHTML(entry.date)}</span>
          <p>${escapeHTML(entry.text)}</p>
        </div>`).join("")}</div>
      ${info.resolved ? `<p class="ds-caption app__tool-status">${escapeHTML(t("Comment.Resolved.Footer"))}</p>` : `${area("text", t("Comment.Reply.Placeholder"))}${author}`}`;
    buttons = `
      ${html.button(t("Comment.Delete"), "data-delete", "ds-button--danger")}
      ${allowsNotes ? html.button(t(info.resolved ? "Comment.Reopen" : "Comment.Resolve"), "data-resolve") : ""}
      ${cancel}${info.resolved ? "" : html.primary(t("Comment.Reply"))}`;
  }
  const { backdrop, form, close, field } = openSheet(app, {
    title: t("Comment.Cell.Header", cell),
    body: `<div class="app__tool-stack">${body}</div>`,
    buttons,
  });
  field("kind")?.addEventListener("change", () => {
    const placeholder = t(field("kind").value === "note" ? "Comment.NewNote.Placeholder" : "Comment.NewThread.Placeholder");
    field("text").placeholder = placeholder;
    field("text").setAttribute("aria-label", placeholder);
  });
  field("text")?.addEventListener("keydown", (event) => {
    if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) form.requestSubmit();
  });
  backdrop.querySelector("[data-delete]")?.addEventListener("click", () => app.engine.call("deleteComments").then(close, fail(app)));
  backdrop.querySelector("[data-resolve]")?.addEventListener("click", () => app.engine.call("resolveComment", { resolved: !info.resolved }).then(close, fail(app)));
  form.addEventListener("submit", () => {
    const text = field("text")?.value.trim();
    if (!text) return;
    const name = field("author")?.value.trim() ?? "";
    if (field("author")) keepName(name);
    const call = !info ? app.engine.call("addComment", { text, note: field("kind")?.value === "note", author: name })
      : info.note ? app.engine.call("updateNote", { text }) : app.engine.call("replyComment", { text, author: name });
    call.then(close, fail(app));
  });
}

// MARK: - Links

export async function showLink(app) {
  const info = await app.engine.call("linkInfo");
  const { backdrop, form, close, field } = openSheet(app, {
    title: t(info.exists ? "Hyperlink.Edit.Title" : "Hyperlink.Add.Title"),
    body: `
      <div class="app__tool-stack">
        <p class="ds-sheet__message">${escapeHTML(t("Hyperlink.Message"))}</p>
        <label class="ds-field"><span class="ds-field__label">${escapeHTML(t("Hyperlink.Target"))}</span>
          ${html.input("target", t("Hyperlink.Target"), info.target, `placeholder="${escapeHTML(t("Hyperlink.Target.Placeholder"))}" data-first`)}</label>
        <label class="ds-field"><span class="ds-field__label">${escapeHTML(t("Hyperlink.Display"))}</span>
          ${html.input("display", t("Hyperlink.Display"), info.display, `placeholder="${escapeHTML(t("Hyperlink.Display.Placeholder"))}"`)}</label>
      </div>`,
    buttons: `
      ${info.exists ? html.button(t("Hyperlink.Remove"), "data-remove") : ""}
      ${html.button(t("Common.Cancel"), "data-close")}
      ${html.primary(t("Common.OK"))}`,
  });
  backdrop.querySelector("[data-remove]")?.addEventListener("click", () => app.engine.call("removeLinks").then(close, fail(app)));
  form.addEventListener("submit", () => {
    if (!field("target").value.trim()) return;
    app.engine.call("setLink", { target: field("target").value, display: field("display").value }).then(close, fail(app));
  });
}

/** Opens the active cell's link: a web or mail address in a new tab, a place in the workbook by going there. */
export async function openLink(app) {
  const result = await app.engine.call("followLink");
  if (result?.url) {
    const url = /^[a-z][a-z0-9+.-]*:/i.test(result.url) ? result.url : `https://${result.url}`;
    if (!/^(https?|mailto|tel):/i.test(url)) throw new Error(t("Hyperlink.CannotOpen"));
    window.open(url, "_blank", "noopener");
    return;
  }
  const [row, column] = app.engine.state.selection;
  app.grid.reveal(row, column);
}

// MARK: - Names

export async function showNames(app) {
  const { backdrop, form, close, field } = openSheet(app, {
    title: t("Panel.Names.Title"),
    wide: true,
    body: `
      <div class="app__tool-stack">
        <div class="app__tool-list app__tool-names"></div>
        <fieldset class="ds-group-box"><legend class="ds-group-box__title" data-form-title></legend><div class="ds-form">
          ${html.row(t("Names.Field.Name"), html.input("name", t("Names.Field.Name"), "", `placeholder="${escapeHTML(t("Names.Field.Name.Prompt"))}"`))}
          ${html.row(t("Names.Field.RefersTo"), html.input("formula", t("Names.Field.RefersTo")))}
          ${html.row("", `<span class="ds-caption">${escapeHTML(t("Names.Field.RefersTo.Footer"))}</span>`)}
          <span class="ds-form__label" data-part="scope">${escapeHTML(t("Names.Field.Scope"))}</span>
          <span class="ds-form__control" data-part="scope">${html.popup("scope", t("Names.Field.Scope"), [["", t("Names.Scope.Workbook")]])}</span>
        </div></fieldset>
      </div>`,
    buttons: `
      ${html.button(t("Names.NewFromSelection"), "data-new")}
      ${html.button(t("Names.Done"), "data-close")}
      ${html.primary(t("Names.Add"))}`,
  });
  const list = backdrop.querySelector(".app__tool-names");
  const submit = form.querySelector('[type="submit"]');
  let info = null;
  let editing = null;

  const startNew = () => {
    editing = null;
    field("name").value = info.suggestedName;
    field("formula").value = info.selectionFormula;
    field("scope").innerHTML = `<option value="">${escapeHTML(t("Names.Scope.Workbook"))}</option><option value="${info.sheet}">${escapeHTML(info.sheetName)}</option>`;
    for (const part of backdrop.querySelectorAll('[data-part="scope"]')) part.hidden = false;
    backdrop.querySelector("[data-form-title]").textContent = t("Names.New.Title");
    submit.textContent = t("Names.Add");
  };
  const startEdit = (entry) => {
    editing = entry;
    field("name").value = entry.name;
    field("formula").value = entry.formula;
    for (const part of backdrop.querySelectorAll('[data-part="scope"]')) part.hidden = true;
    backdrop.querySelector("[data-form-title]").textContent = t("Names.Edit.Title");
    submit.textContent = t("Names.Save");
    field("name").focus();
  };
  const refresh = async () => {
    info = await app.engine.call("names");
    list.innerHTML = info.names.length ? `
      <table class="ds-table">
        <thead><tr><th>${escapeHTML(t("Names.Column.Name"))}</th><th>${escapeHTML(t("Names.Column.RefersTo"))}</th><th>${escapeHTML(t("Names.Column.Scope"))}</th><th></th></tr></thead>
        <tbody>${info.names.map((entry, index) => `
          <tr>
            <td>${escapeHTML(entry.name)}</td><td class="app__tool-formula">${escapeHTML(entry.formula)}</td><td>${escapeHTML(entry.scopeLabel)}</td>
            <td class="app__tool-actions">
              ${html.button(t("Names.GoTo"), `data-go="${index}" ${entry.canGo ? "" : "disabled"}`, "ds-button--ghost ds-button--xs")}
              ${html.button(t("Names.Edit"), `data-edit="${index}"`, "ds-button--ghost ds-button--xs")}
              ${html.button(t("Names.Delete"), `data-delete="${index}"`, "ds-button--ghost ds-button--xs")}
            </td>
          </tr>`).join("")}</tbody>
      </table>` : `<p class="ds-sheet__message app__tool-empty">${escapeHTML(t("Names.Empty"))}</p>`;
    startNew();
  };
  list.addEventListener("click", async (event) => {
    const button = event.target.closest("button");
    if (!button) return;
    try {
      if (button.dataset.go) {
        await app.engine.call("goTo", { text: info.names[Number(button.dataset.go)].name });
        const [row, column] = app.engine.state.selection;
        close();
        app.grid.reveal(row, column);
      } else if (button.dataset.edit) {
        startEdit(info.names[Number(button.dataset.edit)]);
      } else if (button.dataset.delete) {
        const entry = info.names[Number(button.dataset.delete)];
        await app.engine.call("removeName", { name: entry.name, scope: entry.scope });
        await refresh();
      }
    } catch (error) {
      fail(app)(error);
    }
  });
  backdrop.querySelector("[data-new]").addEventListener("click", () => {
    startNew();
    field("name").focus();
  });
  form.addEventListener("submit", async () => {
    const name = field("name").value.trim(), formula = field("formula").value.trim();
    if (!name || !formula) return;
    try {
      if (editing) await app.engine.call("updateName", { name: editing.name, scope: editing.scope, formula, newName: name });
      else await app.engine.call("addName", { name, formula, scope: field("scope").value || null });
      await refresh();
    } catch (error) {
      fail(app)(error);
    }
  });
  await refresh().catch(fail(app));
}

// MARK: - Outline

/** The innermost group holding the active row or column, or the one it summarises. */
function activeGroup(app, axis) {
  const groups = app.engine.layout?.outline?.[axis === "column" ? "columns" : "rows"] ?? [];
  const line = app.engine.state?.active?.[axis === "column" ? 1 : 0];
  return groups.filter((group) => group.summary === line || (line >= group.start && line <= group.end))
    .sort((a, b) => b.level - a.level)[0] ?? null;
}

/** The group to fold from the active cell: its row's if there is one, else its column's. */
export function foldTarget(app) {
  for (const axis of ["row", "column"]) {
    const group = activeGroup(app, axis);
    if (group) return { axis, group };
  }
  return null;
}

export function toggleGroup(app) {
  const target = foldTarget(app);
  if (!target) return null;
  return app.engine.call("toggleOutline", { summary: target.group.summary, level: target.group.level, axis: target.axis });
}

// MARK: - Protection

export async function showProtection(app, target) {
  const info = await app.engine.call("protectionInfo");
  const workbook = target === "workbook";
  const isOn = workbook ? info.workbook : info.sheet;
  const hasPassword = workbook ? info.workbookPassword : info.sheetPassword;
  if (isOn && !hasPassword) return app.engine.call("unprotect", { target, password: "" });
  const password = html.input("password", t(isOn ? "Protection.Password" : "Protection.Password.Optional"), "",
    `type="password" autocomplete="off" placeholder="${escapeHTML(t(isOn ? "Protection.Password" : "Protection.Password.Optional"))}" data-first`);
  const { form, close, field } = openSheet(app, {
    title: t(workbook ? (isOn ? "Protection.UnprotectWorkbook" : "Protection.ProtectWorkbook") : (isOn ? "Protection.UnprotectSheet" : "Protection.ProtectSheet")).replace(/…$/, ""),
    body: `
      <div class="app__tool-stack">
        <p class="ds-sheet__message">${escapeHTML(t(isOn ? "Protection.Unprotect.Message" : workbook ? "Protection.Protect.Workbook.Message" : "Protection.Protect.Sheet.Message"))}</p>
        ${password}
        ${isOn || workbook ? "" : `
          <fieldset class="ds-group-box"><legend class="ds-group-box__title">${escapeHTML(t("Protection.Allow.Title"))}</legend>
            <div class="app__tool-checks">${info.actions.map((action) => html.check("allow", t(action.key), false, `value="${escapeHTML(action.id)}"`)).join("")}</div>
          </fieldset>`}
      </div>`,
    buttons: `${html.button(t("Common.Cancel"), "data-close")}${html.primary(t(isOn ? "Protection.Unprotect" : "Protection.Protect"))}`,
  });
  form.addEventListener("submit", () => {
    const allow = [...form.querySelectorAll('[name="allow"]:checked')].map((box) => box.value);
    const call = isOn ? app.engine.call("unprotect", { target, password: field("password").value })
      : app.engine.call("protect", { target, password: field("password").value, allow });
    call.then(close, (error) => {
      fail(app)(error);
      field("password").select();
    });
  });
  return null;
}

// MARK: - PivotTables

/** The fields of the PivotTable at the selection, made of the cells around it when there is none. */
export async function showPivotTable(app) {
  let pivot;
  try {
    await app.grid.commitIfEditing();
    pivot = await app.engine.call("pivotBegin");
  } catch (error) {
    return fail(app)(error);
  }
  if (!pivot) return null;
  const areas = [["none", t("Pivot.Area.None")], ["rows", t("Pivot.Area.Rows")], ["columns", t("Pivot.Area.Columns")], ["filters", t("Pivot.Area.Filters")]];
  const kinds = ["sum", "count", "average", "max", "min"];
  const kindLabel = (kind) => (kinds.includes(kind) ? t(`Pivot.Aggregation.${kind[0].toUpperCase()}${kind.slice(1)}`) : kind);
  const shares = [["", t("Pivot.ShowAs.Value")], ...pivot.shares.map((share) => [share.id, share.label])];
  const values = pivot.values.map((value, index) => ({ ...value, from: index }));
  const { form, close, field } = openSheet(app, {
    title: t("Pivot.Title"),
    wide: true,
    body: `
      <div class="app__tool-stack">
        <fieldset class="ds-group-box"><legend class="ds-group-box__title">${escapeHTML(t("Pivot.Fields"))}</legend>
          <div class="ds-form">${pivot.fields.map((entry, index) => html.row(entry.name,
            `${html.popup(`area${index}`, entry.name, entry.formula ? areas.slice(0, 1) : areas, entry.area)} ${html.button("Σ", `data-add="${index}" title="${escapeHTML(t("Pivot.AddValue"))}" aria-label="${escapeHTML(t("Pivot.AddValue"))}"`)}`)).join("")}</div>
        </fieldset>
        <fieldset class="ds-group-box"><legend class="ds-group-box__title">${escapeHTML(t("Pivot.Area.Values"))}</legend>
          ${html.check("valuesOnRows", t("Pivot.ValuesOnRows"), pivot.valuesOnRows)}
          <div class="ds-form" data-position></div>
          <div class="ds-form" data-values></div>
        </fieldset>
        ${pivot.fields.map((entry, index) => (entry.items.length ? `
          <fieldset class="ds-group-box"><legend class="ds-group-box__title">${escapeHTML(`${entry.name}: ${t("Pivot.Items")}`)}</legend>
            <div class="app__tool-checks">${entry.items.map((item) => html.check(`item${index}`, item.label, !item.hidden, `value="${item.position}"`)).join("")}</div>
          </fieldset>` : "")).join("")}
        ${pivot.slicers.map((slicer, index) => `
          <fieldset class="ds-group-box"><legend class="ds-group-box__title">${escapeHTML(t("Pivot.Slicer", slicer.caption))}</legend>
            <div class="app__tool-checks">${slicer.items.map((item) => html.check(`slicer${index}`, item.label, item.selected, `value="${item.index}"`)).join("")}</div>
          </fieldset>`).join("")}
        ${(pivot.sliceable ?? []).length ? `
          <fieldset class="ds-group-box"><legend class="ds-group-box__title">${escapeHTML(t("Pivot.AddSlicer"))}</legend>
            <div class="app__tool-checks">${pivot.sliceable.map((index) => html.check("newSlicer", pivot.fields[index].name, false, `value="${index}"`)).join("")}</div>
            <p class="ds-sheet__message">${escapeHTML(t("Pivot.AddSlicer.Footer"))}</p>
          </fieldset>` : ""}
        <fieldset class="ds-group-box"><legend class="ds-group-box__title">${escapeHTML(t("Pivot.Totals"))}</legend>
          <div class="app__tool-checks">
            ${html.check("rowTotals", t("Pivot.Totals.Rows"), pivot.rowTotals)}
            ${html.check("columnTotals", t("Pivot.Totals.Columns"), pivot.columnTotals)}
          </div>
        </fieldset>
      </div>`,
    buttons: `${html.button(t("Pivot.Refresh"), "data-refresh")}${html.button(t("Common.Cancel"), "data-close")}${html.primary(t("Common.OK"))}`,
  });
  const list = form.querySelector("[data-values]");
  const placed = (area) => pivot.fields.map((_, index) => index).filter((index) => field(`area${index}`).value === area);
  // Fields keep the order they had in their area, with new ones after them.
  const ordered = (area) => {
    const now = placed(area);
    const before = (pivot[area] ?? []).filter((index) => pivot.fields[index]?.area === area);
    return [...before.filter((index) => now.includes(index)), ...now.filter((index) => !before.includes(index))];
  };
  const drawPosition = (reset = false) => {
    const onRows = field("valuesOnRows").checked;
    const names = ordered(onRows ? "rows" : "columns").map((index) => pivot.fields[index].name);
    const current = field("valuesPosition");
    const last = current && current.selectedIndex === current.options.length - 1;
    const position = reset || last ? names.length : current ? Number(current.value) : pivot.valuesPosition ?? names.length;
    const options = Array.from({ length: names.length + 1 }, (_, i) => {
      const order = [...names];
      order.splice(i, 0, t("Pivot.Area.Values"));
      return [String(i), order.join(" → ")];
    });
    const container = form.querySelector("[data-position]");
    container.hidden = !names.length || values.length < (onRows ? 1 : 2);
    container.innerHTML = html.row(t("Pivot.ValuesPosition"),
      html.popup("valuesPosition", t("Pivot.ValuesPosition"), options, String(Math.min(position, names.length))));
  };
  form.addEventListener("change", ({ target }) => {
    if (target.name === "valuesOnRows" || target.name.startsWith("area")) drawPosition(target.name === "valuesOnRows");
  });
  const drawValues = () => {
    drawPosition();
    list.innerHTML = values.length ? values.map((value, index) => html.row(pivot.fields[value.field].name,
      `${pivot.fields[value.field].formula ? escapeHTML(pivot.fields[value.field].formula) : html.popup(`kind${index}`, t("Pivot.Summarize"), [...new Set([...(value.aggregation ? [] : [""]), ...kinds, value.aggregation])].map((kind) => [kind, kind ? kindLabel(kind) : t("NumberFormat.Preset.Automatic")]), value.aggregation)}
       ${html.popup(`share${index}`, t("Pivot.ShowAs"), shares, value.share)}
       ${html.button("−", `data-remove="${index}" title="${escapeHTML(t("Pivot.RemoveValue"))}" aria-label="${escapeHTML(t("Pivot.RemoveValue"))}"`)}`)).join("")
      : `<p class="ds-sheet__message">${escapeHTML(t("Pivot.Values.Empty"))}</p>`;
  };
  const keepValues = () => values.forEach((value, index) => {
    value.aggregation = field(`kind${index}`)?.value ?? value.aggregation;
    value.share = field(`share${index}`)?.value ?? value.share;
  });
  drawValues();
  form.addEventListener("click", (event) => {
    const add = event.target.closest("[data-add]"), remove = event.target.closest("[data-remove]");
    if (!add && !remove && !event.target.closest("[data-refresh]")) return;
    keepValues();
    if (add) values.push({ field: Number(add.dataset.add), aggregation: "", share: "" });
    if (remove) values.splice(Number(remove.dataset.remove), 1);
    if (add || remove) return drawValues();
    return app.engine.call("pivotRefresh", { id: pivot.id }).then(close, fail(app));
  });
  form.addEventListener("submit", () => {
    keepValues();
    const unchecked = (name) => [...form.querySelectorAll(`[name="${name}"]:not(:checked)`)].map((box) => Number(box.value));
    const checked = (name) => [...form.querySelectorAll(`[name="${name}"]:checked`)].map((box) => Number(box.value));
    const hidden = {};
    pivot.fields.forEach((entry, index) => {
      if (entry.items.length && field(`area${index}`).value === entry.area) hidden[index] = unchecked(`item${index}`);
    });
    const slicers = {};
    pivot.slicers.forEach((slicer, index) => { slicers[slicer.id] = checked(`slicer${index}`); });
    app.engine.call("pivotApply", {
      id: pivot.id, rows: ordered("rows"), columns: ordered("columns"), filters: ordered("filters"),
      values: values.map((value) => ({ field: value.field, from: value.from ?? null, aggregation: value.aggregation || null, share: value.share || null })),
      valuesOnRows: field("valuesOnRows").checked, valuesPosition: Number(field("valuesPosition").value),
      rowTotals: field("rowTotals").checked, columnTotals: field("columnTotals").checked, hidden, slicers,
      newSlicers: checked("newSlicer"),
    }).then(close, fail(app));
  });
  return null;
}

// MARK: - Passwords

/** Asks for the password a locked workbook opens with; null when given up on. */
export function askPassword(app, name, wasWrong) {
  return new Promise((resolve) => {
    const label = t("Protection.Password");
    const { form, close, backdrop, field } = openSheet(app, {
      title: t("Password.Open.Title", name),
      body: `
        <div class="app__tool-stack">
          <p class="ds-sheet__message">${escapeHTML(t(wasWrong ? "Password.Open.Wrong" : "Password.Open.Message"))}</p>
          ${html.input("password", label, "", `type="password" autocomplete="off" placeholder="${escapeHTML(label)}" data-first`)}
        </div>`,
      buttons: `${html.button(t("Common.Cancel"), "data-close")}${html.primary(t("Password.Open.Confirm"))}`,
    });
    let answer = null;
    form.addEventListener("submit", () => {
      if (!field("password").value) return;
      answer = field("password").value;
      close();
    });
    new MutationObserver((_, observer) => {
      if (backdrop.isConnected) return;
      observer.disconnect();
      resolve(answer);
    }).observe(app.root, { childList: true });
  });
}

/** Sets, changes or takes away the password the workbook is saved with. */
export function showPassword(app) {
  const input = (name, key, first) => html.input(name, t(key), "",
    `type="password" autocomplete="new-password" placeholder="${escapeHTML(t(key))}" ${first ? "data-first" : ""}`);
  const { form, close, field } = openSheet(app, {
    title: t("Password.Set.Title"),
    body: `
      <div class="app__tool-stack">
        <p class="ds-sheet__message">${escapeHTML(t("Password.Set.Message"))}</p>
        ${input("password", "Password.Set.Placeholder", true)}
        ${input("again", "Password.Set.Again", false)}
      </div>`,
    buttons: `${html.button(t("Common.Cancel"), "data-close")}${html.primary(t("Common.OK"))}`,
  });
  form.addEventListener("submit", () => {
    if (field("password").value !== field("again").value) {
      app.showMessage(t("Password.Set.Mismatch"), "error");
      field("again").select();
      return;
    }
    app.engine.call("password", { password: field("password").value }).then(close, fail(app));
  });
}

// MARK: - Charts

export const CHART_KINDS = ["column", "bar", "line", "area", "pie", "doughnut", "scatter", "bubble", "radar", "stock"];
const kindLabel = (kind) => t(`Chart.Kind.${kind[0].toUpperCase()}${kind.slice(1)}`);

export function chartKindItems(app) {
  const allowed = Boolean(app.document && app.engine.info?.allowsCharts && !app.engine.layout?.chart);
  return CHART_KINDS.map((kind) => ({
    label: kindLabel(kind), disabled: !allowed,
    action: async () => {
      try {
        const result = await app.engine.call("addChart", { kind });
        await app.grid.refreshCharts();
        app.grid.selectChart(result.chart);
      } catch (error) {
        fail(app)(error);
      }
    },
  }));
}

const SHAPE_KINDS = [
  ["rectangle", "Shape.Kind.Rectangle"], ["roundedRectangle", "Shape.Kind.RoundedRectangle"], ["ellipse", "Shape.Kind.Oval"],
  ["line", "Shape.Kind.Line"], ["arrow", "Shape.Kind.Arrow"], ["textBox", "Shape.Kind.TextBox"],
];

/** Where a new object of a size goes: the middle of what is on screen, in sheet points. */
function newObjectFrame(app, width, height) {
  const grid = app.grid, z = grid.zoom;
  const left = Math.max(0, grid.sheetX(grid.rowHeaderWidth)), top = Math.max(0, grid.sheetY(grid.headerHeight));
  const visibleWidth = (grid.root.clientWidth - grid.rowHeaderWidth) / z, visibleHeight = (grid.root.clientHeight - grid.headerHeight) / z;
  return {
    x: Math.max(left + 12, left + (visibleWidth - width) / 2), y: Math.max(top + 12, top + (visibleHeight - height) / 2), w: width, h: height,
  };
}

async function addObject(app, command, args) {
  const result = await app.engine.call(command, args);
  await app.grid.refreshCharts();
  if (result?.object) app.grid.selectChart(result.object);
}

/** Reads a picked image upright, no larger than a reader needs, as PNG or JPEG. */
async function pictureFrom(file) {
  const bitmap = await createImageBitmap(file, { imageOrientation: "from-image" });
  const scale = Math.min(1, 2400 / Math.max(bitmap.width, bitmap.height));
  const canvas = document.createElement("canvas");
  canvas.width = Math.max(1, Math.round(bitmap.width * scale));
  canvas.height = Math.max(1, Math.round(bitmap.height * scale));
  canvas.getContext("2d").drawImage(bitmap, 0, 0, canvas.width, canvas.height);
  const jpeg = file.type === "image/jpeg";
  const url = canvas.toDataURL(jpeg ? "image/jpeg" : "image/png", 0.85);
  return { data: url.slice(url.indexOf(",") + 1), type: jpeg ? "jpeg" : "png", width: canvas.width, height: canvas.height };
}

function pickPicture(app) {
  const input = document.createElement("input");
  input.type = "file";
  input.accept = "image/*";
  input.addEventListener("change", async () => {
    const file = input.files?.[0];
    if (!file) return;
    try {
      const picture = await pictureFrom(file);
      const scale = Math.min(1, 320 / Math.max(picture.width, picture.height));
      await addObject(app, "addPicture", { data: picture.data, type: picture.type, ...newObjectFrame(app, picture.width * scale, picture.height * scale) });
    } catch {
      fail(app)(new Error(t("Error.Picture.Unreadable")));
    }
  });
  input.click();
}

export function objectItems(app) {
  const allowed = Boolean(app.document && app.engine.info?.allowsCharts && !app.engine.layout?.chart);
  const selected = app.grid.charts.find((entry) => entry.id === app.grid.selectedChart && entry.object);
  return [
    { label: t("Mac.Menu.InsertPicture"), disabled: !allowed, action: () => pickPicture(app) },
    {
      label: t("Mac.Menu.InsertShape"),
      submenu: SHAPE_KINDS.map(([kind, label]) => ({
        label: t(label), disabled: !allowed,
        action: () => addObject(app, "addShape", { kind, ...newObjectFrame(app, kind === "line" || kind === "arrow" ? 160 : 180, kind === "line" || kind === "arrow" ? 80 : 110) }).catch(fail(app)),
      })),
    },
    { label: t("Object.Format"), disabled: !allowed || !selected?.editable, action: () => showObject(app, selected.id).catch(fail(app)) },
  ];
}

/** A colour as a colour well takes it: six hex digits, or the last six of an ARGB's eight. */
export function wellColor(hex, fallback = "4472C4") {
  const digits = /^(?:[0-9a-f]{2})?([0-9a-f]{6})$/i.exec(hex ?? "")?.[1] ?? fallback;
  return `#${digits.toLowerCase()}`;
}

/** A picture's crop, or a shape's fill, outline and text, with the turn, description and anchoring both have. */
export async function showObject(app, id) {
  const { response } = await app.engine.send({ cmd: "charts" });
  const object = response.result?.objects?.find((entry) => entry.id === id);
  if (!object?.editable) return;
  const shape = object.shape;
  const isLine = shape && (shape.kind === "line" || shape.kind === "arrow");
  const check = (name, label, on) => html.check(name, label, on);
  const color = (name, label, hex) => `<input type="color" class="ds-color-well" name="${name}" value="${wellColor(hex)}" aria-label="${escapeHTML(label)}">`;
  const amount = (name, label, value, attributes) => html.input(name, label, String(value), `type="number" ${attributes}`);
  const percent = (value) => Math.round(value * 100);
  let rows = "";
  if (shape) {
    if (!isLine) rows += html.row(t("Object.Fill"), check("hasFill", t("Object.Fill"), shape.fill != null) + color("fill", t("Object.Fill"), shape.fill));
    rows += html.row(t(isLine ? "Object.Line" : "Object.Outline"), check("hasOutline", t(isLine ? "Object.Line" : "Object.Outline"), shape.outline != null) + color("outline", t("Object.Color"), shape.outline ?? "2F528F"));
    rows += html.row(t("Object.OutlineWidth"), amount("outlineWidth", t("Object.OutlineWidth"), shape.outlineWidth, 'min="0.25" max="24" step="0.25"'));
    if (isLine) {
      rows += html.row(t("Shape.Kind.Arrow"), check("arrowStart", t("Object.ArrowStart"), shape.arrowStart) + check("arrowEnd", t("Object.ArrowEnd"), shape.arrowEnd));
    } else {
      rows += html.row(t("Object.Text"), `<textarea class="ds-text-input" name="text" aria-label="${escapeHTML(t("Object.Text"))}" rows="3">${escapeHTML(shape.text)}</textarea>`);
      rows += html.row(t("Object.TextColor"), color("textColor", t("Object.TextColor"), shape.textColor));
      rows += html.row(t("Object.FontSize"), amount("fontSize", t("Object.FontSize"), shape.fontSize, 'min="6" max="96" step="1"'));
      rows += html.row(t("Object.Align"), html.popup("align", t("Object.Align"), [["leading", t("Object.Align.Leading")], ["center", t("Object.Align.Center")], ["trailing", t("Object.Align.Trailing")]], shape.align));
      rows += html.row(t("Object.VerticalAlign"), html.popup("anchor", t("Object.VerticalAlign"), [["top", t("Object.Anchor.Top")], ["center", t("Object.Anchor.Middle")], ["bottom", t("Object.Anchor.Bottom")]], shape.anchor));
    }
  } else {
    const edges = [["cropLeft", "Object.Crop.Left"], ["cropTop", "Object.Crop.Top"], ["cropRight", "Object.Crop.Right"], ["cropBottom", "Object.Crop.Bottom"]];
    edges.forEach(([name, label], index) => {
      rows += html.row(`${t("Object.Crop")} — ${t(label)} (%)`, amount(name, `${t("Object.Crop")} — ${t(label)}`, percent(object.picture.crop[index]), 'min="0" max="45" step="1"'));
    });
  }
  rows += html.row(t("Object.Rotation"), amount("rotation", t("Object.Rotation"), Math.round(object.rotation), 'min="0" max="359" step="1"'));
  rows += html.row(t("Object.Anchoring"), html.popup("anchoring", t("Object.Anchoring"),
    [["twoCell", t("Object.Anchoring.TwoCell")], ["oneCell", t("Object.Anchoring.OneCell")], ["absolute", t("Object.Anchoring.Absolute")]], object.anchoring));
  rows += html.row(t("Object.AltText"), html.input("alt", t("Object.AltText"), object.alt, `placeholder="${escapeHTML(t("Object.AltText.Footer"))}"`));
  const { backdrop, form, close, field } = openSheet(app, {
    title: t("Object.Title"),
    body: `<div class="ds-form">${rows}</div>`,
    buttons: `
      ${html.button(t(object.picture ? "Picture.Menu.Delete" : "Drawing.Menu.Delete"), "data-delete", "ds-button--danger")}
      ${html.button(t("Common.Cancel"), "data-close")}
      ${html.primary(t("DataValidation.Done"))}`,
  });
  backdrop.querySelector("[data-delete]").addEventListener("click", () => app.engine.call("deleteObject", { object: id }).then(close, fail(app)));
  form.addEventListener("submit", () => {
    const hex = (name) => field(name).value.slice(1).toUpperCase();
    const number = (name, fallback) => (Number.isFinite(field(name).valueAsNumber) ? field(name).valueAsNumber : fallback);
    const args = { object: id, rotation: number("rotation", object.rotation), anchoring: field("anchoring").value, alt: field("alt").value };
    if (shape) {
      args.shape = { outline: field("hasOutline").checked ? hex("outline") : null, outlineWidth: number("outlineWidth", shape.outlineWidth) };
      if (isLine) {
        Object.assign(args.shape, { arrowStart: field("arrowStart").checked, arrowEnd: field("arrowEnd").checked });
      } else {
        Object.assign(args.shape, {
          fill: field("hasFill").checked ? hex("fill") : null, text: field("text").value, textColor: hex("textColor"),
          fontSize: number("fontSize", shape.fontSize), align: field("align").value, anchor: field("anchor").value,
        });
      }
    } else {
      args.crop = ["cropLeft", "cropTop", "cropRight", "cropBottom"].map((name, index) => number(name, percent(object.picture.crop[index])) / 100);
    }
    app.engine.call("updateObject", args).then(close, fail(app));
  });
}

export async function showChart(app, id) {
  const { response } = await app.engine.send({ cmd: "charts" });
  const chart = response.result?.charts.find((entry) => entry.id === id);
  if (!chart) return;
  const groups = ["column", "bar", "line", "area"];
  const { backdrop, form, close, field } = openSheet(app, {
    title: t("Panel.Chart.Title"),
    body: `
      <div class="ds-form">
        ${html.row(t("Chart.Section.Type"), html.popup("kind", t("Chart.Section.Type"), CHART_KINDS.map((kind) => [kind, kindLabel(kind)]), chart.kind))}
        <span class="ds-form__label" data-part="grouping">${escapeHTML(t("Chart.Grouping"))}</span>
        <span class="ds-form__control" data-part="grouping">${html.popup("grouping", t("Chart.Grouping"),
          [["standard", t("Chart.Grouping.Standard")], ["stacked", t("Chart.Grouping.Stacked")], ["percentStacked", t("Chart.Grouping.PercentStacked")]], chart.grouping)}</span>
        ${html.row(t("Chart.Section.Title"), html.input("title", t("Chart.Section.Title"), chart.title, `placeholder="${escapeHTML(t("Chart.Title.Placeholder"))}"`))}
        ${html.row(t("Chart.Legend"), html.popup("legend", t("Chart.Legend"),
          [["", t("Chart.Legend.None")], ["b", t("Chart.Legend.Bottom")], ["t", t("Chart.Legend.Top")], ["r", t("Chart.Legend.Right")], ["l", t("Chart.Legend.Left")]],
          ["b", "t", "r", "l"].includes(chart.legend) ? chart.legend : chart.legend ? "r" : ""))}
      </div>`,
    buttons: `
      ${chart.frame ? html.button(t("Chart.Menu.Delete"), "data-delete", "ds-button--danger") : ""}
      ${html.button(t("Common.Cancel"), "data-close")}
      ${html.primary(t("DataValidation.Done"))}`,
  });
  const arrange = () => {
    for (const part of backdrop.querySelectorAll('[data-part="grouping"]')) part.hidden = !groups.includes(field("kind").value);
  };
  arrange();
  field("kind").addEventListener("change", arrange);
  backdrop.querySelector("[data-delete]")?.addEventListener("click", () => app.engine.call("deleteChart", { chart: id }).then(close, fail(app)));
  form.addEventListener("submit", () => {
    const args = { chart: id, kind: field("kind").value, grouping: field("grouping").value, legend: field("legend").value };
    if (field("title").value !== chart.title) args.title = field("title").value;
    app.engine.call("updateChart", args).then(close, fail(app));
  });
}

export async function showNumbersChart(app) {
  const { charts } = await app.engine.call("numbersCharts");
  if (!charts.length) return;
  const { field, form, close } = openSheet(app, {
    title: t("Chart.Menu.Edit"),
    body: `
      <div class="ds-form">
        ${html.row(t("Panel.Chart.Title"), html.popup("chart", t("Panel.Chart.Title"), charts.map((item, index) => [item.id, `${index + 1}. ${item.title}`])))}
      </div>
      <canvas width="720" height="396" style="width:100%;height:auto"></canvas>
      <div class="ds-form">
        ${html.row(t("Chart.Section.Title"), html.input("title", t("Chart.Section.Title")))}
        ${html.row("", html.check("legend", t("Chart.Legend")))}
        ${html.row(t("Object.AltText"), html.input("alt", t("Object.AltText")))}
      </div>`,
    buttons: html.button(t("Common.Cancel"), "data-close") + html.primary(t("DataValidation.Done")),
  });
  const canvas = form.querySelector("canvas");
  const selected = () => charts[field("chart").selectedIndex];
  const layout = document.createElement("div");
  layout.className = "ds-form";
  canvas.after(layout);
  const dimensions = () => Array.from(layout.querySelectorAll("input"));
  function render() {
    const plot = selected().preview;
    canvas.hidden = !plot;
    if (!plot) return;
    const ctx = canvas.getContext("2d");
    ctx.setTransform(2, 0, 0, 2, 0, 0);
    canvas.setAttribute("aria-label", field("alt").value || field("title").value);
    drawChart(ctx, { ...plot, title: field("title").value, legend: field("legend").checked ? "b" : "" }, 360, 198, {
      paper: "#fff", text: "#222", secondary: "#555", grid: "#ddd", emptyText: t("Chart.Empty"),
    });
  }
  function load() {
    const item = selected();
    field("title").value = item.title;
    field("alt").value = item.alt;
    field("legend").checked = item.legend;
    layout.innerHTML = (item.frame ? (item.canResize ? ["x", "y", "width", "height"] : ["x", "y"]) : []).map(key => {
      const label = t("Chart.Frame." + key[0].toUpperCase() + key.slice(1));
      return html.row(label, html.input(key, label, String(item.frame[key]), 'type="number" step="any" required'));
    }).join("");
    for (const input of dimensions()) input.disabled = !item.editable;
    for (const name of ["title", "legend", "alt"]) field(name).disabled = !item.editable;
    form.querySelector('[type="submit"]').disabled = !item.editable;
    render();
  }
  field("chart").addEventListener("change", load);
  form.addEventListener("input", event => {
    if (event.target === field("chart")) return;
    const item = selected();
    field("chart").disabled = field("title").value !== item.title || field("alt").value !== item.alt ||
      field("legend").checked !== item.legend || dimensions().some(input => input.valueAsNumber !== item.frame[input.name]);
    form.querySelector('[type="submit"]').disabled = !item.editable || dimensions().some(input =>
      !Number.isFinite(input.valueAsNumber) || (["width", "height"].includes(input.name) && input.valueAsNumber <= 0));
    render();
  });
  load();
  form.addEventListener("submit", () => {
    const args = { chart: selected().id, title: field("title").value, legend: field("legend").checked, alt: field("alt").value };
    if (!form.reportValidity()) return;
    if (selected().frame) args.frame = Object.fromEntries(dimensions().map(input => [input.name, input.valueAsNumber]));
    app.engine.call("updateNumbersChart", args).then(close, fail(app));
  });
}

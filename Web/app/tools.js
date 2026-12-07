// The tools that work on a sheet's data from a form under the toolbar.

import { t } from "./i18n.js";
import { dismissSheet } from "../design/sheets.js";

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

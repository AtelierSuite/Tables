// Function autocomplete and argument hints for a formula being typed into a
// text field: the cell editor or the formula bar.

let catalog = null;
let loading = null;

/** Every function's name and syntax, fetched once. */
function functions() {
  if (!loading) {
    loading = fetch(new URL("../build/function-reference.json", import.meta.url))
      .then((response) => (response.ok ? response.json() : []))
      .then((entries) => { catalog = entries; })
      .catch(() => { catalog = []; });
  }
  return catalog;
}

const isWordCharacter = (character) => /[\p{L}\p{N}_.]/u.test(character ?? "");

/** The function name being typed just before `caret`, or null. */
export function wordBefore(text, caret) {
  if (!text.startsWith("=")) return null;
  let quoted = false, named = false;
  for (const character of text.slice(1, caret)) {
    if (character === '"' && !named) quoted = !quoted;
    if (character === "'" && !quoted) named = !named;
  }
  if (quoted || named) return null;
  let start = caret;
  while (start > 1 && isWordCharacter(text[start - 1])) start--;
  if (start === caret || !/\p{L}/u.test(text[start])) return null;
  if ("!$:[".includes(text[start - 1])) return null;
  if (isWordCharacter(text[caret]) || text[caret] === "(") return null;
  return { start, prefix: text.slice(start, caret) };
}

/** The innermost call around `caret` and the argument it is in, or null. */
export function callAround(text, caret) {
  if (!text.startsWith("=")) return null;
  const open = [];
  let word = "", quoted = false, named = false, braces = 0, brackets = 0, escaped = false;
  for (const character of text.slice(1, caret)) {
    if (quoted) { if (character === '"') quoted = false; continue; }
    if (named) { if (character === "'") named = false; continue; }
    // A table reference's square brackets, where a comma separates its parts.
    if (brackets > 0) {
      if (escaped) escaped = false;
      else if (character === "'") escaped = true;
      else if (character === "[") brackets++;
      else if (character === "]") brackets--;
      word = "";
      continue;
    }
    if (character === "[") brackets = 1;
    else if (character === '"') quoted = true;
    else if (character === "'") named = true;
    else if (character === "{") braces++;
    else if (character === "}") braces = Math.max(0, braces - 1);
    else if (character === "(") open.push({ name: word.toUpperCase(), argument: 0 });
    else if (character === ")") open.pop();
    else if (character === "," && braces === 0 && open.length) open[open.length - 1].argument++;
    word = isWordCharacter(character) ? word + character : "";
  }
  return open.findLast((call) => call.name) ?? null;
}

/** A syntax cut around one argument: [before, current, after]. */
export function syntaxParts(syntax, argument) {
  const opening = syntax.indexOf("("), closing = syntax.lastIndexOf(")");
  if (opening < 0 || closing <= opening) return [syntax, "", ""];
  const pieces = syntax.slice(opening + 1, closing).split(", ");
  const repeats = /\.\.\.|…/.test(pieces[pieces.length - 1] ?? "");
  if (repeats && pieces.length >= 2) pieces.splice(-2, 2, pieces.slice(-2).join(", "));
  let index = argument;
  if (index >= pieces.length) {
    if (!repeats) return [syntax, "", ""];
    index = pieces.length - 1;
  }
  if (!pieces[index]) return [syntax, "", ""];
  return [
    syntax.slice(0, opening + 1) + pieces.slice(0, index).map((piece) => piece + ", ").join(""),
    pieces[index],
    pieces.slice(index + 1).map((piece) => ", " + piece).join("") + syntax.slice(closing),
  ];
}

export class FormulaAssist {
  /** @param {HTMLInputElement | HTMLTextAreaElement} input */
  constructor(input) {
    this.input = input;
    this.matches = [];
    this.selected = 0;
    this.word = null;
    this.dismissed = false;
    this.panel = document.createElement("div");
    this.panel.className = "formula-assist";
    this.panel.hidden = true;
    document.body.append(this.panel);
    // Taking a name with the pointer must not take the caret out of the field.
    this.panel.addEventListener("mousedown", (event) => {
      event.preventDefault();
      const row = event.target.closest("[data-index]");
      if (row) this.accept(this.matches[Number(row.dataset.index)]);
    });
    input.addEventListener("input", () => { this.dismissed = false; this.update(); });
    for (const type of ["keyup", "click", "focus"]) input.addEventListener(type, () => this.update());
    input.addEventListener("blur", () => this.hide());
  }

  get isOpen() { return !this.panel.hidden && this.matches.length > 0; }

  hide() {
    this.panel.hidden = true;
    this.matches = [];
  }

  /** True when the key was the list's: arrows through it, Tab or Enter to take a name, Escape to put it away. */
  handleKey(event) {
    if (!this.isOpen || event.metaKey || event.ctrlKey || event.altKey) return false;
    switch (event.key) {
      case "ArrowDown": this.selected = (this.selected + 1) % this.matches.length; break;
      case "ArrowUp": this.selected = (this.selected + this.matches.length - 1) % this.matches.length; break;
      case "Tab": case "Enter": this.accept(this.matches[this.selected]); break;
      case "Escape": this.dismissed = true; this.hide(); break;
      default: return false;
    }
    event.preventDefault();
    if (this.isOpen) this.show();
    return true;
  }

  accept(entry) {
    if (!entry || !this.word) return;
    const { input } = this;
    const insert = entry.name + "(";
    input.value = input.value.slice(0, this.word.start) + insert + input.value.slice(input.selectionEnd);
    const caret = this.word.start + insert.length;
    input.setSelectionRange(caret, caret);
    input.dispatchEvent(new Event("input"));
  }

  update() {
    const { input } = this;
    const text = input.value;
    const all = functions();
    if (this.dismissed || document.activeElement !== input || !text.startsWith("=") || input.selectionStart !== input.selectionEnd) {
      this.hide();
      return;
    }
    if (!all) {
      loading.then(() => this.update());
      return;
    }
    const caret = input.selectionEnd;
    this.word = wordBefore(text, caret);
    if (this.word) {
      const prefix = this.word.prefix.toUpperCase();
      const found = all.filter((entry) => entry.name.startsWith(prefix)).slice(0, 8);
      if (found.length) {
        if (found.map((entry) => entry.name).join() !== this.matches.map((entry) => entry.name).join()) this.selected = 0;
        this.matches = found;
        this.show();
        return;
      }
    }
    this.matches = [];
    const call = callAround(text, caret);
    const entry = call && all.find((candidate) => candidate.name === call.name);
    if (!entry) {
      this.hide();
      return;
    }
    const [before, current, after] = syntaxParts(entry.syntax, call.argument);
    const hint = document.createElement("div");
    hint.className = "formula-assist__hint";
    const strong = document.createElement("strong");
    strong.textContent = current;
    hint.append(before, strong, after);
    this.panel.replaceChildren(hint);
    this.place();
  }

  show() {
    this.panel.replaceChildren(...this.matches.map((entry, index) => {
      const row = document.createElement("div");
      row.className = "formula-assist__row";
      row.dataset.index = String(index);
      if (index === this.selected) row.dataset.highlighted = "";
      const name = document.createElement("span");
      name.className = "formula-assist__name";
      name.textContent = entry.name;
      const syntax = document.createElement("span");
      syntax.className = "formula-assist__syntax";
      syntax.textContent = entry.syntax.slice(entry.name.length);
      row.append(name, syntax);
      return row;
    }));
    this.place();
  }

  place() {
    const frame = this.input.getBoundingClientRect();
    this.panel.hidden = false;
    const height = this.panel.offsetHeight;
    const below = frame.bottom + 4 + height <= window.innerHeight;
    this.panel.style.left = `${Math.max(8, Math.min(frame.left, window.innerWidth - this.panel.offsetWidth - 8))}px`;
    this.panel.style.top = `${below ? frame.bottom + 4 : Math.max(8, frame.top - 4 - height)}px`;
  }
}

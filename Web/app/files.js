// Opening and saving files on the user's device. Where the browser has the File
// System Access API, documents save back in place; elsewhere they open through
// a file picker and save as downloads.

import { t } from "./i18n.js";

const openTypes = () => [
  {
    description: t("Web.FileType.Spreadsheets"),
    accept: {
      "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": [".xlsx"],
      "application/vnd.ms-excel.sheet.macroEnabled.12": [".xlsm"],
      "application/vnd.openxmlformats-officedocument.spreadsheetml.template": [".xltx"],
      "application/vnd.ms-excel.template.macroEnabled.12": [".xltm"],
      "application/vnd.oasis.opendocument.spreadsheet": [".ods"],
      "application/vnd.ms-excel.sheet.binary.macroEnabled.12": [".xlsb"],
      "application/vnd.ms-excel": [".xls"],
      "application/vnd.apple.numbers": [".numbers"],
      "text/csv": [".csv"],
      "text/tab-separated-values": [".tsv", ".tab"],
      "text/plain": [".txt"],
    },
  },
];

export const SAVE_TYPES = {
  xlsx: { descriptionKey: "Web.FileType.Workbook", mime: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", extension: ".xlsx" },
  xlsm: { descriptionKey: "Web.FileType.MacroWorkbook", mime: "application/vnd.ms-excel.sheet.macroEnabled.12", extension: ".xlsm" },
  numbers: { descriptionKey: "Web.FileType.Numbers", mime: "application/vnd.apple.numbers", extension: ".numbers" },
  csv: { descriptionKey: "Web.FileType.CSV", mime: "text/csv", extension: ".csv" },
  tsv: { descriptionKey: "Web.FileType.TSV", mime: "text/tab-separated-values", extension: ".tsv" },
  pdf: { descriptionKey: "Web.FileType.PDF", mime: "application/pdf", extension: ".pdf" },
};

export const canSaveInPlace = typeof globalThis.showSaveFilePicker === "function";

/**
 * Asks the user for a file to open.
 * @returns {Promise<{ name: string, bytes: Uint8Array, handle?: FileSystemFileHandle } | null>}
 */
export async function pickFile() {
  if (typeof window.showOpenFilePicker === "function") {
    try {
      const [handle] = await window.showOpenFilePicker({ types: openTypes(), excludeAcceptAllOption: false, multiple: false });
      return readHandle(handle);
    } catch (error) {
      if (error?.name === "AbortError") return null;
      throw error;
    }
  }
  // Safari can drop the change event of an input that isn't in the document,
  // leaving the first pick unanswered, so the input stays in it until it answers.
  return new Promise((resolve) => {
    const input = document.createElement("input");
    input.type = "file";
    input.accept = Object.values(openTypes()[0].accept).flat().join(",");
    input.hidden = true;
    input.addEventListener("change", async () => {
      input.remove();
      const file = input.files?.[0];
      resolve(file ? { name: file.name, bytes: new Uint8Array(await file.arrayBuffer()) } : null);
    });
    input.addEventListener("cancel", () => {
      input.remove();
      resolve(null);
    });
    document.body.append(input);
    input.click();
  });
}

/** Reads a file the user picked earlier, asking again for permission when the browser wants that. */
export async function readHandle(handle) {
  if (handle.queryPermission && (await handle.queryPermission({ mode: "read" })) !== "granted") {
    if ((await handle.requestPermission({ mode: "read" })) !== "granted") return null;
  }
  const file = await handle.getFile();
  return { name: file.name, bytes: new Uint8Array(await file.arrayBuffer()), handle };
}

/** Writes bytes into a file the user picked, asking for permission to write when needed. */
export async function writeHandle(handle, bytes) {
  if (handle.queryPermission && (await handle.queryPermission({ mode: "readwrite" })) !== "granted") {
    if ((await handle.requestPermission({ mode: "readwrite" })) !== "granted") return false;
  }
  const writable = await handle.createWritable();
  await writable.write(bytes);
  await writable.close();
  return true;
}

/**
 * Asks where to save, and saves there; downloads instead where the browser can't ask.
 * @returns {Promise<{ name: string, handle?: FileSystemFileHandle } | null>}
 */
export async function saveFileAs(bytes, suggestedName, format) {
  const type = SAVE_TYPES[format];
  if (canSaveInPlace) {
    try {
      const handle = await window.showSaveFilePicker({
        suggestedName,
        types: [{ description: t(type.descriptionKey), accept: { [type.mime]: [type.extension] } }],
      });
      if (!(await writeHandle(handle, bytes))) return null;
      return { name: handle.name, handle };
    } catch (error) {
      if (error?.name === "AbortError") return null;
      throw error;
    }
  }
  download(bytes, suggestedName, type.mime);
  return { name: suggestedName };
}

export function download(bytes, name, mime) {
  const url = URL.createObjectURL(new Blob([bytes], { type: mime }));
  const link = document.createElement("a");
  link.href = url;
  link.download = name;
  link.hidden = true;
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(url), 10_000);
}

/** Files the operating system asked the installed app to open (manifest file_handlers). */
export function onLaunchFiles(callback) {
  if (!("launchQueue" in window)) return;
  window.launchQueue.setConsumer(async (params) => {
    const handle = params.files?.[0];
    if (handle) callback(await readHandle(handle));
  });
}

async function readPackage(directory) {
  const parts = [], files = [];
  async function* children(folder) {
    if (folder.values) {
      yield* folder.values();
      return;
    }
    const reader = folder.createReader();
    for (;;) {
      const batch = await new Promise((resolve, reject) => reader.readEntries(resolve, reject));
      if (!batch.length) return;
      yield* batch;
    }
  }
  async function collect(folder, prefix) {
    for await (const entry of children(folder)) {
      const path = prefix + entry.name;
      if (entry.kind === "directory" || entry.isDirectory) await collect(entry, path + "/");
      else {
        const file = entry.getFile ? await entry.getFile()
          : await new Promise((resolve, reject) => entry.file(resolve, reject));
        parts.push({ path, size: file.size });
        files.push(file);
      }
    }
  }
  await collect(directory, "");
  return { name: directory.name, parts, bytes: new Uint8Array(await new Blob(files).arrayBuffer()) };
}

/** Files dropped onto the window. */
export function onDroppedFiles(element, callback, onHover, onError) {
  element.addEventListener("dragover", (event) => {
    if (![...(event.dataTransfer?.types ?? [])].includes("Files")) return;
    event.preventDefault();
    onHover?.(true);
  });
  element.addEventListener("dragleave", (event) => {
    if (event.relatedTarget && element.contains(event.relatedTarget)) return;
    onHover?.(false);
  });
  element.addEventListener("drop", async (event) => {
    onHover?.(false);
    const item = [...(event.dataTransfer?.items ?? [])].find((entry) => entry.kind === "file");
    if (!item) return;
    event.preventDefault();
    const fallback = item.getAsFile();
    const legacy = item.webkitGetAsEntry?.();
    const handle = await item.getAsFileSystemHandle?.() ?? legacy;
    if (handle?.kind === "directory" || handle?.isDirectory) {
      if (/\.numbers$/i.test(handle.name)) {
        try { callback(await readPackage(handle)); }
        catch (error) { onError?.(handle.name, error); }
      }
      return;
    }
    if (handle?.kind === "file") {
      callback(await readHandle(handle));
      return;
    }
    const file = fallback;
    if (file) callback({ name: file.name, bytes: new Uint8Array(await file.arrayBuffer()) });
  });
}

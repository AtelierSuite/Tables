// Tests for the app's own logic that needs no browser, run with Node's built-ins only:
//
//   node Web/tests/app.mjs

import { strict as assert } from "node:assert";
import { wellColor } from "../app/tools.js";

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

if (failures) {
  console.log(`\n${failures} failed`);
  process.exit(1);
}
console.log("\nAll passed");

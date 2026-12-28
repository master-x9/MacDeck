const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const document = {getElementById() {}, querySelectorAll() { return []; }, addEventListener() {}};
const app = vm.createContext({document, window: document});
vm.runInContext(fs.readFileSync(path.join(__dirname, "../ui/app.js"), "utf8"), app);
const page = {tiles: Array(20).fill(null)};
page.tiles[3] = {span: "large"};
page.tiles[9] = {id: "last"};

const neo = app.cellsFor(page);
assert.equal(neo.length, 8);
assert.equal(neo[3].width, 1);
assert.equal(neo[3].height, 1);
vm.runInContext("rows = 3", app);
const classic = app.cellsFor(page);
assert.equal(classic.length, 15);
assert.equal(classic[3].width, 1);
assert.equal(page.tiles[9].id, "last");
page.tiles[9] = null;
assert.equal(app.cellsFor(page)[9], null);
vm.runInContext("rows = 4", app);
assert.equal(app.cellsFor(page).length, 20);
vm.runInContext("rows = 2", app);
page.tiles[3] = null;
page.tiles[2] = {span: "large"};
assert.deepEqual(Array.from(app.cellsFor(page), (cell, i) => cell ? i : null), [0, 1, 2, null, 4, 5, null, null]);

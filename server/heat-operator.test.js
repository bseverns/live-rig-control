import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";
const app = fs.readFileSync(new URL("../src/app.js", import.meta.url), "utf8");
const html = fs.readFileSync(new URL("../public/index.html", import.meta.url), "utf8");

test("H.E.A.T. operator view names unknown endpoint truth and identifies local intent", () => {
  assert.match(html, /id="heat-operator"/);
  assert.match(html, /id="heat-feedback"/);
  assert.match(html, /id="heat-route"/);
  const start = app.indexOf("function renderHeatStatus(");
  assert.notEqual(start, -1, "H.E.A.T. status renderer missing");
  const end = app.indexOf("\nfunction ", start + 1);
  const classes = new Set();
  const context = vm.createContext({ currentProfileId: "heat", oscEnabled: true, oscStatus: "disconnected", midiOutput: null,
    heatOperator: { classList: { toggle: (name, on) => on ? classes.add(name) : classes.delete(name) } },
    heatFeedback: {}, heatRoute: {}, heatState: new Map() });
  vm.runInContext(app.slice(start, end), context);
  context.renderHeatStatus();
  assert.match(context.heatFeedback.textContent, /unknown/i);
  assert.match(context.heatFeedback.textContent, /local intent/i);
  assert.match(context.heatRoute.textContent, /OSC/i);
  assert.match(context.heatRoute.textContent, /disconnected/i);
  context.oscEnabled = false;
  context.renderHeatStatus();
  assert.match(context.heatRoute.textContent, /MIDI/i);
  context.currentProfileId = "msvp";
  context.renderHeatStatus();
  assert.ok(classes.has("hidden"));
});

test("momentary gesture supports keyboard press and safe release on lost capture", () => {
  const start = app.indexOf("function createButtonPad(");
  const end = app.indexOf("\nfunction createSliderPad(", start);
  const events = {}, sent = [];
  const element = { dataset: {}, classList: { add() {}, remove() {} }, addEventListener: (name, handler) => { events[name] = handler; }, setPointerCapture() {} };
  const context = vm.createContext({ document: { createElement: () => element }, getPadState: () => ({ on: false }), padRisk: () => "low", padRiskLabel: () => "low", escapeHtml: x => x, padElements: new Map(), isTogglePad: () => false, handleMomentaryPadPress: () => sent.push("on"), handleMomentaryPadRelease: () => sent.push("off") });
  vm.runInContext(app.slice(start, end), context);
  context.createButtonPad({ id: "cue" });
  events.keydown({ key: " ", repeat: false, preventDefault() {} });
  events.keydown({ key: " ", repeat: true, preventDefault() {} });
  events.keyup({ key: " ", preventDefault() {} });
  events.pointerdown({ pointerId: 1, preventDefault() {} });
  events.lostpointercapture();
  assert.deepEqual(sent, ["on", "off", "on", "off"]);
});

test("clip selection stays selected on repeat and releases only the prior selection", () => {
  const start = app.indexOf("function handleTogglePad(");
  const end = app.indexOf("\nfunction handleMomentaryPadPress(", start);
  const groupStart = app.indexOf("function enforceExclusiveGroup(");
  const groupEnd = app.indexOf("\nfunction getUiConfig(", groupStart);
  const a = { id: "heat_clip_01", toggle: true, group: "clip" };
  const b = { id: "heat_clip_02", toggle: true, group: "clip" };
  const states = new Map(), sent = [];
  const context = vm.createContext({ currentProfileId: "heat", currentProfile: () => ({ pads: [a, b] }),
    getPadState: id => states.get(id) ?? { on: false }, setPadState: (id, state) => states.set(id, state),
    setPadUi: () => {}, addLog: () => {}, sendOutputs: (pad, state) => sent.push([pad.id, state]),
    getGroupInfo: pad => ({ id: pad.group, exclusive: true }), isTogglePad: pad => pad.toggle });
  vm.runInContext(app.slice(start, end) + app.slice(groupStart, groupEnd), context);
  context.handleTogglePad(a);
  assert.deepEqual(sent, [[a.id, "on"]]);
  context.handleTogglePad(a);
  assert.equal(states.get(a.id).on, true);
  assert.deepEqual(sent, [[a.id, "on"], [a.id, "on"]]);
  context.handleTogglePad(b);
  assert.equal(states.get(a.id).on, false);
  assert.equal(states.get(b.id).on, true);
  assert.deepEqual(sent.slice(-2), [[a.id, "off"], [b.id, "on"]]);
});

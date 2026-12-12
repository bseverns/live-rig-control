import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import vm from "node:vm";

const source = fs.readFileSync(new URL("../src/app.js", import.meta.url), "utf8");
const sender = source.slice(source.indexOf("function sendOutputs("), source.indexOf("function dumpState()"));

function setup(profile = "heat") {
  const events = [];
  const context = vm.createContext({
    currentProfileId: profile, oscEnabled: true, oscStatus: "connected", midiOutput: {},
    heatSceneRoutes: new Map(), getProfileVelocityOverride: () => null, getProfileVelocity: () => 100,
    sendNote: (...args) => events.push(["midi", args[5]]), sendCC: () => {}, sendProgramValue: () => {}, sendRealtime: () => {},
    sendOscMessage: (pad, state) => { events.push(["osc", state, pad.queuePolicy]); return true; },
    addLog: () => {}, recordSent: () => {}
  });
  vm.runInContext(sender, context);
  return { context, events };
}
const cue = { id: "heat_cue_payday", midi: { type: "note", channel: 10, note: 65 }, osc: { address: "/video/scene/payday" }, queuePolicy: "ttl" };

test("heat scene press and release use only OSC even if connection settings change", () => {
  const { context, events } = setup();
  context.sendOutputs(cue, "on");
  context.oscEnabled = false;
  context.sendOutputs(cue, "off");
  assert.deepEqual(events, [["osc", "on", "never"], ["osc", "off", "never"]]);
});

test("heat scene MIDI fallback requires OSC to be disabled before press", () => {
  const { context, events } = setup();
  context.oscEnabled = false;
  context.sendOutputs(cue, "on");
  context.oscEnabled = true;
  context.sendOutputs(cue, "off");
  assert.deepEqual(events, [["midi", true], ["midi", false]]);
});

test("unrelated profiles retain their configured MIDI and OSC outputs", () => {
  const { context, events } = setup("other");
  context.sendOutputs(cue, "on");
  assert.deepEqual(events, [["midi", true], ["osc", "on", "ttl"]]);
});

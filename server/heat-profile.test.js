import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const serverDir = path.dirname(fileURLToPath(import.meta.url));
const mappings = JSON.parse(
  fs.readFileSync(path.join(serverDir, "..", "src", "mappings.json"), "utf8")
);
const heat = mappings.profiles.heat;
const byId = new Map(heat.pads.map((pad) => [pad.id, pad]));

test("heat profile has the expected 38-pad shape and grid", () => {
  assert.equal(heat.label, "H.E.A.T. Operator");
  assert.deepEqual(heat.gridSize, [8, 6]);
  assert.equal(heat.pads.length, 38);

  const ids = new Set();
  for (const pad of heat.pads) {
    assert.equal(ids.has(pad.id), false, `duplicate pad id: ${pad.id}`);
    ids.add(pad.id);
    assert.ok(pad.row >= 0 && pad.row < 6, `${pad.id} row outside grid`);
    assert.ok(pad.col >= 0 && pad.col < 8, `${pad.id} col outside grid`);
  }
});

test("heat song cues and clip lanes use the canonical IDs and channels", () => {
  const cues = ["heat_cue_payday", "heat_cue_whips", "heat_cue_yahoo"];
  for (const [index, id] of cues.entries()) {
    const pad = byId.get(id);
    assert.ok(pad, `${id} exists`);
    assert.equal(pad.midi.type, "note");
    assert.equal(pad.midi.channel, 10);
    assert.equal(pad.midi.note, 65 + index);
    assert.equal(pad.midi.onVelocity, 127);
    assert.ok(pad.osc.address.startsWith("/video/scene/"));
  }

  const clips = heat.pads.filter((pad) => /^heat_clip_\d\d$/.test(pad.id));
  assert.equal(clips.length, 8);
  for (const [index, pad] of clips.entries()) {
    assert.equal(pad.midi.note, 72 + index);
    assert.equal(pad.midi.channel, 10);
    assert.equal(pad.toggle, true);
    assert.equal(pad.group?.id, "heat_clip");
    assert.equal(pad.group?.mode, "exclusive");
  }
});

test("blackout, manual override, reset, analysis depth, and speed are wired", () => {
  assert.equal(byId.get("heat_blackout").osc.address, "/rig/state/blackout");
  assert.equal(byId.get("heat_blackout").midi.note, 63);
  assert.equal(byId.get("heat_manual_override").osc.address, "/rig/state/manual_override");
  assert.equal(byId.get("heat_manual_override").midi.cc, 64);
  assert.equal(byId.get("heat_memory_reset").osc.address, "/msvp/memory/reset");
  assert.deepEqual(byId.get("heat_memory_reset").osc.args, ["all"]);
  assert.equal(byId.get("heat_analysis_depth").midi.channel, 15);
  assert.equal(byId.get("heat_analysis_depth").midi.cc, 90);
  assert.equal(byId.get("heat_speed").midi.cc, 86);
  assert.equal(byId.get("heat_speed").ui.min, 0);
  assert.equal(byId.get("heat_speed").ui.max, 127);
});

test("simulation sends canonical payload for a song cue on", () => {
  const out = execFileSync(
    process.execPath,
    ["simulate-mapping.js", "--id", "heat_cue_payday", "--state", "on"],
    { cwd: serverDir, encoding: "utf8" }
  );
  assert.match(out, /OSC -> \/video\/scene\/payday \[1\]/);
  assert.match(out, /MIDI -> note ch10 note 65 vel 127/);
});

test("simulation keeps the current clip on clip-off and latches blackout on", () => {
  const clipOff = execFileSync(
    process.execPath,
    ["simulate-mapping.js", "--id", "heat_clip_01", "--state", "off"],
    { cwd: serverDir, encoding: "utf8" }
  );
  assert.match(clipOff, /OSC -> \/msvp\/clip\/select \[""\]/);

  const blackoutOn = execFileSync(
    process.execPath,
    ["simulate-mapping.js", "--id", "heat_blackout", "--state", "on"],
    { cwd: serverDir, encoding: "utf8" }
  );
  assert.match(blackoutOn, /OSC -> \/rig\/state\/blackout \[1\]/);
});
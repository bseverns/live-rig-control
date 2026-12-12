import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const read = name => fs.readFileSync(new URL(`../src/${name}`, import.meta.url), 'utf8');
const pads = JSON.parse(read('mappings.json')).profiles.heat.pads;

function setup() {
  const packets = [], midi = [], elements = new Map();
  class Socket {
    static OPEN = 1;
    constructor(url) { this.url = url; this.sent = []; this.readyState = 0; Socket.instance = this; }
    open() { this.readyState = 1; this.onopen(); }
    send(value) { const packet = JSON.parse(value); packets.push(packet); this.sent.push(packet); }
    close() { this.readyState = 3; }
  }
  const storage = new Map();
  const window = { location: { protocol: 'http:', hostname: 'localhost', search: '' }, localStorage: { getItem: key => storage.get(key) ?? null, setItem: (key, value) => storage.set(key, value) }, setTimeout: () => 1, clearTimeout() {}, addEventListener() {} };
  const client = vm.createContext({ window, WebSocket: Socket, console });
  vm.runInContext(read('oscClient.js').replaceAll('export ', ''), client);
  const midiClient = vm.createContext({});
  vm.runInContext(read('midi.js').replaceAll('export ', ''), midiClient);
  const document = { getElementById(id) {
    if (!elements.has(id)) elements.set(id, { checked: false, addEventListener(name, fn) { this[name] = fn; }, classList: { toggle() {}, add() {}, remove() {}, contains() { return false; } } });
    return elements.get(id);
  } };
  const context = vm.createContext({ window, document, console, URL, URLSearchParams, ...Object.fromEntries(['connectOscBridge', 'disconnectOscBridge', 'sendOscMessage', 'sendOscValue'].map(k => [k, client[k]])), ...Object.fromEntries(['sendNote', 'sendCC', 'sendProgramChange', 'sendRealtime'].map(k => [k, midiClient[k]])), pads, midi });
  vm.runInContext(read('app.js').replace(/^import[\s\S]*?from "\.\/oscClient\.js";\n/, '').replace(/main\(\);\s*$/, ''), context);
  vm.runInContext(`currentProfileId = 'heat'; profiles = [{id:'heat', pads}]; oscEnabled = true; midiOutput = {send: bytes => midi.push(bytes)}; renderLogs = () => {}; renderStatus = () => {}; renderConnections = () => {}; bindUi();`, context);
  client.subscribeOscStatus(({ status }) => vm.runInContext(`oscStatus = ${JSON.stringify(status)}`, context));
  return { context, client, Socket, packets, midi, elements, run: code => vm.runInContext(code, context) };
}

test('failed blackout does not advance state and repeated safe blackout does not toggle MIDI off', () => {
  const h = setup();
  h.run(`handleTogglePad(pads.find(p => p.id === 'heat_blackout'))`);
  assert.equal(h.run(`getPadState('heat_blackout').on`), false);
  assert.equal(h.run(`getPadState('heat_blackout').lastSent`), null);
  h.client.connectOscBridge('ws://localhost'); h.Socket.instance.open();
  h.run(`handleTogglePad(pads.find(p => p.id === 'heat_blackout'))`);
  assert.deepEqual(h.packets.map(p => p.args[0]), [1]);
  h.run('safeBlackout(); safeBlackout()');
  assert.deepEqual(h.packets.map(p => p.args[0]), [1, 1, 1]);
  assert.equal(h.midi.length, 0);
});

test('blackout off remains pinned to OSC after OSC is disabled', () => {
  const h = setup(); h.client.connectOscBridge('ws://localhost'); h.Socket.instance.open();
  h.run(`handleTogglePad(pads.find(p => p.id === 'heat_blackout'))`);
  h.elements.get('osc-enabled').change();
  h.run(`handleTogglePad(pads.find(p => p.id === 'heat_blackout'))`);
  assert.equal(h.run(`getPadState('heat_blackout').on`), true);
  assert.equal(h.midi.length, 0);
  h.elements.get('osc-enabled').checked = true;
  h.elements.get('osc-enabled').change(); h.client.connectOscBridge('ws://localhost'); h.Socket.instance.open();
  h.run(`handleTogglePad(pads.find(p => p.id === 'heat_blackout'))`);
  assert.deepEqual(h.packets.map(p => p.args[0]), [1, 0]);
  assert.equal(h.run(`getPadState('heat_blackout').on`), false);
});

test('safe blackout never repeats a latched MIDI note after enabling OSC', () => {
  const h = setup();
  h.elements.get('osc-enabled').change();
  h.run(`handleTogglePad(pads.find(p => p.id === 'heat_blackout'))`);
  h.elements.get('osc-enabled').checked = true;
  h.elements.get('osc-enabled').change(); h.client.connectOscBridge('ws://localhost'); h.Socket.instance.open();
  h.run('safeBlackout(); safeBlackout()');
  assert.equal(h.midi.filter(bytes => bytes[1] === 63 && bytes[0] === 153).length, 1);
  assert.equal(h.packets.length, 0);
});

test('disabling OSC releases held effects before closing the real client', () => {
  const h = setup(); h.client.connectOscBridge('ws://localhost'); h.Socket.instance.open();
  h.run(`handleMomentaryPadPress(pads.find(p => p.id === 'heat_effect_hold')); handleMomentaryPadPress(pads.find(p => p.id === 'heat_effect_rgb_displace')); currentProfileId = 'other'`);
  h.elements.get('osc-enabled').change();
  h.run(`handleMomentaryPadRelease(pads.find(p => p.id === 'heat_effect_hold')); handleMomentaryPadRelease(pads.find(p => p.id === 'heat_effect_rgb_displace'))`);
  assert.deepEqual(h.packets.map(p => [...p.args]), [['hold', 1], ['rgb_displace', 1], ['hold', 0], ['none', 0]]);
  assert.equal(h.midi.length, 0);
});

test('intentional OSC disable releases an OSC-held scene before socket closes', () => {
  const h = setup(); h.client.connectOscBridge('ws://localhost'); h.Socket.instance.open();
  h.run(`handleMomentaryPadPress(pads.find(p => p.id === 'heat_cue_payday')); currentProfileId = 'other'`);
  h.elements.get('osc-enabled').change();
  h.run(`handleMomentaryPadRelease(pads.find(p => p.id === 'heat_cue_payday'))`);
  assert.deepEqual(h.packets.map(p => p.args[0]), [1, 0]);
  assert.equal(h.midi.length, 0);
});

for (const [id, press, release] of [
  ['heat_effect_hold', 'handleMomentaryPadPress', 'handleMomentaryPadRelease'],
  ['heat_blackout', 'handleTogglePad', 'handleTogglePad']
]) {
  test(`host change is blocked until ${id} is released on its original bridge`, () => {
    const h = setup(); const host = h.elements.get('osc-host');
    host.value = 'ws://first'; host.change(); h.Socket.instance.open();
    const original = h.Socket.instance;
    h.run(`${press}(pads.find(p => p.id === '${id}'))`);
    host.value = 'ws://second'; host.change();
    assert.equal(h.Socket.instance, original);
    assert.equal(h.run('oscHost'), 'ws://first');
    assert.equal(host.value, 'ws://first');
    assert.equal(h.run(`window.localStorage.getItem('osc_host')`), 'ws://first');
    assert.match(h.run('oscHostHint'), /release|blackout/i);
    h.run(`${release}(pads.find(p => p.id === '${id}'))`);
    assert.equal(original.sent.length, 2);
    assert.equal(original.sent[1].state, 'off');
    host.value = 'ws://second'; host.change();
    assert.notEqual(h.Socket.instance, original);
    assert.equal(h.Socket.instance.url, 'ws://second/');
  });
}

test('a failed held-effect release keeps the original host pinned until retried', () => {
  const h = setup(); const host = h.elements.get('osc-host');
  host.value = 'ws://first'; host.change(); h.Socket.instance.open();
  h.run(`handleMomentaryPadPress(pads.find(p => p.id === 'heat_effect_hold'))`);
  h.Socket.instance.readyState = 3;
  h.run(`handleMomentaryPadRelease(pads.find(p => p.id === 'heat_effect_hold'))`);
  host.value = 'ws://second'; host.change();
  assert.equal(h.run('oscHost'), 'ws://first');
  assert.equal(h.run(`getPadState('heat_effect_hold').on`), true);
  host.value = 'ws://first'; host.change(); h.Socket.instance.open();
  h.run(`handleMomentaryPadRelease(pads.find(p => p.id === 'heat_effect_hold'))`);
  assert.deepEqual([...h.Socket.instance.sent[0].args], ['hold', 0]);
  host.value = 'ws://second'; host.change();
  assert.equal(h.Socket.instance.url, 'ws://second/');
});

test('clip selection uses only OSC when enabled and MIDI fallback when disabled', () => {
  const h = setup(); h.client.connectOscBridge('ws://localhost'); h.Socket.instance.open();
  h.run(`handleTogglePad(pads.find(p => p.id === 'heat_clip_01'))`);
  assert.equal(h.packets.length, 1); assert.equal(h.midi.length, 0);
  h.elements.get('osc-enabled').change();
  h.run(`handleTogglePad(pads.find(p => p.id === 'heat_clip_02'))`);
  assert.equal(h.packets.length, 1); assert.ok(h.midi.length > 0);
});

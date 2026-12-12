import test from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import net from 'node:net';
import dgram from 'node:dgram';
import { once } from 'node:events';
import WebSocket from 'ws';
import osc from 'osc';
import fs from 'node:fs';
import vm from 'node:vm';
import { connectOscBridge, disconnectOscBridge, subscribeOscFeedback, sendOscMessage } from '../src/oscClient.js';

async function freePort(udp = false) {
  const s = udp ? dgram.createSocket('udp4') : net.createServer();
  await new Promise(resolve => udp ? s.bind(0, '127.0.0.1', resolve) : s.listen(0, '127.0.0.1', resolve));
  const port = s.address().port;
  await new Promise(resolve => s.close(resolve));
  return port;
}
test('real UDP MSVP state reaches authenticated WS, invalid and unrelated packets do not', async () => {
  const wsPort = await freePort(), feedbackPort = await freePort(true), commandPort = await freePort(true);
  const child = spawn(process.execPath, ['osc-bridge.js'], { cwd: new URL('.', import.meta.url), env: { ...process.env, WSS_PORT: String(wsPort), OSC_FEEDBACK_PORT: String(feedbackPort), OSC_PORT: String(commandPort), BRIDGE_TOKEN: 'test' }, stdio: ['ignore', 'pipe', 'pipe'] });
  let ws, udp, receiver;
  try {
    await Promise.race([once(child.stdout, 'data'), once(child, 'exit').then(() => { throw Error('bridge exited'); })]);
    ws = new WebSocket(`ws://127.0.0.1:${wsPort}/?token=test`);
    await once(ws, 'open');
    globalThis.WebSocket = WebSocket;
    globalThis.window = globalThis;
    const observed = [];
    const unsubscribe = subscribeOscFeedback(message => observed.push(message));
    const appSocket = connectOscBridge(`ws://127.0.0.1:${wsPort}/?token=test`);
    await once(appSocket, 'open');
    receiver = new osc.UDPPort({ localAddress: '127.0.0.1', localPort: commandPort });
    receiver.open(); await once(receiver, 'ready');
    const effect = JSON.parse(fs.readFileSync(new URL('../src/mappings.json', import.meta.url))).profiles.heat.pads.find(p => p.id === 'heat_effect_rgb_displace');
    const on = once(receiver, 'message'); sendOscMessage(effect, 'on');
    assert.deepEqual((await on)[0].args, ['rgb_displace', 1]);
    const off = once(receiver, 'message'); sendOscMessage(effect, 'off');
    assert.deepEqual((await off)[0].args, ['none', 0]);
    assert.deepEqual(observed, []); // Sending commands is not endpoint feedback.
    udp = new osc.UDPPort({ localAddress: '127.0.0.1', localPort: 0 });
    udp.open(); await once(udp, 'ready');
    const messages = [];
    ws.on('message', data => messages.push(JSON.parse(data)));
    udp.send({ address: '/other', args: [1] }, '127.0.0.1', feedbackPort);
    udp.send({ address: '/msvp/state/frozen', args: [7] }, '127.0.0.1', feedbackPort);
    udp.send({ address: '/msvp/state/clip', args: ['clip01'] }, '127.0.0.1', feedbackPort);
    await new Promise(resolve => setTimeout(resolve, 300));
    assert.equal(messages.length, 1);
    assert.deepEqual(messages[0], { type: 'msvp-state', address: '/msvp/state/clip', value: 'clip01' });
    assert.deepEqual(observed, messages);
    unsubscribe();
  } finally { disconnectOscBridge(); ws?.terminate(); udp?.close(); receiver?.close(); child.kill(); }
});

test('HEAT feedback is unknown, per-field fresh, stale and disconnected without treating intent as confirmation', () => {
  const app = fs.readFileSync(new URL('../src/app.js', import.meta.url), 'utf8');
  const start = app.indexOf('function renderHeatStatus('), end = app.indexOf('\nfunction renderSections(', start);
  const c = vm.createContext({ currentProfileId: 'heat', oscEnabled: true, oscStatus: 'connected', midiOutput: null, heatOperator: { classList: { toggle() {} } }, heatFeedback: {}, heatRoute: {}, heatState: new Map(), Date: { now: () => 10000 } });
  vm.runInContext(app.slice(start, end), c);
  c.renderHeatStatus(); assert.match(c.heatFeedback.textContent, /unknown/i);
  c.heatState.set('/msvp/state/clip', { value: 'clip01', receivedAt: 9000 });
  c.renderHeatStatus(); assert.match(c.heatFeedback.textContent, /clip01/);
  c.heatState.set('/msvp/state/clip', { value: 'clip01', receivedAt: 1 });
  c.renderHeatStatus(); assert.match(c.heatFeedback.textContent, /stale/i);
  c.oscStatus = 'disconnected'; c.renderHeatStatus(); assert.match(c.heatFeedback.textContent, /unknown/i);
});

test('HEAT has explicit effect gestures with nonqueued on/off OSC commands', () => {
  const mapping = JSON.parse(fs.readFileSync(new URL('../src/mappings.json', import.meta.url)));
  const gestures = mapping.profiles.heat.pads.filter(p => p.id.startsWith('heat_effect_'));
  assert.ok(gestures.length >= 2);
  for (const p of gestures) {
    assert.equal(p.osc.address, '/msvp/effect');
    assert.equal(p.queuePolicy, 'never');
    assert.equal(p.toggle, false);
    assert.equal(p.osc.onArgs[1], 1);
    assert.equal(p.osc.offArgs[1], 0);
  }
});

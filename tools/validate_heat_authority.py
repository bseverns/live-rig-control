#!/usr/bin/env python3
"""Compare HEAT controls with bindingRefs and mappings in a live-rig export."""
import argparse
import json
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CUES = {
    'scene.payday': 'heat_cue_payday',
    'scene.whips_chains_whistles_yoyos': 'heat_cue_whips',
    'scene.yahoo_boys': 'heat_cue_yahoo',
}
CUES.update({f'event.select_clip_{i:02}': f'heat_clip_{i:02}' for i in range(1, 9)})


def validate(snapshot, document):
    errors = []
    if snapshot.get('export_version') != '1.1.0':
        errors.append('expected live-rig export_version 1.1.0')
    else:
        # The producer hashes JSON.stringify, whose number and key ordering differ from Python's.
        script = '''
const crypto = require('crypto');
const p = JSON.parse(require('fs').readFileSync(0, 'utf8'));
const s = p.source || {};
const source = (({profile_path, scene_path, controller_paths, contract_path, generated_by}) =>
  ({profile_path, scene_path, controller_paths, contract_path, generated_by}))(s);
const payload = {export_version: p.export_version, source};
for (const key of ['profile', 'scenes', 'states', 'macros', 'bindingRefs', 'mappings',
  'controller_bindings', 'safety_states', 'required_devices', 'optional_devices',
  'visual_endpoints', 'audio_patch_reference', 'clock_doctrine', 'validation_summary']) payload[key] = p[key];
process.stdout.write('sha256:' + crypto.createHash('sha256').update(JSON.stringify(payload)).digest('hex'));
'''
        fingerprint = subprocess.run(['node', '-e', script], input=json.dumps(snapshot), text=True, capture_output=True, check=True).stdout
        if snapshot.get('source', {}).get('build_fingerprint') != fingerprint:
            errors.append('source.build_fingerprint mismatch')
    refs = snapshot.get('bindingRefs', [])
    mappings = snapshot.get('mappings', {}).get('mappings', [])
    if isinstance(mappings, dict):
        mappings = [dict(value, id=value.get('id', key)) for key, value in mappings.items()]
    pads = document.get('profiles', {}).get('heat', {}).get('pads', [])
    for semantic, pad_id in CUES.items():
        matches = [ref for ref in refs if ref.get('semanticId') == semantic]
        if len(matches) != 1:
            errors.append(f'{semantic}: expected exactly one bindingRef')
            continue
        ref = matches[0]
        if set(ref.get('transport', [])) != {'osc', 'midi'}:
            errors.append(f'{semantic}: expected OSC and MIDI bindingRef transports')
        sources = [mapping for mapping in mappings if mapping.get('id') == ref.get('mappingRef')]
        targets = [pad for pad in pads if pad.get('id') == pad_id]
        if len(sources) != 1 or len(targets) != 1:
            errors.append(f'{semantic}: expected one referenced mapping and one {pad_id} pad')
            continue
        source, target = sources[0], targets[0]
        if semantic.startswith('event.'):
            group = target.get('group') or {}
            source_group = snapshot.get('mappings', {}).get('groups', {}).get('heat.clip', {})
            if (source.get('group') != 'heat.clip' or source_group.get('exclusive') is not True
                    or group.get('id') != 'heat_clip' or group.get('mode') != 'exclusive'
                    or group.get('exclusive') is not True):
                errors.append(f'{pad_id}: group exclusivity mismatch')
        expected_interaction = 'toggle' if semantic.startswith('event.') else 'momentary'
        if source.get('interaction') != expected_interaction or source.get('toggle') is not (expected_interaction == 'toggle') or target.get('toggle') is not (expected_interaction == 'toggle') or target.get('mode', expected_interaction) != expected_interaction:
            errors.append(f'{pad_id}: interaction mismatch')
        for field in ('address', 'onArgs', 'offArgs'):
            if field not in source.get('osc', {}) or field not in target.get('osc', {}) or source['osc'][field] != target['osc'][field]:
                errors.append(f'{pad_id}: osc.{field} mismatch')
        if target.get('osc', {}).get('args') != source.get('osc', {}).get('onArgs'):
            errors.append(f'{pad_id}: osc.args mismatch')
        for field in ('type', 'channel', 'note'):
            if field not in source.get('midi', {}) or field not in target.get('midi', {}) or source['midi'][field] != target['midi'][field]:
                errors.append(f'{pad_id}: midi.{field} mismatch')
        for source_field, target_field in (('onValue', 'onVelocity'), ('offValue', 'offVelocity')):
            if source_field not in source.get('midi', {}) or target_field not in target.get('midi', {}) or source['midi'][source_field] != target['midi'][target_field]:
                errors.append(f'{pad_id}: midi.{target_field} mismatch')
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--snapshot', type=Path, default=ROOT.parent / 'live-rig/interop/exports/live-rig.default.json')
    parser.add_argument('--target', type=Path, action='append')
    args = parser.parse_args()
    targets = args.target or [ROOT / 'src/mappings.json', ROOT / 'ios/Sources/LiveRigControlApp/Resources/mappings.json']
    try:
        snapshot = json.loads(args.snapshot.read_text())
        errors = [f'{target}: {error}' for target in targets for error in validate(snapshot, json.loads(target.read_text()))]
    except (OSError, ValueError, TypeError, AttributeError, subprocess.CalledProcessError) as exc:
        print(f'FAIL: {exc}')
        return 1
    if errors:
        print('\n'.join(errors))
        return 1
    print(f'PASS: {len(CUES)} HEAT bindings match {len(targets)} target(s)')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())

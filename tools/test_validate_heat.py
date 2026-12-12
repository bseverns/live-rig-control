import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
PRODUCER = ROOT.parent / 'live-rig'


class HeatInteropTest(unittest.TestCase):
    def test_runtime_export_and_mismatch_rejection(self):
        with tempfile.TemporaryDirectory() as directory:
            export = Path(directory) / 'export.json'
            generated = subprocess.run(['node', 'tools/export-rig-profile.js', '--out', str(export)], cwd=PRODUCER, capture_output=True, text=True)
            self.assertEqual(generated.returncode, 0, generated.stdout + generated.stderr)
            runtime = json.loads(export.read_text())
            self.assertEqual(runtime['export_version'], '1.1.0')
            both = subprocess.run(['python3', 'tools/validate_heat_authority.py', '--snapshot', str(export)], cwd=ROOT, capture_output=True, text=True)
            self.assertEqual(both.returncode, 0, both.stdout + both.stderr)
            mappings = json.loads((ROOT / 'src/mappings.json').read_text())
            target = Path(directory) / 'mappings.json'

            def validate(data, source=runtime):
                target.write_text(json.dumps(data))
                export.write_text(json.dumps(source))
                return subprocess.run(['python3', 'tools/validate_heat_authority.py', '--snapshot', str(export), '--target', str(target)], cwd=ROOT, capture_output=True, text=True)

            valid = validate(mappings)
            self.assertEqual(valid.returncode, 0, valid.stdout + valid.stderr)
            committed = json.loads((PRODUCER / 'interop/exports/live-rig.default.json').read_text())
            result = validate(mappings, committed)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for mutation in ('fingerprint', 'payload'):
                with self.subTest(mutation=mutation):
                    broken = json.loads(json.dumps(runtime))
                    if mutation == 'fingerprint':
                        broken['source']['build_fingerprint'] = 'sha256:' + '0' * 64
                    else:
                        broken['profile']['name'] = 'corrupted'
                    result = validate(mappings, broken)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn('fingerprint', result.stdout + result.stderr)
            for field, value in (('id', 'wrong'), ('mode', 'other'), ('exclusive', False), ('missing', None)):
                for target_path in (ROOT / 'src/mappings.json', ROOT / 'ios/Sources/LiveRigControlApp/Resources/mappings.json'):
                    with self.subTest(group_field=field, target=target_path):
                        broken = json.loads(target_path.read_text())
                        pad = next(p for p in broken['profiles']['heat']['pads'] if p['id'] == 'heat_clip_01')
                        if field == 'missing':
                            del pad['group']
                        else:
                            pad['group'][field] = value
                        result = validate(broken)
                        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                        self.assertIn('group', result.stdout + result.stderr)
            for mutation in ('source_group', 'source_exclusive'):
                with self.subTest(mutation=mutation):
                    broken = json.loads(json.dumps(runtime))
                    if mutation == 'source_group':
                        next(m for m in broken['mappings']['mappings'] if m['id'] == 'heat_clip_01')['group'] = 'wrong'
                    else:
                        broken['mappings']['groups']['heat.clip']['exclusive'] = False
                    # Re-sign the existing export shape so the group check is tested independently.
                    script = "const p=JSON.parse(require('fs').readFileSync(0)); delete p.source.build_fingerprint; process.stdout.write('sha256:'+require('crypto').createHash('sha256').update(JSON.stringify(p)).digest('hex'))"
                    signed = subprocess.run(['node', '-e', script], input=json.dumps(broken), text=True, capture_output=True, check=True).stdout
                    broken['source']['build_fingerprint'] = signed
                    result = validate(mappings, broken)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn('group', result.stdout + result.stderr)
                    self.assertNotIn('fingerprint', result.stdout + result.stderr)
            for field in ('osc', 'midi', 'interaction'):
                with self.subTest(field=field):
                    broken = json.loads(json.dumps(mappings))
                    pad = next(p for p in broken['profiles']['heat']['pads'] if p['id'] == 'heat_clip_01')
                    if field == 'osc':
                        pad['osc']['offArgs'] = ['wrong']
                    elif field == 'midi':
                        pad['midi']['note'] += 1
                    else:
                        pad['toggle'] = False
                    result = validate(broken)
                    self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn(field, result.stdout + result.stderr)
            broken = json.loads(json.dumps(runtime))
            next(r for r in broken['bindingRefs'] if r['semanticId'] == 'scene.payday')['mappingRef'] = 'missing'
            self.assertNotEqual(validate(mappings, broken).returncode, 0)
            broken = json.loads(json.dumps(runtime))
            altered = json.loads(json.dumps(mappings))
            next(m for m in broken['mappings']['mappings'] if m['id'] == 'heat_clip_01')['osc'].pop('offArgs')
            next(p for p in altered['profiles']['heat']['pads'] if p['id'] == 'heat_clip_01')['osc'].pop('offArgs')
            self.assertNotEqual(validate(altered, broken).returncode, 0)


if __name__ == '__main__':
    unittest.main()

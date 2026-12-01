"""Audit the exact bytes published in the bounded OpenWrt component mirror."""
import gzip
import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
SNAPSHOT = ROOT / 'packages/openwrt-23.05.6'


@unittest.skipUnless(SNAPSHOT.exists(), 'Source archive intentionally excludes package mirror')
class PackageSnapshotTests(unittest.TestCase):
    def test_all_packages_match_inventory_and_upstream_index(self):
        manifest = json.loads((SNAPSHOT / 'manifest.json').read_text(encoding='utf-8'))
        installer = (ROOT / 'routewolf-install.sh').read_text(encoding='utf-8')
        self.assertEqual(manifest['release'], '23.05.6')
        indexes = {}
        awg_count = 0
        for record in manifest['packages']:
            with self.subTest(path=record['path']):
                path = SNAPSHOT / record['path']
                self.assertTrue(path.resolve().is_relative_to(SNAPSHOT.resolve()))
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), record['sha256'])
                if record['path'].startswith('awg/'):
                    awg_count += 1
                    self.assertIn(path.name + ") printf '%s\\n' " + record['sha256'], installer)
                    continue
                if path.parent not in indexes:
                    data = gzip.decompress((path.parent / 'Packages.gz').read_bytes()).decode()
                    indexes[path.parent] = data
                    self.assertTrue((path.parent / 'Packages.sig').is_file())
                block = next(b for b in indexes[path.parent].split('\n\n')
                             if 'Filename: '+path.name+'\n' in b+'\n')
                self.assertIn('SHA256sum: '+record['sha256'], block)
        self.assertEqual(awg_count, 9)
        self.assertEqual(len(list(SNAPSHOT.rglob('*.ipk'))), len(manifest['packages']))

    def test_profiles_use_three_distinct_stock_kernel_abis(self):
        manifest = json.loads((SNAPSHOT / 'manifest.json').read_text(encoding='utf-8'))
        installer = (ROOT / 'routewolf-install.sh').read_text(encoding='utf-8')
        self.assertEqual(set(manifest['profiles']), {'ramips/mt76x8', 'ramips/mt7620', 'ath79/generic'})
        self.assertEqual(len({p['kernel'] for p in manifest['profiles'].values()}), 3)
        for profile in manifest['profiles'].values():
            self.assertIn(profile['kernel'], installer)
            for feed in profile['feeds']:
                self.assertTrue((SNAPSHOT / feed / 'Packages.gz').is_file())
                self.assertTrue((SNAPSHOT / feed / 'Packages.sig').is_file())


if __name__ == '__main__':
    unittest.main()

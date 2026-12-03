"""Run the actual bootstrap with controlled fetchers and resource snapshots."""
import hashlib
import io
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / 'install.sh').read_text(encoding='utf-8')


class BootstrapTests(unittest.TestCase):
    def run_bootstrap(self, scenario='valid', memory=24000, total=128000,
                      disk=50000, branch='testing', check_only=False):
        with tempfile.TemporaryDirectory(prefix='rw-bootstrap-') as name:
            folder = Path(name)
            (folder/'overlay').mkdir()
            (folder/'meminfo').write_text(f'MemTotal: {total} kB\nMemAvailable: {memory} kB\n')
            marker = folder/'ran'
            good = folder/'complete.tgz'
            installer = b'#!/bin/sh\nprintf "%s %s" "$ROUTEWOLF_BRANCH" "$1" > "$MARKER"\n'
            if scenario == 'installer-fails': installer += b'exit 9\n'
            with tarfile.open(good, 'w:gz') as archive:
                member = tarfile.TarInfo('routewolf-install.sh')
                member.size = len(installer)
                archive.addfile(member, io.BytesIO(installer))
            manifest = folder/'manifest'
            digest = hashlib.sha256(good.read_bytes()).hexdigest()
            if scenario == 'hash': digest = '0'*64
            manifest.write_text('format=1\narchive=routewolf-install-v60-r70.tar.gz\n'
                f'sha256={digest}\nbytes={good.stat().st_size}\nstaging_kib=1024\n')
            if scenario == 'large-manifest':
                manifest.write_text(manifest.read_text().replace('staging_kib=1024','staging_kib=99999999'))
            (folder/'truncated').write_bytes(good.read_bytes()[:-8])
            fetcher = '''#!/bin/sh
while [ "$#" -gt 1 ]; do
    case "$1" in -O) out=$2; shift ;; esac
    shift
done
printf '%s\n' "$1" >> "$FETCH_LOG"
case "$1" in
  */install-current.manifest) cp "$FIXTURE/manifest" "$out" ;;
  */routewolf-install-v60-r70.tar.gz)
    case "$SCENARIO" in
      oversized) dd if=/dev/zero of="$out" bs=4096 count=8 2>/dev/null ;;
      truncated) cp "$FIXTURE/truncated" "$out" ;;
      retry)
        if [ ! -f "$FIXTURE/attempt" ]; then touch "$FIXTURE/attempt"; cp "$FIXTURE/truncated" "$out";
        else cp "$FIXTURE/complete.tgz" "$out"; fi ;;
      memory-drop)
        cp "$FIXTURE/complete.tgz" "$out"
        printf 'MemTotal: 128000 kB\nMemAvailable: 4000 kB\n' > "$FIXTURE/meminfo" ;;
      *) cp "$FIXTURE/complete.tgz" "$out" ;;
    esac ;;
  *) exit 1 ;;
esac
'''
            scripts = {'uclient-fetch': fetcher, 'curl':'#!/bin/sh\nexit 1\n',
                       'wget':'#!/bin/sh\nexit 1\n',
                       'df':f'#!/bin/sh\necho "Filesystem 1024-blocks Used Available Capacity Mounted"\necho "fixture 100000 0 {disk} 0% /fixture"\n'}
            for command, code in scripts.items():
                p=folder/command;p.write_text(code,newline='\n');p.chmod(0o755)
            source = SOURCE.replace('/bin/uclient-fetch','/missing-native-fetch').replace('/proc/meminfo',
                    (folder/'meminfo').as_posix()).replace('/overlay',(folder/'overlay').as_posix()).replace(
                    '/tmp/routewolf-bootstrap.lock', (folder/'lock').as_posix()).replace(
                    '/tmp/routewolf-install.XXXXXX', (folder/'stage.XXXXXX').as_posix())
            path_prefix = folder.as_posix()
            if os.name == 'nt':
                path_prefix = '/' + path_prefix[0].lower() + path_prefix[2:]
                # Git Bash has no RLIMIT_FSIZE; Linux CI exercises the real cap.
                source = 'ulimit() { :; }\n' + source
            source = 'PATH="' + path_prefix + ':$PATH"\n' + source
            env=dict(os.environ, FIXTURE=folder.as_posix(),
                     FETCH_LOG=(folder/'fetch.log').as_posix(),SCENARIO=scenario,MARKER=marker.as_posix(),ROUTEWOLF_BRANCH=branch)
            if os.name == 'nt': env['TAR_OPTIONS'] = '--force-local'
            args=['sh','-s','--']+(['--check-download'] if check_only else [])+['--fixture']
            result=subprocess.run(args,input=source,text=True,capture_output=True,env=env,timeout=20)
            ran=marker.read_text() if marker.exists() else None
            fetched=(folder/'fetch.log').read_text() if (folder/'fetch.log').exists() else ''
            self.assertFalse((folder/'lock').exists())
            self.assertFalse(list(folder.glob('stage.*')))
            self.assertFalse(list((folder/'overlay').iterdir()))
            return result,ran,fetched

    def test_compact_install_preserves_channel_and_arguments(self):
        r,ran,urls=self.run_bootstrap()
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertEqual(ran,'testing --fixture')
        self.assertIn('/testing/releases/',urls)
        self.assertNotIn('/main/',urls)
        self.assertNotIn('codeload',urls)
        self.assertIn('RouteWolf Beta', r.stdout)
        self.assertIn('могут работать нестабильно', r.stdout)
        self.assertIn('Beta установлена', r.stdout)

    def test_stable_entry_is_labelled_stable(self):
        r,ran,urls=self.run_bootstrap(branch='main')
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertEqual(ran,'main --fixture')
        self.assertIn('Stable (main)',r.stdout)
        self.assertNotIn('Beta установлена',r.stdout)
        self.assertNotIn('/testing/',urls)

    def test_low_memory_fails_before_download(self):
        r,ran,urls=self.run_bootstrap(memory=4000)
        self.assertNotEqual(r.returncode,0)
        self.assertIn('Not enough available RAM',r.stderr)
        self.assertIsNone(ran);self.assertEqual(urls,'')

    def test_low_temporary_space_fails_before_download(self):
        r,ran,urls=self.run_bootstrap(disk=1000)
        self.assertNotEqual(r.returncode,0);self.assertIsNone(ran);self.assertEqual(urls,'')

    def test_64m_uses_flash_and_cleans_it(self):
        r,ran,_=self.run_bootstrap(total=58000,memory=15000)
        self.assertEqual(r.returncode,0,r.stderr)
        self.assertIn('temporary installer sources will use flash',r.stdout)
        self.assertIsNotNone(ran)

    def test_64m_refuses_insufficient_flash_reserve(self):
        r,ran,_=self.run_bootstrap(total=58000,disk=4000)
        self.assertNotEqual(r.returncode,0);self.assertIsNone(ran)
        self.assertIn('Not enough flash',r.stderr)

    def test_memory_is_rechecked_after_download(self):
        r,ran,_=self.run_bootstrap('memory-drop')
        self.assertNotEqual(r.returncode,0);self.assertIsNone(ran)
        self.assertIn('Not enough available RAM',r.stderr)

    def test_bad_downloads_and_size_metadata_never_run(self):
        for scenario in ('hash','truncated','oversized','large-manifest'):
            with self.subTest(scenario=scenario):
                r,ran,urls=self.run_bootstrap(scenario)
                self.assertNotEqual(r.returncode,0);self.assertIsNone(ran)
                self.assertNotIn('codeload',urls)

    def test_retry_after_truncated_download(self):
        r,ran,_=self.run_bootstrap('retry')
        self.assertEqual(r.returncode,0,r.stderr);self.assertIsNotNone(ran)

    def test_check_download_does_not_execute_installer(self):
        r,ran,_=self.run_bootstrap(check_only=True)
        self.assertEqual(r.returncode,0,r.stderr);self.assertIsNone(ran)
        self.assertIn('installer was NOT started',r.stdout)
        self.assertNotIn('Beta установлена',r.stdout)

    def test_beta_entry_overrides_inherited_main_channel(self):
        wrapper=(Path(__file__).resolve().parents[1]/'install-beta.sh').read_text(encoding='utf-8')
        with tempfile.TemporaryDirectory(prefix='rw-beta-entry-') as name:
            folder=Path(name)
            beta=folder/'install-beta.sh';beta.write_text(wrapper,encoding='utf-8',newline='\n')
            (folder/'routewolf-install.sh').write_text('# local marker\n',newline='\n')
            (folder/'install.sh').write_text('#!/bin/sh\nprintf "CHANNEL=%s ARG=%s\\n" "$ROUTEWOLF_BRANCH" "$1"\n',newline='\n')
            r=subprocess.run(['sh',beta.as_posix(),'--check-download'],capture_output=True,encoding='utf-8',
                             env=dict(os.environ,ROUTEWOLF_BRANCH='main'),timeout=10)
            self.assertEqual(r.returncode,0,r.stderr)
            self.assertIn('CHANNEL=testing ARG=--check-download',r.stdout)
            self.assertIn('RouteWolf Beta',r.stdout)

    def test_failed_install_keeps_exit_code_and_does_not_claim_success(self):
        r,ran,_=self.run_bootstrap('installer-fails')
        self.assertEqual(r.returncode,9,r.stderr)
        self.assertIsNotNone(ran)
        self.assertNotIn('Beta установлена',r.stdout)


if __name__ == '__main__': unittest.main()

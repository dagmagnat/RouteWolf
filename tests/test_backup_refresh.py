"""Exercise the actual refresh path without a network or a running proxy."""
from pathlib import Path
import subprocess
import tempfile
import unittest

WORKER = Path(__file__).resolve().parents[1] / 'luci-app-routewolf/root/usr/libexec/routewolf-ui/backup-proxy.sh'


class BackupRefreshTests(unittest.TestCase):
    def test_validate_only_changed_final_candidate(self):
        worker = WORKER.read_text(encoding='utf-8').rsplit('\ncase "${1:-}"', 1)[0]
        worker = worker.replace('/usr/libexec/routewolf-ui/nodes.sh', 'preferences')
        worker = worker.replace('/tmp/routewolf-ui-job/lock', './job-lock')
        fixture = r"""
dir=.
service=service_mock
service_mock() { echo "$1" >> calls; }
uci() { echo preferred; }
preferences() { echo final >> "$2"; }
xray() { grep -qx final "$4" && echo validate >> calls && ! grep -q rejected "$4"; }
cat > subscription <<'EOF'
#!/bin/sh
if [ "$1" = fetch ]; then echo fixture; else cp incoming "$5"; fi
EOF
chmod +x subscription
echo xray > engine
echo full > mode
echo https://example.invalid > source
printf '  "name": "rwsub0"\n  "port": 18683\n' > incoming
refresh
cp config.json first
echo identical >> calls
refresh
echo rejected >> incoming
if refresh; then exit 2; fi
cmp first config.json
echo changed >> calls
sed -i 's/rejected/updated/' incoming
refresh
grep -qx updated config.json
cat calls
"""
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(['sh', '-eu'], input=worker+fixture, cwd=directory,
                                    text=True, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            'validate', 'running', 'restart', 'identical', 'validate', 'changed',
            'validate', 'running', 'restart'])

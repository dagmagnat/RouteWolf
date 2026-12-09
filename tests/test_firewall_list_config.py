"""Repeated list setup must send raw values to UCI, including wildcard dest."""
from pathlib import Path
import subprocess
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / 'routewolf-install.sh').read_text(encoding='utf-8')


def nested_function(name):
    start = SOURCE.index('    ' + name + '() {')
    end = SOURCE.index('\n    }', start) + len('\n    }')
    return SOURCE[start:end]


class FirewallListConfigurationTests(unittest.TestCase):
    def test_existing_sections_receive_unquoted_firewall_values(self):
        cases = {
            'configure_ipv4_cidr_firewall': {
                'match': 'dst_net', 'loadfile': '/tmp/lst/ipv4.lst',
                'src': 'lan', 'dest': '*', 'proto': 'all', 'ipset': 'vpn_subnets',
                'set_mark': '0x1', 'target': 'MARK', 'family': 'ipv4'},
            'configure_ipv6_domain_firewall': {
                'match': 'dst_ip', 'src': 'lan', 'dest': '*', 'proto': 'all',
                'ipset': 'vpn_domains6', 'set_mark': '0x1', 'target': 'MARK', 'family': 'ipv6'},
            'configure_ipv6_cidr_firewall': {
                'match': 'dst_net', 'loadfile': '/tmp/lst/ipv6.lst', 'src': 'lan',
                'dest': '*', 'proto': 'all', 'ipset': 'vpn_subnets6',
                'set_mark': '0x1', 'target': 'MARK', 'family': 'ipv6'},
        }
        fixture = '''
uci_sections_by_option() { echo "firewall.existing_$2"; }
uci() { if [ "$1" = set ]; then printf '%s\\n' "$2"; fi; }
'''
        for name, expected in cases.items():
            with self.subTest(name=name):
                result = subprocess.run(['sh', '-s'], input=fixture + nested_function(name) + '\n' + name,
                                        text=True, capture_output=True, timeout=5)
                self.assertEqual(result.returncode, 0, result.stderr)
                values = {}
                for assignment in result.stdout.splitlines():
                    key, value = assignment.split('=', 1)
                    values[key.rsplit('.', 1)[1]] = value
                for key, value in expected.items():
                    self.assertEqual(values[key], value, f'{name}: UCI {key}')

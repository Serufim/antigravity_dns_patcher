"""Offline regression tests. No system hosts, routes, credentials or network."""
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'ag_unlocker_mac.sh'
DOMAIN = 'daily-cloudcode-pa.googleapis.com'


def name(value):
    return b''.join(bytes([len(x)]) + x.encode() for x in value.split('.')) + b'\0'


def response(records=b'', count=0, flags=0x8180, domain=DOMAIN, ident=0x1234):
    return struct.pack('!6H', ident, flags, 1, count, 0, 0) + name(domain) + struct.pack('!HH', 1, 1) + records


def record(owner=b'\xc0\x0c', kind=1, data=b'\x08\x08\x04\x04'):
    return owner + struct.pack('!HHIH', kind, 1, 60, len(data)) + data


class DNS(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.hosts = self.root / 'hosts'
        self.hosts.write_text('127.0.0.1 localhost\n# keep me\n')
        source = SCRIPT.read_text()
        self.helper = self.root / 'helper.pl'
        self.helper.write_text(source.split("<<'PERLEOF'\n", 1)[1].split('\nPERLEOF', 1)[0])

    def tearDown(self):
        self.tmp.cleanup()

    def shell(self, body):
        env = dict(os.environ, AG_HOSTS=str(self.hosts), AG_NO_ELEVATE='1', SCRIPT=str(SCRIPT),
                   TEST_HELPER=str(self.helper))
        return subprocess.run(['/bin/bash', '-c', 'source "$SCRIPT"; HELPER="$TEST_HELPER"; ' + body],
                              env=env, text=True, capture_output=True, timeout=10)

    def parse(self, data):
        packet = self.root / 'packet'
        packet.write_bytes(data)
        return subprocess.run(['perl', str(self.helper), 'parse', str(packet), DOMAIN],
                              capture_output=True, timeout=2)

    def test_valid_a(self):
        p = self.parse(response(record(), 1))
        self.assertEqual((p.returncode, p.stdout), (0, b'8.8.4.4\n'))

    def test_cname_chain(self):
        records = record(kind=5, data=name('proxy.example')) + record(owner=name('proxy.example'))
        p = self.parse(response(records, 2))
        self.assertEqual((p.returncode, p.stdout), (0, b'8.8.4.4\n'))

    def test_unrelated_a_not_returned(self):
        p = self.parse(response(record(owner=name('other.example')), 1))
        self.assertEqual((p.returncode, p.stdout), (0, b''))

    def test_invalid_packets_fail_bounded(self):
        packets = [b'<html>404</html>', b'', response(record(), 1)[:-1],
                   response(flags=0x8183), response(flags=0x8182), response(flags=0x8380),
                   response(flags=0x0100), response(ident=1), response(domain='other.example'),
                   response(record(data=b'\x01'), 1), response(record(), 1) + b'junk']
        # Owner compression pointer pointing to itself.
        off = len(response())
        packets.append(response(record(owner=struct.pack('!H', 0xc000 | off)), 1))
        for data in packets:
            with self.subTest(data=data[:20]):
                p = self.parse(data)
                self.assertNotEqual(p.returncode, 0)
                self.assertLess(len(p.stderr), 1000)
                self.assertEqual(p.stdout, b'')

    def test_public_filter(self):
        p = self.shell("printf '%s\\n' 127.0.0.1 10.1.2.3 192.168.1.2 100.64.0.1 256.1.1.1 203.0.113.1 8.8.8.8 | public_ips")
        self.assertEqual(p.stdout, '8.8.8.8\n')

    def test_google_prefix_filter(self):
        p = self.shell("GOOGLE_NETS='8.8.8.0/24'; not_google 8.8.8.8 && exit 7; not_google 9.9.9.9")
        self.assertEqual(p.returncode, 0, p.stderr)

    def test_atomic_idempotent_and_revert(self):
        original = self.hosts.read_bytes()
        self.hosts.chmod(0o640)
        p = self.shell("PIN_MAP='daily-cloudcode-pa.googleapis.com:9.9.9.9|'; write_hosts_block")
        self.assertEqual(p.returncode, 0, p.stderr)
        applied = self.hosts.read_bytes()
        self.assertTrue(applied.startswith(original))
        self.assertEqual(self.hosts.stat().st_mode & 0o777, 0o640)
        self.assertEqual(Path(str(self.hosts) + '.ag_backup').read_bytes(), original)
        p = self.shell("PIN_MAP='daily-cloudcode-pa.googleapis.com:9.9.9.9|'; write_hosts_block")
        self.assertEqual(p.returncode, 0)
        self.assertEqual(self.hosts.read_bytes(), applied)
        self.assertEqual(self.shell('remove_hosts_block').returncode, 0)
        self.assertEqual(self.hosts.read_bytes(), original)

    def test_invalid_hosts_never_replaced(self):
        for data in ['# AG_UNLOCKER_HOSTS_BEGIN\nbad\n', '# AG_UNLOCKER_HOSTS_END\n']:
            self.hosts.write_text(data)
            p = self.shell("PIN_MAP='daily-cloudcode-pa.googleapis.com:9.9.9.9|'; write_hosts_block")
            self.assertNotEqual(p.returncode, 0)
            self.assertEqual(self.hosts.read_text(), data)

    def test_lock_blocks_writer(self):
        Path(str(self.hosts) + '.ag_lock').mkdir()
        original = self.hosts.read_bytes()
        p = self.shell("PIN_MAP='daily-cloudcode-pa.googleapis.com:9.9.9.9|'; write_hosts_block")
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(self.hosts.read_bytes(), original)

    def test_failed_backup_preserves_hosts(self):
        Path(str(self.hosts) + '.ag_backup').symlink_to(self.root / 'elsewhere')
        original = self.hosts.read_bytes()
        p = self.shell("PIN_MAP='daily-cloudcode-pa.googleapis.com:9.9.9.9|'; write_hosts_block")
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(self.hosts.read_bytes(), original)

    def test_doh_fallback_and_validation(self):
        packet = self.root / 'packet'
        packet.write_bytes(response(record(), 1))
        p = self.shell('''
CURL_DNS=(--noproxy '*' --interface en0)
curl() {
  local dest='' resolve='' arg
  while [ "$#" -gt 0 ]; do
    arg="$1"; shift
    case "$arg" in -o) dest="$1"; shift;; --resolve) resolve="$1"; shift;; esac
  done
  if [[ "$resolve" == *:1.1.1.1 ]]; then
    echo '<html>error</html>' > "$dest"; printf '404 text/html'
  else cp "${AG_HOSTS%/*}/packet" "$dest"; printf '200 application/dns-message'; fi
}
doh_a_one daily-cloudcode-pa.googleapis.com 'dns.test|1.1.1.1,8.8.8.8|h2'
''')
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout, '8.8.4.4\n')

    def test_probe_rejects_error_and_wrong_peer(self):
        for result in ['403 9.9.9.9 0.1', '400 9.9.9.9 0.1', '404 1.1.1.1 0.1']:
            p = self.shell(f"curl() {{ echo '{result}'; }}; probe_ip {DOMAIN} 9.9.9.9")
            self.assertNotEqual(p.returncode, 0)
        p = self.shell("curl() { echo '404 9.9.9.9 0.1'; }; probe_ip x 9.9.9.9")
        self.assertEqual((p.returncode, p.stdout), (0, '0.1\n'))

    def test_probe_uses_interface_and_no_proxy(self):
        p = self.shell('''
CURL_PROBE=(--noproxy '*' --interface en0)
curl() { printf '%s\\n' "$@" > "${AG_HOSTS%/*}/curl_args"; echo '404 9.9.9.9 0.1'; }
probe_ip daily-cloudcode-pa.googleapis.com 9.9.9.9
''')
        self.assertEqual(p.returncode, 0)
        args = (self.root / 'curl_args').read_text()
        self.assertIn('--interface\nen0', args)
        self.assertIn('--noproxy\n*', args)

    def test_incomplete_plan_does_not_write(self):
        original = self.hosts.read_bytes()
        p = self.shell('''
select_dns_profile() { DOMAINS=(daily-cloudcode-pa.googleapis.com generativelanguage.googleapis.com); }
setup_curl_bypass() { DNS_IF=en0; }
load_google_ranges() { GOOGLE_NETS='8.8.8.0/24'; }
ref_net16() { echo 8.8; }
doh_a_one() { echo 9.9.9.9; }
dig_a() { echo 9.9.9.9; }
probe_api() { return 0; }
sleep() { :; }
probe_ip() { [ "$1" = generativelanguage.googleapis.com ] && echo 0.1; }
dns_pin
''')
        self.assertNotEqual(p.returncode, 0, p.stdout)
        self.assertEqual(self.hosts.read_bytes(), original)

    def test_full_plan_writes_all_domains(self):
        p = self.shell('''
select_dns_profile() { DOMAINS=(daily-cloudcode-pa.googleapis.com generativelanguage.googleapis.com); }
setup_curl_bypass() { DNS_IF=en0; }
load_google_ranges() { GOOGLE_NETS='8.8.8.0/24'; }
ref_net16() { echo 8.8; }
doh_a_one() { echo 9.9.9.9; }
dig_a() { echo 9.9.9.9; }
probe_api() { return 0; }
sleep() { :; }
probe_ip() { echo 0.1; }
dns_pin
''')
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn('9.9.9.9 daily-cloudcode-pa.googleapis.com', self.hosts.read_text())
        self.assertIn('9.9.9.9 generativelanguage.googleapis.com', self.hosts.read_text())

    def test_unstable_candidate_rejected(self):
        p = self.shell(''' 
sleep() { :; }
probe_ip() {
  if [ -f "${AG_HOSTS%/*}/once" ]; then return 1; fi
  touch "${AG_HOSTS%/*}/once"; echo 0.1
}
probe_api() { return 0; }
probe_stable daily-cloudcode-pa.googleapis.com 9.9.9.9
''')
        self.assertNotEqual(p.returncode, 0)

    def test_api_probe_requires_expected_unauthenticated_response(self):
        for code, expected in [('401', 0), ('403', 1), ('404', 1), ('200', 1)]:
            p = self.shell(f"curl() {{ echo '{code} 9.9.9.9 0.1'; }}; probe_api {DOMAIN} 9.9.9.9")
            self.assertEqual(p.returncode, expected)

    def test_check_compares_paths_without_mutating_hosts(self):
        self.hosts.write_text('# AG_UNLOCKER_HOSTS_BEGIN\n9.9.9.9 daily-cloudcode-pa.googleapis.com\n# AG_UNLOCKER_HOSTS_END\n')
        original = self.hosts.read_bytes()
        p = self.shell('''
setup_curl_bypass() { DNS_IF=en0; CURL_DNS=(--interface en0); }
route() { echo 'interface: utun4'; }
curl() {
  case "$*" in *generate_204*) printf 204;;
    *--interface*) printf '000||3.0'; return 28;;
    *) printf '401|9.9.9.9|0.2';; esac
}
dns_check
''')
        self.assertEqual(p.returncode, 1)
        self.assertIn('[direct]: curl=28 HTTP=000 peer=unknown time=3.0', p.stdout)
        self.assertIn('[default]: curl=0 HTTP=401 peer=9.9.9.9', p.stdout)
        self.assertEqual(self.hosts.read_bytes(), original)

    def test_monitor_validates_bounds(self):
        for config in ['AG_SAMPLES=0', 'AG_INTERVAL=61', 'AG_SAMPLES=oops']:
            p = self.shell(config + '; dns_monitor')
            self.assertEqual(p.returncode, 2)

    def test_repair_keeps_healthy_pins(self):
        original = self.hosts.read_bytes()
        p = self.shell('''
select_dns_profile() { :; }; setup_curl_bypass() { :; }
current_pins_healthy() { return 0; }
dns_plan() { echo 'unexpected discovery' >&2; return 9; }
dns_repair
''')
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn('unexpected discovery', p.stderr)
        self.assertEqual(self.hosts.read_bytes(), original)

    def test_transient_failure_does_not_rotate(self):
        p = self.shell('''
select_dns_profile() { :; }; setup_curl_bypass() { :; }; sleep() { :; }
calls=0
current_pins_healthy() { calls=$((calls+1)); [ "$calls" -eq 2 ]; }
dns_plan() { return 9; }
dns_repair
''')
        self.assertEqual(p.returncode, 0)

    def test_repair_failed_discovery_keeps_hosts(self):
        original = self.hosts.read_bytes()
        p = self.shell('''
select_dns_profile() { :; }; setup_curl_bypass() { :; }; sleep() { :; }
current_pins_healthy() { return 1; }
dns_plan() { return 1; }
dns_repair
''')
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(self.hosts.read_bytes(), original)

    def test_repair_applies_complete_replacement(self):
        p = self.shell('''
select_dns_profile() { :; }; setup_curl_bypass() { :; }; sleep() { :; }
current_pins_healthy() { return 1; }
dns_plan() { PIN_MAP='daily-cloudcode-pa.googleapis.com:9.9.9.9|'; }
dns_repair
''')
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn('9.9.9.9 daily-cloudcode', self.hosts.read_text())

    def test_auto_backoff_and_lock_cleanup(self):
        p = self.shell('''
AG_AUTO_INTERVAL=15; AG_AUTO_CYCLES=3
sleep() { echo "pause=$1"; }
dns_repair() { return 1; }
dns_auto
''')
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn('pause=15', p.stdout)
        self.assertIn('pause=30', p.stdout)
        self.assertFalse(Path(str(self.hosts) + '.ag_auto_lock').exists())

    def test_auto_rejects_duplicate_instance(self):
        Path(str(self.hosts) + '.ag_auto_lock').mkdir()
        p = self.shell('AG_AUTO_CYCLES=1; dns_auto')
        self.assertEqual(p.returncode, 1)

    def test_vpn_route_guard(self):
        for interface, expected in [('utun5', 0), ('en0', 1)]:
            p = self.shell(f'''HOSTS=/etc/hosts; AG_PATH=vpn; DNS_IF=en0
PIN_MAP='daily-cloudcode-pa.googleapis.com:9.9.9.9|'
route() {{ echo 'interface: {interface}'; }}
check_apply_route''')
            self.assertEqual(p.returncode, expected)

    def test_managed_ip_rejects_duplicate_and_private(self):
        for rows in ['10.1.2.3 daily-cloudcode-pa.googleapis.com\n',
                     '9.9.9.9 daily-cloudcode-pa.googleapis.com\n8.8.8.8 daily-cloudcode-pa.googleapis.com\n']:
            self.hosts.write_text('# AG_UNLOCKER_HOSTS_BEGIN\n' + rows + '# AG_UNLOCKER_HOSTS_END\n')
            p = self.shell('managed_ip daily-cloudcode-pa.googleapis.com')
            self.assertNotEqual(p.returncode, 0)

    def test_vpn_separates_dns_and_transport_paths(self):
        p = self.shell('''
AG_PATH=vpn; AG_INTERFACE=en0
ipconfig() { echo 192.168.1.2; }
route() { echo 'interface: utun5'; }
setup_curl_bypass >/dev/null || exit 8
printf 'dns:%s\n' "${CURL_DNS[*]}"
printf 'probe:%s\n' "${CURL_PROBE[*]}"
''')
        self.assertEqual(p.returncode, 0)
        lines = p.stdout.splitlines()
        self.assertIn('--interface en0', lines[0])
        self.assertNotIn('--interface', lines[1])
        self.assertIn('--noproxy *', lines[1])

    def test_route_mismatch_fails_without_writing(self):
        # read-only route stub; check_apply_route never edits system state.
        p = self.shell("HOSTS=/etc/hosts; PIN_MAP='daily-cloudcode-pa.googleapis.com:9.9.9.9|'; DNS_IF=en0; route() { echo 'interface: utun4'; }; check_apply_route")
        self.assertNotEqual(p.returncode, 0)
        self.assertIn('Выключи VPN', p.stdout)


if __name__ == '__main__':
    unittest.main()

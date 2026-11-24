from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
import gemini_dns as g
import ag_dns as ag

PINS = dict.fromkeys(g.GEMINI_DOMAINS, '9.9.9.9')
APINS = dict.fromkeys(ag.PROFILES['desktop'], '8.8.4.4')

class IsolationTests(unittest.TestCase):
    def test_both_watch_sessions_and_independent_recovery(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / 'hosts'
            original = b'127.0.0.1 localhost\n# keep me\n'
            p.write_bytes(original)
            a, b = ag.Hosts(p), g.Hosts(p)
            at = a.begin()
            a.write(APINS, at)
            bt = b.begin()
            b.write(PINS, bt)
            self.assertEqual(a.pins(), APINS)
            self.assertEqual(b.pins(), PINS)
            a.write(APINS, at)
            self.assertEqual(b.pins(), PINS)
            b.recover()
            self.assertEqual(a.pins(), APINS)
            self.assertEqual(a.token(), at)
            self.assertEqual(b.pins(), {})
            a.finish(at)
            self.assertEqual(p.read_bytes(), original)

    def test_shared_mutation_lock_separate_session_locks(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / 'hosts'
            p.write_bytes(b'')
            a, b = ag.Hosts(p), g.Hosts(p)
            self.assertEqual(a.lock, b.lock)
            self.assertNotEqual(a.watch_lock, b.watch_lock)
            with ag.locked(a.lock):
                with self.assertRaises(g.Failure):
                    b.begin()

    def test_rejects_antigravity_domain_in_gemini_block(self):
        with self.assertRaises(g.Failure):
            g.render_hosts(b'', APINS)

class ProbeTests(unittest.TestCase):
    @patch('gemini_dns.curl')
    def test_web_redirect_and_native_404_are_transport_only(self, curl):
        net = Mock(probe_interface=None)
        curl.return_value = g.Reply(302, '9.9.9.9', .1, 'text/html', b'')
        self.assertTrue(g.probe('gemini.google.com', '9.9.9.9', net)[0])
        curl.return_value = g.Reply(404, '9.9.9.9', .1, 'text/html', b'')
        self.assertTrue(g.probe('robinfrontend-pa.googleapis.com', '9.9.9.9', net)[0])
        self.assertFalse(g.probe('gemini.google.com', '9.9.9.9', net)[0])
        curl.return_value = g.Reply(403, '9.9.9.9', .1, 'text/html', b'')
        self.assertFalse(g.probe('robinfrontend-pa.googleapis.com', '9.9.9.9', net)[0])
        curl.return_value = g.Reply(200, '1.1.1.1', .1, 'text/html', b'')
        self.assertFalse(g.probe('gemini.google.com', '9.9.9.9', net)[0])

    @patch('gemini_dns.probe')
    @patch('gemini_dns.resolve')
    @patch('gemini_dns.curl')
    def test_missing_native_proxy_rejects_whole_plan(self, curl, resolve, probe):
        net = Mock(physical='en0')
        net.unchanged.return_value = True
        curl.return_value = g.Reply(200, '', .1, 'application/json', b'{"prefixes":[{"ipv4Prefix":"8.8.8.0/24"}]}')
        resolve.side_effect = lambda d, p, n: ['8.8.8.8'] if p in g.REFERENCES or d.startswith('robin') else ['9.9.9.9']
        probe.return_value = (True, .1, 'transport only')
        with self.assertRaises(g.Failure):
            g.Planner(g.GEMINI_DOMAINS, net).discover()

class CustomEndpointTests(unittest.TestCase):
    @patch('gemini_dns.curl')
    def test_personalized_path_preserved_with_valid_dns_response(self, curl):
        import base64
        import struct
        def answer(url, interface, resolve):
            self.assertTrue(url.startswith('https://s1.ntgw-relay.site/dns-query/u10054?dns='))
            self.assertEqual(resolve, ('s1.ntgw-relay.site', '170.168.76.52'))
            encoded = url.split('?dns=')[1]
            query = base64.urlsafe_b64decode(encoded + '=' * (-len(encoded) % 4))
            ident = struct.unpack('!H', query[:2])[0]
            body = struct.pack('!6H', ident, 0x8180, 1, 1, 0, 0) + query[12:]
            body += b'\xc0\x0c' + struct.pack('!HHIH', 1, 1, 60, 4) + b'\x09\x09\x09\x09'
            return g.Reply(200, resolve[1], .1, 'application/dns-message', body)
        curl.side_effect = answer
        self.assertEqual(g.resolve_wire('gemini.google.com',
                         ('s1.ntgw-relay.site', ('170.168.76.52',)), Mock(physical=None)), ['9.9.9.9'])


class ResolverRefreshTests(unittest.TestCase):
    @patch('gemini_dns.resolve_wire')
    def test_refresh_uses_current_addresses_instead_of_stale_bootstrap(self, wire):
        wire.side_effect = [['9.9.9.9'], ['9.9.9.9'], ['8.8.4.4']]
        net = Mock()
        self.assertEqual(g.resolve('gemini.google.com', ('dns.example', ('1.1.1.1',)), net),
                         ['8.8.4.4'])
        self.assertEqual(wire.call_args.args[1], ('dns.example', ('9.9.9.9',)))

    @patch('gemini_dns.resolve_wire')
    def test_reference_outage_keeps_bootstrap_fallback(self, wire):
        wire.side_effect = [[], [], ['8.8.4.4']]
        provider = ('dns.example', ('9.9.9.9',))
        self.assertEqual(g.resolve('gemini.google.com', provider, Mock()), ['8.8.4.4'])
        self.assertEqual(wire.call_args.args[1], provider)

    @patch('gemini_dns.signal.signal')
    @patch('gemini_dns.watch')
    def test_web_watch_does_not_require_native_api(self, watch, signal):
        self.assertEqual(g.main(['watch', '--profile', 'web']), 0)
        self.assertEqual(watch.call_args.args[1], ('gemini.google.com',))

    @patch('gemini_dns.signal.signal')
    @patch('gemini_dns.watch')
    def test_default_watch_preserves_native_domains(self, watch, signal):
        self.assertEqual(g.main(['watch']), 0)
        self.assertEqual(watch.call_args.args[1], g.GEMINI_DOMAINS)


if __name__ == '__main__':
    unittest.main()

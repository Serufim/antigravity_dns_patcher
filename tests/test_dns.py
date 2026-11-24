"""Offline tests: DNS wire validation, hosts transactions, cancellation and recovery."""
from pathlib import Path
import json
import os
import struct
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ag_dns as ag

D = 'daily-cloudcode-pa.googleapis.com'
G = 'generativelanguage.googleapis.com'
PINS = {D: '9.9.9.9', G: '8.8.4.4'}


def name(value):
    return b''.join(bytes([len(x)]) + x.encode() for x in value.split('.')) + b'\0'


def record(owner=b'\xc0\x0c', kind=1, data=b'\x09\x09\x09\x09'):
    return owner + struct.pack('!HHIH', kind, 1, 60, len(data)) + data


def response(records=b'', count=0, flags=0x8180, domain=D, ident=123):
    return struct.pack('!6H', ident, flags, 1, count, 0, 0) + name(domain) + b'\0\1\0\1' + records


class RegionLogTests(unittest.TestCase):
    def test_old_partial_duplicate_and_rotated_log(self):
        error = b'FAILED_PRECONDITION: User location is not supported for the API use.\n'
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'log'
            path.write_bytes(error)
            monitor = ag.RegionLog(path)
            self.assertFalse(monitor.failed())
            with path.open('ab') as f:
                f.write(error[:20])
            self.assertFalse(monitor.failed())
            with path.open('ab') as f:
                f.write(error[20:] + error)
            self.assertTrue(monitor.failed())
            self.assertFalse(monitor.failed())
            path.unlink()
            self.assertFalse(monitor.failed())
            path.write_bytes(error)
            self.assertTrue(monitor.failed())
            monitor.reset()
            self.assertFalse(monitor.failed())



class WireTests(unittest.TestCase):
    def test_a_and_cname(self):
        self.assertEqual(ag.dns_answers(response(record(), 1), D, 123), ['9.9.9.9'])
        data = record(kind=5, data=name('proxy.test')) + record(owner=name('proxy.test'))
        self.assertEqual(ag.dns_answers(response(data, 2), D, 123), ['9.9.9.9'])

    def test_unrelated_and_private_not_returned(self):
        for data in [record(owner=name('other.test')), record(data=b'\x7f\0\0\1')]:
            self.assertEqual(ag.dns_answers(response(data, 1), D, 123), [])

    def test_bad_packets(self):
        packets = [b'<html>404</html>', b'', response(record(), 1)[:-1],
                   response(flags=0x8183), response(flags=0x8182), response(flags=0x8380),
                   response(flags=0x0100), response(ident=1), response(domain='other.test'),
                   response(record(data=b'\1'), 1), response(record(), 1) + b'junk']
        off = len(response())
        packets.append(response(record(owner=struct.pack('!H', 0xc000 | off)), 1))
        packets.append(response(record(kind=5, data=name(D)), 1))
        for packet in packets:
            with self.subTest(packet=packet[:20]), self.assertRaises(ag.Failure):
                ag.dns_answers(packet, D, 123)

    def test_public_addresses(self):
        for value in ['10.0.0.1', '127.0.0.1', '100.64.0.1', '224.0.0.1', '192.0.2.1', '999.1.1.1', '::1']:
            self.assertFalse(ag.public_ip(value), value)
        self.assertTrue(ag.public_ip('9.9.9.9'))

    @patch('ag_dns.curl')
    def test_doh_fallback(self, curl):
        def answer(url, interface, resolve):
            if resolve[1] == '1.1.1.1':
                return ag.Reply(404, '1.1.1.1', .1, 'text/html', b'<html>')
            import base64
            query = url.split('dns=')[1]
            ident = struct.unpack('!H', base64.urlsafe_b64decode(query + '=' * (-len(query) % 4))[:2])[0]
            return ag.Reply(200, '8.8.8.8', .1, 'application/dns-message', response(record(), 1, ident=ident))
        curl.side_effect = answer
        self.assertEqual(ag.resolve_wire(D, ('dns.test', ('1.1.1.1', '8.8.8.8')), Mock(physical='en0')), ['9.9.9.9'])
        self.assertEqual(curl.call_count, 2)


class HostsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.path = Path(self.temp.name) / 'hosts'
        self.original = b'127.0.0.1 localhost\n# foreign comment\n'
        self.path.write_bytes(self.original)
        self.path.chmod(0o640)
        self.hosts = ag.Hosts(self.path)

    def tearDown(self):
        self.temp.cleanup()

    def test_atomic_preserves_contents_mode_and_backup(self):
        token = self.hosts.begin()
        self.hosts.write(PINS, token)
        self.assertTrue(self.path.read_bytes().startswith(self.original))
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o640)
        self.assertEqual(self.hosts.backup.read_bytes(), self.original)
        self.assertEqual(self.hosts.pins(), PINS)
        self.hosts.write(PINS, token)
        self.assertEqual(self.hosts.backup.read_bytes(), self.original)
        self.hosts.finish(token)
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_recover_cancels_inflight_writer(self):
        token = self.hosts.begin()
        self.hosts.write(PINS, token)
        self.hosts.recover()
        with self.assertRaises(ag.Cancelled):
            self.hosts.write(PINS, token)
        self.assertEqual(self.path.read_bytes(), self.original)
        self.hosts.finish(token)
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_old_session_cannot_clear_new_session(self):
        old = self.hosts.begin()
        new = self.hosts.begin()
        self.hosts.write(PINS, new)
        self.hosts.finish(old)
        self.assertEqual(self.hosts.pins(), PINS)

    def test_begin_removes_old_broken_pins(self):
        self.path.write_bytes(ag.render_hosts(self.original, PINS))
        self.hosts.begin()
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_recover_removes_invalid_rows_inside_own_block(self):
        self.path.write_bytes(self.original + (ag.BEGIN + '\ninvalid stuff\n' + ag.END + '\n').encode())
        self.hosts.recover()
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_bad_markers_do_not_truncate_hosts(self):
        for text in [ag.BEGIN + '\n', ag.END + '\n', ag.BEGIN + '\n' + ag.BEGIN + '\n']:
            self.path.write_text(text)
            with self.assertRaises(ag.Failure):
                self.hosts.recover()
            self.assertEqual(self.path.read_text(), text)

    def test_failed_replace_keeps_original(self):
        token = self.hosts.begin()
        real = os.replace
        def fail_hosts(src, dst):
            if Path(dst) == self.path:
                raise OSError('simulated disk error')
            real(src, dst)
        with patch('ag_dns.os.replace', side_effect=fail_hosts), self.assertRaises(OSError):
            self.hosts.write(PINS, token)
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_symlink_refused(self):
        target = self.path.with_name('target')
        target.write_bytes(self.original)
        self.path.unlink()
        self.path.symlink_to(target)
        with self.assertRaises(ag.Failure):
            self.hosts.recover()
        self.assertEqual(target.read_bytes(), self.original)

    def test_flock_released_without_deleting_lockfile(self):
        with ag.locked(self.hosts.watch_lock):
            with self.assertRaises(ag.Failure):
                with ag.locked(self.hosts.watch_lock):
                    pass
        with ag.locked(self.hosts.watch_lock):
            pass

    def controller(self):
        token = self.hosts.begin()
        planner = Mock()
        planner.network.unchanged.return_value = True
        planner.healthy.return_value = True
        planner.discover.return_value = PINS
        return ag.Controller(self.hosts, token, planner), planner

    def test_region_failure_withdraws_and_rejects_before_discovery(self):
        controller, planner = self.controller()
        planner.rejected = set()
        monitor = Mock()
        monitor.failed.return_value = True
        controller.region_log = monitor
        controller.applied_at = 1000
        self.hosts.write(PINS, controller.token)
        def fail(current):
            self.assertEqual(self.hosts.pins(), {})
            self.assertEqual(planner.rejected, set(PINS.values()))
            raise ag.Failure('exhausted')
        planner.discover.side_effect = fail
        with self.assertRaises(ag.Failure):
            controller.tick(1031)
        self.assertEqual(self.hosts.pins(), {})

    def test_controller_first_plan_then_keep_healthy(self):
        controller, planner = self.controller()
        controller.tick(1000)
        self.assertEqual(self.hosts.pins(), PINS)
        controller.tick(1015)
        self.assertEqual(planner.discover.call_count, 1)

    def test_broken_pins_removed_before_discovery(self):
        controller, planner = self.controller()
        self.hosts.write(PINS, controller.token)
        planner.healthy.return_value = False
        def fail(current):
            self.assertEqual(self.hosts.pins(), {})
            raise ag.Failure('all proxies dead')
        planner.discover.side_effect = fail
        with self.assertRaises(ag.Failure):
            controller.tick(1000)
        self.assertEqual(self.hosts.pins(), {})

    def test_network_change_removes_pins(self):
        controller, planner = self.controller()
        self.hosts.write(PINS, controller.token)
        planner.network.unchanged.return_value = False
        with self.assertRaises(ag.Failure):
            controller.tick(1000)
        self.assertEqual(self.hosts.pins(), {})

    def test_new_plan_fails_final_check(self):
        controller, planner = self.controller()
        planner.healthy.return_value = False
        with self.assertRaises(ag.Failure):
            controller.tick(1000)
        self.assertEqual(self.hosts.pins(), {})

    def test_provider_outage_keeps_freshly_checked_healthy_pins(self):
        controller, planner = self.controller()
        self.hosts.write(PINS, controller.token)
        planner.discover.side_effect = ag.Failure('DNS down')
        controller.tick(1000)
        self.assertEqual(self.hosts.pins(), PINS)
        self.assertEqual(planner.healthy.call_count, 2)

    def test_cancel_during_discovery_prevents_reapply(self):
        controller, planner = self.controller()
        def cancel(current):
            self.hosts.recover()
            return PINS
        planner.discover.side_effect = cancel
        with self.assertRaises(ag.Cancelled):
            controller.tick(1000)
        self.assertEqual(self.hosts.pins(), {})

    @patch('ag_dns.Network.capture')
    @patch('ag_dns.Planner')
    def test_watch_normal_exit_removes_pins(self, planner_class, capture):
        planner = planner_class.return_value
        planner.network = capture.return_value
        planner.network.unchanged.return_value = True
        planner.discover.return_value = PINS
        planner.healthy.return_value = True
        selected = (ag.PROVIDERS[-1],)
        ag.watch(self.hosts, (D, G), 'vpn', None, 15, cycles=1, providers=selected)
        planner_class.assert_called_once_with((D, G), capture.return_value, selected)
        self.assertEqual(self.hosts.pins(), {})
        self.assertEqual(self.hosts.token(), '')

    @patch('ag_dns.Network.capture')
    @patch('ag_dns.Planner')
    def test_watch_interrupt_cleans_up(self, planner_class, capture):
        planner = planner_class.return_value
        planner.network = capture.return_value
        planner.network.unchanged.return_value = True
        planner.discover.side_effect = KeyboardInterrupt
        with self.assertRaises(KeyboardInterrupt):
            ag.watch(self.hosts, (D, G), 'vpn', None, 15, cycles=1)
        self.assertEqual(self.hosts.pins(), {})
        self.assertEqual(self.hosts.token(), '')


class PlannerTests(unittest.TestCase):
    def setUp(self):
        self.network = Mock()
        self.network.unchanged.return_value = True
        self.network.physical = 'en0'
        self.planner = ag.Planner((D, G), self.network)
        self.ranges = ag.Reply(200, '', .1, 'application/json',
                              b'{"prefixes":[{"ipv4Prefix":"8.8.8.0/24"}]}')

    def answers(self, domain, provider, network):
        if provider[0] in {p[0] for p in ag.REFERENCES}:
            return ['8.8.8.8']
        return ['8.8.8.9', '9.9.9.9', '1.1.1.1']

    @patch('ag_dns.probe')
    @patch('ag_dns.resolve')
    @patch('ag_dns.curl')
    def test_selected_provider_keeps_references_and_rejects_old_other_pin(self, curl, resolve, probe):
        curl.return_value = self.ranges
        selected = (ag.PROVIDERS[-1],)
        resolve.side_effect = lambda d, p, n: (['8.8.8.8'] if p in ag.REFERENCES else ['9.9.9.9'])
        probe.return_value = (True, .1, 'ok')
        planner = ag.Planner((D, G), self.network, selected)
        self.assertEqual(planner.discover({D: '1.1.1.1'}), {D: '9.9.9.9', G: '9.9.9.9'})
        self.assertEqual({c.args[1] for c in resolve.call_args_list}, set(selected + ag.REFERENCES))

    @patch('ag_dns.probe')
    @patch('ag_dns.resolve')
    @patch('ag_dns.curl')
    def test_rejected_ips_never_probed_or_selected(self, curl, resolve, probe):
        curl.return_value = self.ranges
        resolve.side_effect = self.answers
        probe.return_value = (True, .1, 'ok')
        self.planner.rejected = {'1.1.1.1', '9.9.9.9'}
        with self.assertRaises(ag.Failure):
            self.planner.discover()
        probe.assert_not_called()

    def test_empty_provider_selection_rejected(self):
        with self.assertRaises(ag.Failure):
            ag.Planner((D, G), self.network, ())

    @patch('ag_dns.probe')
    @patch('ag_dns.resolve')
    @patch('ag_dns.curl')
    def test_google_filtered_and_healthy_current_preferred(self, curl, resolve, probe):
        curl.return_value = self.ranges
        resolve.side_effect = self.answers
        probe.side_effect = lambda d, ip, n, stable: (True, .1 if ip == '1.1.1.1' else .5, 'ok')
        result = self.planner.discover({D: '9.9.9.9'})
        self.assertEqual(result, {D: '9.9.9.9', G: '1.1.1.1'})
        self.assertNotIn('8.8.8.9', [c.args[1] for c in probe.call_args_list])

    @patch('ag_dns.probe')
    @patch('ag_dns.resolve')
    @patch('ag_dns.curl')
    def test_missing_required_domain_rejects_plan(self, curl, resolve, probe):
        curl.return_value = self.ranges
        resolve.side_effect = self.answers
        probe.side_effect = lambda d, ip, n, stable: (d != D, .1, 'ok')
        with self.assertRaises(ag.Failure):
            self.planner.discover()

    @patch('ag_dns.probe')
    @patch('ag_dns.resolve')
    @patch('ag_dns.curl')
    def test_network_change_rejects_completed_plan(self, curl, resolve, probe):
        curl.return_value = self.ranges
        resolve.side_effect = self.answers
        probe.return_value = (True, .1, 'ok')
        self.network.unchanged.return_value = False
        with self.assertRaises(ag.Failure):
            self.planner.discover()


class ProbeTests(unittest.TestCase):
    @patch('ag_dns.curl')
    def test_api_requires_json_401_and_expected_peer(self, curl):
        net = Mock(probe_interface=None)
        body = json.dumps({'error': {'status': 'UNAUTHENTICATED'}}).encode()
        curl.return_value = ag.Reply(401, '9.9.9.9', .1, 'application/json', body)
        self.assertTrue(ag.probe(D, '9.9.9.9', net)[0])
        for r in [ag.Reply(401, '9.9.9.9', .1, '', b'<html>'),
                  ag.Reply(401, '8.8.8.8', .1, '', body),
                  ag.Reply(400, '9.9.9.9', .1, '', body)]:
            curl.return_value = r
            self.assertFalse(ag.probe(D, '9.9.9.9', net)[0])

    @patch('ag_dns.time.sleep')
    @patch('ag_dns.curl')
    def test_unstable_candidate_rejected(self, curl, sleep):
        curl.side_effect = [ag.Reply(404, '9.9.9.9', .1, '', b''), ag.Failure('timeout')]
        self.assertFalse(ag.probe(G, '9.9.9.9', Mock(probe_interface='en0'), stable=True)[0])

    @patch('ag_dns.route')
    def test_exact_route_guard(self, route):
        net = ag.Network('vpn', 'en0', '192.168.1.2', ('utun5', ''))
        route.return_value = ('utun4', '')
        self.assertFalse(net.route_matches('9.9.9.9'))
        route.return_value = ('utun5', '')
        self.assertTrue(net.route_matches('9.9.9.9'))
        self.assertIsNone(net.probe_interface)
        self.assertEqual(ag.Network('direct', 'en0', 'x', ('utun5', '')).probe_interface, 'en0')

    def test_cli_bad_options(self):
        with self.assertRaises(SystemExit):
            ag.main(['watch', '--interval', '0'])


class CustomEndpointTests(unittest.TestCase):
    @patch('ag_dns.curl')
    def test_personalized_path_preserved_with_valid_dns_response(self, curl):
        import base64
        import struct
        def answer(url, interface, resolve):
            self.assertTrue(url.startswith('https://s1.ntgw-relay.site/dns-query/EXAMPLE_KEY?dns='))
            self.assertEqual(resolve, ('s1.ntgw-relay.site', '170.168.76.52'))
            encoded = url.split('?dns=')[1]
            query = base64.urlsafe_b64decode(encoded + '=' * (-len(encoded) % 4))
            ident = struct.unpack('!H', query[:2])[0]
            body = struct.pack('!6H', ident, 0x8180, 1, 1, 0, 0) + query[12:]
            body += b'\xc0\x0c' + struct.pack('!HHIH', 1, 1, 60, 4) + b'\x09\x09\x09\x09'
            return ag.Reply(200, resolve[1], .1, 'application/dns-message', body)
        curl.side_effect = answer
        self.assertEqual(ag.resolve_wire(D,
                         ('https://s1.ntgw-relay.site/dns-query/EXAMPLE_KEY', ('170.168.76.52',)), Mock(physical=None)), ['9.9.9.9'])


class ResolverRefreshTests(unittest.TestCase):
    @patch('ag_dns.resolve_wire')
    def test_refresh_uses_current_addresses_instead_of_stale_bootstrap(self, wire):
        wire.side_effect = [['9.9.9.9'], ['9.9.9.9'], ['8.8.4.4']]
        net = Mock()
        self.assertEqual(ag.resolve(D, ('dns.example', ('1.1.1.1',)), net),
                         ['8.8.4.4'])
        self.assertEqual(wire.call_args.args[1], ('dns.example', ('9.9.9.9',)))

    @patch('ag_dns.resolve_wire')
    def test_reference_outage_keeps_bootstrap_fallback(self, wire):
        wire.side_effect = [[], [], ['8.8.4.4']]
        provider = ('dns.example', ('9.9.9.9',))
        self.assertEqual(ag.resolve(D, provider, Mock()), ['8.8.4.4'])
        self.assertEqual(wire.call_args.args[1], provider)



class ProviderFileTests(unittest.TestCase):
    def test_comments_duplicates_and_multiple_keys_on_same_host(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'dns.txt'
            first = 'https://s1.ntgw-relay.site/dns-query/first'
            second = 'https://s1.ntgw-relay.site/dns-query/second'
            path.write_text(f'# comment\n\n{first}\n{first}\n{second}\n')
            providers = ag.load_providers(path)
            self.assertEqual(providers[:2], ((first, ()), (second, ())))
            self.assertEqual(len(providers), len(ag.PROVIDERS) + 2)

    def test_missing_file_keeps_public_defaults(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(ag.load_providers(Path(tmp) / 'missing'), ag.PROVIDERS)

    def test_rejects_dot_and_invalid_urls_with_line_number(self):
        for value in ('EXAMPLE_KEY.s1.ntgw-relay.site', 'http://dns.example/dns-query',
                      'https://user:pass@dns.example/dns-query',
                      'https://dns.example/dns-query?dns=bad', 'https://dns.example:853/dns-query'):
            with self.subTest(value=value), tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / 'dns.txt'
                path.write_text('# comment\n' + value)
                with self.assertRaisesRegex(ValueError, 'строка 2'):
                    ag.load_providers(path)

    @patch('ag_dns.curl')
    def test_custom_url_path_and_tls_hostname(self, curl):
        def answer(url, interface, resolve):
            self.assertTrue(url.startswith('https://dns.example/custom/new-key?dns='))
            self.assertEqual(resolve, ('dns.example', '9.9.9.9'))
            import base64
            query = url.split('?dns=')[1]
            ident = struct.unpack('!H', base64.urlsafe_b64decode(query + '=' * (-len(query) % 4))[:2])[0]
            return ag.Reply(200, '9.9.9.9', .1, 'application/dns-message',
                            response(record(), 1, ident=ident))
        curl.side_effect = answer
        self.assertEqual(ag.resolve_wire(D, ('https://dns.example/custom/new-key', ('9.9.9.9',)),
                                        Mock(physical='en0')), ['9.9.9.9'])

    @patch('ag_dns.signal.signal')
    @patch('ag_dns.watch')
    def test_launcher_loads_config_and_hostname_filter(self, watch, signal):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'dns.txt'
            url = 'https://dns.example/custom/key'
            path.write_text(url)
            self.assertEqual(ag.main(['watch', '--providers-file', str(path),
                                     '--provider', 'dns.example', '--no-region-switch']), 0)
            self.assertEqual(watch.call_args.args[6], ((url, ()),))

    @patch('ag_dns.signal.signal')
    @patch('ag_dns.Hosts')
    def test_bad_config_cannot_block_recovery(self, hosts, signal):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'dns.txt'
            path.write_text('invalid')
            self.assertEqual(ag.main(['recover', '--providers-file', str(path)]), 0)
            hosts.return_value.recover.assert_called_once()


class CooperativeCancelAndHelperTests(unittest.TestCase):
    def test_stop_event_cancels_running_subprocess_quickly(self):
        import threading
        import time
        ag.reset_stop()
        timer = threading.Timer(0.1, ag.request_stop)
        timer.start()
        started = time.monotonic()
        try:
            with self.assertRaises(ag.Cancelled):
                ag.run([sys.executable, '-c', 'import time; time.sleep(10)'], timeout=10)
        finally:
            timer.cancel()
            ag.reset_stop()
        self.assertLess(time.monotonic() - started, 1.5)

    def test_watch_stop_file_cancels_and_removes_pins(self):
        import threading
        import time
        with tempfile.TemporaryDirectory() as tmp:
            hosts_path = Path(tmp) / 'hosts'
            original = b'127.0.0.1 localhost\n'
            hosts_path.write_bytes(original)
            stop_file = Path(tmp) / 'stop.flag'
            hosts = ag.Hosts(hosts_path, use_helper=False)

            def slow_discover(self_planner, current=None):
                hosts.write(PINS, hosts.token())
                time.sleep(0.2)
                ag.sleep_cancelable(10)
                return PINS

            def trigger_stop():
                time.sleep(0.25)
                stop_file.write_text('stop\n')

            t = threading.Thread(target=trigger_stop)
            t.start()
            started = time.monotonic()
            with patch('ag_dns.Network.capture') as capture, \
                 patch.object(ag.Planner, 'discover', slow_discover), \
                 patch.object(ag.Planner, 'healthy', return_value=True):
                capture.return_value.mode = 'direct'
                capture.return_value.physical = 'en0'
                capture.return_value.unchanged.return_value = True
                with self.assertRaises(ag.Cancelled):
                    ag.watch(hosts, (D, G), 'auto', None, 15, cycles=1, stop_file=stop_file)
            t.join()
            self.assertLess(time.monotonic() - started, 2.0)
            self.assertEqual(hosts_path.read_bytes(), original)

    def test_locked_timeout_waits_and_raises_on_expiry(self):
        import threading
        with tempfile.TemporaryDirectory() as tmp:
            lock_path = Path(tmp) / 'test.lock'
            with ag.locked(lock_path):
                with self.assertRaises(ag.Failure):
                    with ag.locked(lock_path, timeout=0.15):
                        pass

    def test_curl_adds_doh_headers_for_custom_paths_without_dns_query(self):
        seen = {}
        def fake_run(args, timeout=10, cancelable=True):
            seen['args'] = args
            Path(args[args.index('--output') + 1]).write_bytes(b'ok')
            return '200\t1.2.3.4\t0.1\tapplication/dns-message'
        with patch('ag_dns.run', side_effect=fake_run):
            ag.curl('https://api.example.ru/invite?dns=AAAB', 'en0', ('api.example.ru', '1.2.3.4'))
        self.assertIn('--http2', seen['args'])
        self.assertIn('accept: application/dns-message', seen['args'])

    @patch('ag_dns.resolve_wire')
    def test_resolve_prioritizes_bootstrap_overlap_first(self, wire):
        wire.side_effect = [['159.194.200.33', '37.230.192.51'], [], ['9.9.9.9']]
        provider = ('dns.geohide.ru', ('37.230.192.51', '45.155.204.190'))
        self.assertEqual(ag.resolve(D, provider, Mock()), ['9.9.9.9'])
        self.assertEqual(wire.call_args.args[1], ('dns.geohide.ru', ('37.230.192.51', '159.194.200.33')))

    def test_helper_hosts_delegates_and_maps_exit_2_to_cancelled(self):
        hosts = ag.Hosts(Path('/etc/hosts'), use_helper=True, helper_path=Path('/bin/true'))
        with patch('ag_dns.subprocess.run') as mock_run:
            mock_run.return_value = Mock(returncode=0, stdout='tok-1\n', stderr='')
            self.assertEqual(hosts.begin(), 'tok-1')
            self.assertEqual(mock_run.call_args.args[0][-1], 'begin')
            mock_run.return_value = Mock(returncode=2, stdout='', stderr='cancelled')
            with self.assertRaises(ag.Cancelled):
                hosts.write(PINS, 'tok-1')


class SyncAndProbeTests(unittest.TestCase):
    def test_parse_feeds_and_sync_filters_google_only_without_touching_custom(self):
        curated = json.dumps({
            'version': 1,
            'providers': [
                {'url': 'https://dns.zapret.moe/dns-query', 'name': 'Zapret', 'bootstrap': ['188.114.96.12'], 'source': 'builtin'},
                {'url': 'http://bad.example/dns-query', 'name': 'Bad', 'bootstrap': [], 'source': 'builtin'},
            ],
        }).encode()
        fancy = json.dumps([
            {'key': 'comss', 'name': 'Comss', 'doh_endpoints': {'comss': 'https://dns.comss.one/dns-query'}},
            {'key': 'bezmezhau', 'name': 'Bezmezhau', 'doh_endpoints': {'b': 'https://dns.bezmezhau.com/dns-query'}},
            {'key': 'dead', 'name': 'Dead', 'doh_endpoints': {'d': 'https://dead.example/dns-query'}},
        ]).encode()
        self.assertEqual(len(ag.parse_curated_feed(curated)), 1)
        self.assertEqual(len(ag.parse_fancy_feed(fancy)), 3)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            custom_file = root / 'antigravity_dns.txt'
            custom_file.write_text('https://my.personal.dns/invite/secret\n')
            synced_file = root / 'synced_dns.json'

            def fake_curl(url, interface=None, resolve=None, post=False):
                if url == 'curated://feed':
                    return ag.Reply(200, '1.1.1.1', .1, 'application/json', curated)
                if url == 'fancy://feed':
                    return ag.Reply(200, '1.1.1.1', .1, 'application/json', fancy)
                if 'gstatic.com' in url:
                    return ag.Reply(200, '1.1.1.1', .1, 'application/json',
                                    b'{"prefixes":[{"ipv4Prefix":"172.217.0.0/16"}]}')
                raise ag.Failure('unexpected curl')

            def fake_resolve(domain, provider, net):
                src = provider[0]
                if 'dns.comss.one' in src:
                    return ['172.217.112.4']
                if 'dns.bezmezhau.com' in src:
                    return ['143.20.64.55']
                return []

            with patch('ag_dns.curl', side_effect=fake_curl), \
                 patch('ag_dns._resolve_references', return_value={D: {'172.217.112.4'}}), \
                 patch('ag_dns.resolve', side_effect=fake_resolve), \
                 patch('ag_dns._fresh_addresses', return_value={'143.20.64.55'}):
                report = ag.sync_providers(
                    synced_file,
                    network=Mock(physical='en0'),
                    curated_url='curated://feed',
                    fancy_url='fancy://feed',
                )

            self.assertEqual(report['curated_count'], 1)
            self.assertEqual(report['fancy_added'], 1)
            self.assertEqual(report['fancy_skipped_google'], 1)
            self.assertEqual(report['fancy_unreachable'], 1)
            self.assertEqual(custom_file.read_text(), 'https://my.personal.dns/invite/secret\n')
            loaded = ag.load_providers(custom_file, synced_file)
            urls = [ag.doh_endpoint(p[0])[1] for p in loaded]
            self.assertEqual(urls[0], 'https://my.personal.dns/invite/secret')
            self.assertIn('https://dns.bezmezhau.com/dns-query', urls)
            self.assertNotIn('https://dns.comss.one/dns-query', urls)

    def test_probe_provider_reports_status_reasons(self):
        net = Mock(physical='en0')
        ranges = [ag.ipaddress.ip_network('172.217.0.0/16')]
        refs = {D: {'172.217.112.4'}, G: {'172.217.112.4'}}

        with patch('ag_dns.resolve', return_value=[]):
            res = ag.probe_provider(('https://dead.example/dns-query', ()), net, (D, G), refs, ranges)
            self.assertFalse(res['ok'])
            self.assertEqual(res['status'], 'no_dns')

        with patch('ag_dns.resolve', return_value=['172.217.112.4']):
            res = ag.probe_provider(('https://google.example/dns-query', ()), net, (D, G), refs, ranges)
            self.assertFalse(res['ok'])
            self.assertEqual(res['status'], 'google_only')

        with patch('ag_dns.resolve', return_value=['185.4.64.180']), \
             patch('ag_dns.probe', return_value=(False, float('inf'), '/usr/bin/curl: exit 60')):
            res = ag.probe_provider(('https://tls.example/dns-query', ()), net, (D, G), refs, ranges)
            self.assertFalse(res['ok'])
            self.assertEqual(res['status'], 'tls_error')

        with patch('ag_dns.resolve', return_value=['185.4.64.180']), \
             patch('ag_dns.probe', return_value=(True, 0.123, 'ok')):
            res = ag.probe_provider(('https://good.example/dns-query', ()), net, (D, G), refs, ranges)
            self.assertTrue(res['ok'])
            self.assertEqual(res['status'], 'ok')
            self.assertEqual(res['latency_ms'], 123)


if __name__ == '__main__':
    unittest.main()

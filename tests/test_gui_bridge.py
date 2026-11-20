"""Offline tests for GUI edits, probe isolation, and elevation command construction."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

spec = importlib.util.spec_from_file_location('gui_bridge', Path(__file__).resolve().parents[1] / 'gui/bridge.py')
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


class BridgeTests(unittest.TestCase):
    def test_add_remove_preserves_comments_and_other_key(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            config = root / 'dns.txt'
            config.write_text('# keep\nhttps://dns.example/key1\n')
            with patch.object(bridge, 'ROOT', root), patch.object(bridge, 'CONFIG', config):
                bridge.save('https://dns.example/key2')
                bridge.save('https://dns.example/key2')
                self.assertEqual(config.read_text().count('key2'), 1)
                bridge.save('https://dns.example/key1', remove=True)
                self.assertEqual(config.read_text(), '# keep\nhttps://dns.example/key2\n')
                before = config.read_bytes()
                with self.assertRaises(ValueError):
                    bridge.save('dns.example')
                self.assertEqual(config.read_bytes(), before)

    @patch.object(bridge.ag, 'Hosts')
    @patch.object(bridge.ag, 'Planner')
    @patch.object(bridge.ag.Network, 'capture')
    @patch.object(bridge.ag, 'load_providers')
    def test_probe_checks_complete_plan_without_hosts_writes(self, load, capture, planner, hosts):
        load.return_value = (('dns.example', ('9.9.9.9',)),)
        planner.return_value.discover.return_value = {'domain': '9.9.9.9'}
        planner.return_value.healthy.return_value = True
        result = bridge.main(['probe', 'dns.example'])
        self.assertEqual(result['plan'], {'domain': '9.9.9.9'})
        hosts.assert_not_called()
        planner.return_value.healthy.return_value = False
        with self.assertRaises(bridge.ag.Failure):
            bridge.main(['probe', 'dns.example'])

    @patch.object(bridge, 'elevated')
    def test_start_quotes_urls_and_preserves_user_log_identity(self, elevated):
        with tempfile.NamedTemporaryFile() as log:
            bridge.main(['start', "https://dns.example/key'quoted", log.name])
            command = elevated.call_args.args[0]
            import shlex
            parts = shlex.split(command)
            self.assertIn("https://dns.example/key'quoted", parts)
            self.assertIn('SUDO_UID=' + str(bridge.os.getuid()), parts)
            self.assertIn('watch', parts)

    @patch.object(bridge, 'elevated')
    def test_stop_invokes_recovery(self, elevated):
        bridge.main(['stop'])
        self.assertIn('recover', elevated.call_args.args[0])

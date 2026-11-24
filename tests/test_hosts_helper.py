"""Offline integration tests for the compiled native HostsHelper binary."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / 'gemini_unlocker'))
import ag_dns as ag
import gemini_dns as gd


class HostsHelperTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.bin_dir = tempfile.TemporaryDirectory()
        cls.helper = Path(cls.bin_dir.name) / 'ag-unlock-hosts'
        uname_m = subprocess.run(['uname', '-m'], capture_output=True, text=True, check=True).stdout.strip()
        subprocess.run(
            ['swiftc', '-target', f'{uname_m}-apple-macos13.0', '-O',
             str(ROOT / 'gui/HostsHelper.swift'), '-o', str(cls.helper)],
            check=True,
        )

    @classmethod
    def tearDownClass(cls):
        cls.bin_dir.cleanup()

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.hosts_path = Path(self.temp.name) / 'hosts'
        self.original = b'127.0.0.1 localhost\n# custom comment\n'
        self.hosts_path.write_bytes(self.original)
        self.hosts_path.chmod(0o640)

    def tearDown(self):
        self.temp.cleanup()

    def run_helper(self, *args, with_hosts=True):
        cmd = [str(self.helper)]
        if with_hosts:
            cmd += ['--hosts', str(self.hosts_path)]
        cmd += list(args)
        return subprocess.run(cmd, capture_output=True, text=True)

    def test_version_and_lifecycle(self):
        ver = self.run_helper('--version', with_hosts=False)
        self.assertEqual(ver.returncode, 0)
        self.assertEqual(ver.stdout.strip(), '1')

        begin = self.run_helper('begin')
        self.assertEqual(begin.returncode, 0, begin.stderr)
        token = begin.stdout.strip()
        self.assertTrue(token)

        apply_res = self.run_helper(
            'apply', token,
            'daily-cloudcode-pa.googleapis.com=185.4.64.180',
            'generativelanguage.googleapis.com=185.4.64.180',
        )
        self.assertEqual(apply_res.returncode, 0, apply_res.stderr)
        self.assertTrue(self.hosts_path.read_bytes().startswith(self.original))
        self.assertEqual(self.hosts_path.stat().st_mode & 0o777, 0o640)
        self.assertEqual(Path(str(self.hosts_path) + '.ag-v3.backup').read_bytes(), self.original)
        self.assertEqual(
            ag.Hosts(self.hosts_path, use_helper=False).pins(),
            {
                'daily-cloudcode-pa.googleapis.com': '185.4.64.180',
                'generativelanguage.googleapis.com': '185.4.64.180',
            },
        )

        clear_res = self.run_helper('clear', token)
        self.assertEqual(clear_res.returncode, 0, clear_res.stderr)
        self.assertEqual(self.hosts_path.read_bytes(), self.original)

        finish_res = self.run_helper('finish', token)
        self.assertEqual(finish_res.returncode, 0, finish_res.stderr)
        self.assertEqual(self.hosts_path.read_bytes(), self.original)

    def test_recover_cancels_active_session_with_exit_2(self):
        token = self.run_helper('begin').stdout.strip()
        self.assertEqual(
            self.run_helper('apply', token, 'daily-cloudcode-pa.googleapis.com=9.9.9.9').returncode,
            0,
        )
        rec = self.run_helper('recover')
        self.assertEqual(rec.returncode, 0, rec.stderr)
        self.assertEqual(self.hosts_path.read_bytes(), self.original)

        late_apply = self.run_helper('apply', token, 'daily-cloudcode-pa.googleapis.com=9.9.9.9')
        self.assertEqual(late_apply.returncode, 2)
        self.assertEqual(self.hosts_path.read_bytes(), self.original)

    def test_rejects_foreign_domains_private_ips_symlinks_and_bad_blocks(self):
        token = self.run_helper('begin').stdout.strip()
        for bad in (
            'example.com=9.9.9.9',
            'gemini.google.com=9.9.9.9',
            'daily-cloudcode-pa.googleapis.com=127.0.0.1',
            'daily-cloudcode-pa.googleapis.com=10.0.0.1',
            'daily-cloudcode-pa.googleapis.com=172.16.0.1',
            'daily-cloudcode-pa.googleapis.com=192.168.1.1',
            'daily-cloudcode-pa.googleapis.com=100.64.0.1',
            'daily-cloudcode-pa.googleapis.com=224.0.0.1',
            'daily-cloudcode-pa.googleapis.com=01.02.03.04',
        ):
            with self.subTest(bad=bad):
                res = self.run_helper('apply', token, bad)
                self.assertNotEqual(res.returncode, 0)
                self.assertEqual(self.hosts_path.read_bytes(), self.original)

        bad_block = ag.BEGIN + '\n'
        self.hosts_path.write_text(bad_block)
        self.assertNotEqual(self.run_helper('recover').returncode, 0)
        self.assertEqual(self.hosts_path.read_text(), bad_block)

        target = self.hosts_path.with_name('target')
        target.write_bytes(self.original)
        self.hosts_path.unlink()
        self.hosts_path.symlink_to(target)
        self.assertNotEqual(self.run_helper('recover').returncode, 0)
        self.assertEqual(target.read_bytes(), self.original)

    def test_preserves_gemini_block_and_shares_lock_format(self):
        g_hosts = gd.Hosts(self.hosts_path)
        g_token = g_hosts.begin()
        g_hosts.write(dict.fromkeys(gd.GEMINI_DOMAINS, '9.9.9.9'), g_token)

        token = self.run_helper('begin').stdout.strip()
        res = self.run_helper('apply', token, 'daily-cloudcode-pa.googleapis.com=8.8.4.4')
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(g_hosts.pins(), dict.fromkeys(gd.GEMINI_DOMAINS, '9.9.9.9'))
        self.assertEqual(
            ag.Hosts(self.hosts_path, use_helper=False).pins(),
            {'daily-cloudcode-pa.googleapis.com': '8.8.4.4'},
        )
        self.assertEqual(self.run_helper('recover').returncode, 0)
        self.assertEqual(g_hosts.pins(), dict.fromkeys(gd.GEMINI_DOMAINS, '9.9.9.9'))
        g_hosts.finish(g_token)
        self.assertEqual(self.hosts_path.read_bytes(), self.original)

    def test_install_self_and_uninstall_self_in_isolated_root(self):
        with tempfile.TemporaryDirectory() as root_dir:
            root = Path(root_dir)
            for bad_user in ('', 'bad user', '-dash', '../root', 'a;id'):
                res = self.run_helper('--install-root', str(root), 'install-self', bad_user, with_hosts=False)
                self.assertNotEqual(res.returncode, 0)

            res = self.run_helper('--install-root', str(root), 'install-self', 'test_user.1', with_hosts=False)
            self.assertEqual(res.returncode, 0, res.stderr)

            helper_dst = root / 'Library/PrivilegedHelperTools/local.antigravity.dns.hosts'
            sudoers_dst = root / 'etc/sudoers.d/ag-unlock'
            self.assertTrue(helper_dst.is_file())
            self.assertTrue(sudoers_dst.is_file())
            self.assertEqual(helper_dst.stat().st_mode & 0o777, 0o755)
            self.assertEqual(sudoers_dst.stat().st_mode & 0o777, 0o440)
            self.assertEqual(
                sudoers_dst.read_text(),
                'test_user.1 ALL=(root) NOPASSWD: /Library/PrivilegedHelperTools/local.antigravity.dns.hosts\n',
            )
            visudo = subprocess.run(['/usr/sbin/visudo', '-cf', str(sudoers_dst)], capture_output=True, text=True)
            self.assertEqual(visudo.returncode, 0, visudo.stderr)

            uninst = self.run_helper('--install-root', str(root), 'uninstall-self', with_hosts=False)
            self.assertEqual(uninst.returncode, 0, uninst.stderr)
            self.assertFalse(helper_dst.exists())
            self.assertFalse(sudoers_dst.exists())


if __name__ == '__main__':
    unittest.main()

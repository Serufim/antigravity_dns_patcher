"""Compile and execute Swift unit tests for DNSWire and Diagnostics."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class SwiftEngineTests(unittest.TestCase):
    def test_swift_dns_wire_and_diagnostics(self):
        with tempfile.TemporaryDirectory() as tmp:
            exe = Path(tmp) / 'swift_engine_tests'
            uname_m = subprocess.run(['uname', '-m'], capture_output=True, text=True, check=True).stdout.strip()
            subprocess.run(
                [
                    'swiftc',
                    '-target', f'{uname_m}-apple-macos13.0',
                    '-O',
                    '-parse-as-library',
                    str(ROOT / 'gui/DNSWire.swift'),
                    str(ROOT / 'tests/swift_engine_tests.swift'),
                    '-o', str(exe),
                ],
                check=True,
            )
            run = subprocess.run([str(exe)], capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertIn('SWIFT_TESTS_OK', run.stdout)


if __name__ == '__main__':
    unittest.main()

import unittest
import tempfile
from pathlib import Path
from gui.diagnostics import inspect, marker_counts

class DiagnosticTests(unittest.TestCase):
    def test_counts_across_chunk_boundary_and_does_not_modify(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'binary'
            data = b'x' * (1024 * 1024 - 5) + b'ineligible inexigible ineligible'
            path.write_bytes(data)
            self.assertEqual(marker_counts(path), [2, 1])
            self.assertEqual(path.read_bytes(), data)

    def test_report_distinguishes_unknown_and_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.assertIn('не найден', inspect(root))
            (root / 'Antigravity.app').mkdir()
            self.assertIn('не удалось проверить', inspect(root))

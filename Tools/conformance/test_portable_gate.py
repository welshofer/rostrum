"""Negative controls for the mandatory portable gate."""
import importlib.metadata
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import check_dependencies
from compare_images import compare
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[2]


class PortableGateTests(unittest.TestCase):
    def test_missing_oracles_fail_instead_of_skipping(self):
        result = subprocess.run([sys.executable, '-S', str(Path(check_dependencies.__file__))],
                                capture_output=True, text=True, env={'PATH': ''})
        self.assertNotEqual(result.returncode, 0)
        for missing in ('python-pptx', 'resvg-py', 'zip', 'unzip'):
            self.assertIn(missing, result.stderr)

    def test_wrong_rasterizer_version_is_rejected(self):
        version = importlib.metadata.version
        with patch.object(importlib.metadata, 'version',
                          side_effect=lambda name: '0.0.0' if name == 'resvg-py' else version(name)):
            self.assertIn('resvg-py: expected 0.5.0, found 0.0.0', check_dependencies.check())

    def test_shifted_pixels_fail_the_unchanged_threshold(self):
        with tempfile.TemporaryDirectory() as directory:
            paths = [Path(directory) / name for name in ('reference.png', 'candidate.png')]
            for path, offset in zip(paths, (0, 3)):
                image = Image.new('RGB', (100, 100), 'white')
                ImageDraw.Draw(image).rectangle((20 + offset, 20, 80 + offset, 80), fill='black')
                image.save(path)
            self.assertTrue(compare(paths[0], paths[0])['passed'])
            result = compare(*paths)
            self.assertFalse(result['passed'])
            self.assertEqual(result['channelTolerance'], 16)
            self.assertEqual(result['fractionTolerance'], 0.005)

    def test_changed_producer_fixture_is_rejected(self):
        fixture = ROOT / 'Tests/RostrumTests/Fixtures/ImageOffice'
        manifest = json.loads((fixture / 'manifest.json').read_text())
        for variant in manifest['variants']:
            variant['source'] = str(fixture / variant['source'])
            variant['sourceSHA256'] = '0' * 64
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'manifest.json'
            path.write_text(json.dumps(manifest))
            result = subprocess.run([sys.executable, str(ROOT / 'Tools/conformance/check_image_office.py'),
                                     str(path), directory, '--output', directory], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('producer fixture hash mismatch', result.stderr)

    def test_release_gate_and_notes_render_avoid_stripped_asserts(self):
        import ast
        for rel in ('Tools/conformance/release_gate.py', 'Tools/conformance/check_notes_render.py'):
            tree = ast.parse((ROOT / rel).read_text())
            asserts = [node for node in ast.walk(tree) if isinstance(node, ast.Assert)]
            self.assertEqual(asserts, [], f'{rel} still contains assert statements stripped by python3 -O')

        # Even under python3 -O, wrong python-pptx version must fail release_gate.py.
        with tempfile.TemporaryDirectory() as directory:
            stub = Path(directory) / 'pptx.py'
            stub.write_text('__version__ = "0.0.0"\n')
            env = {'PYTHONPATH': directory, 'PATH': ''}
            result = subprocess.run(
                [sys.executable, '-O', str(ROOT / 'Tools/conformance/release_gate.py'), '--semantic-only'],
                capture_output=True, text=True, env=env,
            )
            self.assertNotEqual(result.returncode, 0)
            payload = json.loads(result.stdout)
            self.assertTrue(any('expected python-pptx 1.0.2' in err for err in payload['errors']), payload)

    def test_double_table_borders_hardening(self):
        import check_double_table_borders as borders
        # 1. --styles boundaryPassed == False must fail row['passed'].
        row = {'passed': True}
        borders.apply_style_boundary(row, [{'point': (0, 0), 'maxChannelDelta': 5}])
        self.assertFalse(row['boundaryPassed'])
        self.assertFalse(row['passed'])

        # 2. PDF vertex comparison handles empty sets and zero-length lines cleanly.
        empty_row = borders.evaluate_pdf_vertices(1, [], {(0.0, 0.0)})
        self.assertFalse(empty_row['passed'])
        self.assertEqual(empty_row['maxVertexErrorPt'], float('inf'))
        zero_svg = '<svg xmlns="http://www.w3.org/2000/svg"><line x1="0" y1="0" x2="0" y2="0" stroke="#0000FF" stroke-width="12700"/></svg>'
        pts, invalid = borders.extract_blue_line_vertices(zero_svg)
        self.assertTrue(invalid)
        self.assertEqual(pts, [])

        # 3. Band bounds handle empty expected/actual without ValueError.
        band_row = borders.evaluate_band_bounds(25, [], [(0.0, 1.0, 10.0, 2.0)])
        self.assertFalse(band_row['passed'])
        self.assertEqual(band_row['maxBandBoundaryErrorPt'], float('inf'))

        # 4. RGBA renders composite onto white rather than black.
        transparent = Image.new('RGBA', (2, 2), (0, 0, 0, 0))
        composited = borders.composite_rgb_over_white(transparent)
        self.assertEqual(composited.getpixel((0, 0)), (255, 255, 255))

        # 5. Missing package metadata is caught cleanly instead of raising PackageNotFoundError or ModuleNotFoundError.
        with patch.object(borders, 'metadata_version', side_effect=importlib.metadata.PackageNotFoundError('resvg-py')):
            with self.assertRaises(ValueError):
                borders.verify_png_oracle_versions()
            with tempfile.TemporaryDirectory() as directory:
                out_path = Path(directory) / 'out.json'
                with patch('sys.argv', [
                    'check_double_table_borders.py',
                    directory,
                    str(ROOT / 'Tests/RostrumTests/Fixtures/DoubleTableBorders'),
                    '--output', str(out_path),
                ]), patch('sys.stderr', new_callable=io.StringIO) as stderr:
                    with self.assertRaises(SystemExit) as exited:
                        borders.main()
                    self.assertEqual(exited.exception.code, 2)
                    self.assertIn('requires resvg-py0.5.0 and Pillow13.0.0', stderr.getvalue())


if __name__ == '__main__':
    unittest.main()

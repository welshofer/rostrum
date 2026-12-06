"""Unit tests for Loop 44 tool hardening (compare_exports, extract-schema, design-audit, rostrum-gen)."""
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]


def load_module(name: str, relative_path: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / relative_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class CompareExportsHardeningTests(unittest.TestCase):
    def _make_minimal_pptx(self, path: Path, slide_count: int = 1) -> None:
        sld_ids = "".join(f'<p:sldId id="{256 + i}" r:id="rId{i + 1}"/>' for i in range(slide_count))
        xml = (
            '<p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
            'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
            f'<p:sldIdLst>{sld_ids}</p:sldIdLst></p:presentation>'
        )
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr("ppt/presentation.xml", xml)

    def test_malformed_reviewed_slides_fails_with_parser_error(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            deck = root / "deck.pptx"
            self._make_minimal_pptx(deck, slide_count=1)
            exports_dir = root / "exports"
            exports_dir.mkdir()
            Image.new("RGB", (8, 8), (255, 255, 255)).save(exports_dir / "Slide1.png")
            manifest = root / "manifest.json"
            result = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "Lectern/Tools/CompositionRegression/compare_exports.py"),
                    "record", str(deck), str(exports_dir), str(manifest),
                    "--reviewer", "qa", "--powerpoint-version", "16.113.3",
                    "--reviewed-slides", "1,bogus",
                ],
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertNotIn("Traceback", result.stderr)
            self.assertFalse(manifest.exists())

    def test_rgba_white_compositing_pre_mkdir_validation_and_stale_diff_cleanup(self):
        script = ROOT / "Lectern/Tools/CompositionRegression/compare_exports.py"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            deck = root / "deck.pptx"
            self._make_minimal_pptx(deck, slide_count=1)
            base_dir = root / "base"
            base_dir.mkdir()
            # Baseline is solid white RGB; candidate is fully transparent RGBA.
            # Compositing RGBA over white must match solid white (unchanged), not black.
            Image.new("RGB", (8, 8), (255, 255, 255)).save(base_dir / "Slide1.png")
            manifest = root / "baseline.json"
            subprocess.run(
                [
                    sys.executable, str(script), "record",
                    str(deck), str(base_dir), str(manifest),
                    "--reviewer", "qa", "--powerpoint-version", "16.113.3",
                    "--reviewed-slides", "1",
                ],
                check=True, capture_output=True, text=True,
            )

            cand_dir = root / "cand"
            cand_dir.mkdir()
            Image.new("RGBA", (8, 8), (0, 0, 0, 0)).save(cand_dir / "Slide1.png")
            out_dir = root / "out"
            out_dir.mkdir()
            stale_diff = out_dir / "Slide1-difference.png"
            stale_diff.write_bytes(b"stale")
            run_ok = subprocess.run(
                [sys.executable, str(script), "compare", str(manifest), str(cand_dir), str(out_dir)],
                capture_output=True, text=True,
            )
            self.assertEqual(run_ok.returncode, 0, run_ok.stderr)
            records = json.loads((out_dir / "comparison.json").read_text())
            self.assertEqual(records[0]["status"], "unchanged")
            self.assertFalse(stale_diff.exists())

            # Tampering with baseline slide must fail BEFORE creating a new output directory.
            (base_dir / "Slide1.png").write_bytes(b"corrupted")
            untouched_out = root / "must-not-exist"
            run_bad = subprocess.run(
                [sys.executable, str(script), "compare", str(manifest), str(cand_dir), str(untouched_out)],
                capture_output=True, text=True,
            )
            self.assertEqual(run_bad.returncode, 2)
            self.assertFalse(untouched_out.exists())


class ExtractSchemaHardeningTests(unittest.TestCase):
    def test_effective_decls_respects_python_mro_left_over_right_and_diamond(self):
        schema = load_module("extract_schema", "Tools/extract-schema.py")
        classes = {
            "Common": {"bases": [], "decls": {"x": {"val": "common"}, "c": {"val": "common"}}},
            "Left": {"bases": ["Common"], "decls": {"x": {"val": "left"}, "l": {"val": "left"}}},
            "Right": {"bases": ["Common"], "decls": {"x": {"val": "right"}, "r": {"val": "right"}}},
            "Child": {"bases": ["Left", "Right"], "decls": {"own": {"val": "child"}}},
        }
        decls = schema.effective_decls("Child", classes)
        self.assertEqual(decls["x"]["val"], "left")
        self.assertEqual(decls["c"]["val"], "common")
        self.assertEqual(decls["l"]["val"], "left")
        self.assertEqual(decls["r"]["val"], "right")
        self.assertEqual(decls["own"]["val"], "child")

    def test_effective_decls_rejects_inheritance_cycle_cleanly(self):
        schema = load_module("extract_schema", "Tools/extract-schema.py")
        classes = {
            "A": {"bases": ["B"], "decls": {}},
            "B": {"bases": ["A"], "decls": {}},
        }
        with self.assertRaises(SystemExit) as exited:
            schema.effective_decls("A", classes)
        self.assertIn("inheritance cycle", str(exited.exception))


if __name__ == "__main__":
    unittest.main()

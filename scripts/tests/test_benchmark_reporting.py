"""CPU comparisons must not inherit scheduling noise or invent missing samples."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class BenchmarkReportingTests(unittest.TestCase):
    def compare(self, baseline_cpu):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            for name, wall, cpu in [("baseline", 100, baseline_cpu), ("candidate", 200, 5)]:
                sample = {"phases": {"render": wall}, "scenario": "control"}
                if cpu is not None:
                    sample["cpuPhases"] = {"render": cpu}
                binary = folder / name
                binary.write_text(
                    f"#!{sys.executable}\nimport os\nfrom pathlib import Path\n"
                    "Path(os.environ['ROSTRUM_BENCH_OUTPUT']).write_bytes(b'same saved bytes')\n"
                    f"print({json.dumps(sample)!r})\n"
                )
                binary.chmod(0o755)
            # The runner records the compiler version but does not build when
            # both binaries are supplied. This test needs no Swift toolchain.
            swift = folder / "swift"
            swift.write_text(f"#!{sys.executable}\nprint('test compiler')\n")
            swift.chmod(0o755)
            output = folder / "report.json"
            subprocess.run(
                [sys.executable, str(ROOT / "Tools/rostrum-bench/run.py"),
                 "--binary", str(folder / "candidate"),
                 "--paired-binary", str(folder / "baseline"),
                 "--runs", "2", "--warmups", "0", "--scenarios", "control",
                 "--output", str(output)],
                cwd=ROOT, env=dict(os.environ, PATH=str(folder) + os.pathsep + os.environ["PATH"]),
                check=True, capture_output=True,
            )
            return json.loads(output.read_text())["scenarios"]["control"]

    def test_scheduling_delay_is_distinct_from_cpu_work(self):
        result = self.compare(baseline_cpu=7)
        self.assertGreater(result["phases"]["render"]["candidate"]["medianMS"],
                           result["phases"]["render"]["baseline"]["medianMS"])
        self.assertEqual(result["cpuPhases"]["render"]["baseline"]["medianMS"], 7)
        self.assertEqual(result["cpuPhases"]["render"]["candidate"]["medianMS"], 5)

    def test_older_baseline_does_not_get_a_fabricated_cpu_comparison(self):
        result = self.compare(baseline_cpu=None)
        self.assertNotIn("cpuPhases", result)
        self.assertEqual(result["samples"]["candidate"][0]["cpuPhases"]["render"], 5)

    def test_invalid_runs_or_warmups_fail_under_python_O(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "report.json"
            for extra in (["--runs", "1"], ["--warmups", "-1"]):
                result = subprocess.run(
                    [sys.executable, "-O", str(ROOT / "Tools/rostrum-bench/run.py"),
                     "--output", str(out), *extra],
                    cwd=ROOT, capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("--runs must be >= 2", result.stderr)

    def test_unique_output_paths_and_single_mode_determinism(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            swift = folder / "swift"
            swift.write_text(f"#!{sys.executable}\nprint('test compiler')\n")
            swift.chmod(0o755)
            pptx_stub = folder / "pptx.py"
            pptx_stub.write_text("class Presentation:\n    def __init__(self, path):\n        self.slides = []\n")

            log_path = folder / "paths.log"
            binary = folder / "bench-ok"
            binary.write_text(
                f"#!{sys.executable}\nimport json, os\nfrom pathlib import Path\n"
                f"out = os.environ['ROSTRUM_BENCH_OUTPUT']\n"
                f"with open({str(log_path)!r}, 'a') as f: f.write(out + '\\n')\n"
                "Path(out).write_bytes(b'deterministic-bytes')\n"
                "print(json.dumps({'phases': {'render': 10}, 'scenario': 'control'}))\n"
            )
            binary.chmod(0o755)
            env = dict(
                os.environ,
                PATH=str(folder) + os.pathsep + os.environ["PATH"],
                PYTHONPATH=str(folder) + (os.pathsep + os.environ["PYTHONPATH"] if os.environ.get("PYTHONPATH") else ""),
            )
            report_path = folder / "single.json"
            subprocess.run(
                [sys.executable, "-O", str(ROOT / "Tools/rostrum-bench/run.py"),
                 "--binary", str(binary), "--runs", "2", "--warmups", "1",
                 "--scenarios", "control", "--output", str(report_path)],
                cwd=ROOT, env=env, check=True, capture_output=True, text=True,
            )
            seen = log_path.read_text().splitlines()
            self.assertEqual(len(seen), 3)
            self.assertEqual(len(set(seen)), 3)

            # Non-deterministic output in single-binary mode must fail loudly.
            counter = folder / "count.txt"
            flaky = folder / "bench-flaky"
            flaky.write_text(
                f"#!{sys.executable}\nimport json, os\nfrom pathlib import Path\n"
                f"c = Path({str(counter)!r})\n"
                "n = int(c.read_text()) + 1 if c.exists() else 1\n"
                "c.write_text(str(n))\n"
                "Path(os.environ['ROSTRUM_BENCH_OUTPUT']).write_bytes(f'run-{n}'.encode())\n"
                "print(json.dumps({'phases': {'render': 10}, 'scenario': 'control'}))\n"
            )
            flaky.chmod(0o755)
            bad = subprocess.run(
                [sys.executable, "-O", str(ROOT / "Tools/rostrum-bench/run.py"),
                 "--binary", str(flaky), "--runs", "2", "--warmups", "0",
                 "--scenarios", "control", "--output", str(folder / "flaky.json")],
                cwd=ROOT, env=env, capture_output=True, text=True,
            )
            self.assertNotEqual(bad.returncode, 0)
            self.assertIn("Saved output differs across runs", bad.stderr)

    def test_render_regression_handles_zero_baseline_median_and_hardening(self):
        reg_source = (ROOT / "Tools/render-regression/main.swift").read_text()
        prof_source = (ROOT / "Tools/render-profile/main.swift").read_text()
        self.assertNotIn("/tmp/isolated-render", reg_source)
        self.assertNotIn("Int(args[1])!", reg_source)
        self.assertNotIn("Int(args[2])!", prof_source)

        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            swift = folder / "swift"
            swift.write_text(f"#!{sys.executable}\nprint('test compiler')\n")
            swift.chmod(0o755)
            for name in ("baseline", "candidate"):
                driver = folder / name
                driver.write_text(
                    f"#!{sys.executable}\nimport json, sys\nfrom pathlib import Path\n"
                    "scenario, iters, prefix = sys.argv[1], int(sys.argv[2]), sys.argv[3]\n"
                    "Path(prefix + '.svg').write_text('<svg/>')\n"
                    "Path(prefix + '-issues.json').write_text('[]')\n"
                    "Path(prefix + '-inheritance.json').write_text('{}')\n"
                    "print(json.dumps({'scenario': scenario, 'millisecondsIncludingWarmup': [0.0] * iters}))\n"
                )
                driver.chmod(0o755)
            out = folder / "comparison.json"
            work = folder / "work"
            env = dict(os.environ, PATH=str(folder) + os.pathsep + os.environ["PATH"])
            subprocess.run(
                [sys.executable, "-O", str(ROOT / "Tools/render-regression/run.py"),
                 "--baseline", str(folder / "baseline"),
                 "--candidate", str(folder / "candidate"),
                 "--baseline-revision", "aaa", "--candidate-revision", "bbb",
                 "--output", str(out), "--work-dir", str(work),
                 "--iterations", "3", "--scenarios", "table-banded"],
                cwd=ROOT, env=env, check=True, capture_output=True, text=True,
            )
            payload = json.loads(out.read_text())
            entry = payload["scenarios"]["table-banded"]
            self.assertIsNone(entry["candidateReductionPercent"])
            self.assertTrue(entry["exactOutputs"])

            bad_scenario = subprocess.run(
                [sys.executable, "-O", str(ROOT / "Tools/render-regression/run.py"),
                 "--baseline", str(folder / "baseline"),
                 "--candidate", str(folder / "candidate"),
                 "--baseline-revision", "aaa", "--candidate-revision", "bbb",
                 "--output", str(out), "--work-dir", str(work),
                 "--iterations", "3", "--scenarios", "file:"],
                cwd=ROOT, env=env, capture_output=True, text=True,
            )
            self.assertEqual(bad_scenario.returncode, 2)


if __name__ == "__main__":
    unittest.main()

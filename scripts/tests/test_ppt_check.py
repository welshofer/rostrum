"""Acceptance-helper process contract, without launching Office."""
import importlib.util
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

tools = Path(__file__).resolve().parents[2] / 'Tools'
spec = importlib.util.spec_from_file_location('ppt_check', tools / 'ppt-check.py')
module = importlib.util.module_from_spec(spec)
with patch.object(sys, 'path', [str(tools), *sys.path]):
    spec.loader.exec_module(module)
    from conformance import powerpoint_check as pp

class AcceptanceTests(unittest.TestCase):
    def test_private_temp_alias_requires_exact_copy_identity(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            actual = root / 'private' / 'var'
            actual.mkdir(parents=True)
            short = root / 'var'
            owned = actual / 'checked #1.pptx'
            owned.write_bytes(b'private')
            short.symlink_to(actual, target_is_directory=True)
            with patch.object(pp, '_TEMP_ALIASES', ((actual, short),)):
                self.assertEqual(module.office_alias(owned), short / owned.name)
                short.unlink()
                short.mkdir()
                (short / owned.name).write_bytes(owned.read_bytes())
                self.assertEqual(module.office_alias(owned), owned)
                self.assertEqual(module.office_alias(root / 'other' / owned.name), root / 'other' / owned.name)

    def test_status_and_owned_copy(self):
        for status, code in [('OK', 0), ('REPAIR', 1), ('REJECTED-DIALOG', 1), ('TIMEOUT', 3), ('AMBIGUOUS-DIALOG', 4), ('UNSAVED-COPY', 4)]:
            with self.subTest(status=status), tempfile.TemporaryDirectory() as folder:
                source = Path(folder) / 'user source.pptx'
                with zipfile.ZipFile(source, 'w') as archive:
                    archive.writestr('sentinel', 'unchanged')
                original = source.read_bytes()
                owned = Path(folder) / 'owned'
                owned.mkdir()
                calls = []
                def run(args, **kwargs):
                    calls.append(args)
                    if args[0] == 'open':
                        self.assertNotEqual(Path(args[-1]), source)
                        self.assertEqual(Path(args[-1]).read_bytes(), original)
                        return subprocess.CompletedProcess(args, 0, '')
                    self.assertEqual(args[2], calls[0][-1])
                    self.assertNotIn('close every', kwargs['input'])
                    return subprocess.CompletedProcess(args, 0, status)
                with patch.object(module.tempfile, 'mkdtemp', return_value=str(owned)), patch.object(module.subprocess, 'run', side_effect=run), patch('sys.argv', ['ppt-check', str(source)]), patch('sys.stdout', new_callable=io.StringIO):
                    self.assertEqual(module.main(), code)
                self.assertEqual(source.read_bytes(), original)
                self.assertEqual(owned.exists(), code != 0)

    def test_automation_failure(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / 'test.pptx'
            with zipfile.ZipFile(source, 'w') as archive:
                archive.writestr('test', 'test')
            for failure, expected in [(OSError('no automation'), 4), (subprocess.TimeoutExpired('osascript', 40), 3)]:
                owned = Path(folder) / str(expected)
                owned.mkdir()
                with patch.object(module.tempfile, 'mkdtemp', return_value=str(owned)), patch.object(module.subprocess, 'run', side_effect=failure), patch('sys.argv', ['ppt-check', str(source)]), patch('sys.stdout', new_callable=io.StringIO):
                    self.assertEqual(module.main(), expected)

    def test_missing_input(self):
        with patch('sys.argv', ['ppt-check', '/missing/never.pptx']), patch('sys.stderr', new_callable=io.StringIO):
            with self.assertRaises(SystemExit) as error:
                module.main()
            self.assertEqual(error.exception.code, 2)

    def test_symlinked_temp_dir_resolves_and_passes_file_uri(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            source = root / 'user deck.pptx'
            with zipfile.ZipFile(source, 'w') as archive:
                archive.writestr('sentinel', 'unchanged')
            real_owned = root / 'real-owned'
            real_owned.mkdir()
            link_owned = root / 'link owned #1'
            link_owned.symlink_to(real_owned)
            calls = []
            def run(args, **kwargs):
                calls.append((args, kwargs))
                if args[0] == 'open':
                    return subprocess.CompletedProcess(args, 0, '')
                return subprocess.CompletedProcess(args, 0, 'OK')
            with patch.object(module.tempfile, 'mkdtemp', return_value=str(link_owned)), \
                 patch.object(pp, '_TEMP_ALIASES', ((real_owned, link_owned),)), \
                 patch.object(module.subprocess, 'run', side_effect=run), \
                 patch('sys.argv', ['ppt-check', str(source)]), \
                 patch('sys.stdout', new_callable=io.StringIO):
                self.assertEqual(module.main(), 0)
            expected_target = (real_owned / (real_owned.name + '.pptx')).resolve()
            self.assertEqual(calls[0][0][-1], str(expected_target))
            self.assertEqual(calls[1][0][2], str(expected_target))
            self.assertEqual(calls[1][0][4], expected_target.as_uri())
            alias = link_owned / expected_target.name
            self.assertEqual(calls[1][0][5:], [str(alias), alias.as_uri()])
            self.assertNotIn('"file://" & targetPath', module.OBSERVE)
            self.assertIn('targetURI', module.OBSERVE)

    def test_powerpoint_check_hardening(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder).resolve()
            source = root / 'fixture.pptx'
            with zipfile.ZipFile(source, 'w') as archive:
                archive.writestr('sentinel', 'ok')
            real_owned = root / 'real-office'
            real_owned.mkdir()
            link_owned = root / 'link office #1'
            link_owned.symlink_to(real_owned)
            calls = []
            apple_replies = iter(['WAIT', 'OPEN', 'OPEN', 'OPEN', 'CLOSED'])
            def run(args, **kwargs):
                calls.append((args, kwargs))
                if args[0] == 'open':
                    return subprocess.CompletedProcess(args, 0, '')
                return subprocess.CompletedProcess(args, 0, next(apple_replies))
            with patch.object(pp.sys, 'platform', 'darwin'), \
                 patch.object(pp.Path, 'exists', return_value=True), \
                 patch.object(pp.tempfile, 'mkdtemp', return_value=str(link_owned)), \
                 patch.object(pp, '_TEMP_ALIASES', ((real_owned, link_owned),)), \
                 patch.object(pp.subprocess, 'run', side_effect=run), \
                 patch.object(pp.time, 'sleep', return_value=None):
                result = pp.check(source, timeout=10)
            self.assertEqual(result['exitCode'], 0)
            self.assertIsNone(result['retainedCopy'])
            expected_own = (real_owned / (real_owned.name + '.pptx')).resolve()
            open_call = next(c for c in calls if c[0][0] == 'open')
            self.assertEqual(open_call[0][-1], str(expected_own))
            self.assertEqual(open_call[1].get('timeout'), 15)
            probe_calls = [c for c in calls if c[0][0] == 'osascript' and c[0][2] == pp.PROBE and c[0][3] == expected_own.stem]
            self.assertEqual(len(probe_calls), 3)
            self.assertEqual(probe_calls[0][0][4], str(expected_own))
            self.assertEqual(probe_calls[0][0][5], expected_own.as_uri())
            alias = link_owned / expected_own.name
            self.assertEqual(probe_calls[0][0][6:], [str(alias), alias.as_uri()])
            close_calls = [c for c in calls if c[0][0] == 'osascript' and c[0][2] == pp.CLOSE]
            self.assertEqual(len(close_calls), 1)
            self.assertEqual(close_calls[0][0][3], expected_own.stem)
            self.assertEqual(close_calls[0][0][4], str(expected_own))
            self.assertEqual(close_calls[0][0][5], str(alias))
            self.assertEqual(pp.classify('REJECTED-DIALOG'), 2)
            self.assertIn('name of p is item 1 of argv', pp.CLOSE)
            self.assertIn('full name of p as text', pp.PROBE)
            self.assertIn('saved of p', pp.PROBE)
            self.assertIn('AXDocument', pp.PROBE)
            self.assertIn('full name of p as text', pp.CLOSE)
            self.assertIn('saved of p', pp.CLOSE)

            # Failure paths: UNSAVED-COPY on close and open timeout retain copy cleanly.
            fail_dir = root / 'real-office-fail'
            fail_dir.mkdir()
            unsaved_replies = iter(['WAIT', 'OPEN', 'OPEN', 'OPEN', 'UNSAVED-COPY'])
            def run_unsaved(args, **kwargs):
                if args[0] == 'open':
                    return subprocess.CompletedProcess(args, 0, '')
                return subprocess.CompletedProcess(args, 0, next(unsaved_replies))
            with patch.object(pp.sys, 'platform', 'darwin'), \
                 patch.object(pp.Path, 'exists', return_value=True), \
                 patch.object(pp.tempfile, 'mkdtemp', return_value=str(fail_dir)), \
                 patch.object(pp.subprocess, 'run', side_effect=run_unsaved), \
                 patch.object(pp.time, 'sleep', return_value=None):
                unsaved = pp.check(source, timeout=10)
            self.assertEqual(unsaved['status'], 'UNSAVED-COPY')
            self.assertEqual(unsaved['exitCode'], 4)
            self.assertEqual(unsaved['retainedCopy'], str((fail_dir / (fail_dir.name + '.pptx')).resolve()))

            timeout_dir = root / 'real-office-timeout'
            timeout_dir.mkdir()
            def run_timeout(args, **kwargs):
                if args[0] == 'open':
                    raise subprocess.TimeoutExpired(args, 15)
                return subprocess.CompletedProcess(args, 0, 'WAIT')
            with patch.object(pp.sys, 'platform', 'darwin'), \
                 patch.object(pp.Path, 'exists', return_value=True), \
                 patch.object(pp.tempfile, 'mkdtemp', return_value=str(timeout_dir)), \
                 patch.object(pp.subprocess, 'run', side_effect=run_timeout):
                timed_out = pp.check(source, timeout=10)
            self.assertEqual(timed_out['status'], 'ERROR')
            self.assertEqual(timed_out['exitCode'], 4)
            self.assertEqual(timed_out['retainedCopy'], str((timeout_dir / (timeout_dir.name + '.pptx')).resolve()))


if __name__ == '__main__':
    unittest.main()

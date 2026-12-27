"""No app launch: process checks and xcodebuild are mocked in owned temp trees."""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]

class AppTestPreflightTests(unittest.TestCase):
    def test_reuse_requires_both_binaries_and_never_generates_or_builds(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / 'scripts').mkdir()
            shutil.copy(ROOT / 'Lectern/scripts/test-app.sh', root / 'scripts/test-app.sh')
            (root / 'scripts/generate-project.sh').write_text('touch generated\n')
            (root / 'bin').mkdir()
            for name, body in [('pgrep', 'exit 1'), ('xcodebuild', 'printf "%s\\n" "$@" > arguments')]:
                path = root / 'bin' / name
                path.write_text('#!/bin/bash\n' + body + '\n')
                path.chmod(0o755)
            env = dict(os.environ, PATH=str(root / 'bin') + os.pathsep + os.environ['PATH'],
                       LECTERN_TEST_CONFIGURATION='Release',
                       LECTERN_TEST_DERIVED_DATA_PATH=str(root / 'isolated products'))
            command = ['bash', str(root / 'scripts/test-app.sh'), '--test-without-building', '-quiet']
            host = root / 'isolated products/Build/Products/Release/LecternTestHost.app/Contents'
            for path in [root / 'Lectern.xcodeproj', host / 'MacOS/LecternTestHost',
                         host / 'PlugIns/LecternAppTests.xctest/Contents/MacOS/LecternAppTests']:
                failed = subprocess.run(command, env=env, capture_output=True, text=True)
                self.assertNotEqual(failed.returncode, 0)
                self.assertIn('--build-only', failed.stderr)
                self.assertFalse((root / 'arguments').exists())
                if path.suffix == '.xcodeproj': path.mkdir()
                else:
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(b'binary')
            passed = subprocess.run(command, env=env, capture_output=True, text=True)
            self.assertEqual(passed.returncode, 0, passed.stderr)
            self.assertFalse((root / 'generated').exists())
            args = (root / 'arguments').read_text().splitlines()
            self.assertIn('test-without-building', args)
            self.assertIn('-quiet', args)
            self.assertNotIn('test', args)
            self.assertNotIn('build-for-testing', args)

    def test_active_apps_or_failed_inspection_stop_before_any_generation(self):
        for blocked in ('Lectern', 'LecternTestHost', 'inspection-error'):
            with self.subTest(blocked=blocked), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                (root / 'scripts').mkdir()
                shutil.copy(ROOT / 'Lectern/scripts/test-app.sh', root / 'scripts/test-app.sh')
                (root / 'scripts/generate-project.sh').write_text('touch generated\n')
                (root / 'bin').mkdir()
                probe = root / 'bin/pgrep'
                probe.write_text('#!/bin/bash\nif [ "$BLOCKED" = inspection-error ]; then exit 2; fi\n[ "$2" = "$BLOCKED" ]\n')
                probe.chmod(0o755)
                builder = root / 'bin/xcodebuild'
                builder.write_text('#!/bin/bash\ntouch built\n')
                builder.chmod(0o755)
                env = dict(os.environ, PATH=str(root / 'bin') + os.pathsep + os.environ['PATH'], BLOCKED=blocked)
                result = subprocess.run(['/bin/bash', str(root / 'scripts/test-app.sh')], env=env, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse((root / 'generated').exists())
                self.assertFalse((root / 'built').exists())
                self.assertIn('error:', result.stderr)
                if blocked != 'inspection-error':
                    self.assertIn(blocked + ' is running', result.stderr)
                    self.assertIn('no process was stopped', result.stderr)

    def test_app_starting_during_generation_still_prevents_test_execution(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / 'scripts').mkdir()
            shutil.copy(ROOT / 'Lectern/scripts/test-app.sh', root / 'scripts/test-app.sh')
            (root / 'scripts/generate-project.sh').write_text('touch app-started\n')
            (root / 'bin').mkdir()
            probe = root / 'bin/pgrep'
            probe.write_text('#!/bin/bash\n[ -f app-started ] && [ "$2" = Lectern ]\n')
            probe.chmod(0o755)
            builder = root / 'bin/xcodebuild'
            builder.write_text('#!/bin/bash\ntouch built\n')
            builder.chmod(0o755)
            env = dict(os.environ, PATH=str(root / 'bin') + os.pathsep + os.environ['PATH'])
            result = subprocess.run(['/bin/bash', str(root / 'scripts/test-app.sh')], env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertTrue((root / 'app-started').exists())
            self.assertFalse((root / 'built').exists())
            self.assertIn('Lectern is running', result.stderr)

    def test_test_derived_data_ignores_production_override_and_accepts_its_own(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / 'scripts').mkdir()
            shutil.copy(ROOT / 'Lectern/scripts/test-app.sh', root / 'scripts/test-app.sh')
            (root / 'scripts/generate-project.sh').write_text('exit 0\n')
            (root / 'bin').mkdir()
            probe = root / 'bin/pgrep'
            probe.write_text('#!/bin/bash\nexit 1\n')
            probe.chmod(0o755)
            builder = root / 'bin/xcodebuild'
            builder.write_text('#!/bin/bash\nprintf "%s\\n" "$@" > build-arguments.txt\n')
            builder.chmod(0o755)
            production_path = str(root / 'production data')
            test_path = str(root / 'isolated test data')
            env = dict(os.environ, PATH=str(root / 'bin') + os.pathsep + os.environ['PATH'],
                       LECTERN_DERIVED_DATA_PATH=production_path)
            env.pop('LECTERN_TEST_DERIVED_DATA_PATH', None)
            for override, expected in [(None, '.build-xcode-tests'), (test_path, test_path)]:
                with self.subTest(override=override):
                    if override is not None:
                        env['LECTERN_TEST_DERIVED_DATA_PATH'] = override
                    subprocess.run(['/bin/bash', str(root / 'scripts/test-app.sh')], env=env,
                                   check=True, capture_output=True, text=True)
                    args = (root / 'build-arguments.txt').read_text().splitlines()
                    self.assertEqual(args[args.index('-derivedDataPath') + 1], expected)
                    self.assertNotIn(production_path, args)

    @unittest.skipUnless(shutil.which('xcodegen'), 'XcodeGen required')
    def test_generated_test_host_is_separate_and_normal_identity_is_unchanged(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            shutil.copy(ROOT / 'Lectern/project.yml', root / 'project.yml')
            for directory in ['App/Resources/Styles', 'AppTests/Fixtures', 'PhoneTests']:
                (root / directory).mkdir(parents=True)
            subprocess.run(['xcodegen', 'generate', '--quiet'], cwd=root, check=True, capture_output=True)
            project = (root / 'Lectern.xcodeproj/project.pbxproj').read_text()
            self.assertIn('PRODUCT_BUNDLE_IDENTIFIER = com.lectern.app;', project)
            self.assertIn('PRODUCT_BUNDLE_IDENTIFIER = com.lectern.app.testhost;', project)
            self.assertIn('PRODUCT_MODULE_NAME = Lectern;', project)
            self.assertIn('INFOPLIST_KEY_LecternTestHost = YES;', project)
            self.assertIn('TEST_HOST = "$(BUILT_PRODUCTS_DIR)/LecternTestHost.app/Contents/MacOS/LecternTestHost";', project)
            self.assertNotIn('TEST_HOST = "$(BUILT_PRODUCTS_DIR)/Lectern.app/', project)
            schemes = root / 'Lectern.xcodeproj/xcshareddata/xcschemes'
            normal = ET.parse(schemes / 'Lectern.xcscheme')
            self.assertEqual(normal.findall('.//TestableReference'), [])
            tests = ET.parse(schemes / 'LecternTests.xcscheme')
            self.assertEqual([r.attrib['BlueprintName'] for r in tests.findall('.//TestableReference/BuildableReference')], ['LecternAppTests'])
            self.assertEqual(tests.find('.//MacroExpansion/BuildableReference').attrib['BuildableName'], 'LecternTestHost.app')
            # build-ios.sh names this scheme. Xcode only makes one up for a
            # target that no other scheme builds, and the phone tests build it.
            self.assertTrue((schemes / 'Lectern-iOS.xcscheme').exists())

    def test_phone_test_never_starts_over_an_open_app(self):
        running = '12 0 UIKitApplication:com.lectern.app[8dd0][rb-legacy]'
        cases = {  # simulator, its processes before and after the build, what runs
            'closed': ('Booted', '- 0 other', '- 0 other', ['build-for-testing', 'test-without-building'], ''),
            'shut down': ('Shutdown', 'fail', 'fail', ['build-for-testing', 'test-without-building'], ''),
            'open': ('Booted', running, running, [], 'no process was stopped'),
            'opened during the build': ('Booted', '- 0 other', running, ['build-for-testing'], 'no process was stopped'),
            'unknown': ('Booted', 'fail', 'fail', [], 'Could not check'),
        }
        for name, (state, before, after, actions, message) in cases.items():
            with self.subTest(name), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                (root / 'scripts').mkdir()
                shutil.copy(ROOT / 'Lectern/scripts/test-phone.sh', root / 'scripts/test-phone.sh')
                (root / 'scripts/generate-project.sh').write_text('exit 0\n')
                (root / 'before').write_text(before)
                (root / 'after').write_text(after)
                (root / 'bin').mkdir()
                probe = ('case "$*" in\n  "simctl list devices") echo "iPhone (DEVICE) (%s)" ;;\n'
                         '  *) jobs="$(cat before)"; [ -f actions ] && jobs="$(cat after)"\n'
                         '     [ "$jobs" = fail ] && exit 1; echo "$jobs" ;;\nesac' % state)
                for tool, body in [('xcrun', probe), ('xcodebuild', 'echo "$1" >> actions')]:
                    path = root / 'bin' / tool
                    path.write_text('#!/bin/bash\n' + body + '\n')
                    path.chmod(0o755)
                env = dict(os.environ, PATH=str(root / 'bin') + os.pathsep + os.environ['PATH'])
                result = subprocess.run(['/bin/bash', str(root / 'scripts/test-phone.sh'), 'DEVICE'], env=env, capture_output=True, text=True)
                ran = (root / 'actions').read_text().split() if (root / 'actions').exists() else []
                self.assertEqual(ran, actions, result.stderr)
                self.assertEqual(result.returncode == 0, message == '', result.stderr)
                self.assertIn(message, result.stderr)

if __name__ == '__main__':
    unittest.main()

"""Check scope boundaries and redaction with deliberately synthetic inputs."""

import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
import zipfile


SPEC = importlib.util.spec_from_file_location(
    "publication_audit", Path(__file__).resolve().parents[1] / "publication-audit.py"
)
AUDIT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(AUDIT)


class PublicationAuditTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.git("init", "--quiet")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.com",
                 "commit", "--allow-empty", "--quiet", "-m", "Synthetic fixture")

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.root), *args], stderr=subprocess.DEVNULL)

    def test_candidates_are_redacted_in_text_and_archived_xml(self):
        candidate = "sk-proj-" + "syntheticOnly1234567890" * 3
        (self.root / "example.txt").write_text("example\n" + candidate + "\n")
        with zipfile.ZipFile(self.root / "example.pptx", "w") as archive:
            archive.writestr("ppt/slides/slide1.xml", "<text>" + candidate + "</text>")
        self.git("add", "example.txt", "example.pptx")
        report = AUDIT.audit(self.root, False)
        self.assertEqual(report["finding_counts"], {"provider_credential_candidate": 2})
        self.assertEqual(report["counts"]["archive_text_members"], 1)
        self.assertNotIn(candidate, json.dumps(report))
        self.assertEqual({entry["path"] for entry in report["findings"]},
                         {"example.txt", "example.pptx!ppt/slides/slide1.xml"})

    def test_nonignored_untracked_scope_preserves_ignored_files(self):
        (self.root / ".gitignore").write_text(".env\n.signing.local\n")
        self.git("add", ".gitignore")
        # A candidate is present only in private ignored inputs.
        candidate = "ghp_" + "syntheticOnly1234567890" * 2
        (self.root / ".env").write_text(candidate)
        (self.root / ".signing.local").write_text(candidate)
        (self.root / "public.txt").write_text("Public fixture text.")
        tracked = AUDIT.audit(self.root, False)
        prepared = AUDIT.audit(self.root, True)
        self.assertEqual(tracked["counts"]["files"], 1)
        self.assertEqual(prepared["counts"]["files"], 2)
        self.assertEqual(prepared["findings"], [])
        self.assertEqual(prepared["limitations"], [])

    def test_profanity_is_located_without_echoing_it(self):
        word = "\u0066\u0075\u0063\u006b\u0069\u006e\u0067"
        (self.root / "example.txt").write_text("First line\n" + word + "\n")
        self.git("add", "example.txt")
        report = AUDIT.audit(self.root, False)
        self.assertEqual(report["findings"], [{"category": "profanity", "path": "example.txt", "line": 2}])
        self.assertNotIn(word, json.dumps(report))

    def test_tracked_symlinks_do_not_read_their_targets(self):
        (self.root / "link.txt").symlink_to(self.root / "unavailable-private-input.txt")
        self.git("add", "link.txt")
        report = AUDIT.audit(self.root, False)
        self.assertEqual(report["findings"], [])
        self.assertEqual(report["limitations"], [{"path": "link.txt", "reason": "symlink not followed"}])

    def test_archive_hidden_text_secrets_zlib_errors_and_spoofed_zip_bombs(self):
        # 1. Secrets inside archived .env, .py, and extensionless id_rsa must be scanned.
        token = "sk-proj-" + "syntheticArchiveSecret123456"
        key_header = "-----BEGIN RSA " + "PRIVATE KEY-----\nfake\n"
        with zipfile.ZipFile(self.root / "bundle.zip", "w") as archive:
            archive.writestr(".env", f"API_KEY={token}\n")
            archive.writestr("tools/helper.py", f'KEY = "{token}"\n')
            archive.writestr("id_rsa", key_header)
            archive.writestr("logo.png", b"\x89PNG\r\n\x1a\n" + token.encode())
            archive.writestr("opaque_blob", b"\x00\x01\x02" + token.encode())
        self.git("add", "bundle.zip")
        report = AUDIT.audit(self.root, False)
        paths = {entry["path"] for entry in report["findings"]}
        self.assertEqual(paths, {"bundle.zip!.env", "bundle.zip!tools/helper.py", "bundle.zip!id_rsa"})
        self.assertNotIn(token, json.dumps(report))
        self.assertEqual(report["limitations"], [])

        # 2. Corrupt deflate stream raising zlib.error must be caught cleanly as a limitation.
        corrupt_path = self.root / "corrupt.zip"
        with zipfile.ZipFile(corrupt_path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("notes.txt", "hello world " * 100)
        raw = bytearray(corrupt_path.read_bytes())
        # Corrupt the compressed payload right after the local file header + filename.
        header_len = 30 + len(b"notes.txt")
        for idx in range(header_len, min(header_len + 16, len(raw))):
            raw[idx] ^= 0xFF
        corrupt_path.write_bytes(bytes(raw))
        self.git("add", "corrupt.zip")
        corrupt_report = AUDIT.audit(self.root, False)
        self.assertTrue(
            any("corrupt.zip" in item["path"] for item in corrupt_report["limitations"]),
            corrupt_report["limitations"],
        )

        # 3. Oversized member (both honest header and spoofed ZipInfo.file_size) must not OOM and must record limitations.
        honest_bomb = self.root / "honest-bomb.zip"
        with zipfile.ZipFile(honest_bomb, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("huge.txt", b"A" * (33 * 1024 * 1024))
        self.git("add", "honest-bomb.zip")
        honest_report = AUDIT.audit(self.root, False)
        self.assertTrue(
            any(item["path"] == "honest-bomb.zip!huge.txt" and "32 MiB" in item["reason"]
                for item in honest_report["limitations"]),
            honest_report["limitations"],
        )

        # Spoofed small ZipInfo.file_size must also be bounded cleanly without uncaught exceptions.
        spoof_path = self.root / "spoofed-bomb.zip"
        bomb_raw = bytearray(honest_bomb.read_bytes())
        local_idx = bomb_raw.find(b"PK\x03\x04")
        cd_idx = bomb_raw.find(b"PK\x01\x02")
        self.assertGreaterEqual(local_idx, 0)
        self.assertGreaterEqual(cd_idx, 0)
        bomb_raw[local_idx + 22:local_idx + 26] = (10).to_bytes(4, "little")
        bomb_raw[cd_idx + 24:cd_idx + 28] = (10).to_bytes(4, "little")
        spoof_path.write_bytes(bytes(bomb_raw))
        self.git("add", "spoofed-bomb.zip")
        spoof_report = AUDIT.audit(self.root, False)
        self.assertTrue(
            any(item["path"] == "spoofed-bomb.zip!huge.txt" for item in spoof_report["limitations"]),
            spoof_report["limitations"],
        )

        # 4. Cumulative per-archive decompression > 128 MiB must hit the streaming archive cap.
        cumulative_path = self.root / "cumulative-bomb.zip"
        chunk = b"B" * (28 * 1024 * 1024)
        with zipfile.ZipFile(cumulative_path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for index in range(5):
                archive.writestr(f"part{index}.txt", chunk)
        self.git("add", "cumulative-bomb.zip")
        cumulative_report = AUDIT.audit(self.root, False)
        self.assertTrue(
            any(item["path"] == "cumulative-bomb.zip" and "128 MiB" in item["reason"]
                for item in cumulative_report["limitations"]),
            cumulative_report["limitations"],
        )


if __name__ == "__main__":
    unittest.main()

"""Local Git regression tests for safe CI-only release retries."""
import subprocess
import tempfile
import unittest
from pathlib import Path

from release_source_check import verify


class ReleaseSourceCheckTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.git("init", "-q")
        self.write("pubspec.yaml", "version: 0.1.442+443\n")
        self.write("lib/main.dart", "void main() {}\n")
        self.write("tool/publish-release.ps1", "# Original publisher\n")
        self.tagged = self.commit()

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.root), *args]).decode().strip()

    def write(self, path, text):
        path = self.root / path
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def commit(self):
        self.git("add", "-A")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "-c", "commit.gpgsign=false", "commit", "-qm", "Fixture")
        return self.git("rev-parse", "HEAD")

    def test_ci_only_retry(self):
        self.write("tool/publish-release.ps1", "# Fixed publisher\n")
        self.write(".github/workflows/publish-release.yml", "# CI fix\n")
        self.write("docs/RELEASE_PIPELINE.md", "Instructions\n")
        verify(self.root, self.tagged, self.commit())

    def test_app_and_build_changes_rejected(self):
        for path in ("lib/main.dart", "pubspec.yaml", "tool/package.ps1",
                     ".github/workflows/windows.yml", "windows/runner/main.cpp",
                     "native/core.rs", "pubspec.lock", "assets/logo.png"):
            with self.subTest(path=path):
                self.git("reset", "--hard", self.tagged)
                self.write(path, "Changed\n")
                with self.assertRaisesRegex(ValueError, "different application/build sources"):
                    verify(self.root, self.tagged, self.commit())

    def test_app_rename_into_allowed_file_rejected(self):
        self.git("mv", "lib/main.dart", "tool/publish-macos.py")
        with self.assertRaisesRegex(ValueError, "lib/main.dart"):
            verify(self.root, self.tagged, self.commit())

    def test_unknown_tag_and_wrong_checkout_rejected(self):
        with self.assertRaises(subprocess.CalledProcessError):
            verify(self.root, "0" * 40, self.tagged)
        self.write("tool/publish-release.ps1", "# New publisher\n")
        self.commit()
        with self.assertRaisesRegex(ValueError, "checkout"):
            verify(self.root, self.tagged, self.tagged)

    def test_identical_commit(self):
        verify(self.root, self.tagged, self.tagged)


if __name__ == "__main__":
    unittest.main()

"""Check which engine each host downloads, without touching the network or a real engine."""
from pathlib import Path
import tempfile
import unittest
from unittest import mock
import zipfile

import build
import ssf_tools


class EngineBootstrapTests(unittest.TestCase):
    def test_each_host_uses_an_archive_the_release_publishes(self):
        expected = {
            ("Windows", "x86_64"): "win64.exe.zip",
            ("Linux", "x86_64"): "linux.x86_64.zip",
            ("Linux", "arm64"): "linux.arm64.zip",
            ("Darwin", "arm64"): "macos.arm64.zip",
            ("Darwin", "x86_64"): "macos.x86_64.zip",
        }
        for host, suffix in expected.items():
            with self.subTest(host=host), mock.patch.object(ssf_tools, "host", return_value=host):
                self.assertEqual(ssf_tools.engine_layout()[0], f"Godot_v{ssf_tools.GODOT_VERSION}_{suffix}")

    def test_an_older_mac_engine_is_replaced(self):
        current = f"{build.TEMPLATE_VERSION}.official"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "godot"
            godot = root / "Godot.app/Contents/MacOS/Godot"
            leftover = root / "Godot.app/Contents/old-release-file"
            godot.parent.mkdir(parents=True)
            godot.write_text("4.7.2.stable.official")
            leftover.touch()
            archive = Path(directory) / "engine.zip"
            with zipfile.ZipFile(archive, "w") as bundle:
                bundle.writestr("Godot.app/Contents/MacOS/Godot", current)
            with mock.patch.multiple(
                    build, GODOT_ROOT=root, DOWNLOADS=Path(directory), engine_layout=lambda: (archive.name, godot),
                    download=lambda name, *_: Path(directory) / name, verify_checksum=lambda *_: None,
                    engine_version=lambda path: path.read_text()):
                build.bootstrap(templates=False)
                self.assertEqual(godot.read_text(), current)
                self.assertFalse(leftover.exists(), "files from the old app must not survive inside the new one")
                leftover.touch()
                build.bootstrap(templates=False)
                self.assertTrue(leftover.exists(), "a current engine is left alone")


if __name__ == "__main__":
    unittest.main()

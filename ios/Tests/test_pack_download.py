"""Drive the real pack downloader through dropped connections and busy servers on macOS."""
from hashlib import sha256
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

IOS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(IOS / "Tools"))
import prism_pack as pack

KEY = "42" * 20
RELEASE = "https://github.com/achimala/superdream/releases/download/graphics-1/"
RIGHTS = dict(
    license="MIT", attribution="Test", source="https://example.com/", scope="Test data"
)


class Download(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.work.cleanup)
        cls.probe = Path(cls.work.name) / "check"
        console = [
            IOS / "Console" / name
            for name in (
                "InstalledContent.swift",
                "ContentStore.swift",
                "PackDownload.swift",
            )
        ]
        modules = cls.probe.parent / "modules"
        subprocess.run(
            ["swiftc", "-module-cache-path", modules, *console]
            + [IOS / "Tests/PackDownloadProbe.swift", "-o", cls.probe],
            check=True,
        )

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.directory = Path(work.name)
        self.temporary = self.directory / "temporary"
        self.temporary.mkdir()
        self.active = self.directory / "support/Packs" / KEY / "active.json"

    def publish(self, version):
        """Split one archive into parts a, b and c, as a graphics release does."""
        source = self.directory / "source"
        source.mkdir()
        (source / "mesh.bin").write_bytes(bytes(range(256)) * 400)
        (source / "room.json").write_bytes(b"{}")
        archive = self.directory / "base.prismpack"
        index, _, digest = pack.build("base", source, archive, KEY, rights=RIGHTS)
        data = archive.read_bytes()
        served = self.directory / "served"
        served.mkdir()
        parts = []
        third = len(data) // 3 + 1
        for i, name in enumerate("abc"):
            part = plain = data[i * third : (i + 1) * third]
            if version == 2:
                part = struct.pack("<BI", 0, len(plain)) + plain
            (served / name).write_bytes(part)
            entry = dict(
                url=RELEASE + name, sha256=sha256(part).hexdigest(), bytes=len(part)
            )
            if version == 2:
                entry["decodedBytes"] = len(plain)
            parts.append(entry)
        release = dict(
            generation=index["generation"],
            sha256=digest,
            bytes=len(data),
            parts=parts,
            rights=RIGHTS,
            graphicsVersion=1,
        )
        (served / "packs.json").write_text(
            json.dumps(dict(version=version, packs={KEY: release}))
        )
        return served, index["generation"]

    def drive(self, served, faults, mode="install"):
        run = subprocess.run(
            [self.probe, self.directory / "support", self.temporary, KEY, served]
            + [json.dumps(faults), mode],
            text=True,
            capture_output=True,
            timeout=60,
        )
        self.assertEqual(list(self.temporary.iterdir()), [], "Left temporary files")
        requests = [
            line.split()[1] for line in run.stdout.splitlines() if line[:4] == "GET "
        ]
        self.assertEqual(requests[:2], ["packs.json", "packs.json.sig"], run.stderr)
        return run, "".join(requests[2:])

    def test_interruption_repeats_only_the_current_part(self):
        for version in (1, 2):
            with self.subTest(version=version):
                self.directory = Path(tempfile.mkdtemp(dir=self.work.name))
                served, generation = self.publish(version)
                run, requests = self.drive(served, {"b": ["drop", "busy", "drop"]})
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertEqual(requests, "abbbbc")
                self.assertIn("installed " + generation, run.stdout)

    def test_long_outage_gives_up_without_installing(self):
        served, _ = self.publish(2)
        run, requests = self.drive(served, {"b": ["drop"] * 9})
        self.assertEqual(run.returncode, 1, run.stdout)
        self.assertEqual(requests, "abbbbb")
        self.assertFalse(self.active.exists())

    def test_damaged_part_is_not_requested_again(self):
        served, _ = self.publish(2)
        run, requests = self.drive(served, {"b": ["corrupt"]})
        self.assertEqual(run.returncode, 1, run.stdout)
        self.assertEqual(requests, "ab")
        self.assertIn("damaged", run.stderr)
        self.assertFalse(self.active.exists())

    def test_cancel_ends_the_wait(self):
        served, _ = self.publish(2)
        run, requests = self.drive(served, {"b": ["drop"]}, mode="cancel")
        self.assertEqual(run.returncode, 1, run.stdout)
        self.assertEqual(requests, "ab")
        self.assertIn("CancellationError", run.stderr)


if __name__ == "__main__":
    unittest.main()

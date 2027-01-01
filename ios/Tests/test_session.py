"""Play a tiny generated cartridge through the real session and core in an iOS simulator.

Run ./setup simulator first. The test uses a booted simulator or starts one.
"""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

IOS = Path(__file__).resolve().parents[1]
LOCAL = IOS.parent / ".local"
CORE = LOCAL / "iphonesimulator"


def cartridge(kind=3):
    """Each new press of A or B adds one to a counter. Only A saves it in battery RAM.

    The counter lives in work RAM. Starting the game loads it from battery RAM,
    which is 255 when new, so the first press saves zero.
    """
    rom = bytearray(0x8000)
    rom[0x100:0x108] = bytes.fromhex("00c35001 ceed6666")  # Entry and a recognized header.
    rom[0x134:0x13B] = b"COUNTER"
    rom[0x147:0x14A] = bytes([kind, 0, 2])  # 8 KiB of battery RAM. 3 is MBC1, 16 adds a clock.
    code = bytes.fromhex(
        "f3 3e0a ea0000"  # Enable battery RAM.
        "2100c0 fa00a0 77 0600"  # counter = saved, held = 0
        "f044 fe90 20fa"  # Wait for the vertical blank.
        "3e10 e000 f000 f000 2f e603"  # Read A and B.
        "b8 280d 47 a7 2809"  # Continue only on a new press.
        "34 7e cb48 2003 ea00a0"  # counter += 1, and saved = counter unless B is down
        "f044 fe90 28fa 18d7"  # Wait for the next frame.
    )
    rom[0x150 : 0x150 + len(code)] = code
    for byte in rom[0x134:0x14D]:
        rom[0x14D] = (rom[0x14D] - byte - 1) & 255
    return bytes(rom)


def simulator():
    listing = subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "--json"]
    )
    devices = [
        device
        for runtime, group in json.loads(listing)["devices"].items()
        if "iOS" in runtime
        for device in group
    ]
    if not devices:
        raise unittest.SkipTest("No iOS simulator is installed")
    device = next((d for d in devices if d["state"] == "Booted"), devices[-1])
    subprocess.run(["xcrun", "simctl", "bootstatus", device["udid"], "-b"], check=True)
    return device["udid"]


@unittest.skipUnless((CORE / "libmgba.a").is_file(), "Run ./setup simulator first")
class Session(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        work = tempfile.TemporaryDirectory()
        cls.addClassCleanup(work.cleanup)
        cls.work = Path(work.name)
        target = ["-target", "arm64-apple-ios18.0-simulator"]
        sdk = ["xcrun", "--sdk", "iphonesimulator"]
        core = IOS / "Platform/Core"
        include = [LOCAL / "mgba-0.10.5/include", CORE / "include"]
        subprocess.run(
            [*sdk, "clang", *target, "-O2", "-c", IOS / "Console/Core.c"]
            + [f"@{CORE / 'defines.rsp'}", "-o", cls.work / "core.o"]
            + [f"-I{path}" for path in (core, *include)],
            check=True,
        )
        subprocess.run(
            [*sdk, "swiftc", *target, "-I", core, "-module-name", "PlatformKit"]
            + ["-module-cache-path", cls.work / "modules"]
            + sorted((IOS / "Platform/Engine").glob("*.swift"))
            + [IOS / "Tests/SessionProbe.swift", cls.work / "core.o", CORE / "libmgba.a"]
            + ["-framework", "CoreFoundation", "-lz", "-o", cls.work / "check"],
            check=True,
        )
        cls.device = simulator()

    def setUp(self):
        self.storage = Path(tempfile.mkdtemp(dir=self.work))
        self.rom = self.storage / "Counter.gb"
        self.rom.write_bytes(cartridge())

    def play(self, *steps):
        run = subprocess.run(
            ["xcrun", "simctl", "spawn", self.device, self.work / "check"]
            + [self.storage, self.rom, *steps],
            text=True,
            capture_output=True,
            timeout=300,  # The first launch after a boot can take over a minute.
        )
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        return run.stdout

    def file(self, suffix):
        (path,) = self.storage.glob("*" + suffix)
        return path

    @property
    def counter(self):
        return self.file(".sav").read_bytes()[0]

    def test_quick_resume_continues_without_an_in_game_save(self):
        self.play("60", "press", "60", "change", "60", "close")
        self.assertEqual(self.counter, 0)
        self.assertEqual(self.play("press", "60", "close"), "")
        self.assertEqual(self.counter, 2)

    def test_crash_after_an_in_game_save_keeps_that_progress(self):
        # The resume is replaced about 300 frames after the last one.
        for frames, outdated in (("0", True), ("60", True), ("250", True), ("400", False)):
            with self.subTest(frames=frames):
                self.setUp()
                self.play("60", "press", "60", "save", "press", "press", frames, "crash")
                self.assertEqual(self.counter, 2)
                notice = self.play("60", "press", "60", "close")
                self.assertEqual(self.counter, 3)
                self.assertEqual("older than your in-game save" in notice, outdated)

    def test_clock_changes_keep_the_quick_resume(self):
        self.rom.write_bytes(cartridge(16))
        # The core adds the clock to the battery file a few frames after this resume.
        self.play("60", "press", "save", "60", "crash")
        self.assertGreater(self.file(".sav").stat().st_size, 8192)
        self.assertEqual(self.play("close"), "")

    def test_resume_from_an_earlier_version(self):
        # Seconds from the resume to the battery save, and the counter after one more press.
        for age, expected in ((-60, 2), (0.5, 2), (60, 1)):
            with self.subTest(age=age):
                self.setUp()
                self.play("60", "press", "60", "change", "60", "close")
                resume = self.file("-v1.state")
                subprocess.run(["xattr", "-c", resume], check=True)
                made = resume.stat().st_mtime
                os.utime(self.file(".sav"), (made + age, made + age))
                self.play("60", "press", "60", "close")
                self.assertEqual(self.counter, expected)

    def test_unusable_quick_resume_starts_from_the_battery_save(self):
        self.play("60", "press", "press", "60", "close")
        resume = self.file("-v1.state")
        valid = resume.read_bytes()
        for damaged in (b"", valid[:-1], bytes(len(valid))):
            with self.subTest(bytes=len(damaged)):
                before = self.counter
                resume.write_bytes(damaged)
                self.assertIn("couldn’t be opened", self.play("60", "press", "60", "close"))
                self.assertEqual(self.counter, before + 1)
                self.assertEqual(self.play("close"), "")


if __name__ == "__main__":
    unittest.main()

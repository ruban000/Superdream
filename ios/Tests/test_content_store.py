"""Exercise the real desktop writer, Swift installer and native on-disk roots on macOS."""
from hashlib import sha256
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest

IOS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(IOS/'Tools'))
import prism_pack as pack

KEY = '42' * 20


class Store(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = tempfile.TemporaryDirectory()
        cls.probe = Path(cls.work.name)/'check'
        subprocess.run(['swiftc','-module-cache-path',cls.probe.parent/'modules',
                        IOS/'Console/InstalledContent.swift',IOS/'Console/ContentStore.swift',
                        IOS/'Console/PackDownload.swift',IOS/'Tests/ContentStoreProbe.swift','-o',cls.probe],check=True)

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.directory = Path(work.name)
        self.support = self.directory/'support'
        self.store = self.support/'Packs'/KEY
        self.active = self.store/'active.json'
        self.save = self.support/'Saves'/f'{KEY}.sav'
        self.save.parent.mkdir(parents=True)
        self.save.write_bytes(b'preserve')
        self.base = self.make('base', {'model/skin.png': b'original','model/body.bin': b'body','room.json': b'{}'})

    def tearDown(self):
        self.assertEqual(self.save.read_bytes(),b'preserve')

    def make(self, name, files, **options):
        folder = self.directory/name
        for path,data in files.items():
            target=folder/path
            target.parent.mkdir(parents=True,exist_ok=True)
            target.write_bytes(data)
        archive = self.directory/(name+'.prismpack')
        pack.build('overlay' if 'base' in options else 'base',folder,archive,KEY,**options)
        return archive

    def drive(self,*args,fails=False,revision=KEY):
        before = self.active.read_bytes() if self.active.exists() else None
        run=subprocess.run([self.probe,self.support,revision,*args],text=True,capture_output=True)
        if fails:
            self.assertEqual(run.returncode,1,run.stdout+run.stderr)
            self.assertIn('Installation failed',run.stderr)
            self.assertEqual(before,self.active.read_bytes() if self.active.exists() else None)
        else:
            self.assertEqual(run.returncode,0,run.stderr)
        return run.stdout.split()

    def root(self):
        return self.store/'generations'/json.loads(self.active.read_bytes())['generation']

    def test_download_rewinds_after_partial_response_and_service_outage(self):
        archive = self.make("network", {"model/body.bin": b"body"}, rights={
            "license": "MIT", "attribution": "Test", "scope": "Fixture", "source": "https://example.org/base"})
        self.drive("retry", archive, sha256(archive.read_bytes()).hexdigest())
        self.assertEqual((self.root() / "model/body.bin").read_bytes(), b"body")

    def test_same_size_base_edit_invalidates_the_composition_cache(self):
        self.drive("install", self.base)
        current = self.root()
        source = self.directory / "input"
        source.mkdir()
        (source / "entry.json").write_bytes(b"{}")
        before = self.active.read_bytes()
        output = self.directory / "changed.dreampack"
        self.drive("changedBase", source, current.name, output, fails=True)
        self.assertTrue(output.exists())
        self.assertEqual((current / "model/body.bin").read_bytes(), b"edit")
        self.assertEqual(self.active.read_bytes(), before)

    def test_verified_compact_base_survives_restart_and_repairs_receipt(self):
        original = self.make("meadow", {"tree.bin": b"pine" * 2051})
        archive = self.directory / "compact.dreampack"
        pack.compact(original, archive, ["*.bin"])
        generation = self.drive("install", archive)[0]
        receipt = self.store / "base-inventory.stamp"
        source = self.directory / "base"
        output = self.directory / "first.dreampack"

        # Every drive starts a new process. A hit leaves the seeded receipt untouched.
        seeded = receipt.stat()
        self.drive("make", source, generation, output)
        self.assertEqual(receipt.stat().st_ino, seeded.st_ino)
        self.assertEqual(pack.inspect(output, original)[0]["base"], generation)

        # A single-file identity omits the path, so it cannot authenticate this change.
        receipt.write_bytes(receipt.read_bytes().replace(b"tree.bin", b"fake.bin"))
        repaired = self.directory / "second.dreampack"
        self.drive("make", source, generation, repaired)
        self.assertIn(b"tree.bin", receipt.read_bytes())
        self.assertEqual(output.read_bytes(), repaired.read_bytes())

        receipt.unlink()
        receipt.symlink_to(self.save)
        self.drive("make", source, generation, self.directory / "third.dreampack")
        self.assertTrue(receipt.is_symlink())

    def test_changed_staged_file_and_later_same_size_edit(self):
        generation = self.drive("replaceStagedBase", self.base)[0]
        receipt = self.store / "base-inventory.stamp"
        self.assertFalse(receipt.exists())
        source = self.directory / "personal"
        source.mkdir()
        (source / "layer.json").write_bytes(b"{}")
        self.drive("make", source, generation, self.directory / "first.dreampack")
        self.assertTrue(receipt.is_file())

        file = self.root() / "model/body.bin"
        before = file.stat()
        file.write_bytes(b"edit")
        os.utime(file, ns=(before.st_atime_ns, before.st_mtime_ns))
        output = self.directory / "changed.dreampack"
        self.drive("make", source, generation, output, fails=True)
        self.assertFalse(output.exists())

    def test_native_personal_pack_preserves_layers_and_is_portable(self):
        self.drive("install", self.base)
        initial = self.root().name
        first = self.make(
            "first", {"model/skin.png": b"first", "other.json": b"4"}, base=self.base
        )
        self.drive("install", first)
        lower = self.root().name
        previous = self.active.read_bytes()
        pack_file = self.directory / "new.dreampack"
        source = self.directory / "loose"
        (source / "model").mkdir(parents=True)
        (source / "model/skin.png").write_bytes(b"second")
        (source / "extra.json").write_bytes(b"5")
        generation, base, count = self.drive("make", source, lower, pack_file)
        self.assertEqual(self.active.read_bytes(), previous)
        self.assertEqual(initial, base)
        self.assertEqual(int(count), pack_file.stat().st_size)
        index, entries, _ = pack.inspect(pack_file, self.base)
        self.assertEqual(index["generation"], generation)
        self.assertEqual(entries, pack.scan(source))
        self.drive("reject", pack_file, fails=True)
        self.drive("apply", pack_file, lower)
        self.assertEqual((self.root() / "model/skin.png").read_bytes(), b"second")
        self.assertEqual((self.root() / "other.json").read_bytes(), b"4")
        layers = json.loads(self.active.read_bytes())["layers"]
        self.assertEqual(len(layers), 2)
        self.assertEqual(self.drive("label", layers[-1]), [pack_file.name, count])
        self.drive("apply", pack_file, lower, fails=True)
        self.drive("apply", pack_file, self.root().name)
        self.assertEqual(json.loads(self.active.read_bytes())["layers"], layers)
        self.drive("remove", layers[-1])
        self.assertEqual(self.root().name, lower)
        self.assertEqual((self.root() / "model/skin.png").read_bytes(), b"first")
        self.drive("rollback")
        self.assertEqual((self.root() / "model/skin.png").read_bytes(), b"second")
        self.drive("remove", layers[0])
        self.assertFalse((self.root() / "other.json").exists())
        self.assertEqual(self.root().name, generation)
        self.drive("remove")
        self.assertEqual(self.root().name, initial)
        self.drive("apply", pack_file, initial)
        self.assertEqual(self.root().name, generation)

    def test_native_writer_compact_and_order_independent(self):
        self.drive("install", self.base)
        files = {
            "z.bin": b"ABCD" * ((pack.FRAME // 4) + 501),
            "a.json": b"{}",
            "folder/image.png": b"png",
            "small.bin": b"small",
        }
        archives = []
        for i, order in enumerate((files, reversed(files))):
            source = self.directory / f"tree{i}"
            for name in order:
                path = source / name
                path.parent.mkdir(exist_ok=True, parents=True)
                path.write_bytes(files[name])
            output = self.directory / f"tree{i}.dreampack"
            self.drive("make", source, self.root().name, output)
            self.assertEqual(pack.inspect(output, self.base)[1], pack.scan(source))
            self.assertLess(output.stat().st_size, 1 << 20)
            archives.append(output)
        self.assertEqual(archives[0].read_bytes(), archives[1].read_bytes())
        self.drive("personalPicker", archives[0])
        self.assertLess((self.root() / "z.bin").stat().st_size, len(files["z.bin"]))
        self.assertEqual(
            pack.scan(self.root(), installed=True)["z.bin"]["sha256"],
            sha256(files["z.bin"]).hexdigest(),
        )

    def test_native_writer_interruption_and_races_are_atomic(self):
        self.drive("install", self.base)
        source = self.directory / "input"
        source.mkdir()
        out = self.directory / "target.dreampack"
        generation = self.root().name
        for operation in ("makeCancel", "makeChange", "makeReplace", "makeTarget"):
            (source / "a.json").write_bytes(b"{}")
            self.drive(operation, source, generation, out, fails=True)
            self.assertFalse(list(self.directory.glob(".personal-*")))
            if operation == "makeTarget":
                self.assertEqual(out.read_bytes(), b"keep")
            else:
                self.assertFalse(out.exists())
        self.drive("make", source, generation, out, fails=True)
        self.assertEqual(out.read_bytes(), b"keep")
        out.unlink()
        self.drive("make", source, "a" * 64, out, fails=True)
        self.drive("make", source, generation, source / "output.dreampack", fails=True)
        self.drive(
            "make", source, generation, self.store / "output.dreampack", fails=True
        )
        changed = subprocess.run(
            [self.probe, self.support, KEY, "makeSwitch", source, generation, out],
            check=False,
            capture_output=True,
            timeout=10,
        )
        self.assertEqual(changed.returncode, 1)
        self.assertTrue(json.loads(self.active.read_bytes())["disabled"])
        self.assertEqual(self.root().name, generation)
        self.assertFalse(list(self.directory.glob(".personal-*")))
        self.drive("make", source, generation, out, fails=True)
        self.assertFalse(out.exists())

    def test_native_writer_validates_paths_and_rejects_aliases(self):
        self.drive("install", self.base)
        output = self.directory / "result.dreampack"
        source = self.directory / "input"
        source.mkdir()
        generation = self.root().name
        self.drive("make", source, generation, output, fails=True)
        for name in (
            "..bad.json",
            "foo..bar.bin",
            "bad file.json",
            "helper.sh",
            "MODEL/skin.png",
        ):
            path = source / name
            path.parent.mkdir(exist_ok=True)
            path.write_bytes(b"data")
            self.drive("make", source, generation, output, fails=True)
            path.unlink()
        (source / "link.json").symlink_to(self.save)
        self.drive("make", source, generation, output, fails=True)
        self.assertFalse(output.exists())

    def test_compact_overlay_and_literal_base_are_interchangeable(self):
        original = self.make("plain", {"tree.bin": b"pine" * 7919, "color.json": b"47"})
        compact = self.directory / "base.dreampack"
        header, _, pin = pack.compact(original, compact, ["*.bin"])
        expanded = self.directory / "expanded"
        pack.extract(compact, expanded, expected_sha256=pin)
        self.assertEqual((expanded / "tree.bin").read_bytes(), b"pine" * 7919)
        self.assertEqual(self.drive("install", compact)[0], header["generation"])
        stored = (self.root() / "tree.bin").read_bytes()
        self.assertTrue(stored.startswith(pack.BINARY))
        self.assertLess(len(stored), 7919)
        self.assertNotEqual(pack.scan(self.root()), pack.scan(expanded))
        self.assertEqual(pack.scan(self.root(), installed=True), pack.scan(expanded))
        layer = self.make("custom", {"tree.bin": b"cedar" * 2017}, base=original)
        overlay = self.directory / "art.dreampack"
        change, _, _ = pack.compact(layer, overlay, ["*.bin"])
        self.assertEqual(pack.inspect(overlay, compact)[0], change)
        self.assertEqual(self.drive("install", overlay)[0], change["generation"])
        self.assertEqual(
            pack.identity(KEY, pack.scan(self.root(), installed=True)),
            change["generation"],
        )
        self.assertEqual((self.root() / "color.json").read_bytes(), b"47")
        self.assertEqual(self.drive("install", original)[0], change["generation"])
        self.assertEqual(self.drive("remove")[0], header["generation"])
        self.assertEqual((self.root() / "tree.bin").read_bytes(), stored)

    def test_author_overlay_from_compact_install_and_rebuild_unchanged_base(self):
        original = self.make(
            "meadow", {"tree.bin": b"pine" * 2051, "light.json": b"31"}
        )
        compact = self.directory / "small.prismpack"
        header, _, _ = pack.compact(original, compact, ["*.bin"])
        self.drive("install", compact)
        installed = self.root()
        rebuilt = self.directory / "rebuilt.prismpack"
        pack.build("base", installed, rebuilt, KEY)
        self.assertEqual(original.read_bytes(), rebuilt.read_bytes())
        override = self.make("dusk", {"light.json": b"23"}, base=installed)
        self.assertEqual(
            pack.inspect(override, original)[0]["base"], header["generation"]
        )
        self.drive("install", override)
        self.assertEqual((self.root() / "light.json").read_bytes(), b"23")
        self.assertEqual(
            (self.root() / "tree.bin").read_bytes(),
            (installed / "tree.bin").read_bytes(),
        )
        diff = self.directory / "changes.prismpack"
        pack.build("overlay", self.root(), diff, KEY, base=original, complete=True)
        self.assertEqual(override.read_bytes(), diff.read_bytes())

    def test_installed_scan_rejects_incomplete_or_oversized_frames(self):
        folder = self.directory / "generation"
        folder.mkdir()
        entry = folder / "body.bin"
        data = bytes(range(20)) * (pack.FRAME // 20 + 21)
        payload = pack.frame(data[: pack.FRAME]) + pack.frame(data[pack.FRAME :])
        header = pack.BINARY + struct.pack("<I", len(data))
        entry.write_bytes(header + payload)
        self.assertEqual(
            pack.scan(folder, installed=True)["body.bin"],
            {"bytes": len(data), "sha256": sha256(data).hexdigest()},
        )
        for invalid in (
            header[:-1],
            header + payload[:-1],
            header + payload + b"!",
            pack.BINARY + struct.pack("<I", pack.MAX_FILE + 1) + payload,
        ):
            entry.write_bytes(invalid)
            with self.assertRaises(ValueError):
                pack.scan(folder, installed=True)

    def test_bad_compact_data_never_replaces_a_working_install(self):
        self.drive("install", self.base)
        plain = self.make("other", {"mesh.bin": b"x" * 4097})
        candidate = self.directory / "incoming.dreampack"
        pack.compact(plain, candidate, ["*.bin"])
        raw = candidate.read_bytes()
        table = 12 + int.from_bytes(raw[8:12], "little")
        start = table + 4
        for position, bad in (
            (table, bytes(4)),
            (table, struct.pack("<I", 4098)),
            (start, b"!"),
            (start + 8, struct.pack("<I", 2**31)),
            (start + 12, b"X"),
            (start + 13, bytes(4)),
            (start + 17, bytes(len(raw) - start - 17)),
        ):
            candidate.write_bytes(raw[:position] + bad + raw[position + len(bad) :])
            with self.assertRaises(ValueError):
                pack.inspect(candidate)
            self.drive("install", candidate, fails=True)

    def test_app_update_metadata_retries_only_once(self):
        self.drive('install', self.base)
        self.assertEqual(self.drive('unstable', fails=True)[:2], ['visits', '2'])
        self.assertEqual(self.drive('metadata')[:2], ['visits', '2'])
        self.assertEqual(self.drive('cached')[:2], ['visits', '0'])

    def test_app_update_changed_file_fails_immediately(self):
        self.drive('install', self.base)
        self.assertEqual(self.drive('resize', fails=True)[:2], ['visits', '1'])

    def test_reimport_same_url_after_replacement(self):
        update=self.make('update',{'image.bin':b'new'})
        self.assertNotEqual(self.base.stat().st_size,update.stat().st_size)
        self.assertEqual(self.drive('reimport',self.base,update)[0],sha256(b'new').hexdigest())
        self.assertEqual((self.root()/'image.bin').read_bytes(),b'new')
        self.assertEqual(self.drive('rollback')[0],pack.inspect(self.base)[0]['generation'])

    def test_reimport_rejects_replacement_link(self):
        self.drive('install',self.base)
        link=self.directory/'link.prismpack'
        link.symlink_to(self.base)
        self.drive('reimport',self.base,link,fails=True)

    def test_priority_disable_remove_and_rollback(self):
        first=self.make('first',{'model/skin.png':b'red'},base=self.base)
        second=self.make('second',{'model/skin.png':b'blue'},base=self.base)
        self.drive('install',first,fails=True)
        self.drive('install',self.base)
        base=self.root()
        red=self.drive('install',first)
        old=self.root()
        blue=self.drive('install',second)
        self.assertEqual((self.root()/'model/skin.png').read_bytes(),b'blue')
        self.assertEqual((old/'model/skin.png').read_bytes(),b'red')
        self.assertEqual((base/'model/skin.png').read_bytes(),b'original')
        self.assertEqual(self.drive('install',self.base),blue)
        self.assertEqual(self.drive('install',first)[0],red[0])
        self.assertEqual(self.drive('remove',red[4])[0],blue[0])
        self.assertEqual(self.drive('deactivate'),['classic'])
        self.assertEqual(self.drive('prune'),['classic'])
        self.assertEqual(self.drive('reactivate')[0],blue[0])
        self.assertEqual(self.drive('rollback')[0],red[0])
        self.assertEqual(self.drive('remove')[0],base.name)
        self.drive('prune')
        self.assertTrue(old.is_dir())
        self.assertFalse((base.parent/blue[0]).exists())
        self.assertEqual(self.drive('rollback')[0],red[0])

    def test_overlay_from_extracted_files_installs_over_downloaded_base(self):
        root = self.directory / "downloaded"
        original, _, _ = pack.extract(self.base, root)
        replacement = self.make("personal", {"model/skin.png": b"new"}, base=root)
        record, files, _ = pack.inspect(replacement, self.base)
        self.assertEqual(set(files), {"model/skin.png"})
        self.assertEqual(self.drive("install", self.base)[0], original["generation"])
        self.assertEqual(self.drive("install", replacement)[0], record["generation"])
        self.assertEqual((self.root() / "model/skin.png").read_bytes(), b"new")
        self.assertEqual((self.root() / "model/body.bin").read_bytes(), b"body")
        self.assertEqual(self.drive("remove")[0], original["generation"])
        self.assertEqual((self.root() / "model/skin.png").read_bytes(), b"original")

    def test_offline_base_and_complete_group(self):
        full={'room.json':b'{}','model/body.bin':b'smaller'}
        partial=self.make('custom',{'model/body.bin':b'smaller'},base=self.directory/'base',replace=['model'])
        complete=self.make('full',full,base=self.base,complete=True)
        result,changed,_=pack.inspect(complete,self.base)
        self.assertEqual(list(changed),['model/body.bin'])
        self.assertEqual(result['remove'],['model/skin.png'])
        base=pack.inspect(self.base)[0]['generation']
        folder=self.store/'generations'/base
        (self.directory/'base').rename(self.directory/'source')
        folder.parent.mkdir(parents=True)
        (self.directory/'source').rename(folder)
        self.active.write_text(json.dumps(dict(version=1,revision=KEY,generation=base)))
        self.assertEqual(self.drive('install',partial)[0],result['generation'])
        self.assertEqual(self.drive('install',complete)[0],result['generation'])
        self.assertFalse((self.root()/'model/skin.png').exists())
        self.assertEqual(self.drive('remove')[0],base)
        self.drive('prune')
        self.assertTrue((folder/'model/skin.png').exists())

    def test_single_file_and_rollback_on_failure(self):
        data=b'{"version":1,"petals":10,"heart":20}'
        one=self.make('one',{'flowers.json':data})
        self.assertEqual(self.drive('install',one,sha256(one.read_bytes()).hexdigest())[0],sha256(data).hexdigest())
        renamed=self.make('renamed',{'other.json':data})
        self.drive('install',renamed,fails=True)
        broken=self.make('broken',{'flowers.json':b'{"version":2}'})
        self.drive('install',broken,fails=True)
        self.drive('install',self.base,'0'*64,fails=True)
        self.drive('install',self.base,fails=True,revision='0'*40)
        self.drive('install',self.base,fails=True,revision='../Saves')
        self.drive('reject',self.base,fails=True)
        self.drive('full',self.base,fails=True)
        stage=self.store/'staging'
        stage.mkdir()
        (stage/'partial').write_bytes(b'interrupted')
        self.drive('install',self.base)
        self.assertFalse(stage.exists())
        self.assertEqual(self.drive('rollback')[0],sha256(data).hexdigest())

    def test_malformed_data(self):
        self.drive('install',self.base)
        other=self.make('one',{'one.json':b'{}'})
        raw=other.read_bytes()
        damaged=self.directory/'corrupt.prismpack'
        cases=[raw[:-1],raw+b'!',raw[:-1]+b'?',pack.MAGIC+struct.pack('<I',8<<21)]
        for name in ('../x.json','bin.swift','folder//x.json','a/../../x.json','/x.json','folder\\x.json'):
            obj=pack.inspect(other)[0]
            obj['files'][0]['path']=name
            header=pack.encode(obj)
            cases.append(pack.MAGIC+struct.pack('<I',len(header))+header+b'{}')
        obj=pack.inspect(other)[0]
        obj['files'][0]['bytes']=pack.MAX_FILE+1
        header=pack.encode(obj)
        cases.append(pack.MAGIC+struct.pack('<I',len(header))+header+b'{}')
        for n,data in enumerate(cases):
            with self.subTest(case=n):
                damaged.write_bytes(data)
                self.drive('install',damaged,fails=True)
                with self.assertRaises(ValueError):
                    pack.inspect(damaged)
        (self.directory/'base/alias.bin').symlink_to(self.save)
        with self.assertRaises(ValueError):
            pack.scan(self.directory/'base')
        (self.store/'staging').symlink_to(self.save.parent)
        self.drive('install',self.base,fails=True)

    def test_corrupt_overlay_and_incompatible_base(self):
        self.drive('install',self.base)
        updated=self.make('update',{'update.bin':b'replacement'})
        wrong=self.make('wrong',{'update.bin':b'broken'},base=updated)
        self.drive('install',wrong,fails=True)
        valid=self.make('option',{'model/body.bin':b'native'},base=self.base)
        self.drive('install',valid)
        self.drive('install',updated,fails=True)
        (self.root()/'model/body.bin').write_bytes(b'corrupt')
        self.drive('rollback')
        self.drive('rollback',fails=True)
        self.drive('install',valid,fails=True)

    def layers(self, generation):
        return json.loads(" ".join(self.drive("artwork", generation)))

    def test_artwork_tracks_older_layers_disabled_packs_and_rollback(self):
        first = self.make(
            "first",
            {"model/skin.png": b"red", "model/extra.bin": b"earlier"},
            base=self.base,
        )
        second = self.make(
            "second",
            {"model/skin.png": b"blue", "model/body.bin": b"new"},
            base=self.base,
            replace=["model"],
            remove=["room.json"],
        )
        base = self.drive("install", self.base)[0]
        self.assertEqual(self.layers(base), [])
        red = self.drive("install", first)
        blue = self.drive("install", second)
        folder = self.store / "layers" / red[4]
        (folder / "label.json").unlink()
        before = self.active.read_bytes()
        rows = self.layers(blue[0])
        self.assertEqual(self.active.read_bytes(), before)
        self.assertEqual([item["id"] for item in rows], blue[4:])
        self.assertEqual(rows[0]["label"], "")
        self.assertEqual(rows[0]["paths"], ["model/extra.bin", "model/skin.png"])
        self.assertEqual(rows[1]["label"], second.name)
        self.assertEqual(rows[1]["paths"], ["model/body.bin", "model/skin.png"])
        self.assertEqual(rows[1]["removed"], ["model/extra.bin", "room.json"])
        self.assertTrue(all(not row["origin"] and not row["files"] for row in rows))
        self.drive("artwork", red[0], fails=True)
        self.drive("deactivate")
        self.assertEqual(self.layers(blue[0]), rows)
        self.drive("reactivate")
        self.drive("rollback")
        self.assertEqual(self.layers(red[0]), rows[:1])

    def test_artwork_requires_the_checked_index_and_ignores_unusable_hints(self):
        pack = self.make("brush", {"model/body.bin": b"painted"}, base=self.base)
        self.drive("install", self.base)
        generation, _, _, _, layer = self.drive("install", pack)
        folder = self.store / "layers" / layer
        original = self.layers(generation)
        # Viewing inventory should never touch the large model payload.
        (folder / "files/model/body.bin").unlink()
        source = folder / "source.json"
        source.write_text("broken")
        self.assertEqual(self.layers(generation), original)
        source.write_text(
            json.dumps({"id": "0" * 64, "origin": "wrong", "filenames": {}})
        )
        self.assertEqual(self.layers(generation), original)
        source.unlink()
        source.symlink_to(self.save)
        self.assertEqual(self.layers(generation), original)
        index = folder / "index.json"
        copy = folder / "saved.json"
        index.rename(copy)
        index.symlink_to(copy)
        self.drive("artwork", generation, fails=True)
        index.unlink()
        index.write_bytes(copy.read_bytes().replace(b"body.bin", b"fake.bin"))
        self.drive("artwork", generation, fails=True)

    def test_picker_roles_names_and_old_personal_layers(self):
        personal = self.make("ink", {"model/skin.png": b"handmade"}, base=self.base)
        named = personal.with_suffix(".dreampack")
        personal.rename(named)
        self.drive("basePicker", self.base)
        self.drive("personalPicker", self.base, fails=True)
        self.drive("basePicker", named, fails=True)
        layer = self.drive("personalPicker", named)[4]
        self.assertEqual(self.drive("label", layer), [named.name, str(named.stat().st_size)])
        self.assertEqual((self.root()/"model/skin.png").read_bytes(), b"handmade")
        self.assertFalse((self.root()/"label.json").exists())
        self.drive("remove", layer)
        self.drive("prune")
        self.assertEqual(self.drive("label", layer)[0], named.name)  # rollback still owns it
        label = self.store/"layers"/layer/"label.json"
        label.unlink()  # existing installations omit display metadata
        self.assertEqual(self.drive("label", layer), ["unlabelled"])
        self.assertEqual(self.drive("rollback")[4], layer)
        self.drive("remove", layer)
        self.assertEqual((self.root()/"model/skin.png").read_bytes(), b"original")


if __name__=='__main__':
    unittest.main()

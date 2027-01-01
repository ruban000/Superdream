"""Generate the console with optional, separately exported title modules."""
from __future__ import annotations

import argparse
import fcntl
import json
import os
import plistlib
import re
import shutil
import subprocess
import tempfile
import time
from hashlib import sha256
from pathlib import Path
from typing import NamedTuple

IOS = Path(__file__).resolve().parents[1]
APP = "superdream"
CLASSIC = "superdream classic"
APP_VERSION = "0.1.0"
OFFICIAL_ID = "ai.dreamslate.superdream"
SHELF_SHADER = "Console/Library/HoloSurface.metal"
HOST = (
    [
        "Console/Library/" + name + ".swift"
        for name in (
            "CartridgeStage",
            "Library",
            "SaveBackup",
            "Handheld",
            "HoloStage",
            "HoloShelf",
            "PrintedLabel",
            "DeckShell",
        )
    ]
    + [
        "Console/" + name + ".swift"
        for name in (
            "AppUpdates",
            "AppSettings",
            "Package",
            "ConsoleController",
            "InstalledContent",
            "ContentStore",
            "Enhancements",
            "PackDownload",
            "ModelSource",
            "PersonalArtwork",
            "PersonalImport",
            "PersonalBrowser",
            "ArtworkReview",
            "ArtworkGallery",
        )
    ]
    + ["Platform/Host/Player.swift", "Platform/Host/ExternalPad.swift"]
)
ENGINE = ['Platform/Engine/'+name+'.swift' for name in ('Archive', 'Models', 'Packs', 'Session', 'World')]
SHARED = [
    "Platform/Core/" + name + ".h"
    for name in ("GameDriver", "GameReadImpl", "GameRead", "GameCore")
]
FLAGS = {
    "HEADER_SEARCH_PATHS": "$(SRCROOT)/Platform/Core $(SRCROOT)/../.local/mgba-0.10.5/include $(SRCROOT)/../.local/$(PLATFORM_NAME)/include",
    "OTHER_CFLAGS": "@$(SRCROOT)/../.local/$(PLATFORM_NAME)/defines.rsp",
}
DEFAULTS = dict(ARCHS='arm64', SWIFT_VERSION='5.0', USE_HEADERMAP=False, SWIFT_OPTIMIZATION_LEVEL='-O',
                GCC_OPTIMIZATION_LEVEL='3', ENABLE_USER_SCRIPT_SANDBOXING=False,
                SWIFT_INCLUDE_PATHS='$(SRCROOT)/Platform/Core')


SOURCE_TYPES = {'.swift','.h','.c','.metal'}
REGISTRY = 'Generated/Installed.swift'


def identifier(value):
    if not isinstance(value, str) or not re.fullmatch('[A-Za-z][A-Za-z0-9_]*', value):
        raise ValueError(f'Invalid module identifier {value!r}')
    return value


def check_file(root, name, types):
    if (
        Path(name).name != name
        or Path(name).suffix not in types
        or (root / name).resolve() != root / name
        or not (root / name).is_file()
    ):
        raise ValueError(f'invalid source path {name}')
    return name


class Package:
    def __init__(self, name):
        self.name = identifier(name)
        self.root = IOS/'Packages'/name
        self.prefix = f'Packages/{name}/'
        if self.root.resolve() != self.root:
            raise ValueError('package symlink')
        config = json.loads((self.root/'package.json').read_text())
        if config.keys() - {
            "entry",
            "style",
            "bridge",
            "demo",
            "tools",
            "support",
            "modelImport",
        }:
            raise ValueError(f'Unknown settings for {name}')
        self.entry = identifier(config['entry'])
        self.style = identifier(config['style'])
        self.demo = config.get('demo')
        self.tools = config.get('tools', [])
        self.model_import = config.get("modelImport")
        if self.model_import not in (None, "glb"):
            raise ValueError(f"Unknown model importer for {name}")
        names = (self.root/'Sources.txt').read_text().splitlines()
        if not names or len(set(names)) != len(names) or {'Demo.swift','Package.swift'} & set(names):
            raise ValueError('empty or duplicate title membership')
        self.folder = self.root/'Sources'
        if not self.folder.is_dir() or self.folder.is_symlink():
            raise ValueError(f"Missing or linked source directory in {name}")
        self.inputs = [
            str(
                (self.folder / check_file(self.folder, n, SOURCE_TYPES)).relative_to(
                    IOS
                )
            )
            for n in names
        ]
        actual = {p.name for p in self.folder.iterdir() if p.name != ".DS_Store"}
        if actual != set(names):
            raise ValueError(
                f"Unlisted sources in {name}: {sorted(actual - set(names))}"
            )
        self.files = ['Package.swift','package.json','Sources.txt']
        self.support = [check_file(self.root,n,{'.swift'}) for n in config.get('support',[])]
        self.files.extend(self.support)
        if self.demo:
            self.files.append(check_file(self.root,self.demo,{'.swift'}))
        self.files.extend(check_file(self.root,n,{'.py','.s'}) for n in self.tools)
        self.settings = dict(SWIFT_ACTIVE_COMPILATION_CONDITIONS=f'$(inherited) {name.upper()}_PACKAGE')
        if 'bridge' in config:
            header = self.inputs[names.index(config['bridge'])]
            self.settings.update(
                HEADER_SEARCH_PATHS="$(SRCROOT)/Platform/Core",
                SWIFT_OBJC_BRIDGING_HEADER=header,
            )
        # Titles may consume the observation API, never the emulator implementation.
        for path in self.inputs + [self.prefix + f for f in self.files if f.endswith('.swift')]:
            source = (IOS / path).read_text()
            if re.search(
                r'^\s*#\s*(?:include|import)\s*[<"][^">]*\.\./', source, re.MULTILINE
            ):
                raise ValueError(f"{path} includes code outside its package")
            if re.search(
                r"\b(?:mCore|gameCurrentCore|LEGACY_READERS)\b|(?:mgba/|GameDriver\.h|GameReadImpl\.h)",
                source,
            ):
                raise ValueError(f'{path} depends on driver internals')

    @property
    def code(self):
        return [f for f in self.inputs if f.endswith(('.swift','.c'))]

    @property
    def shaders(self):
        return [f for f in self.inputs if f.endswith('.metal')]


def select(classic=False, packages=None):
    if classic:
        return []
    names = sorted(packages if packages is not None else
                   [p.parent.name for p in (IOS/'Packages').glob('*/package.json')])
    if len(set(names)) != len(names):
        raise ValueError('duplicate game module')
    return [Package(n) for n in names]


def registry(games, catalog=None):
    # Compile an explicit publisher allowlist into this build. No runtime code downloads.
    rows = []
    if catalog is not None:
        def unique(pairs):
            obj = dict(pairs)
            if len(obj) != len(pairs):
                raise ValueError('duplicate catalog key')
            return obj

        def public_url(value):
            if not isinstance(value, str) or len(value) > 2048:
                return False
            match = re.fullmatch(r'https://([a-zA-Z0-9.-]+)((?:/[a-zA-Z0-9_.~-]+)+)', value)
            if not match or len(match[1]) > 253 or {'.', '..'}.intersection(match[2].split('/')):
                return False
            labels = match[1].split('.')
            return (len(labels) >= 2 and labels[-1][:1].isalpha()
                    and all(re.fullmatch(r'[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?', part)
                            for part in labels))

        records = json.loads(catalog.read_text(encoding='utf-8'), object_pairs_hook=unique)
        if not isinstance(records, dict):
            raise ValueError('expected revision to pack dictionary')
        for revision, item in sorted(records.items()):
            if not re.fullmatch('[a-f0-9]{40}', revision) or not isinstance(item, dict) or set(item) != {'sha256','url','bytes'}:
                raise ValueError('invalid revision or download fields')
            url, digest, length = item['url'], item['sha256'], item['bytes']
            if (not public_url(url) or not isinstance(digest, str) or not re.fullmatch('[a-f0-9]{64}', digest)
                    or type(length) is not int or not 0 < length <= 8 * 1024**3):
                raise ValueError('invalid HTTPS URL, SHA-256 or byte count')
            rows.append(f'  "{revision}": PackDownload(url: "{url}", sha256: "{digest}", bytes: {length})')
    pins = ('[\n' + ',\n'.join(rows) + '\n].filter { key, _ in installed.contains { $0.revision == key } }'
            if rows else '[:]')
    imports = ''.join(f'import {p.name}\n' for p in games)
    entries = ', '.join(f'{p.entry}.self' for p in games)
    return f'import CartridgeUI\n{imports}\nlet installed: [GamePackage.Type] = [{entries}]\n@MainActor let published: [String: PackDownload] = {pins}\n'


# Optional native model decoding is shared by all packages that request it.
# The C++ adapter is built once with the pinned decoder in Tools/draco.py.
GLB_FOLDER = "Import/GLB"


def model_sources():
    folder = IOS / GLB_FOLDER
    if folder.is_symlink() or folder.resolve() != folder:
        raise ValueError("Linked model importer")
    names = {
        "GLB.swift",
        "Mesh.swift",
        "Images.swift",
        "SkinLayout.swift",
        "DracoBridge.cpp",
        "DracoBridge.h",
        "module.modulemap",
    }
    if {p.name for p in folder.iterdir() if p.name != ".DS_Store"} != names:
        raise ValueError("Unexpected model importer membership")
    return [
        GLB_FOLDER + "/" + check_file(folder, f, {".swift", ".h", ".cpp", ".modulemap"})
        for f in sorted(names)
    ]


def imports_models(games):
    return any(package.model_import == "glb" for package in games)


def modules(games):
    return ['MetalCore'] + sorted({p.style for p in games}) if games else []


def rendering(module):
    folder = IOS/'Rendering'/module
    files = [str(p.relative_to(IOS)) for p in sorted(folder.iterdir()) if p.suffix in SOURCE_TYPES]
    if not any(f.endswith('.swift') for f in files):
        raise ValueError(f'empty graphics module {module}')
    return files


# Console controls and blank cartridges are part of the app. Only these
# exact resources belong in the build. All game artwork lives elsewhere.
HARDWARE_PIN = "2af74d03d44d606cfedc97c65525b5a7b7c20d8945bb26ed4f485d4913c1ae1a"


def hardware(root):
    manifest = IOS / "Console/Hardware.sha256"
    if (
        manifest.is_symlink()
        or sha256(manifest.read_bytes()).hexdigest() != HARDWARE_PIN
    ):
        raise ValueError("Console artwork inventory changed")
    expected = {}
    for line in manifest.read_text().splitlines():
        digest, name = line.split("  ")
        expected[name] = digest
    if root.resolve() != root or not root.is_dir():
        raise ValueError(f"Missing or linked console artwork at {root}")
    seen = set()
    directories = {str(parent) for name in expected for parent in Path(name).parents}
    for path in root.rglob("*"):
        name = str(path.relative_to(root))
        if path.is_symlink():
            raise ValueError(f"Linked artwork: {name}")
        if name in directories and path.is_dir():
            continue
        if (
            name not in expected
            or not path.is_file()
            or path.stat().st_size > 24 << 20
            or sha256(path.read_bytes()).hexdigest() != expected[name]
        ):
            raise ValueError(f"Unexpected console artwork: {name}")
        seen.add(name)
    if seen != expected.keys():
        raise ValueError(f"Missing console artwork: {sorted(expected.keys() - seen)}")
    return sorted(seen | (directories - {"."}))


def export(folder, classic=False, packages=None):
    games = select(classic, packages)
    folder.mkdir(parents=True, exist_ok=False)
    def copy(name, target=None):
        src = IOS/name
        if src.resolve() != src:
            raise ValueError(f'symlink in export {name}')
        dest = folder/(target or name)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src,dest)

    copy("Console/Hardware.sha256")
    for name in hardware(IOS / "Console/Hardware"):
        if (IOS / "Console/Hardware" / name).is_file():
            copy("Console/Hardware/" + name)
    for name in HOST + ENGINE + SHARED + [SHELF_SHADER] + ['Console/'+n for n in ('Main.swift','Empty.swift','Core.c','Mark.swift','build.py')] + [
            'Platform/Core/module.modulemap', 'Tools/core.sh', 'Tools/mgba.sh', 'Tools/prism_pack.py', 'Tools/PACKS.md',
            'Console/DISTRIBUTION.md', 'Tests/test_content_store.py', 'Tests/ContentStoreProbe.swift',
            'Tests/test_pack_download.py', 'Tests/PackDownloadProbe.swift',
            'Tests/test_session.py', 'Tests/SessionProbe.swift']:
        copy(name)
    for module in modules(games):
        for name in rendering(module):
            copy(name)
    if imports_models(games):
        for name in model_sources():
            copy(name)
    for p in games:
        for n in p.files:
            copy(p.prefix+n)
        for name in p.inputs:
            copy(name)


class Branding(NamedTuple):
    name: str
    renderer: Path
    icon: Path | None
    bundle_id: str | None

    @property
    def official(self):
        return self.bundle_id is None

    @property
    def asset_catalog(self):
        if self.official and self.icon:
            layers = self.icon.with_name("AppIcon.icon")
            if (layers / "icon.json").is_file():
                return "../branding/superdream/AppIcon.icon"
        return "Generated/Identity.xcassets"

    def display_name(self, target):
        return CLASSIC if self.official and target == CLASSIC else self.name

    def identifier(self, target, primary):
        root = OFFICIAL_ID if self.official else self.bundle_id
        if target == (APP if self.official else primary):
            return root
        suffix = "classic" if target == CLASSIC else target.lower()
        return root + "." + suffix


def branding(independent=False, name=None, icon=None, bundle_id=None):
    renderer = IOS / "Console/Mark.swift"
    reserved = IOS.parent / "branding/superdream/Mark.png"
    if (
        not independent
        and name is None
        and icon is None
        and bundle_id is None
        and reserved.is_file()
    ):
        return Branding(APP, renderer, reserved, None)

    name = "Console" if name is None else name
    if (
        not 1 <= len(name) <= 30
        or name != name.strip()
        or not name[0].isalnum()
        or not all(c.isalnum() or c in " .-_" for c in name)
        or "superdream" in "".join(c for c in name.casefold() if c.isalnum())
    ):
        raise ValueError(
            "Expected a non-reserved app name of 1–30 letters, digits, spaces, dots, underscores or hyphens"
        )
    bundle_id = "org.example.console" if bundle_id is None else bundle_id
    labels = bundle_id.split(".")
    if (
        len(bundle_id) > 200
        or len(labels) < 2
        or not bundle_id[:1].isalpha()
        or not all(
            re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", label)
            for label in labels
        )
        or bundle_id.lower() == OFFICIAL_ID
        or bundle_id.lower().startswith(OFFICIAL_ID + ".")
    ):
        raise ValueError("Expected an independent reverse-DNS bundle ID")
    if icon is not None:
        if not icon.is_file() or not 0 < icon.stat().st_size <= 16 << 20:
            raise ValueError("Expected a PNG file up to 16 MiB")
        with icon.open("rb") as stream:
            if stream.read(8) != b"\x89PNG\r\n\x1a\n":
                raise ValueError("Expected a PNG icon")
    return Branding(name, renderer, icon, bundle_id)


def spec(classic=False, packages=None, brand=None):
    brand = brand or branding()
    targets, schemes = {}, {}
    games = select(classic, packages)
    def add(name, files, deps=(), app=False, **settings):
        if name in targets:
            raise ValueError(f'module name collision {name}')
        targets[name] = dict(type='application' if app else 'library.static', platform='iOS',
                             sources=files, dependencies=[dict(target=d) for d in deps],
                             settings=dict(base={**DEFAULTS, **settings}))
    add('PlatformKit', ENGINE)
    add(
        "CartridgeUI",
        HOST,
        ["PlatformKit"],
        SWIFT_ACTIVE_COMPILATION_CONDITIONS="$(inherited) CONSOLE_MODULE",
        SWIFT_OBJC_BRIDGING_HEADER="Platform/Core/GameCore.h",
    )
    add('Driver', ['Console/Core.c'], **FLAGS)
    for module in modules(games):
        add(module, [n for n in rendering(module) if n.endswith('.swift')],
            [] if module == 'MetalCore' else ['MetalCore'], SWIFT_INCLUDE_PATHS='')

    def with_model_reader(settings):
        paths = settings.get("SWIFT_INCLUDE_PATHS", DEFAULTS["SWIFT_INCLUDE_PATHS"])
        return {
            **settings,
            "SWIFT_INCLUDE_PATHS": (paths + " $(SRCROOT)/" + GLB_FOLDER).strip(),
        }

    if imports_models(games):
        add(
            "ModelImport",
            [n for n in model_sources() if n.endswith(".swift")],
            SWIFT_INCLUDE_PATHS="$(SRCROOT)/" + GLB_FOLDER,
        )
    for p in games:
        dependencies = ["CartridgeUI", "PlatformKit", "MetalCore", p.style]
        if p.model_import:
            dependencies.append("ModelImport")
        add(
            p.name,
            p.code + [p.prefix + n for n in ["Package.swift"] + p.support],
            dependencies,
            **(with_model_reader(p.settings) if p.model_import else p.settings),
        )

    def app(name, selected, demo=False):
        graphics = modules(selected)
        shaders = [f for m in graphics for f in rendering(m) if f.endswith('.metal')]
        shaders.extend(f for p in selected for f in p.shaders)
        settings = {}
        if graphics:
            settings['MTL_HEADER_SEARCH_PATHS'] = ' '.join('$(SRCROOT)/Rendering/'+m for m in graphics)
        if demo:
            p, = selected
            deps = graphics
            inputs = p.code+[p.prefix+p.demo]
            settings['SWIFT_INCLUDE_PATHS'] = ''
        else:
            shaders.append(SHELF_SHADER)
            deps = ['CartridgeUI','PlatformKit','Driver'] + [p.name for p in selected] + graphics
            inputs = ['Console/Main.swift',REGISTRY if selected else 'Console/Empty.swift']
            settings.update(
                HEADER_SEARCH_PATHS="$(SRCROOT)/Platform/Core",
                OTHER_LDFLAGS="$(SRCROOT)/../.local/$(PLATFORM_NAME)/libmgba.a -framework CoreFoundation -lz -lcompression",
            )
        if imports_models(selected):
            deps = [*deps, "ModelImport"]
            settings = with_model_reader(settings)
            settings["OTHER_LDFLAGS"] = settings.get("OTHER_LDFLAGS", "") + (
                " $(SRCROOT)/../.local/$(PLATFORM_NAME)/libdracodec.a -lc++"
            )
        add(
            name,
            inputs + shaders + [brand.asset_catalog],
            deps,
            True,
            **settings,
            ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon",
            MARKETING_VERSION=APP_VERSION,
            INFOPLIST_FILE="$(DERIVED_FILE_DIR)/Display.plist",
            INFOPLIST_KEY_CFBundleDisplayName=brand.display_name(name),
            PRODUCT_BUNDLE_IDENTIFIER=brand.identifier(name, APP if games else CLASSIC),
            TARGETED_DEVICE_FAMILY="1",
            GENERATE_INFOPLIST_FILE=False,
            ENABLE_DEBUG_DYLIB=False,
        )
        if not demo:
            targets[name]["sources"].append(
                {
                    "path": "Console/Hardware",
                    "type": "folder",
                    "buildPhase": "resources",
                }
            )
        # Stamp a target-local plist before Xcode processes and signs the app.
        # Building Classic in parallel must not change the enhanced app's plist.
        targets[name]["preBuildScripts"] = [
            {
                "name": "Set app build number",
                "basedOnDependencyAnalysis": False,
                "inputFiles": ["$(SRCROOT)/Generated/Display.plist"],
                "outputFiles": ["$(DERIVED_FILE_DIR)/Display.plist"],
                "script": 'python3 "$SRCROOT/Console/build.py" --stamp "$SCRIPT_OUTPUT_FILE_0"',
            }
        ]
        targets[name]['postBuildScripts'] = [dict(name='Check app contents',
            basedOnDependencyAnalysis=False,
            script='python3 "$SRCROOT/Console/build.py" --product "$TARGET_BUILD_DIR/$WRAPPER_NAME"')]
        schemes[name] = dict(build={'targets': {name:'all'}})
    app(CLASSIC, [])
    if games:
        app(APP, games)
    for p in games:
        if p.demo:
            app(p.name+'Demo', [p], demo=True)
    return dict(name=APP, options=dict(deploymentTarget={'iOS':'18.0'}), targets=targets, schemes=schemes)


def product(app):
    if app.stem not in {APP, CLASSIC} and app.stem not in {p.name+'Demo' for p in select() if p.demo}:
        raise ValueError('unknown product')
    expected = {app.stem, 'Info.plist', 'PkgInfo', 'embedded.mobileprovision',
                '_CodeSignature', '_CodeSignature/CodeResources'}
    expected.update({'default.metallib', 'Assets.car', 'AppIcon60x60@2x.png', 'AppIcon76x76@2x~ipad.png'})
    if app.stem in {APP, CLASSIC}:
        expected.add("Hardware")
        expected.update("Hardware/" + n for n in hardware(app.resolve() / "Hardware"))
    if not (app/'default.metallib').is_file():
        raise ValueError('missing compiled shader code')
    for item in app.rglob('*'):
        if item.is_symlink() or str(item.relative_to(app)) not in expected:
            raise ValueError(f'unexpected application payload {item}')
    binary = (app/app.stem).read_bytes()
    if b'gameCurrentCore' in binary:
        raise ValueError('legacy reader bridge in product')
    if b'FieldStage' in binary or b'StageChoices' in binary:
        raise ValueError('prototype presentation linked into console')


def stamp(output):
    # A clean ZIP has no Git history. Start at UTC minutes since the epoch,
    # then advance even for repeated Run actions in the same minute.
    base = IOS / "Generated/Display.plist"
    display = plistlib.loads(base.read_bytes())
    counter = IOS.parent / ".local/app-build"
    counter.parent.mkdir(exist_ok=True)
    with counter.open("a+") as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        stream.seek(0)
        build = max(int(time.time() // 60), int(stream.read() or 0) + 1)
        stream.seek(0)
        stream.truncate()
        stream.write(str(build))
        stream.flush()
    display["CFBundleVersion"] = f"{build // 10000}.{build // 100 % 100}.{build % 100}"
    output.write_bytes(plistlib.dumps(display))


def update_channel(brand, source_install):
    if not brand.official:
        return "independent"
    if source_install and not os.environ.get("CI"):
        return "source"
    return "development"


def identity(brand=None, source_install=False):
    brand = brand or branding()
    generated = IOS/'Generated'
    generated.mkdir(exist_ok=True)
    # Xcode's automatic Info.plist generation discards a per-build
    # CFBundleVersion. Supply the same scene and launch keys explicitly.
    display = {
        "CFBundleDevelopmentRegion": "$(DEVELOPMENT_LANGUAGE)",
        "CFBundleDisplayName": "$(INFOPLIST_KEY_CFBundleDisplayName)",
        "CFBundleExecutable": "$(EXECUTABLE_NAME)",
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "$(PRODUCT_NAME)",
        "CFBundlePackageType": "$(PRODUCT_BUNDLE_PACKAGE_TYPE)",
        "CFBundleShortVersionString": "$(MARKETING_VERSION)",
        "LSRequiresIPhoneOS": True,
        "UIApplicationSceneManifest": {
            "UIApplicationSupportsMultipleScenes": True,
            "UISceneConfigurations": {},
        },
        "UILaunchScreen": {},
        "UIStatusBarHidden": True,
        "UIRequiresFullScreen": False,
        "UISupportedInterfaceOrientations": [
            "UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight",
        ],
        "CADisableMinimumFrameDurationOnPhone": True,
        "ConsoleTitle": brand.name,
        "ConsoleUpdateChannel": update_channel(brand, source_install),
        # Register both extensions for Files. The cartridge-scoped picker
        # handles these data files, not a system-wide document-open handler.
        "UTImportedTypeDeclarations": [
            {
                "UTTypeIdentifier": OFFICIAL_ID + ".graphics-pack",
                "UTTypeDescription": "Graphics Pack",
                "UTTypeConformsTo": ["public.data"],
                "UTTypeTagSpecification": {
                    "public.filename-extension": ["dreampack", "prismpack"]
                },
            }
        ],
    }
    with tempfile.TemporaryDirectory(dir=generated) as temp:
        command = [
            "xcrun",
            "swift",
            "-module-cache-path",
            IOS.parent / ".local/modules",
            brand.renderer,
            Path(temp),
        ]
        if brand.icon is not None:
            command.append(brand.icon)
        subprocess.run(command, check=True)
        catalog = generated / "Identity.xcassets"
        if catalog.exists():
            shutil.rmtree(catalog)
        (Path(temp) / catalog.name).rename(catalog)
        (generated / "Display.plist").write_bytes(plistlib.dumps(display))


def main():
    ap = argparse.ArgumentParser()
    choice = ap.add_mutually_exclusive_group()
    choice.add_argument('--classic',action='store_true')
    choice.add_argument('--packages',nargs='+')
    ap.add_argument('--catalog',type=Path,help='pinned base downloads for the selected build')
    ap.add_argument('--export',type=Path)
    ap.add_argument('--product',type=Path)
    ap.add_argument("--stamp", type=Path, help=argparse.SUPPRESS)
    ap.add_argument(
        "--source-install",
        action="store_true",
        help="enable daily app release checks by default for official player builds",
    )
    ap.add_argument(
        "--independent",
        action="store_true",
        help="use independent branding even in an official checkout",
    )
    ap.add_argument("--name", help="independent app name (default Console)")
    ap.add_argument(
        "--icon",
        type=Path,
        help="independent 1024x1024 PNG (transparency flattened onto white)",
    )
    ap.add_argument(
        "--bundle-id",
        help="independent primary bundle ID (default org.example.console)",
    )
    args = ap.parse_args()
    if args.stamp:
        stamp(args.stamp)
        return
    if (args.export or args.product) and (
        args.independent
        or any(v is not None for v in (args.name, args.icon, args.bundle_id))
    ):
        ap.error("branding options apply only to project generation")
    if args.product:
        product(args.product)
        return
    games = select(args.classic, args.packages)
    if args.catalog and (not games or args.export):
        ap.error('--catalog applies when generating an enhanced Xcode project')
    if args.export:
        export(args.export,args.classic,args.packages)
        return
    hardware(IOS / "Console/Hardware")
    try:
        brand = branding(args.independent, args.name, args.icon, args.bundle_id)
        identity(brand, args.source_install)
    except (ValueError, subprocess.CalledProcessError) as error:
        ap.error(str(error))
    if games:
        path = IOS/REGISTRY
        path.parent.mkdir(exist_ok=True)
        if not path.exists() or path.read_text() != registry(games, args.catalog):
            path.write_text(registry(games, args.catalog))
    with tempfile.TemporaryDirectory() as temp:
        config = Path(temp) / (APP + ".json")
        config.write_text(json.dumps(spec(args.classic, args.packages, brand)))
        subprocess.run(['xcodegen','generate','-n','-s',config,'-p',IOS,'-r',IOS],check=True)


if __name__=='__main__':
    main()

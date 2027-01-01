# Build superdream from local source

## Install the app

Open Terminal in the folder containing `ios/` and `setup`. On an Apple silicon
Mac, use Xcode 27.2 with the Metal toolchain, Python 3.9+, CMake and XcodeGen.
Open Xcode once to finish installing its components.

```sh
./setup
open ios/superdream.xcodeproj
```

Setup downloads and verifies mGBA 0.10.5 on the first run, builds the emulator
and generates the project. Choose the **superdream** scheme, or **superdream
classic** if that’s the only one available. Select the matching app target
and open **Signing & Capabilities**. Choose your team and a unique bundle
identifier for your own installation. Connect your iPhone running iOS 18 or
later, select it as the destination and press **Run**. Follow any prompts
for device pairing or Developer Mode.

For an arm64 iPhone simulator, run `./setup simulator` in place of `./setup`
and pick an installed simulator in Xcode. You can skip device signing.

### Keep your saves

Before deleting the app or switching builds, save in-game and return to
the library. Press and hold the cartridge, choose **Saves → Export .sav**
and save a copy outside the app. Keep the original filename so **Import
.sav** can match it to your cartridge. This file contains your in-game save.
Quick resume stays in the app.

Keep the same signing team and bundle identifier for updates. Changing the
identifier gives you a separate installation. Check signing again each time
you regenerate the project.

### Import a game

In Files on your iPhone, make sure your legally obtained `.gb`, `.gbc` or
`.gba` is unzipped. In superdream tap **Import from Files** or **+**,
choose the ROM and select its cartridge to play.
Classic uses the original graphics and works offline. For supported games,
[install a graphics pack](#graphics-packs) to change how the game looks.

### Play Classic with a controller or keyboard

Pair a controller in the Bluetooth settings of your iPhone, or connect a
keyboard. Both work alongside the touch controls in Classic.

| Game | Controller | Keyboard |
| --- | --- | --- |
| D-pad | D-pad or left stick | Arrow keys |
| A, B | A, B | X, Z |
| L, R | Shoulder buttons or triggers | A, S |
| Start | Menu | Return |
| Select | Options or Y | Delete |

The remaining sections cover build troubleshooting, optional checks and
manual setup for source folders that don’t include the setup script. Use a
fresh folder with a short path without spaces. Run commands from the parent
of `ios/`.

## Check the tools

If setup reports a missing tool, check that Xcode is selected for command-line
tools and that the tools are on your shell’s PATH. For a physical phone,
replace `iphonesimulator` with `iphoneos` in the last two checks.

```sh
python3 -V
cmake --version
xcodegen --version
xcodebuild -version
xcrun --sdk iphonesimulator --show-sdk-version
xcrun --sdk iphonesimulator --find metal
```

The minimum OS is iOS 18.0. The compiler also needs SDK declarations for
the iOS 27.1 layout APIs in the console.
If those names are unknown, check the selected Xcode and SDK.

## Check the source without building an app

This smoke test needs only Python. It makes a disposable data pack with a
synthetic revision. Expect the inspection to list one file, `demo.json`, and
the same archive SHA-256 as the writer. This pack is for testing the tool only.

```sh
(
  set -eu
  work=$(mktemp -d)
  mkdir "$work/data"
  printf '%s\n' '{"version":1}' > "$work/data/demo.json"
  rev=$(printf '%040d' 0)
  python3 -B ios/Tools/prism_pack.py base "$work/data" "$work/test.prismpack" --revision "$rev"
  python3 -B ios/Tools/prism_pack.py inspect "$work/test.prismpack" --list
  python3 -B ios/Tools/prism_pack.py extract "$work/test.prismpack" "$work/extracted"
  cmp "$work/data/demo.json" "$work/extracted/demo.json"
)
```

All source kits include a Mac test of the Swift installer. It exercises compact
and plain archives, personal overlays, rollback and damaged files in temporary
directories. Use Xcode's `swiftc` and a Python environment with `brotli>=1.2`
and `numpy` installed. This extra test is optional. Building and running the
iPhone app requires neither Python package.

```sh
python3 -B ios/Tests/test_content_store.py
```

Expect `OK`. Both checks use synthetic data and run without a cartridge or
the emulator core.

## Prepare the core and generate the project manually

The build looks for mGBA 0.10.5 at `.local/mgba-0.10.5/`, beside `ios/`.
For an offline build, use a trusted local copy of the tag archive specified
in `ios/Tools/mgba.sh`. Place it at `.local/core.tgz` after creating
`.local/`. Verify and extract it in the fresh directory before running
the core build.

```sh
(
  set -eu
  test ! -e .local/mgba-0.10.5
  echo '91d6fbd32abcbdf030d58d3f562de25ebbc9d56040d513ff8e5c19bee9dacf14  .local/core.tgz' | shasum -a 256 -c -
  tar -C .local -xf .local/core.tgz
  test -f .local/mgba-0.10.5/CMakeLists.txt
)
```

Stop on an error. The helper trusts an existing source directory without
checking it. If the directory is absent, running `core.sh` will use `curl`
to download the tag archive, overwrite `.local/core.tgz`, check its digest
and extract it. Skip that network path by preparing the directory first.

```sh
(
  set -eu
  CMAKE_GENERATOR='Unix Makefiles' bash ios/Tools/core.sh iphonesimulator
  test -s .local/iphonesimulator/libmgba.a
  test -s .local/iphonesimulator/defines.rsp
  python3 -B ios/Console/build.py
  open ios/superdream.xcodeproj
)
```

If either file is missing or empty, check the CMake output. The script derives
compiler flags from Make's `CMakeFiles/mgba.dir/flags.make`. For a stale generator,
moved tree or different SDK, repeat in a fresh directory. The simulator and
device each need their own library.

For a physical phone, replace `iphonesimulator` with `iphoneos` in all three
commands above that mention it. Follow the [signing steps](#install-the-app).

By default the project includes all available game packages. Use
`python3 -B ios/Console/build.py --classic` to generate just the emulator.
Use `--packages` followed by package directory names to select specific games.

## Optional sample

If the sample package is included, run `./setup sample`. Copy both printed
files to Files on your phone. Import the cartridge, then install its graphics
pack using the steps below. The scheme ending in **Demo** also lets you try
the renderer directly in a simulator without a cartridge or emulator build.

If your source folder has the sample but no setup script, create the files
with Xcode’s ARM assembler and the pack tool.

```sh
(
  set -eu
  set -- ios/Packages/*/fixture.py
  test "$#" -eq 1 && test -f "$1" || exit 1
  work=$(mktemp -d)
  rev=$(python3 -B "$1" "$work/sample")
  data="$work/sample/Library/Application Support"
  python3 -B ios/Tools/prism_pack.py base "$data/Packs/$rev/generations/"* \
    "$work/base.prismpack" --revision "$rev"
  python3 -B ios/Tools/prism_pack.py inspect "$work/base.prismpack" --list
  printf '%s\n' "$data/Games/$rev.gba" "$work/base.prismpack"
)
```

## Graphics packs

When you import a supported ROM on unmetered Wi-Fi, superdream checks GitHub
for a signed list of graphics packs and automatically installs the
first matching pack when there’s enough space. Keep the screen open during
the transfer and tap **Play Enhanced** when it finishes. **Play Classic**
stops the transfer. To opt out, open **Download settings** and turn off
**Download on import**. GitHub sees the requested download. Your ROM, saves and
personal artwork stay on your device.

Press and hold a cartridge and choose **Enhancements** to manage graphics.

- **Import from Files** installs a matching base pack you already have.
- **Import models** appears under **Personal artwork** for supported games
  when enhanced graphics are active. Choose self-contained GLB files, a ZIP,
  a folder or a public GitHub repository you have permission to use. Check
  the matches, preview your choices and tap **Create personal pack**.
  Choose **Install pack**, **Save to Files** or both.
- **Open a personal pack** installs a matching `.dreampack` or `.prismpack`.
  **Remove** reveals the artwork underneath.
- **Use Classic** restores the original graphics. **Use enhanced graphics**
  switches back without reinstalling anything.

If **Enhancements** is missing, check the selected scheme, game package
and ROM edition. You can still play in Classic. Keep the original files for your personal packs.

### Graphics updates

With **Update graphics on Wi-Fi** enabled, the app checks GitHub up to once
a day when you play with enhanced graphics. An update downloads while
the app is running and takes effect the next time it launches. Leave enough
space for a complete download and the previous version. For a manual check,
open **Enhancements → Check for updates**. Manual downloads can use cellular data.

Compatible personal layers carry forward. If the two packs change the same
files, the app keeps the installed artwork. Back up any personal files before
removing a conflicting pack. You can roll back to the previous installation.
Graphics updates leave saves alone.

Graphics packs are data only. Keep executable code, scripts, shaders,
cartridges and saves out of them. Use trusted, authorized `.json`, `.bin`
and `.png` inputs with the paths and formats required by the compiled package.
Extensions alone cannot establish safety. Inspect packs before import.
Check SHA-256 against an independently trusted value. A revision identifies
a cartridge and a digest checks bytes. Neither proves authorship or permission.
An overlay needs its exact base. Allow space for staging and rollback.

## Dependency notices and redistribution review

Paths below are relative to the local **mGBA 0.10.5** source directory.
The console links `libmgba.a` statically. Building locally and distributing
source, binaries or content are separate decisions.

- **mGBA**. The Copyright section of `README.md` credits Jeffrey Pfau,
  © 2013–2022. `LICENSE` contains Mozilla Public License 2.0. Review §§3.1–3.4
  on covered source, modifications, executable distribution, larger works
  and notices. Preserve applicable notices and tell recipients how to obtain
  the license and the covered source for the version actually shipped.
- **inih**. `src/third-party/inih/LICENSE.txt` credits Ben Hoyt, © 2009,
  under the three-clause BSD terms. Retain the copyright, conditions and
  disclaimer, including in materials accompanying a binary. The upstream
  README lists 2009–2020. Preserve the file's text verbatim.
- **blip_buf**. `src/third-party/blip_buf/blip_buf.c` credits Shay Green,
  © 2003–2009, and states GNU LGPL 2.1 or later.
  `src/third-party/blip_buf/license.txt` contains LGPL 2.1. Review §6 before
  sharing a linked executable, including prominent notice, the license copy,
  modification and reverse-engineering terms, and a way for recipients to
  modify the library and relink. Check that signing and channel terms allow
  the chosen approach.

`CMakeLists.txt` lines 104 and 583 select inih and blip_buf. Lines 1053–1054
name the install copies `res/licenses/inih.txt` and `res/licenses/blip_buf.txt`.
The core script only builds the library. It does not run the install step.
Collect those texts and `LICENSE` with the corresponding attributions for
review. Check the full README inventory, source headers, changes and actual
link inputs for additional obligations. These notes do not replace the texts.

Before sharing anything, establish terms for the app source and each package
and verify rights for every included asset. Review the final archive, notices,
source availability, signing and store rules separately. Keep generated
projects, dependency caches, signing materials, local data and recordings
out of source exports. This guide grants no redistribution rights.

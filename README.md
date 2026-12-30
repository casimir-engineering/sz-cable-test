# SZ Cable Test

A small Mac app that shows what a USB-C cable says it can do, then checks whether it really does it.

<a href="https://github.com/casimir-engineering/sz-cable-test/releases/latest/download/SZCableTest.dmg"><img src="https://img.shields.io/badge/Download%20for%20macOS-Apple%20Silicon-2ea44f?style=for-the-badge&logo=apple&logoColor=white" alt="Download for macOS (Apple Silicon)" height="46"></a>

Apple Silicon · macOS 14+ · Signed and notarized

<img src="docs/screenshot.png" width="360" alt="SZ Cable Test showing a cable that passed at 80 Gb/s">

- **What the cable claims.** Plug it in and see its advertised speed and power, type, length, maker and certification number. Open **Every field the cable can report** for the rest, blank ones included, each with its raw value.
- **What it really does.** Plug both ends into your Mac and press **Start test**. The app sends data from one port to the other and finds the best speed with nothing lost, each way and both ways at once, then checks that the data arrives intact. It takes 1 to 2 minutes.
- **A clear answer.** A colored banner says whether the cable is good, and for what speed.
- **What slowed it down.** A busy or hot Mac, Low Power Mode or battery power can lower the result, so the app measures them too.

The speed test needs a cable that connects as Thunderbolt or USB4, and an administrator's password. It covers data only: the power rating is what the cable claims. During a test the two ports leave your Mac's Thunderbolt network bridge; they go back by themselves once you unplug one end.

## Install

Download `SZCableTest.dmg` with the button above, open it and drag SZ Cable Test onto Applications. Nothing leaves your Mac.

## Command line

The app is also a command-line tool, made to be easy for scripts and AI agents. To call it `sz-cable-test`:

```bash
sudo ln -sf "/Applications/SZ Cable Test.app/Contents/MacOS/sz-cable-test" /usr/local/bin/sz-cable-test
```

- `sz-cable-test list [--all] [--json]` lists the ports and cables; `--all` adds every field.
- `sudo sz-cable-test test [--ports 2,3] [--json] [--quiet]` runs the speed test.
- `sz-cable-test help` has the rest.

`--json` prints one JSON object on standard output, always with every field. A test's progress goes to standard error. The tool never asks for a password: without administrator rights it stops at once with exit status 5. Ctrl-C stops a test safely.

| Exit status of `test` | Meaning |
|---|---|
| 0 | Good cable |
| 1 | A problem with the cable |
| 2 | Wrong command |
| 3 | Can't tell: the Mac was the limit |
| 4 | No cable with both ends in this Mac |
| 5 | No administrator rights |
| 6 | The test did not finish |

## Build

Swift and one C file, no dependencies:

```bash
./build.sh            # build/SZ Cable Test.app, signed for this Mac only
./build.sh --release  # Developer ID signature, notarized app and disk image
```

`make-icon.swift` draws the icon.

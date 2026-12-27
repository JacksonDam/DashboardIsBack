<p align="center"><img src="docs/icon.png" width="128" alt=""></p>

# DashboardIsBack

The Dashboard from Mac OS X Lion, on today's macOS. The original widgets and artwork run unchanged; the app running them is new, native code for Apple silicon and Intel. Flips, slides and fades inside the widgets run at your screen's full refresh rate.

<p align="center"><img src="docs/dashboard.png" width="100%" alt="The Dashboard with its widget bar open. A new Tile Game widget appears in a ripple."></p>

This repository and the app contain none of Apple's files. On first start the app copies them from your own Lion installer.

## Install

You need macOS 10.15 or later, on Apple silicon or Intel. So far it has only been tested on macOS 27 with Apple silicon, where the Intel version ran through Rosetta.

1. Download this repository and run this in its folder:

   ```sh
   ./install.sh
   ```

   It checks what the build needs, offers to install Apple's Command Line Tools if they are missing, builds the app and copies it to your Applications folder. `./install.sh --help` lists its options.

2. Open Dashboard and choose **Download Lion from Apple** (4.7 GB, free). Wait for the download to finish.
3. Choose **Choose Installer…**, or drag the downloaded `InstallMacOSX.dmg` to the window. An “Install Mac OS X Lion” app works too.

Importing takes a few seconds and about 40 MB. Afterwards you can delete the download.

## Use

- Open it with F12 (fn-F12 on most keyboards), from the icon in the menu bar, or by opening the app again.
- Leave it with Escape, the arrow, or by switching Spaces.
- The plus opens the widget bar. Click a widget there or drag it out.
- Hold Option over a widget to see its close box. Hold Shift for slow motion.

## What does not work

- ESPN, Flight Tracker, Movies, Ski Report and Translation: their servers are gone.
- Web Clip.
- Newer macOS puts the Dashboard to the right of the current desktop rather than left.

## Privacy

Everything stays on your Mac, except for what the widgets look up: Weather uses open-meteo.com, Stocks uses Yahoo Finance, and Unit Converter uses frankfurter.dev.

## Build

`./install.sh --build-only` makes `release/Dashboard.app` and installs nothing.

| | |
|---|---|
| `src/Dashboard.m` | the board, the widget bar, the effects and the app |
| `src/Widget.m` | loads a `.wdgt` into a web view |
| `src/Scripting.m` | the `widget` object, and replacements for the widgets' plug-ins |
| `src/Import.m`, `src/Setup.m` | picks the Dashboard's files out of Lion's installer, and the window that asks for it |
| `src/Archive.m` | reads disk images, HFS+ and packages without unpacking them to the disk |
| `src/test.m` | tests in windows that never appear on the screen |
| `data/dashboard.js` | calls that WebKit has dropped since |
| `data/Parsers` | the new data sources |
| `tools/icon.m` | draws the icon |

How it works:

- The Dashboard is a full-screen window, so macOS does the sliding. An invisible window left on the previous Space leads back there.
- In that Space the widget bar lies under everything. Opening it slides the background up, and the widgets it would cover are pushed up by its edge.
- A closed widget is drawn by a small Core Image kernel (`sucked`). The ripple (`DBRing`, `bent`) bends the live board with QuartzCore's private mesh transform; without that class new widgets only fade in.

Tests: `DB_FILES` names a folder of imported files. `--render`, `--board`, `--app`, `--import FROM TO` and `--setup-picture FILE` show nothing. `--space FOLDER` takes over the screen for about 14 seconds, `--space question` for about 9.

## License

The code is available under the [MIT License](LICENSE.md). It does not cover Mac OS X, Dashboard or the widgets, which belong to Apple. This project is not connected to Apple.

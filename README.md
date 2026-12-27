<p align="center"><img src="docs/icon.png" width="128" alt=""></p>

# DashboardIsBack

The Dashboard from Mac OS X Lion, on today's macOS. The original widgets and artwork run unchanged; the app running them is new, native code for Apple silicon. This also supports Intel machines running macOS 10.15 Catalina. All animations run at your screen's full refresh rate.

<p align="center"><img src="docs/dashboard.png" width="100%" alt="The Dashboard with its widget bar open. A new Tile Game widget appears in a ripple."></p>

This repository and the app contain none of Apple's files. On first start the app copies them from your own Lion installer.

## Install

You need macOS 10.15 or later, on Apple silicon or Intel. So far it has only been tested on macOS 27 with Apple silicon, where the Intel version ran through Rosetta.

### Download the app

1. Download [Dashboard.app.zip](https://github.com/JacksonDam/DashboardIsBack/releases/latest/download/Dashboard.app.zip) from the [latest release](https://github.com/JacksonDam/DashboardIsBack/releases/latest), unzip it and move Dashboard to your Applications folder.
2. The app is not yet notarized, so you will need to allow it to run the first time: open it once, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. On macOS 14 and earlier, Control-click the app and choose **Open** instead.

### Or build it yourself

An app that you build on your own Mac opens without that step.

```
git clone https://github.com/JacksonDam/DashboardIsBack.git
cd DashboardIsBack
./install.sh
```

`install.sh` checks what the build needs, offers to install Apple's Command Line Tools if they are missing, builds the app and copies it to your Applications folder. `./install.sh --help` lists its options.

### Import Lion

1. Open Dashboard and choose **Download Lion from Apple** (4.7 GB, free). Wait for the download to finish.
2. Choose **Choose Installer…**, or drag the downloaded `InstallMacOSX.dmg` to the window. An “Install Mac OS X Lion” app works too.

Importing takes a few seconds and about 40 MB of additional storage. Afterwards you can delete the 4.7GB download.

## Use

- Open it with F12 (fn-F12 on most keyboards), from the icon in the menu bar, or by opening the app again.
- Leave it with Escape, the arrow, or by switching Spaces.
- The plus opens the widget bar. Click a widget there or drag it out.
- Hold Option over a widget to see its close box. Hold Shift for slow motion.

## What does not work

- ESPN, Movies, Ski Report and Translation: their servers are gone.
- Web Clip.
- Flight Tracker only knows flights that are in the air or have just landed, and only where a receiver on the ground hears them, so not over the oceans. Its times can be a few minutes off.
- Newer macOS puts the Dashboard to the right of the current desktop rather than left.

## Privacy

Everything stays on your Mac, except for what the widgets look up: Weather uses open-meteo.com, Stocks uses Yahoo Finance, Unit Converter uses frankfurter.dev, and Flight Tracker uses adsb.lol and open-meteo.com.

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

## License

The code is available under the [MIT License](LICENSE.md). It does not cover Mac OS X, Dashboard or the widgets, which belong to Apple. This project is not connected to Apple.

The flight data comes from [adsb.lol](https://www.adsb.lol) and is available under the [Open Database License](https://opendatacommons.org/licenses/odbl/).

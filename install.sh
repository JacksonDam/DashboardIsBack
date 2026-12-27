#!/bin/bash
# Checks what Dashboard needs, builds it from this folder and installs the app.
# The app holds none of Apple's files; it imports them from a Lion installer.
set -euo pipefail

usage() {
    cat <<'TEXT'
Usage: ./install.sh [options]

Checks what the build needs, builds Dashboard.app and copies it to your Applications folder.

  --check        only say what is missing, change nothing
  --build-only   build the app and leave it in release/Dashboard.app
  --to FOLDER    install into FOLDER instead of /Applications
  --help         show this text
TEXT
}

check_only=0 build_only=0 folder=
while [ $# -gt 0 ]; do
    case $1 in
        --check) check_only=1 ;;
        --build-only) build_only=1 ;;
        --to) [ $# -gt 1 ] || { usage >&2; exit 2; }; folder=$2; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

if [ -t 1 ]; then bold=$'\033[1m' green=$'\033[32m' red=$'\033[31m' plain=$'\033[0m'; else bold= green= red= plain=; fi
step() { printf '\n%s%s%s\n' "$bold" "$1" "$plain"; }
good() { printf '  %sok%s       %s\n' "$green" "$plain" "$1"; }
bad()  { printf '  %smissing%s  %s\n' "$red" "$plain" "$1"; missing=1; }
stop() { printf '\n%s%s%s\n' "$red" "$1" "$plain" >&2; exit 1; }

case $folder in ''|/*) ;; *) folder=$PWD/$folder ;; esac
cd "$(dirname "${BASH_SOURCE[0]}")"
[ -f src/Dashboard.m ] || stop "Run install.sh from the DashboardIsBack folder it came in."
missing=0

step "Checking this Mac"
[ "$(uname -s)" = Darwin ] || stop "Dashboard only runs on macOS."
version=$(sw_vers -productVersion)
major=${version%%.*} minor=${version#*.} minor=${minor%%.*}
[ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ] && chip="Apple silicon" || chip="Intel"
if [ "$major" -ge 11 ] || { [ "$major" = 10 ] && [ "$minor" -ge 15 ]; }; then good "macOS $version, $chip"; else bad "macOS 10.15 or later (this Mac has $version)"; fi

free_mb=$(df -m . | awk 'NR==2 {print $4}')
if [ "$free_mb" -ge 100 ]; then good "$((free_mb / 1024)) GB free"; else bad "100 MB of free space (there are $free_mb MB)"; fi

have_tools() { xcode-select -p >/dev/null 2>&1 && xcrun --find clang >/dev/null 2>&1; }
if have_tools; then
    good "Xcode Command Line Tools"
elif [ "$check_only" = 1 ]; then
    bad "Xcode Command Line Tools (install.sh can install them)"
else
    printf '  %smissing%s  Xcode Command Line Tools\n' "$red" "$plain"
    echo "           macOS now asks to install them. Choose Install; this window waits."
    xcode-select --install >/dev/null 2>&1 || true
    waited=0
    until have_tools; do
        sleep 10
        waited=$((waited + 10))
        [ "$waited" -lt 5400 ] || stop "The Command Line Tools are still missing. Install them, then run install.sh again."
    done
    good "Xcode Command Line Tools"
fi

sdk=0
if have_tools; then
    if ! said=$(xcrun clang --version 2>&1); then
        case $said in
            *license*) bad "agreement to Xcode's licence: run  sudo xcodebuild -license accept" ;;
            *) bad "a working clang: $said" ;;
        esac
    fi
    sdk=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo 0)
    case $sdk in
        10.15*|1[1-9]*|[2-9][0-9]*) good "macOS $sdk SDK" ;;
        *) bad "macOS 10.15 SDK or later (found $sdk): update the Command Line Tools in Software Update" ;;
    esac
    xcrun --find codesign >/dev/null 2>&1 || bad "codesign"
fi

[ "$missing" = 0 ] || stop "Something is missing, see above. Nothing was changed."
if [ "$check_only" = 1 ]; then printf '\nEverything is there. Run ./install.sh to build.\n'; exit 0; fi

step "Building"
app=release/Dashboard.app
rm -rf "$app.new"
mkdir -p "$app.new/Contents/MacOS" "$app.new/Contents/Resources"
# The first SDK that knows Apple silicon is the one for macOS 11
case $sdk in 10.*) chips="-arch x86_64" ;; *) chips="-arch arm64 -arch x86_64" ;; esac
frameworks=
for name in Cocoa WebKit CoreText EventKit Contacts CoreServices QuartzCore CoreVideo IOSurface Carbon CoreImage ImageIO; do frameworks="$frameworks -framework $name"; done
if ! xcrun --sdk macosx clang $chips -mmacosx-version-min=10.15 -fobjc-arc -O2 -flto -Wall -Wunguarded-availability -Wno-deprecated-declarations \
    -Wl,-dead_strip -Wl,-x -o "$app.new/Contents/MacOS/Dashboard" src/*.m $frameworks -lcompression -lz -lbz2; then
    rm -rf "$app.new"
    stop "The build failed, see above."
fi
cp src/Info.plist "$app.new/Contents/"
cp -R data/dashboard.js data/Parsers data/Dashboard.icns "$app.new/Contents/Resources/"
xattr -cr "$app.new"
codesign --force -s - "$app.new" 2>/dev/null
codesign --verify --strict "$app.new"
rm -rf "$app"
mv "$app.new" "$app"
good "$app"
if [ "$build_only" = 1 ]; then exit 0; fi

step "Installing"
if [ -z "$folder" ]; then
    folder=/Applications
    [ -w "$folder" ] || folder=$HOME/Applications
fi
mkdir -p "$folder"
to=$folder/Dashboard.app
if [ -e "$to" ]; then
    id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$to/Contents/Info.plist" 2>/dev/null || true)
    [ "$id" = org.dashboardisback.Dashboard ] || stop "$to is something else. Move it away, or use --to FOLDER."
    if pgrep -f "$to/Contents/MacOS/Dashboard" >/dev/null; then stop "Dashboard is open. Quit it from its icon in the menu bar and run install.sh again."; fi
fi
rm -rf "$to.new"
ditto "$app" "$to.new"
rm -rf "$to"
mv "$to.new" "$to"
good "$to"
printf '\nOpen Dashboard. The first time, it asks for your Mac OS X Lion installer, or downloads it from Apple.\n'

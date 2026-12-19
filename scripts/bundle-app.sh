#!/bin/bash
# Builds build/Collie.app (Collie + collied + collie), signed with hardened runtime: identity "Collie Local"
# (scripts/make-signing-cert.sh; override with COLLIE_SIGN_IDENTITY) when present, else ad-hoc. Idempotent.
set -euo pipefail
cd "$(dirname "$0")/.."
# stable identity keeps TCC grants across rebuilds; ad-hoc = new code identity every build
ID="${COLLIE_SIGN_IDENTITY:-Collie Local}"
IDS="$(security find-identity -v -p codesigning || true)"  # variable: grep -q + pipefail can SIGPIPE
if grep -qF "\"$ID\"" <<<"$IDS"; then SIGN="$ID"
else SIGN="-"; echo "warning: no \"$ID\" signing identity (run scripts/make-signing-cert.sh): ad-hoc, TCC grants reset on every rebuild" >&2; fi
# COLLIE_TIMESTAMP=1 (scripts/release.sh): secure timestamp, required by notarization; off by default (needs network)
TS=(); [ "${COLLIE_TIMESTAMP:-}" = 1 ] && TS=(--timestamp)
# one --product per invocation: repeated flags build only the last
# Dependencies at our deployment target too (Package.swift platforms): SwiftPM builds them at their own (gRPC's: macOS 11), and
# then the stdlib's inlined generics they and we both emit (e.g. Clock.sleep(for:)) differ under one weak symbol; the linker mixed
# one module's body with another's async context size, and collied aborted in swift_task_dealloc on every Task.sleep.
TARGET=(-Xswiftc -target -Xswiftc "$(uname -m)-apple-macosx15.0")
# COLLIE_INTERNAL=1 (Package.swift) compiles internal-only code in, for a local bundle; never in a release (COLLIE_VERSION)
if [ -n "${COLLIE_VERSION:-}" ] && [ -n "${COLLIE_INTERNAL:-}" ]; then
  echo "error: COLLIE_INTERNAL is set for a release build (COLLIE_VERSION=$COLLIE_VERSION): internal code never ships" >&2; exit 1
fi
for p in CollieApp collied collie collie-ctty collie-simhid CollieSimScreen CollieEmuScreen; do swift build -c release "${TARGET[@]}" --product "$p"; done
BIN="$(swift build -c release --show-bin-path)"
APP=build/Collie.app
rm -rf "$APP"
# collie/collied live in Helpers/: "Collie" and "collie" collide in MacOS/ on case-insensitive APFS
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/CollieApp" "$APP/Contents/MacOS/Collie"
cp "$BIN/collied" "$BIN/collie" "$BIN/collie-ctty" "$BIN/collie-simhid" "$APP/Contents/Helpers/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# COLLIE_VERSION (scripts/release.sh, from the tag) overrides the version; the plist in git stays untouched
if [ -n "${COLLIE_VERSION:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $COLLIE_VERSION" "$APP/Contents/Info.plist"
  # Sparkle compares CFBundleVersion: it grows with the tag (scripts/ci/build-number.sh)
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(scripts/ci/build-number.sh "$COLLIE_VERSION")" "$APP/Contents/Info.plist"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# "Novidades do Collie" of this version (scripts/release-notes.sh --json from its CHANGELOG section): only a versioned
# build has one, and a version whose section has no Highlights fails here (dev builds keep the app's bundled table)
if [ -n "${COLLIE_VERSION:-}" ]; then scripts/release-notes.sh "$COLLIE_VERSION" --json > "$APP/Contents/Resources/whatsnew.json"; fi
cp Resources/NOTICE-scrcpy "$APP/Contents/Resources/"
# collied finds it at <Helpers>/../Resources/scrcpy-server; without it device panels show an error instead of video
if [ -f vendor/scrcpy-server ]; then cp vendor/scrcpy-server "$APP/Contents/Resources/scrcpy-server"
else echo "warning: vendor/scrcpy-server missing (run scripts/fetch-scrcpy-server.sh): no device video" >&2; fi
# Android accessibility helper (H1, committed APK): collied installs <Helpers>/../Resources/collie-helper.apk; missing = uiautomator only
cp Resources/collie-helper.apk "$APP/Contents/Resources/"
# Bundled fonts: ATSApplicationFontsPath (Info.plist) registers Resources/Fonts; missing = system fonts
cp Resources/NOTICE-fonts "$APP/Contents/Resources/"
if ls vendor/fonts/*.ttf >/dev/null 2>&1; then
  mkdir -p "$APP/Contents/Resources/Fonts"; cp vendor/fonts/*.ttf "$APP/Contents/Resources/Fonts/"
else echo "warning: vendor/fonts missing (run scripts/fetch-fonts.sh): system fonts" >&2; fi
# Design engine: the pin (version, URL, sha256, team) always; collied reads <Helpers>/../Resources/figcraft-engine.json.
# The engine itself (scripts/build-figcraft.sh) only in local builds; COLLIE_BUNDLE_FIGCRAFT=0 (release.sh) skips it.
cp Resources/NOTICE-figcraft Resources/figcraft-engine.json "$APP/Contents/Resources/"
if [ "${COLLIE_BUNDLE_FIGCRAFT:-}" = 0 ]; then echo "note: design engine not bundled (COLLIE_BUNDLE_FIGCRAFT=0): the app downloads it" >&2
elif [ -x vendor/figcraft/bin/figcraft-server ] && [ -f vendor/figcraft/web/index.html ]; then
  mkdir -p "$APP/Contents/Resources/figcraft"
  cp -R vendor/figcraft/bin vendor/figcraft/web vendor/figcraft/licenses "$APP/Contents/Resources/figcraft/"
  # --deep doesn't sign Mach-O under Resources: sign the helpers themselves
  codesign --force -s "$SIGN" --options runtime ${TS[@]+"${TS[@]}"} "$APP/Contents/Resources/figcraft/bin/"*
else echo "note: vendor/figcraft missing: design engine left to download (scripts/build-figcraft.sh embeds it)" >&2; fi
# Diagram editor (scripts/build-drawio.sh): draw.io embed web UI + licence under Resources/drawio/
cp Resources/NOTICE-drawio "$APP/Contents/Resources/"
if [ -f vendor/drawio/web/index.html ]; then
  mkdir -p "$APP/Contents/Resources/drawio/web"
  rsync -a --delete vendor/drawio/web/ "$APP/Contents/Resources/drawio/web/"   # no stale files from an older build
  cp vendor/drawio/LICENSE "$APP/Contents/Resources/drawio/"
else echo "warning: vendor/drawio missing (run scripts/build-drawio.sh): no diagram editor" >&2; fi
# Offline web libraries (scripts/fetch-weblibs.sh): served as collie-lib:// from Resources/weblibs/
cp Resources/NOTICE-weblibs "$APP/Contents/Resources/"
if [ -f vendor/weblibs/manifest.json ]; then
  mkdir -p "$APP/Contents/Resources/weblibs"
  rsync -a --delete vendor/weblibs/ "$APP/Contents/Resources/weblibs/"
elif [ "${COLLIE_ALLOW_NO_WEBLIBS:-}" = 1 ]; then echo "warning: vendor/weblibs missing: pages get no offline libraries" >&2
else echo "error: vendor/weblibs missing (run scripts/fetch-weblibs.sh; COLLIE_ALLOW_NO_WEBLIBS=1 bundles without)" >&2; exit 1; fi
# de-2: the iOS Simulator screen service (IOSurface over XPC). Its own process: a crash in CoreSimulator's private API ends it,
# not the app; missing = iOS panels use the daemon's axe stream-video. Signed before the app, like Sparkle's services.
XPC="$APP/Contents/XPCServices/CollieSimScreen.xpc"
mkdir -p "$XPC/Contents/MacOS"
cp "$BIN/CollieSimScreen" "$XPC/Contents/MacOS/CollieSimScreen"
cp Resources/CollieSimScreen-Info.plist "$XPC/Contents/Info.plist"
codesign --force -s "$SIGN" --options runtime ${TS[@]+"${TS[@]}"} "$XPC"
# de-6b: the Android emulator screen service (its gRPC straight to the panel, raw frames into IOSurfaces over XPC). Its own
# process, like CollieSimScreen; missing = emulator panels use the daemon's gRPC (then scrcpy). Signed before the app.
XPC="$APP/Contents/XPCServices/CollieEmuScreen.xpc"
mkdir -p "$XPC/Contents/MacOS"
cp "$BIN/CollieEmuScreen" "$XPC/Contents/MacOS/CollieEmuScreen"
cp Resources/CollieEmuScreen-Info.plist "$XPC/Contents/Info.plist"
codesign --force -s "$SIGN" --options runtime ${TS[@]+"${TS[@]}"} "$XPC"
# Sparkle (the app's updater): the framework next to the binary, signed inside out (its XPC services and helper app, then the
# framework) before the app, with the same hardened runtime and timestamp the notarization needs
mkdir -p "$APP/Contents/Frameworks"
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"   # keeps the Versions/ symlinks
SPK="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
for x in "$SPK"/XPCServices/*.xpc "$SPK/Updater.app" "$SPK/Autoupdate"; do
  [ -e "$x" ] && codesign --force -s "$SIGN" --options runtime ${TS[@]+"${TS[@]}"} "$x"
done
codesign --force -s "$SIGN" --options runtime ${TS[@]+"${TS[@]}"} "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --deep -s "$SIGN" --options runtime ${TS[@]+"${TS[@]}"} "$APP"
# Local/ad-hoc identities have no Team ID: hardened runtime's library validation then refuses Sparkle.framework at launch
# ("mapping process and mapped file (non-platform) have different Team IDs"). Developer ID shares one team: untouched.
if [[ "$SIGN" != "Developer ID Application:"* ]]; then
  ENT="$(mktemp)"; trap 'rm -f "$ENT"' EXIT
  printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
    '<plist version="1.0"><dict><key>com.apple.security.cs.disable-library-validation</key><true/></dict></plist>' > "$ENT"
  codesign --force -s "$SIGN" --options runtime --entitlements "$ENT" ${TS[@]+"${TS[@]}"} "$APP"
fi
codesign -v "$APP"
echo "ok: $APP"
echo "Instalar: copie $APP para /Applications antes do primeiro uso (collied iniciado pelo launchd a partir de ~/Documents, ~/Desktop ou ~/Downloads trava no TCC)."

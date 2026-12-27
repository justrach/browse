#!/bin/bash
# Assembles a double-clickable .app around the SwiftPM binary — and, when
# asked, the disk image people install it from and the ZIP the updater
# fetches.
#
#   ./build.sh                 debug-free release build, ad-hoc signed: runs here
#   ./build.sh release dmg     + branded DMG, ZIP and appcast.json
#   ./build.sh release ship    + both notarised, the DMG stapled
#   SEARCH_PREBUILT_APP=/path/to/browse.app SEARCH_PREBUILT_METADATA=/path/to/metadata.json \
#     ./build.sh release ship
#                               package an already-built CI app without SwiftPM
#
# Same shape as the one next door: SwiftPM builds the executable, and a macOS
# app bundle is just a folder with a plist and the binary in the right place.
#
# The three files keep the same names from release to release, so the site
# links to them once and the updater reads one address forever. ./publish.sh
# copies them into the site.
#
# "dmg" lays the disk image's window out with dmgbuild, installed into .build
# on first use (Python 3 and a network, once).
#
# What "ship" needs, once:
#   - a Developer ID Application certificate in the login keychain
#     (SEARCH_SIGN_IDENTITY names it; otherwise the first one found is used)
#   - a notarytool profile: xcrun notarytool store-credentials "search"
#     (SEARCH_NOTARY_PROFILE names it; default "search")
#   - nothing else: the appcast names this VERSION's GitHub release, which
#     ./publish.sh github makes. SEARCH_DOWNLOAD_URL names another https
#     folder instead. No upstream release address is used by this fork.
#
# NOTES.md, next to this script, is what's new: newest release first, one
# paragraph each. The first paragraph goes into the appcast, and from there
# under the version line in Settings.
set -euo pipefail

cd "$(dirname "$0")"
CONFIG="${1:-release}"
STEP="${2:-app}"
UNIVERSAL="${SEARCH_UNIVERSAL:-$( [ "$STEP" = "dmg" ] || [ "$STEP" = "ship" ] && echo 1 || echo 0 )}"
NAME="browse"
SLUG="browse"
APP="build/$NAME.app"
VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD=""
# The oldest macOS this runs on — in the plist, and in the appcast so an
# older Mac is not handed a build it can't open.
MINIMUM="14.0"

if [ -n "${SEARCH_PREBUILT_APP:-}" ]; then
  [ "$CONFIG" = "release" ] || { echo "a prebuilt app requires release configuration" >&2; exit 1; }
  [ -d "$SEARCH_PREBUILT_APP" ] || { echo "prebuilt app is missing: $SEARCH_PREBUILT_APP" >&2; exit 1; }
  SOURCE="$(cd "$SEARCH_PREBUILT_APP" && pwd -P)"
  mkdir -p build
  DEST="$(cd build && pwd -P)/$NAME.app"
  python3 - "$SOURCE" "$DEST" <<'PY'
import os, sys
source, dest = sys.argv[1:]
if os.path.commonpath((source, dest)) in (source, dest):
    sys.exit("prebuilt app must be outside build/browse.app")
PY
  PLIST="$SOURCE/Contents/Info.plist"
  [ -f "$PLIST" ] || { echo "prebuilt app has no Info.plist" >&2; exit 1; }
  [ "$(plutil -extract CFBundleIdentifier raw -o - "$PLIST")" = "com.codegraff.search" ] \
    || { echo "prebuilt app has the wrong bundle identifier" >&2; exit 1; }
  [ "$(plutil -extract CFBundleShortVersionString raw -o - "$PLIST")" = "$VERSION" ] \
    || { echo "prebuilt app version does not match VERSION ($VERSION)" >&2; exit 1; }
  [ "$(plutil -extract CFBundleExecutable raw -o - "$PLIST")" = "Browse" ] \
    || { echo "prebuilt app has the wrong executable" >&2; exit 1; }
  [ -x "$SOURCE/Contents/MacOS/Browse" ] \
    || { echo "prebuilt app has no executable Browse" >&2; exit 1; }
  BUILD="$(plutil -extract CFBundleVersion raw -o - "$PLIST")"
  [[ "$BUILD" =~ ^[0-9]+$ ]] || { echo "prebuilt app has an invalid build number" >&2; exit 1; }
  MINIMUM="$(plutil -extract LSMinimumSystemVersion raw -o - "$PLIST")"
  [[ "$MINIMUM" =~ ^[0-9]+\.[0-9]+$ ]] || { echo "prebuilt app has an invalid minimum macOS version" >&2; exit 1; }
  [ -f "${SEARCH_PREBUILT_METADATA:-}" ] \
    || { echo "prebuilt app requires CI metadata.json" >&2; exit 1; }
  TAG_COMMIT="$(git rev-parse -q --verify "refs/tags/v$VERSION^{commit}")" \
    || { echo "v$VERSION is not a local tag" >&2; exit 1; }
  [ "$TAG_COMMIT" = "$(git rev-parse HEAD)" ] \
    || { echo "check out the exact v$VERSION commit before packaging" >&2; exit 1; }
  python3 - "$SEARCH_PREBUILT_METADATA" "$SOURCE" "$VERSION" "$BUILD" "$TAG_COMMIT" <<'PY'
import hashlib, json, sys
metadata_path, app, version, build, commit = sys.argv[1:]
with open(metadata_path) as source:
    metadata = json.load(source)
with open(f"{app}/Contents/MacOS/Browse", "rb") as source:
    executable_sha256 = hashlib.sha256(source.read()).hexdigest()
if (metadata.get("source_commit") != commit
        or metadata.get("tag") != f"v{version}"
        or metadata.get("version") != version
        or str(metadata.get("build")) != build
        or metadata.get("bundle_id") != "com.codegraff.search"
        or metadata.get("executable_sha256") != executable_sha256):
    sys.exit("prebuilt app does not match the CI tag, build and executable")
PY
  codesign --verify --deep --strict "$SOURCE" \
    || { echo "prebuilt app has an invalid signature" >&2; exit 1; }
  rm -rf "$APP"
  ditto "$SOURCE" "$APP"
else
  # A build number that only ever goes up, so the updater can tell newer
  # builds from older ones without parsing version strings.
  BUILD="$(date +%Y%m%d%H%M)"
  SWIFT_FLAGS=(-c "$CONFIG")
  if [ "$CONFIG" = "release" ]; then
    SWIFT_FLAGS+=(-Xswiftc -Osize -Xlinker -dead_strip)
  fi

  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

  if [ "$UNIVERSAL" = "1" ]; then
    ARM_SCRATCH=".build/universal-arm64"
    X86_SCRATCH=".build/universal-x86_64"
    swift build "${SWIFT_FLAGS[@]}" --triple arm64-apple-macosx --scratch-path "$ARM_SCRATCH"
    swift build "${SWIFT_FLAGS[@]}" --triple x86_64-apple-macosx --scratch-path "$X86_SCRATCH"
    ARM_DIR="$(swift build "${SWIFT_FLAGS[@]}" --triple arm64-apple-macosx --scratch-path "$ARM_SCRATCH" --show-bin-path)"
    X86_DIR="$(swift build "${SWIFT_FLAGS[@]}" --triple x86_64-apple-macosx --scratch-path "$X86_SCRATCH" --show-bin-path)"
    lipo -create "$ARM_DIR/Browse" "$X86_DIR/Browse" -output "$APP/Contents/MacOS/Browse"
    if [ -x "$ARM_DIR/browse-mcp" ] && [ -x "$X86_DIR/browse-mcp" ]; then
      lipo -create "$ARM_DIR/browse-mcp" "$X86_DIR/browse-mcp" -output "$APP/Contents/MacOS/browse-mcp"
    fi
    DSYM_TARGET="$APP/Contents/MacOS/Browse"
  else
    swift build "${SWIFT_FLAGS[@]}"
    BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" --show-bin-path)"
    BINARY="$BIN_DIR/Browse"
    MCP_BINARY="$BIN_DIR/browse-mcp"
    cp "$BINARY" "$APP/Contents/MacOS/Browse"
    if [ -x "$MCP_BINARY" ]; then cp "$MCP_BINARY" "$APP/Contents/MacOS/browse-mcp"; fi
    DSYM_TARGET="$BINARY"
  fi
  cp LICENSE "$APP/Contents/Resources/"
  cp docs/legal/upstream-mit.txt "$APP/Contents/Resources/LICENSE.MIT"

# Symbols stay out of the app. The linker leaves every function's name and a
# map back to the source in the binary — more than half of what the app weighs,
# and nothing the app reads while it runs. They are kept beside the build
# instead, as a dSYM that turns addresses in a crash report back into names
# (Console, or atos -o "build/browse.app.dSYM/Contents/Resources/DWARF/Browse").
if [ "$CONFIG" = "release" ]; then
  rm -rf "$APP.dSYM"
  dsymutil "$DSYM_TARGET" -o "$APP.dSYM" 2>/dev/null || echo "no dSYM this time" >&2
  strip "$APP/Contents/MacOS/Browse"
  if [ -f "$APP/Contents/MacOS/browse-mcp" ]; then strip "$APP/Contents/MacOS/browse-mcp"; fi
fi

# Build the macOS icon from the mark used in the app — browse's own, the
# same as the website's: two pages and the sun between them.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
SOURCE_ICON="Icon/browse.png"
[ -f "$SOURCE_ICON" ] || { echo "missing $SOURCE_ICON" >&2; exit 1; }
for POINTS in 16 32 128 256 512; do
  for SCALE in 1 2; do
    PIXELS=$((POINTS * SCALE))
    SUFFIX=""
    [ "$SCALE" -eq 2 ] && SUFFIX="@2x"
    sips -s format png -z "$PIXELS" "$PIXELS" "$SOURCE_ICON" \
      --out "$ICONSET/icon_${POINTS}x${POINTS}${SUFFIX}.png" >/dev/null
  done
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
sips -s format png -z 256 256 "$SOURCE_ICON" --out "$APP/Contents/Resources/BrandMark.png" >/dev/null
cp Icon/Sun.png "$APP/Contents/Resources/Sun.png"
mkdir -p "$APP/Contents/Resources/PreviewFavicons"
cp Assets/PreviewFavicons/*.png "$APP/Contents/Resources/PreviewFavicons/"
mkdir -p "$APP/Contents/Resources/ProviderMarks"
cp Assets/ProviderMarks/*.png Assets/ProviderMarks/LICENSE "$APP/Contents/Resources/ProviderMarks/"
mkdir -p "$APP/Contents/Resources/Guides"
cp Resources/Guides/*.json "$APP/Contents/Resources/Guides/"
# The ad blocker's lists, as ./shield-lists last made them.
mkdir -p "$APP/Contents/Resources/Shield"
cp Assets/Shield/*.json.xz Assets/Shield/version Assets/Shield/NOTICE "$APP/Contents/Resources/Shield/"
rm -rf "$ICONSET"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>Browse</string>
  <key>CFBundleIdentifier</key><string>com.codegraff.search</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>$MINIMUM</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHumanReadableCopyright</key><string>A CodeGraff product. AGPL-3.0; license notices in the app bundle.</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Owning http and https is what sends a link clicked in Mail here.
       Appearing in Desktop & Dock → Default web browser also needs the
       XHTML document type below. -->
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>Web address</string>
      <key>CFBundleURLSchemes</key>
      <array><string>http</string><string>https</string></array>
    </dict>
    <dict>
      <key>CFBundleURLName</key><string>browse command</string>
      <key>CFBundleURLSchemes</key>
      <array><string>browse</string></array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Web page</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSItemContentTypes</key>
      <array><string>public.html</string><string>com.apple.web-internet-location</string></array>
    </dict>
    <!-- macOS only lists an app under Desktop & Dock → Default web browser
         when it claims public.xhtml as well as public.html. http and https
         alone, which Search already had, are not enough. -->
    <dict>
      <key>CFBundleTypeName</key><string>XHTML page</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSItemContentTypes</key>
      <array><string>public.xhtml</string></array>
    </dict>
  </array>
  <!-- A browser goes wherever it is pointed, including at http sites and at
       whatever is running on localhost. -->
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
  <!-- A browser is asked for these by the pages it shows, not by itself. macOS
       still wants a sentence to put in its own prompt, and touching the APIs
       without one is a crash rather than a refusal. -->
  <key>NSCameraUsageDescription</key>
  <string>Websites you visit can ask to use your camera. browse asks you the first time each site does and keeps your answer; Settings › Privacy forgets them.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>Use your microphone to dictate a draft on this Mac with CodeGraff. Websites can also request microphone access separately. Manage site permissions in Settings › Privacy.</string>
  <key>NSPhotoLibraryAddUsageDescription</key>
  <string>browse adds the pictures you choose with Add Image to Photos to your library. It can't see or read anything already there.</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>Files you download are saved to your Downloads folder.</string>
  <key>NSUserActivityTypes</key>
  <array><string>NSUserActivityTypeBrowsingWeb</string></array>
</dict>
</plist>
PLIST
plutil -insert BrowseReleaseName -string "$(cat RELEASE_NAME)" "$APP/Contents/Info.plist"
fi

# Signing. A Developer ID certificate, when there is one, with the hardened
# runtime Gatekeeper insists on for anything notarised; otherwise ad-hoc,
# which is enough for the app to run on the machine that built it — and
# which the updater refuses to swap anything in under.
IDENTITY="${SEARCH_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
  | grep -o '"Developer ID Application: [^"]*"' | head -1 | tr -d '"' || true)}"
# Passkeys need an entitlement Apple grants to browsers on request, and a
# Developer ID provisioning profile that carries it. With the profile next to
# this script, both go in; without it, the app is signed as before, because
# a restricted entitlement with no profile behind it is an app that won't open.
ENTITLEMENTS="Browse.entitlements"
# A passkey profile must match this bundle identifier. A profile for another
# app cannot be reused here, and one that doesn't carry the passkey
# entitlement would sign an app that can't use it — both are refused, and the
# app is signed without passkeys, as before.
PROFILE="${SEARCH_PROVISION_PROFILE:-browse.provisionprofile}"
rm -f "$APP/Contents/embedded.provisionprofile"
if [ -n "$IDENTITY" ] && [ -f "$PROFILE" ]; then
  DECODED="$(security cms -D -i "$PROFILE" 2>/dev/null || true)"
  APPID="$(printf '%s' "$DECODED" | plutil -extract 'Entitlements.com\.apple\.application-identifier' raw -o - - 2>/dev/null || true)"
  PASSKEYS="$(printf '%s' "$DECODED" | plutil -extract 'Entitlements.com\.apple\.developer\.web-browser\.public-key-credential' raw -o - - 2>/dev/null || true)"
  if [ "$APPID" = "WWP9DLJ27P.com.codegraff.search" ] && [ "$PASSKEYS" = "true" ]; then
    cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
    ENTITLEMENTS="Browse.passkeys.entitlements"
    echo "passkeys: $PROFILE embedded"
    PROFILE_PLIST="$(mktemp -t browse-profile)"
    printf '%s' "$DECODED" > "$PROFILE_PLIST"
    profile_has() { /usr/libexec/PlistBuddy -c "Print :Entitlements:$1" "$PROFILE_PLIST" >/dev/null 2>&1; }
    if /usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.developer.icloud-container-identifiers" "$PROFILE_PLIST" 2>/dev/null \
        | grep -q "iCloud.com.codegraff.search"; then
      ENTITLEMENTS="build/Browse.icloud.entitlements"
      mkdir -p build
      cp "Browse.icloud.entitlements" "$ENTITLEMENTS"
      for key in com.apple.developer.icloud-container-environment com.apple.developer.aps-environment; do
        profile_has "$key" || /usr/libexec/PlistBuddy -c "Delete :$key" "$ENTITLEMENTS" >/dev/null
      done
      echo "iCloud: $PROFILE carries iCloud.com.codegraff.search, Sync with iCloud enabled"
    else
      echo "iCloud: $PROFILE has no iCloud container — built with passkeys (add iCloud.com.codegraff.search to profile to enable CloudKit)"
    fi
    rm -f "$PROFILE_PLIST"
  else
    echo "note: $PROFILE isn't a Developer ID profile for com.codegraff.search with passkeys (app id: ${APPID:-none}, passkeys: ${PASSKEYS:-no}) — signing without passkeys" >&2
  fi
fi
if [ -n "$IDENTITY" ]; then
  # Sign helper CLI tools first with hardened runtime alone — restricted app
  # entitlements (like passkeys) apply only to the main browser executable.
  if [ -f "$APP/Contents/MacOS/browse-mcp" ]; then
    codesign --force --timestamp --options runtime \
      --sign "$IDENTITY" "$APP/Contents/MacOS/browse-mcp"
  fi
  codesign --force --timestamp --options runtime \
    --entitlements "$ENTITLEMENTS" \
    --sign "$IDENTITY" "$APP"
  echo "signed as: $IDENTITY"
else
  # A build that cannot sign at all is not a build: `|| true` here let one
  # through as though it had finished, leaving a bundle that would not open.
  # set -e stops it now, with codesign's own words above.
  if [ -f "$APP/Contents/MacOS/browse-mcp" ]; then
    codesign --force --sign - "$APP/Contents/MacOS/browse-mcp"
  fi
  codesign --force --sign - "$APP"
  [ "$STEP" != "app" ] && echo "no Developer ID certificate found — the DMG will only open on this Mac" >&2
fi

echo "built: $APP ($VERSION, build $BUILD)"
[ "$STEP" = "app" ] && exit 0

# The disk image: the app beside a shortcut to Applications, on a white
# window with an arrow between them — drawn by Installer/background.swift and
# laid out by Installer/dmg.py through dmgbuild, which writes the Finder's
# layout file itself, so no Finder is scripted and no window opens mid-build.
# dmgbuild is installed into .build the first time, and needs Python 3 and a
# network then; without it the image is the plain one it always was.
DMG="build/$SLUG.dmg"
ART="build/installer"
rm -rf "$ART" "$DMG"
DMGBUILD=".build/dmgbuild/bin/dmgbuild"
if [ ! -x "$DMGBUILD" ]; then
  { python3 -m venv .build/dmgbuild && .build/dmgbuild/bin/pip install --quiet "dmgbuild==1.6.7"; } >/dev/null 2>&1 || true
fi
if [ -x "$DMGBUILD" ] \
  && swift Installer/background.swift "$ART" >/dev/null \
  && tiffutil -cathidpicheck "$ART/background.png" "$ART/background@2x.png" -out "$ART/background.tiff" >/dev/null 2>&1
then
  "$DMGBUILD" -s Installer/dmg.py \
    -D app="$APP" -D background="$ART/background.tiff" -D icon="$APP/Contents/Resources/AppIcon.icns" \
    "$NAME" "$DMG" >/dev/null
else
  echo "note: no dmgbuild — a plain disk image, without its window laid out" >&2
  STAGE="build/dmg"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO -quiet "$DMG"
  rm -rf "$STAGE"
fi
rm -rf "$ART"
[ -n "$IDENTITY" ] && codesign --force --timestamp --sign "$IDENTITY" "$DMG"
echo "packed: $DMG"

# The ZIP is what the updater fetches, and its hash is what the updater
# checks before opening it.
ZIP="build/$SLUG.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo "packed: $ZIP"

# What the updater reads. The first paragraph of NOTES.md, with the two
# characters JSON minds escaped, is the line under the version in Settings.
# By default, the GitHub release ./publish.sh github makes for this VERSION —
# the feed the app reads is that release's appcast.json.
BASE="${SEARCH_DOWNLOAD_URL:-https://github.com/justrach/browse/releases/download/v$VERSION}"
BASE="${BASE%/}"
NOTES=""
if [ -f NOTES.md ]; then
  NOTES="$(awk 'NF { printf "%s%s", (n++ ? " " : ""), $0; next } n { exit }' NOTES.md \
    | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"
fi
# The oldest WebKit build, per macOS, that has every security fix that
# matters (WebKitCheck.swift); ./webkit-floor raises one on the live release.
WEBKIT="$(python3 -c 'import json,sys; print(json.dumps(json.load(open("webkit-floor.json"))))' 2>/dev/null || echo '{}')"
if [ -n "$BASE" ]; then
cat > build/appcast.json <<JSON
{
  "version": "$VERSION",
  "build": $BUILD,
  "url": "$BASE/$SLUG.zip",
  "dmg": "$BASE/$SLUG.dmg",
  "sha256": "$SHA",
  "notes": "$NOTES",
  "minimumSystemVersion": "$MINIMUM",
  "webkit": $WEBKIT
}
JSON
  echo "wrote: build/appcast.json ($VERSION, build $BUILD)"
else
  rm -f build/appcast.json
  echo "no appcast: set SEARCH_DOWNLOAD_URL for a fork-owned release feed"
fi
[ "$STEP" = "dmg" ] && exit 0

# Notarisation: Apple looks both over. The ticket is stapled to the image,
# so it opens on a Mac that has never seen this app and is offline; the ZIP
# is fetched by an app that already trusts it, and is left as hashed.
[ -z "$IDENTITY" ] && { echo "can't ship without a Developer ID certificate" >&2; exit 1; }
# CI keeps its notary profile in a keychain of its own (SEARCH_NOTARY_KEYCHAIN).
NOTARY=(--keychain-profile "${SEARCH_NOTARY_PROFILE:-search}")
[ -n "${SEARCH_NOTARY_KEYCHAIN:-}" ] && NOTARY+=(--keychain "$SEARCH_NOTARY_KEYCHAIN")
for FILE in "$DMG" "$ZIP"; do
  # notarytool waits, and then exits 0 whatever Apple decided — so the
  # answer is read, and anything but Accepted stops here.
  OUT="$(xcrun notarytool submit "$FILE" "${NOTARY[@]}" --wait 2>&1)" || { echo "$OUT" >&2; exit 1; }
  echo "$OUT"
  echo "$OUT" | grep -q "status: Accepted" || { echo "Apple didn't accept $FILE" >&2; exit 1; }
done
xcrun stapler staple "$DMG"
echo "shipped: $DMG, $ZIP and build/appcast.json — ./publish.sh github puts them in a release"

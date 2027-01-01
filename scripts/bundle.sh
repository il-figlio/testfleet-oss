#!/bin/zsh
# Puts a built TestFleet into an app bundle, unsigned.
# Usage: scripts/bundle.sh <debug|release> <path/to/TestFleet.app> [bundle id]
# BIN names another folder for the two built programs.
set -euo pipefail
cd "$(dirname "$0")/.."
config="$1" app="$2" bundle_id="${3:-local.testfleet}"
bin="${BIN:-.build/$config}" version="$(<VERSION)"
# macOS wants a number that only goes up, so 0.2.1 becomes 201.
IFS=. read -r major minor patch <<< "$version"
build=$((major * 10000 + minor * 100 + patch))

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/TestFleet" "$app/Contents/MacOS/TestFleet"
cp "$bin/testfleet-cli" "$app/Contents/MacOS/testfleet-cli"

if [[ -x "$bin/collect-apple" ]]; then cp "$bin/collect-apple" "$app/Contents/MacOS/collect-apple"; fi
if [[ -x "$bin/beta-manager" ]]; then
  cp "$bin/beta-manager" "$app/Contents/MacOS/beta-manager"
fi
remote="$app/Contents/Resources/Remote"
mkdir -p "$remote"
for f in Remote/*.{py,js,mjs,html,css,png,webmanifest,swift} Remote/testfleet; do
  case "$f" in *.test.mjs|*/test_*.py) continue ;; esac
  cp "$f" "$remote/"
done

# The asset compiler can reuse a different project's working directory.
# Keep both paths absolute and print diagnostics if the tool fails.
resources="${app:A}/Contents/Resources"
if ! diagnostics="$(xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$resources" \
  --app-icon AppIcon --platform macosx --minimum-deployment-target 15.0 \
  --output-partial-info-plist /dev/null)"; then
  print -u2 -- "$diagnostics"
  exit 1
fi
[[ -s "$resources/AppIcon.icns" && -s "$resources/Assets.car" ]] || { print -u2 "Missing Mac icon assets"; exit 1; }

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>TestFleet</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIconName</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleName</key><string>TestFleet</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict></plist>
PLIST

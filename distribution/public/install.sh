#!/bin/bash
# TestFleet 0.8.4 · Build a pinned public revision on this Mac.
# Keep the body inside a function so a truncated pipe cannot start an install.
install_testfleet() (
  set -euo pipefail
  umask 077
  revision=593c1fcb2b2f88aa7f0da938f0502cc777e09170
  digest=62d4200a1f076aeee6e49b8066bfef9a771254c95c9162b9b42ce74c7a7cf613
  root="${TESTFLEET_INSTALL_ROOT:-$HOME}"
  app="$root/Applications/TestFleet.app"
  cli="$root/.local/bin/testfleet"
  fail() { printf 'TestFleet: %s\n' "$*" >&2; exit 1; }
  [[ "$(uname -s)" == Darwin ]] || fail 'Requires macOS.'
  [[ "$root" == /* && "$root" != / ]] || fail 'Use an absolute installation directory.'
  [[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ]] || fail 'Requires macOS 15 or newer.'
  xcodebuild -version >/dev/null || fail 'Install and open Xcode first.'
  if [[ "$root" == "$HOME" && ( -e /Applications/TestFleet.app || -L /Applications/TestFleet.app ) ]]; then
    fail 'Found /Applications/TestFleet.app. Leaving it and the CLI unchanged.'
  fi
  for path in "$app" "$cli"; do
    [[ ! -e "$path" && ! -L "$path" ]] || fail "Already present: $path. Nothing replaced."
  done
  mkdir -p "$root/Applications" "$root/.local/bin"
  stage="$(mktemp -d "$root/Applications/.testfleet.XXXXXXXX")"
  trap 'rm -r -- "$stage"' EXIT
  echo 'Downloading TestFleet 0.8.4 from GitHub…'
  curl --proto '=https' --proto-redir '=https' --retry 2 -fsSL \
    "https://codeload.github.com/il-figlio/testfleet-oss/tar.gz/$revision" -o "$stage/source.tgz"
  cd "$stage"
  printf '%s  source.tgz\n' "$digest" | shasum -a 256 -c - || fail 'Download checksum mismatch.'
  tar -xzf source.tgz
  cd "testfleet-oss-$revision"
  export SDKROOT=macosx
  swift build -c release --jobs 4
  scripts/bundle.sh release "$stage/TestFleet.app"
  codesign --force --deep --sign - "$stage/TestFleet.app"
  codesign --verify --deep --strict "$stage/TestFleet.app"
  [[ -x "$stage/TestFleet.app/Contents/MacOS/testfleet-cli" ]] || fail 'CLI missing.'
  cd "$root"
  mv -n "$stage/TestFleet.app" "$app"
  [[ ! -e "$stage/TestFleet.app" ]] || fail 'Destination changed during build.'
  ln -s "$app/Contents/MacOS/testfleet-cli" "$cli"
  printf 'Installed %s\nTry "%s" --help\n' "$app" "$cli"
  case ":$PATH:" in *":$root/.local/bin:"*) ;; *) printf 'Add %s/.local/bin to your PATH to use testfleet.\n' "$root";; esac
)
install_testfleet

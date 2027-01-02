# TestFleet

[Website](https://testfleet.roguelitelabs.xyz/) · [Preview options review](docs/preview-options.md)

TestFleet tracks iOS builds from a Git commit to a specific TestFlight audience. Find the archive on your Mac, check which changes it includes and verify that Apple gave access to the tester you selected.

![TestFleet running tests for Fieldnote 1.3.0 on macOS](docs/testing.png)

## A build in context

Fieldnote is a fictional trail recorder. These captures come from the Mac app running with sample data.

**Find the archive.** Select a project in Apps on this Mac to compare its branch, local edits and build history. Here build 82 is a dry run. Its presence on disk says nothing about TestFlight availability.

![Studio Mac showing the Fieldnote checkout and its local archives](docs/welcome-builds.png)

**Review the candidate.** Five commits separate this build from the previous upload. Check the source revision and intended tester group before signing.

![Fieldnote’s five commits and estimated release steps](docs/ready.png)

## Requirements

- macOS 15 or later
- Full Xcode with Swift 6. The public build was tested with Xcode 27.2.
- Node.js 18 or later and Python 3 for inventory commands and MCP

For an owner-only release, prepare the following.

- an iOS project pushed to a Git remote named `origin`
- a signing team, an app record and an App Store Connect API key
- an internal TestFlight group containing only you
- an owner file at `~/.config/testfleet/owner.json`

XcodeGen, the GitHub CLI, Tailscale and Peach are needed only for the features that use them.

## Install on a Mac

With Xcode installed and opened once, run the following in Terminal.

```sh
curl -fsSL https://testfleet.roguelitelabs.xyz/install.sh | bash
```

[Inspect the installer](distribution/public/install.sh) before running it. It checks the public 0.8.4 source archive against a pinned SHA-256 digest, builds locally and ad hoc signs the app. It installs `~/Applications/TestFleet.app` and `~/.local/bin/testfleet` without sudo. Add `~/.local/bin` to your PATH if needed. Existing app installations and destination links are left alone.

## Safe first steps

**1. Scan a folder**

```sh
git clone https://github.com/il-figlio/testfleet-oss.git
cd testfleet-oss
Remote/testfleet discover --root "$HOME/Code"
```

Replace `$HOME/Code` with a folder containing your projects. The scan is local and runs no builds or project scripts. TestFleet records each command in `~/.local/state/testfleet`.

**2. Try the demo**

```sh
export SDKROOT=macosx
swift build
TESTFLEET_DEMO=ready .build/debug/TestFleet
```

**3. Optional system-wide install from a checkout**

```sh
./install.sh
```

This replaces `/Applications/TestFleet.app` with an ad hoc signed build. It also links `testfleet` into `/opt/homebrew/bin` when that folder is writable.

**4. Check a project**

```sh
testfleet repo check ~/Code/MyApp
```

This lists what is missing before a first release. It contacts Apple if you have already added a key.

## Releasing

Before shipping, create `~/.config/testfleet/owner.json` outside the app repository. Replace both placeholders using the App Store Connect issuer ID and your beta tester resource ID. The tester ID is different from your email address. Verify the internal group contains just that tester.

```json
{
  "issuer": "YOUR_ISSUER_ID",
  "tester": "YOUR_BETA_TESTER_RESOURCE_ID"
}
```

Keep the file private and restrict its permissions with `chmod 600 ~/.config/testfleet/owner.json`.


| Command | Effect |
| --- | --- |
| `testfleet repo add PATH` | Registers the app and writes `release.json` if needed |
| `testfleet doctor APP` | Fetches Git and checks App Store Connect |
| `testfleet dry-run APP` | Tests, archives and exports locally with no upload or push |
| `testfleet ship APP --owner-only` | Prepares a proposal for review and starts nothing |
| `testfleet ship APP` | **Runs a live release** |

The default finish step pushes a commit containing the updated build number to the configured branch. Set `afterShip` in `release.json` to `pullRequest`, `tag` or `nothing` to change that.

Test commands and hooks run as your user, so use TestFleet only with repos you trust. A dry run still signs in to Apple and lets Xcode update provisioning.

### When a build fails

In this demo, the archive stopped because the provisioning profile lacked an App Group. TestFleet shows which capability to check before retrying.

![Fieldnote archive failure with App Group repair steps](docs/failed.png)

## Agents

`testfleet mcp` starts a stdio server that exposes inventory metadata. Add `--app ID` to limit it to one app, or `--plans` to include review instructions. Its tools cannot start builds or approve releases.

## Peach previews

Peach previews are optional and require the `peach` CLI. Setup uploads nothing.

```sh
python3 Remote/install-peach.py ~/Code/MyApp MyApp.xcodeproj --expect "Welcome"
python3 Remote/peach.py --upload FULL_COMMIT_SHA
```

The second command builds that commit, uploads the app to Peach Cloud and uses cloud minutes. Review the commit first. The check covers the first screen only.

## Limits

- The owner-only release flow checks for one pinned internal tester. Manage any wider distribution separately.
- No setup command creates `owner.json` yet. `doctor APP`, `dry-run` and `ship` fail without it.
- API keys are stored as files in `~/.appstoreconnect/testfleet`, readable only by your user. They are not in Keychain.
- Inventory can be stale or incomplete because it uses cached data and capped scans.
- The local installer uses ad hoc signing without notarization.

## Reproduce the screenshots

Run the debug executable on a Mac with a graphical session. Each scene uses sample data and exits after saving its window. The inventory fixture avoids reading project folders.

```sh
swift build
for scene in welcome-builds testing ready failed; do
  case "$scene" in welcome-builds|testing) mode=dark ;; *) mode=light ;; esac
  TESTFLEET_DEMO="$scene" TESTFLEET_APPEARANCE="$mode" TESTFLEET_WIDTH=1120 \
    TESTFLEET_SNAPSHOT="$PWD/docs/$scene.png" .build/debug/TestFleet
done
```

## Contributing

See [the contributor guide](CONTRIBUTING.md) for focused checks and sample data. Run the Swift tests from the repository root.

```sh
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=tag.gpgSign GIT_CONFIG_VALUE_0=false swift test
```

The variables turn off Git tag signing for this command only.

## Credit and license

TestFleet is available under the [MIT License](LICENSE). See [attribution](ATTRIBUTION.md) for upstream credits.

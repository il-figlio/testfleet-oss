# Contributing to TestFleet

Thanks for helping. TestFleet builds and ships real apps, so contributions need to be easy to review and safe to test on any machine.

## Keep pull requests small

- Make one change per pull request. Send refactors, formatting and renames separately from behavior changes.
- Open an issue before starting a large feature or a change to how releases work.
- Add a test with each bug fix that fails before the fix and passes after it.
- Match the style of the file you are editing.
- Explain any new dependency in the description. The Swift package currently has no external dependencies.
- Leave `VERSION` alone unless a maintainer asks you to change it.

In the description, say what changed, why, and which test commands you ran. Mention anything you could not test. Include a screenshot for visible interface changes, using synthetic data.

## Set up

You need macOS 15 or later and an Xcode with Swift 6 or later. The web and remote tools in `Remote/` also need Node.js 18 or later and Python 3.

```bash
export SDKROOT=macosx
swift build
```

Setting `SDKROOT` avoids a fallback to a broken Command Line Tools SDK.

`swift build` is enough for most work. `install.sh` writes to `/Applications/TestFleet.app`, signs it ad hoc and may link `testfleet` into `/opt/homebrew/bin`. Run it only when you want to update your installed copy.

## Run the tests

Run the suites that cover your change from the repository root.

| Area | Command |
| --- | --- |
| Swift code in `Sources/` | `SDKROOT=macosx swift test -j 4` |
| JavaScript in `Remote/` | `node --test Remote/*.test.mjs` |
| Python in `Remote/` | `python3 -B -m unittest discover -s Remote -p 'test_*.py'` |

Run all three if your change crosses those areas.

If your Git setup signs tags, turn that off for the Swift test run only.

```bash
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=tag.gpgSign GIT_CONFIG_VALUE_0=false \
  SDKROOT=macosx swift test -j 4
```

## Use synthetic fixtures

Tests should pass without an Apple account, signing certificate, Tailscale network or Peach account.

- Create files in a unique temporary directory and remove them when the test ends.
- Use invented app names, bundle IDs such as `com.example.orchard`, and addresses at `example.com` or `example.test`.
- Build Git fixtures from scratch with a test identity and commit signing disabled.
- Replace Apple, upload and cloud calls with fakes that record each request. Assert that no write happens before approval.
- Keep test servers on `127.0.0.1` with an automatically assigned port.
- Write small fixtures by hand. Scrubbed copies of real data can still identify people or apps.

These existing helpers are good starting points.

- `Tests/TestFleetCoreTests/TestRepo.swift` creates a disposable app repository.
- `Tests/Remote/controls.mjs` creates a workspace with fake Apple, inventory and release adapters.
- `Remote/test_peach.py` exercises a real Git export while faking the cloud commands.

## Never upload from a test

Automated tests and pull request checks must never contact App Store Connect, invite testers, notify anyone or start a cloud preview.

Do not run these commands to validate a contribution.

- `testfleet ship`, `testfleet remote-ship`, `testfleet resume` and `testfleet retry` can upload or distribute a real build.
- `python3 Remote/peach.py --upload FULL_COMMIT_SHA` uploads a preview and uses cloud minutes.

`testfleet dry-run` rehearses a release without an upload or push. It still builds a real project and may use your local signing setup, so keep it out of automated tests.

A change to upload code can be reviewed with fakes alone. Say in the pull request that the live path is untested, and a maintainer can decide whether to check it.

## Protect private data

Check your diff, logs and screenshots before you push. Leave out the following.

- Signing keys, certificates, provisioning profiles and `.env` files
- `owner.json`, `remote.json` and `accounts.json`
- Archives, IPA files and build logs
- Real tester names, email addresses, feedback and crash reports
- Private repository URLs, machine names and local paths

`.gitignore` covers many of these files, but it cannot catch private values pasted into source, fixtures or a pull request.

If you commit a credential, revoke it right away and tell a maintainer privately. Deleting it in a later commit leaves it in the Git history.

## Before you open a pull request

- [ ] The change does one thing.
- [ ] Relevant tests pass, and the description lists the commands.
- [ ] New fixtures are synthetic and clean up after themselves.
- [ ] No test performs a real upload, invitation or notification.
- [ ] The diff contains no private data.

## License

TestFleet uses the [MIT License](LICENSE). Contributions are accepted under the same license.

# Review brief — local and hosted previews

Decide whether TestFleet should add an explicit local Peach preview alongside native Xcode and opt-in cloud previews. Measure the cost of a verified workflow, including local compilation. Do not infer savings from launch time.

## What we know

Checked January 1, 2027. Recheck [Peach pricing](https://peachsim.com/pricing) and [supported projects](https://peachsim.com/llms.txt) before a pilot.

| Option | Where work happens | Question for the reviewer |
| --- | --- | --- |
| Xcode simulator | Local Apple toolchain | What is the baseline for this commit, device and flow? |
| Normal Peach | Own machine or agent sandbox, unlimited on Free | Can it build and drive the same SwiftUI or UIKit screen without a cloud upload? |
| Durable Peach | Cloud runtime, possibly local build and upload | Does remote execution save enough local CPU and memory to justify metering? |
| One | Separate framework and CLI for web and native apps | Can its checks cover the landing site or projects authored with One? |

Peach supports One among several inputs. Installing [One](https://onestack.dev/skill.md) does not convert existing Swift projects or grant cloud capacity. TestFleet’s Mac app remains Swift. The public landing site uses One static export.

The published Free plan includes five concurrent Durable Simulators and 500 active minutes per month, then USD 0.01 per minute. Peach says idle metering stops after 15 minutes of inactivity. This is a plan allowance, not evidence of remaining credit, account eligibility or a hard cap. Local host and sandbox costs still count. Never infer a fresh balance from a new month.

## Review tasks

1. Trace the installed versions and authentication requirements. Identify a documented, strictly local command and verify there is no upload or automatic cloud fallback. Separate CLI access, project compatibility and billing.
2. Compare one simple app and one dependency-heavy app on identical commits. Use the same phone profile, fresh and warm caches, three trials each. Record unsupported features and failures, including build failures. Reuse equivalent evidence before scheduling any run.
3. Measure source prep, compile, install, boot, first visible label and one interaction with an asserted result. Record host CPU seconds, peak memory, disk delta, elapsed time, network bytes, billable minutes and thermal pressure. Report machine-wide load separately. Calculate paired deltas against Xcode, including negative results. Mark missing data unknown.
4. Before any hosted trial, verify workspace usage, active sessions, budget enforcement, cleanup and who can view artifacts. Require explicit upload authorization, trusted artifacts and a verified zero-spend boundary. If unavailable, skip cloud and report why. Exclude keys, signing material, source, credentials, saves and private links.
5. Return a per-project compatibility matrix, evidence paths, proposed settings, fallback behavior and rollback. Leave scheduling unchanged. A screenshot proves only a screen rendered. Use native signing and hardware checks for release, VPN, WebRTC, audio and device control.

## Public implementation

Start with `Remote/peach.py`, `Remote/install-peach.py`, `Remote/test_peach.py` and the Lab view in `Remote/suite-lab.js`. The explicit preview uses a reviewed commit, invokes `peach stream ios`, waits for a label and saves a screenshot. Treat this path as cloud-capable. Its history fields for cloud usage, upload bytes and savings are initially unknown. Check actual billing independently. Do not invoke the upload path during a read-only review.

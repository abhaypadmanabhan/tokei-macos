---
date: 2026-12-08
started: "04:59"
ended: "05:22"
client: Tokei
project: Popover refresh and compact quota rows
title: Hide fresh idle age and preserve important quota rows
status: in-progress
tags: [popover, freshness, quota, proof]
artifacts:
  - docs/FEATURES.md
  - AIUsageDashboard/Tests/UITests/PopoverHeaderTests.swift
verification: Debug base/head builds passed; 23 focused and 11 sync-caller native XCTest cases passed through a standalone XCTestSuite executable; real isolated parser refresh and idle stills inspected; secscan PASS.
constraint: Fixed-clock completion and five-minute boundaries, lower-ranked warning/failure rows, compact Codex monogram, failed cache-upgrade refresh and unpriced fixture assertions.
handoff: Factory Lead handles cross-model review, publication and CI under the worker publishing restriction.
---

## Outcome

The popover hides its age line when fresh and idle, briefly confirms refresh completion, and names an update reparse while it runs. Quota keeps the busiest three rows and any additional warning or failed reading. The compact Codex badge is text. These changes are local and have not shipped.

## Detail

The existing 34pt headline remains unchanged and visibly shows 1000M at idle. The Debug-only unpriced fixture shows "1000M new tokens today" without a dollar goal. A real capture exposed an older-provider timestamp shortening the completion message; the new boundary test uses the refresh completion clock while retaining data-age warnings after five minutes.

One xcodebuild test attempt under the required lock stalled before test execution. Only the owned xcodebuild process was stopped; testmanagerd was untouched. The direct focused runner then ran the actual XCTest methods without that service. Touched-file lint still reports the same 15 baseline violations; new test/copy/fixture lines are clean. The repository fast gate exits 1: the worker tree is intentionally uncommitted and project lint has 668 violations, also 668 in the archived baseline. SwiftFormat is unavailable. The 11 targeted-sync/low-power caller tests also pass. The eight-still ZIP is uploaded and its Drive folder, MIME type, byte size and MD5 match the local file.

## Next

Review and publish the local change proposal, run GitHub build-and-test, and perform any additional accessibility acceptance required by the release.

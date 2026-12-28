<!--
Thank you for the pull request. An automated staged review reads this
description, and maintainers decide from it, so clear facts here save rounds.
Remove HTML comments once filled in.
-->

## Summary

<!-- The concrete problem or need, and what this PR changes. Link the issue if there is one. -->

## Verification

<!--
What you ran and what you observed (e.g. `make check`, `make mac-zip-check`,
`make test`, `(cd Relay && go vet ./... && go test -race ./...)`, `make mac-run`,
or physical custom-firmware device / Mac / Ghost Remote `.ipa` runs).
For visible UI changes, include before/after screenshots (or recordings for motion).
State plainly what you could not test.
-->

## AI assistance

<!-- Harness and model, e.g. "Claude Code, Claude Opus ..."; "unknown" if your session does not tell you; "None" if no AI was used. -->

## Self Agent Review Report

<!--
Required for every pull request (enforced by the PR hygiene check).
Complete a staged self-review following .github/prompts/auto-code-review.md
before opening or updating the PR.
-->

### Stage 1: Requirement

<!-- Why this change is needed (fix vs addition), whether existing code already covers it, and why the scope is minimal. -->

### Stage 2: Implementation approach

<!-- Why this mechanism addresses the root cause, key invariants/contracts checked (process split / 6 MB daemon jetsam budget, TerminalTransport seam, PTY hot path, remote wire/pairing compatibility, Ghost Remote isolation, Relay Go stdlib constraints), and what device/Mac/UI evidence is attached or still pending. -->

### Stage 3: Code & Verification

<!-- Result of reviewing the full merge-base diff: edge cases, concurrency/memory/cleanup checks, tests run, and known limitations or remaining risks. -->

# iGhostVT — Agent Notes

Ghostty-powered terminal for iOS 15+ custom firmware (roothide & rootless) and macOS (Catalyst), plus Ghost Remote (ad-hoc `.ipa` remote-only client) and a Go TCP relay (`Relay/`).

> Automated invariants are enforced by `make check`, `make mac-zip-check`, `Scripts/check-repo-invariants.py`, `make test`, and `(cd Relay && go test -race ./...)`. Do not duplicate checkable rules in prose.

## Architecture & Domain Boundaries

- **Process split (`ighostvtd` / `ighostvtd-io` / `ighostvtd-remote` / `ighostvt-mcp`)**:
  - `ighostvtd` (`iGhostVTDaemon/`) is the launchd job under iOS's stock 6 MB jetsam cap (Dopamine may multiply to 18 MB while `launchctl print` still reports 6 MB; `ProcessType=Interactive` does not raise it). Keep `ighostvtd` a thin op-only XPC proxy — all PTYs, replay buffers, and unbounded queues belong in `ighostvtd-io` (`iGhostVTIO/`).
  - Never interpret request payload fields beyond the op code in `ighostvtd`; backpressure relies on per-peer in-flight counting and bounded socket backlog.
- **Transport seam**: Keep the `TerminalTransport` protocol decoupled from XPC to support future SSH transports.
- **PTY output hot path**: Never schedule per-event main-thread work on PTY output; coalesce via `OutputSignal`/throttles and keep transport pause thresholds below libghostty's 1 MiB unattached drop cap.
- **Terminal core (`libghostty-spm`)**: Engine and UIKit-wrapper fixes belong upstream in `libghostty-spm` and ship via a new package release, not app-side workarounds.
  - Keep occluded panes mounted in `RootView`'s single structural `ZStack` across compact/regular size classes so resizing/switching never recreates surfaces or loses scrollback past 256 KiB.
  - Keep `FindDock` at the bottom (Ghostty scrolls each selected match to the viewport's top row). Ghostty search core invariants: match 0 is newest, ASCII-case-insensitive substring only, unkeyed/stale reports require retrying selection, Escape always fires `terminalDidEndSearch`.
  - Never reintroduce a separate touch text-selection sheet; customize inline touch menus only via `touchMenuItems(for:)` / `touchSelectionMenuItems(for:)` on `LockableTerminalView`.
- **Remote access & Relay (`Relay/`)**:
  - A patch release (`x.y.z`) must NEVER add a new remote operation or break wire compatibility within the `x.y` release line.
  - Drop zone files are intentionally NOT end-to-end encrypted (plaintext control + zstd on disk); never describe drop as E2E encrypted.
  - `ighostvt-mcp` reaches every session on this device and on its paired hosts by design; the app's consent is the only gate. Session ids repeat between devices, so a host's is always given as `<id>@<host id>`, never bare. It dials hosts with the client `ighostvt-cli` uses (`Shared/Client`).
  - Relay wire types live in `Relay/internal/protocol/`; vendored zstd update steps live in `Shared/Zstd/README.md`.
- **UI & Platform Judgment Calls**:
  - Never open a throwaway Mac tab at launch and close it for an incoming Apple event/URL: killing zsh mid-history-read leaves `$HISTFILE.LOCK` and stalls the next shell 10 s (use `LaunchRequest`).
  - Keep MCP Settings switch labeled `"MCP Server"` and do not name third-party client apps in its footer.
  - Ghost Remote only connects to other devices and has no terminal of its own. Leave code it has no use for out of its target: whole files by membership first, `#if !GHOST_REMOTE` for the rest. `AppEdition` is for what differs at run time, `EditionText` (one file per app) for texts that name iGhostVT.
  - Ghost Remote pairs with this project's own SPAKE2+ on public API only (`GhostRemote/PairingSPAKE2Plus.swift`, `Shared/P256`), byte-compatible with the system corecrypto that iGhostVT and its helpers use. Never change one side alone.
  - Do not attempt to pre-grant macOS Local Network permission in `mac-install.sh` (no TCC/MDM exists for LaunchAgents).
  - Do not read hinge/fold reserved regions; trust physical iPhone Duo hardware over 27.1 Simulator status-bar occlusion geometry.
  - Terminal fonts ship as packages of their own (`igvt-font-*` repositories), never in the app: a `.igvtfont` folder under the bootstrap's `/usr/share/ighostvt/fonts`, or one opened in the app and kept in `PackageArchitecture.sharedFolder`, read by `FontPackage` either way. Ghost Remote and the Mac have only those opened in them. On the Mac `font-codepoint-map` goes before the font: pin only the Chinese ranges the chosen font lacks. The manifest and the path of `config.ghostty` (`ConfigurationExport`, which fastfetch reads, iOS only) are contracts with other projects.
  - App shell pickers must query the daemon's fixed candidate list via `RuntimeEnvironment` (unprefixed paths); never enumerate binary dirs or persist resolved install roots. Never apply `symredirect` to only one side of the app/daemon physical-path boundary.

## Build, Verify & Release Policy

- **Commands**: `make check`, `make mac-zip-check`, `make test`, `(cd Relay && go vet ./... && go test -race ./...)`, `make mac-run`, `make deb-roothide`, `make deb-rootless`, `make ipa`, `make mac-zip`.
- **Testing boundaries**: iOS Simulator has no daemon (`make mac-run` covers full-stack off-device; physical custom-firmware device covers GPU entitlements, bootstrap layouts, privilege drop, Live Activities, and stdlib floor verification beyond `audit-ios-floor.sh`).
- **Debugging blank first terminal**: Run `ighostvt-cli capture` with timestamps first; on busy/post-reboot devices read Dog's on-device journal and `ighostvtd.log` (unified-log relays / `pymobiledevice3 syslog` drop lines).
- **Upstream sync**: `Scripts/audit-ios-floor.sh` is copied verbatim from `platformize-app-ios`; send fixes upstream there first.
- **Releases**: Routine releases bump `CURRENT_PROJECT_VERSION` only (`make release`); `MARKETING_VERSION` changes rarely (`make release VERSION=x.y.z`). Write `Documents/Releases/<id>.md` before tagging (one headline, symptom-first bullets, closing package selection & `SHA256SUMS` line). GitHub Pages deploys `Documents/Web/` via GitHub Actions.

## PR Review & Hygiene

- Every pull request must include `## AI assistance` and a `## Self Agent Review Report` covering **Stage 1: Requirement**, **Stage 2: Implementation approach**, and **Stage 3: Code & Verification** (see `.github/pull_request_template.md`), enforced by the `PR hygiene` workflow (`.github/workflows/pr-hygiene.yml`).
- The automated `PR Review` workflow (`.github/workflows/pr-review.yml`, rules in `.github/prompts/auto-code-review.md`) runs staged advisory reviews on pull requests and publishes a verdict label (`auto-code-review:pass`, `:changes`, `:clarify`, `:evidence`, `:error`, or `:limit`).

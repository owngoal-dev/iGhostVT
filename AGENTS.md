# iGhostVT — Agent Notes

Ghostty-powered terminal for iOS 15+ on custom firmware — roothide and
rootless bootstraps both — and for the Mac; visionOS is no longer supported. The app
renders; the bundled `ighostvtd` LaunchDaemon owns every terminal session. `ighostvtd` is a thin XPC proxy under launchd's 6 MB
jetsam limit; it spawns one child, `ighostvtd-io`, and forwards the wire to
it. The PTYs, the replay buffers, and every shell live in `ighostvtd-io`,
which launchd never sized — so a session's buffers cannot jetsam the daemon.

## Hard rules

- **No project generators.** `iGhostVT.xcodeproj/project.pbxproj` is
  hand-written and checked in (objectVersion 77, file-system-synchronized
  groups — files added under `iGhostVT/`, `iGhostVTDaemon/`, `Shared/Protocol/`
  join
  their target automatically). Never introduce XcodeGen/Tuist/etc.
- **Versions live in `Configuration/Version.xcconfig` only** (edit via
  `make set-version`). xcconfigs attach at project level; a target-level
  `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` in the pbxproj silently
  shadows them and ships the wrong build number. `make check` rejects this —
  keep it that way, and watch for Xcode injecting these keys back.
- **A release is `<MARKETING_VERSION>-<CURRENT_PROJECT_VERSION>`**, the
  release id (`1.6.43-456`, `make print-release-id`), and a routine release
  raises `CURRENT_PROJECT_VERSION` alone (`make release`).
  `CURRENT_PROJECT_VERSION` is the build that ships, and it only rises:
  CI builds the committed number and never overrides it, and upstream's
  releases and the App Store build's uploads share one counter, one up a
  release (`release.sh` refuses a build that is not above the current).
  Up to 1.6.42 CI numbered the build from its own runs (run number plus
  100; 1.6.42 shipped build 454, though the file said 182). The id is the
  tag (`v1.6.43-456`), every asset's name (the debs, the dSYM zips,
  `GhostRemote-1.6.43-456.ipa`, the Mac zip, its dSYMs and its notarized
  copy), the release note (`Documents/Releases/1.6.43-456.md`), the relay
  image's release tag, and the .deb's Debian `Version` — dpkg splits it at
  the hyphen and reads the build as the revision, so 1.6.43-456 sorts above
  1.6.43-455 and above a plain 1.6.43 (no revision is 0). The GitHub
  Release is titled `1.6.43 (456)`. **1.6.43 (build 455) was the last
  release without the build in its id** — tag `v1.6.43`, assets named
  `…-1.6.43…`, title `iGhostVT 1.6.43`: the checks of 1.6.42 and earlier
  (`UpdateCheck`, `MacUpdater`) split the tag on `.` alone and read
  `43-456` as no number, so the release that brought them `ReleaseVersion`
  had to be one they could see. A client still on 1.6.42 or earlier sees
  no release after it and updates through the APT repository, AltStore, or
  by hand (`Scripts/mac-install.sh`, `make mac-update-from-github`).
  Upstream's `MARKETING_VERSION` moves rarely — `make release
  VERSION=x.y.z`, then back to raising the build alone; the builds go on
  rising across it. The App Store build keeps its own marketing version
  (its sync pins it, 1.6.42 while upstream is 1.6.43) and uploads
  upstream's build number. Every update check orders releases with
  `ReleaseVersion` (`Shared/Protocol/ReleaseVersion.swift`): the marketing
  version, then the build — the installed `CFBundleShortVersionString` and
  `CFBundleVersion` against the tag's, a tag without the build
  (`v1.6.43`) reading as build 0. The release line on the wire
  (`RemoteAccess.wireVersion`, `x.y.0`) does not change with any of it.
- **The app never spawns processes.** `ighostvtd-io` forks the shells
  (`forkpty`+`execve`), and on the Mac the three tools its update needs
  (`ditto`, `xattr`, `open`; `MacUpdater`); `ighostvtd` spawns only its
  children — `ighostvtd-io` (`IOSupervisor`), `ighostvtd-remote`
  (`RemoteSupervisor`), which runs while remote access is on, and dormant
  (`--dormant`: no listener, no Bonjour, no relay; gone after a minute
  unasked) while it is off and the app asks about the paired devices, so
  turning the switch off stops them connecting and forgets nobody — the
  devices stay listed and removable — and `ighostvt-mcp`
  (`MCPSupervisor`, below), while its switch is on — via `posix_spawn`. Peer
  authentication is still the daemon's, gated by the kernel audit token
  before a byte is forwarded. Keep that boundary; don't add process APIs to
  the app or to the proxy.
- **`ighostvtd` must stay small.** It is the launchd job, and launchd caps a
  daemon at 6 MB on the device (jetsam) — a replay buffer or an XPC send
  queue growing there is what this split exists to prevent. Everything with a
  buffer belongs in `ighostvtd-io`. The proxy interprets no request field but
  the operation code, so the protocol grows without it changing; it counts
  output in flight per peer (`xpc_connection_send_barrier`) and stops reading
  the socket — stalling the io side's PTYs — rather than queue without bound,
  and cuts a peer that will not drain (the app reconnects and replays) —
  one that takes *nothing* for the grace, since every byte it does take
  pushes the deadline back: `ighostvtd-remote` behind a slow relay is
  congested for minutes and draining all along, and cutting it after ten
  seconds is what dropped an `sz` mid-file. The helper's own pause band
  (512 → 384 KiB) is narrow for the same reason: while it holds the
  connection suspended it takes nothing — so while paused it lets one
  message through every 3 s (`trickleInterval`, up to 8 MiB held): a relay
  stalled for ten or twenty seconds still drains, and the lab saw the
  proxy cut a device with a megabyte in flight before it did. The
  other direction is bounded the same way: when the io socket's write
  backlog passes 1 MiB the proxy `xpc_connection_suspend`s every peer (a
  peer arriving mid-pause is suspended at registration) and resumes them,
  balanced, once it drains below 256 KiB — a paste into a program that is
  not reading stalls the pasters, not the proxy's memory. Keep
  Foundation out of it: `DaemonFileLog` uses `strftime`, not `DateFormatter`,
  for exactly this reason.
- Depends on the **released**
  [libghostty-spm](https://github.com/Lakr233/libghostty-spm) package
  (`upToNextMajor` from 2.2.2026112401, Ghostty 56de3f0f on Zig 0.17.1).
  2.2.2026112401, the same binary (`upstream.56de3f0f6786`), reworks
  `AppTerminalView`'s direct-touch scrolling on a Mac's touch display:
  reports are resampled once per refresh (`TerminalTouchResampler`,
  internal in `Platform/Shared/`), glides start from the finger's last
  25 ms instead of `NSPanGestureRecognizer`'s stale running average, slow
  lifts and caught glides settle forward to the row ahead (with a
  glide-stopping tap clicking nothing), and main-thread wakeup draws are
  skipped while scrolling. This app's Mac build is Catalyst (the UIKit
  view), so none of those AppKit paths run here and nothing in iGhostVT
  changes.
  2.2.2026112303, the same binary as 2.2.2026112302, lets a finger reach
  links on iOS: a plain tap on an http or https link opens it and leaves
  the keyboard alone (any other link — Ghostty's regex matches file paths —
  still gets the plain click and the keyboard toggle), a tap carries the
  accessory bar's sticky modifiers, so ⌘ armed Command-clicks, and the
  touch menu leads with Open Link (`terminal.openLink`) when a link lies
  under the press or where the selection began. A long press now selects
  the word under the finger, a drag before the lift extends it, and the
  lift opens the selection menu. None of it opens anything unless the host
  takes the link: Ghostty's own opener opens nothing on iOS and refuses
  every link it finds on Catalyst, and a tap whose link was not taken
  falls back to the keyboard toggle. Every tab therefore sets
  `TerminalViewState.onOpenURL` (`TerminalLinkOpener`): an http or https
  link goes to the system's browser, and anything else — a file path, an
  OSC 8 target in `tel:` or another app's scheme, which a program chose —
  goes back to Ghostty and opens nothing. Before this a ⌘-click on the Mac
  opened nothing either. `LockableTerminalView` already offered an
  Open Link of its own for a selection that is one web link, put back
  together across the rows a program broke it over; when both apply, its
  own takes the library's place, so the menu never lists two.
  2.2.2026112302 moves from Ghostty 5ebe501a to 56de3f0f, 42 commits
  (binary `upstream.56de3f0f6786`), most of them Kitty's OSC 72 drag and
  drop reworked and none in `Parser.zig`, `stream.zig`, `modes.zig` or
  `Terminal.zig`, so `TerminalStreamTracker` needs nothing.
  2.2.2026112301 keeps the Ghostty pin and adds one engine patch, 0023
  (binary `upstream.5ebe501a6342-2`), and changes how a precision scroll
  ends. On iOS a lift UIKit takes for a stop (slower than about 250 pt/s)
  goes on to the row ahead at the finger's speed, where it slid back to
  the nearer row from rest; while the hidden scroll view moves only the
  render thread draws (a wakeup's frame is owed until it rests, since the
  main thread's synchronous draw stood the picture still for a frame and
  could land ahead of an older one), the surface's display link runs to
  the end of the deceleration so the display keeps one rate, and
  `scrollViewDidScroll` waits up to 6.5 ms for 0023 to say the frame
  holding that step reached the layer, so the text moves in UIKit's own
  commit, one frame less behind the finger. The AppKit view's snap after
  a trackpad scroll now sets off at the scroll's speed, but this app's Mac
  build is Catalyst, the UIKit view: there, as with an iPad's trackpad or
  mouse, the snap waits out the pan's `idleDelay` (0.12 s), by when the
  scroll's speed has faded (`velocityStaleAfter`, 0.1 s), so it eases in
  and out from rest — where the cubic ease-out it used set off at three
  times its average speed. 2.2.2026112201 added
  `TerminalSurfaceOptions.scrollBehavior` — `.settlesOnRow` (the
  library's default), `.restsAnywhere`, `.rowAtATime` — and a read-only
  cell reader on `TerminalSurface`, which nothing here uses. This app
  never takes the library's default: every surface is built with
  `SmoothScrolling.behavior` — `.rowAtATime` unless Settings ▸ Advanced ▸
  Experimental Features ▸ Smooth Scrolling is on, then `.settlesOnRow` —
  and `TerminalTab` writes a flip into open tabs the way it writes the
  resize throttle (the behavior is outside a surface's identity, so it
  switches the live surface and rebuilds nothing). Pixel scrolling was
  on from 1.6.29 to 1.6.35; 1.6.36 put it behind the switch, off.
  2.2.2026111701 moves from Ghostty cf5519b2 to 5ebe501a, 91 commits
  (binary `upstream.5ebe501a6342`). Upstream 8ad3f607 stops a column
  reflow leaving stale prompt copies behind and has the reflow write the
  prompt's rows blank itself, so the package's 0015 (hold the frame while
  the shell redraws the prompt) now measures the prompt before the resize;
  its 0014 test fix brought the patched tree's own `zig build
  test-lib-vt` to all 7217 passing. The parser's table and the mode list
  are unchanged; `stream.zig` only reworked CSI digit accumulation,
  keeping its u16 saturation, so `TerminalStreamTracker` needs nothing.
  `copy-on-select` now defaults to `primary` on macOS, which the package
  already sends nowhere (it advertises the selection clipboard and drops
  its writes), and Catalyst is its own OS tag anyway. Measured against
  1.6.32 on the virtual iPhones (26.4, 27.0.1), the iPad, the Duo and a
  macOS 15 VM: render, replay, prompt over rotations, folds and window
  resizes, synchronized output, keyboard and Pinyin — no difference.
  2.2.2026111601, the same binary as 2.2.2026111501, stops a hardware keyboard's first keys
  under an input method reaching the shell: in a fresh process `n` `i`
  Space under Pinyin sent `nii`, on iOS 26.4 and 27 alike. The
  calibration flush now forwards a press still down with the event it
  came in (handed over with none, the input method never claimed it),
  and each forwarded key waits its own 250 ms for the claim before a raw
  replay (a flush on the next turn replayed `i` 16 ms after its forward,
  6 ms before the claim). It also took back the week's Ghostty pin
  (d4cf6ec2), whose XCFramework build failed.
  2.2.2026111501 keeps Ghostty cf5519b2 and adds one patch (binary
  `upstream.cf5519b22f91-3`, whose slices also carry the compiled
  sources' notices under `Headers/Licenses`): on a surface that opts in —
  every one the package's views build — a precision scroll (a trackpad, a
  Magic Mouse, a finger) moves the picture by the pixel, and the views
  bring it back to a whole row when the scroll ends, because hit testing
  and the selection count whole rows. On iOS one finger over scrollback is
  handed to a hidden `UIScrollView` whose pan is attached to the terminal
  view (UIKit's deceleration and bounce); a program tracking the mouse, a
  screen with nothing to scroll back to, two fingers and a selection drag
  keep the view's own pan, and the interaction lock's refused `hitTest`
  keeps a finger off both. It also has `TerminalViewState` hand the core's
  search reports to `onSearch` (`TerminalSearchEvent`), which
  `TerminalSearch` takes; the app's own `@retroactive` conformance went
  with that release, since two would not compile.
  2.2.2026111301 moves from Ghostty 042b16b6 to cf5519b2, 203 commits
  (binary `upstream.cf5519b22f91`): the parser's table, the mode list and
  the config keys this app writes are unchanged, and `ghostty.h` now says
  which pointers may be null, which the package adapts to. It also anchors
  the iOS input method's candidate bar on the cursor's row (it sat one row
  low), runs the touch momentum at the display's rate, and on a Mac with a
  touch display lets a finger scroll and pinch on Catalyst too.
  2.2.2026111302, the same binary, claims Ctrl+Shift+letter, Ctrl+Shift+'
  and Ctrl+Backspace as key commands on UIKit: on Catalyst the text input
  system ran Cocoa's key bindings, which took Ctrl+Shift+A, B, E, F, N, P
  and V as selection commands, Ctrl+Shift+' as a typed `"` and
  Ctrl+Backspace as a delete, and none reached the program.
  2.2.2026110701 moves from Ghostty 1e9e14af to 042b16b6, 404 commits
  (binary `upstream.042b16b6146a`). The parser's table, the mode list, the
  shell-integration environment and the config keys this app writes are
  unchanged; Ghostty now answers DECXCPR (`CSI ? 6 n`) and keeps mode 5522
  on every platform, and `TerminalStreamTracker` already cut the one and
  kept the other. A finger, its momentum and a wheel all send points ×
  display scale (a finger was ×3, a wheel ×1), so the text moves with a
  finger on every scale and a wheel on an iPad or a Retina Mac goes twice
  as far as it did. `TerminalOpenURLKind` gains `.osc8`, which nothing here
  switches on. 2.2.2026110702, the same binary, strips control bytes from
  the bash title (zsh's `%~` always showed them as text) and adds
  `pasteWithProtection(text:)`; the library's own drop goes through it, but
  this app replaces that interaction, so `TerminalDropDelegate` calls it
  itself. 2.2.2026103001 leaves `font-thicken` at Ghostty's default, off: the
  package's default config had turned it on, and CoreText's smoothing
  drew JetBrains Mono and PingFang on the Mac visibly heavier than
  Ghostty does — Chinese read like a Linux rasteriser's. The app sets no
  `font-thicken` of its own (a Settings ▸ Ghostty Configuration line
  still can); the same Swift-only binary `upstream.1e9e14af5df1-3`.
  2.2.2026102101 pastes text as the text it is when UIKit also offers it
  as a link: on Catalyst, `UIPasteboard.string =` — the terminal's own
  copy, an OSC 52 write — registers `public.url` beside any text that
  starts like a scheme, percent-encoded, and the URL-first rule pasted
  `Worker: 04` and a line of Chinese as `Worker:%2004%0A%E6…`. A URL that
  percent-decodes to the string is now dropped; the same Swift-only binary
  `upstream.1e9e14af5df1-3`. 2.2.2026101901 keeps Shift, Option and Control on Return: on Catalyst
  modified Return is claimed as a key command, and hardware control keys
  carry no C0/DEL text that would make the kitty encoder drop consumed
  modifiers. Shift+Enter now inserts a newline in Claude Code instead of
  submitting the prompt. This Swift-only release uses the same
  `upstream.1e9e14af5df1-3` binary as 2.2.2026101502. 2.x
  selects text inline on iOS — a long press puts handles and the edit menu
  on the terminal itself — and removed the long-press hand-off
  (`onTextSelectionRequest`) the app's own selection sheet hung off, so the
  app has no selection UI of its own; customise the menus through
  `touchMenuItems(for:)` / `touchSelectionMenuItems(for:)` on
  `LockableTerminalView`, never by bringing a sheet back. Copy as One Line
  is `OneLineText.join` (tested by `Tests/OneLineText`): a program that lays
  out its own text drops the space where it breaks a row, so a row that
  stops short of the terminal's width, or ends padded, joins with a space,
  and one that fills it closes up only when the word across the break would
  not have fit a row — a cut path or link, not a word boundary. Match an item
  there by its identifier (`terminal.copy`, `terminal.paste`, …), never by
  its title: since 2.2.2026100701 the titles are localized, and they follow
  the user's language only because `Info.plist` sets
  `CFBundleAllowMixedLocalizations`. That release also adds the iOS 17+
  selection loupe and puts away, on a tap, the accessory bar iOS 27 left
  behind after hardware-keyboard input; below it the touch menus read
  English on every system. 2.2.2026100702 applies the surface option's
  `fontSize` as a set size, so a config reload (a theme change, the system
  switching light and dark) no longer snaps an open tab to the config's
  `font-size` — which, after Settings ▸ Text Size changed, resized tabs
  that should keep theirs — and reports the size back
  (`TerminalViewState.fontSize`). 2.2.2026101002 hands a press the
  surface declined (Caps Lock, a bare modifier, a language key, a key
  loaned to the input method) straight to `UIApplication`, where the text
  input system takes it, instead of `super`: on iPadOS 26.0 the walk up
  the responder chain passed SwiftUI's `UIKitKeyPressResponder`, whose
  forward lands back on the hosting view below it, and the press circled
  until the main thread's stack overflowed — 1.4.24 crashed on such a key
  (`EXC_BAD_ACCESS`, "Thread stack size exceeded due to excessive
  recursion"). **Nothing in this app may pass a press up with `super`
  from a view inside SwiftUI either**: the alert card's `ClaimView` hands
  every press but Return to `UIApplication` for the same reason, and
  `TerminalWindow`, above the hosting view, is the only place a
  `super.presses…` is safe. 2.2.2026101003 puts the viewport back where
  a touch selection began — the bottom, when it began there — once the
  selection goes, if a drag past the edge scrolled it into history and
  the user has not scrolled since. 2.2.2026101301 (Ghostty 1e9e14af,
  binary `upstream.1e9e14af5df1-2`) stops a hardware key typing twice
  under an input method that commits late (Korean: every jamo after the
  first late claim was replayed raw as well as committed), stops the
  cursor timer redrawing a surface every 600 ms while it is unfocused or
  not blinking, ships its touch-menu titles as compiled
  `.lproj/Localizable.strings` instead of a string catalog
  (`CFBundleAllowMixedLocalizations` still decides their language), and
  adds `selectionRegion()` and a search delegate the app does not use.
  2.2.2026101501 redraws the touch highlight when a program repaints the
  text under an unchanged selection — it kept the old rows' shapes.
  2.2.2026101502 (binary `upstream.1e9e14af5df1-3`) builds libghostty
  without GNU libintl (LGPL) and sets `LANG` / `LANGUAGE` from the
  preferred languages in Swift before `ghostty_init`, as libintl did.
  2.2.2026101001 draws a symbol key of
  the accessory bar as all of its text on one line, in a capsule that
  widens to fit (`TerminalInputAccessoryItem.buttonTitle`, which the
  app's key editor reads too), and takes a presentation for it:
  `.symbol(text, presentation: .text(label) / .image(…))`. Settings ▸
  Accessory Keys builds on that: a custom key (`KeyboardBarKey.custom`,
  persisted as `custom:` + JSON beside the `sym:` codes) shows a label of
  its own while it sends its text, and tapping a character key on the
  bar opens it in the key editor. The editor's one appearance field is
  the Nickname; the code also reads an SF Symbol look, which an edit
  keeps while no nickname is given. Hidden, until a UI for it is
  decided: an image dropped on the editor brings up Fill with Image and
  Delete Image, and a saved one is a PNG in Application Support
  (`KeyboardBarPictures`, swept of files no key names on every save)
  that fills the round button. In the editor's lists a plain symbol key's circle (no
  nickname) shows its first character; its name spells the rest. iOS only — the
  bar does not exist on Catalyst. 2.2.2026100901 copies without the
  padding a TUI paints around its lines — trailing blanks off every line,
  and at most the selection's start column of indent off every later one
  (`TerminalCopyText`) — from the touch selection, the menu's Copy and ⌘C
  alike, and the touch highlight covers only each row's text; Claude
  Code's rows are separate lines with no soft-wrap mark, so the line
  breaks themselves stay. 2.2.2026100801 repeats a held
  arrow, Home/End or function key on Mac Catalyst, at the user's Key Repeat
  setting — UIKit reports such a press once there and spent its repeats on
  the empty text document, so a held arrow moved one step; text keys were
  already repeated by the system — and ends the repeat when the window
  loses the keyboard or a key command fires. 2.2.2026100703 keeps
  `TerminalViewState.backgroundColor` following the color scheme when a
  view whose delegate is not the state switches it through the controller;
  the app's views always have the state as delegate and read no background
  from it, so nothing here changed. 1.6.20261003 makes
  a tap below the cursor row, when nothing has mouse
  capture, click the cursor's cell, so raising the keyboard no longer
  pushes the top lines into scrollback; 1.6.20261002 bounds the main-queue
  work an output flood can cause — the view state's publishes (title, pwd,
  scrollbar…) coalesce into at most one flush per turn and off-main
  wakeups into one outstanding hop — and gives `InMemoryTerminalSession`
  an output-backlog API
  (`pendingOutputByteCount`, `setOutputBacklogHandler(highWater:lowWater:)`);
  it moves to DisplayLink 3.0 (the package formerly named MSDisplayLink).
  1.6.20260929 handed the hardware presses ghostty ignores (Caps Lock, bare
  modifiers, language keys) on to UIKit, so an iPad keyboard can switch
  input language in the terminal, and publishes the surface's effective
  background (`TerminalViewState.backgroundColor`, OSC 11 included);
  1.6.20260928 gave the UIKit view key repeat — a held hardware key, and the
  software keyboard's held backspace, repeat instead of firing once; below
  1.6.20260928 they fired once. 1.6.20260922 fixed resize flicker from stale
  IOSurfaces, synchronized clears, and semantic prompt redraws. The text
  primitive is `paste(text:)`; the
  `sendText` spellings it replaced are
  gone, and they never typed keystrokes anyway. Below that: generated configs
  are scoped to the host's bundle id; the `<major.minor>.<YYYYMMDD>` track
  began in 1.5.20260903, Ghostty c4e16970a, with
  precision scroll, pointer style via `UIPointerInteraction`, and clipboard
  reads through the shared pasteboard reader; below 1.5.2 the UIKit view's resize
  throttle is armed before any size was sent and a surface keeps the
  session it was built with past teardown, the host-managed backend
  ignores LNM, and the shipped shell-integration scripts put the OSC 133;B
  mark before the user's `PROMPT_COMMAND`; below 1.5.0 the XCFramework has no
  visionOS slice and the wrapper does not compile for xros; below 1.4.9, `TerminalViewState` publishes
  from inside SwiftUI's update pass; below 1.4.10, a hardware Escape drops
  the keyboard on iOS instead of reaching the shell; below 1.4.11 it does
  the same on Catalyst, where it resigns the terminal and every key after
  it is lost until the next click; below 1.4.12 the UIKit view stretches
  the engine's layer to the new bounds while a resize throttle still
  holds the surface at the old size, and the whole pane flickers for the
  length of every throttled resize — which `TerminalTab`'s throttle, on
  for a tab with a program in front of its shell, opens on every drag).
  Since 1.4.0 the package's bare-semver tags are its own release sequence,
  decoupled from ghostty's;
  the `upstream.X.Y.Z` tags hold the XCFramework binaries. Terminal-library
  changes land in that repo and ship via a new package release — don't
  reintroduce a local path reference to a sibling checkout.
- **CI builds; Release publishes what CI built.** `ci.yml` compiles, packages
  and verifies all three flavours on every push and pull request, and keeps
  `build/Packages/` as the artifact `ighostvt-<sha>` for thirty days.
  `release.yml` runs on the tag, **compiles nothing**, waits for that commit's
  CI run, refuses to publish unless it passed, and attaches the bytes CI
  verified. Never rebuild at tag time: a second build is a different runner
  image and bytes no test ever ran against. The
  workflow stays named `Release` — `pages.yml` watches for it, and
  `Scripts/release.sh` finds the run by that name and then checks all eleven
  assets by name (and then waits for Notarize's twelfth), so an asset that
  is renamed breaks the cut — and the app's Check for Updates, which fetches
  the notarized zip and the two debs by the same names. The relay's
  container image follows the same rule: CI pushes
  `ghcr.io/<owner>/ighostvt-relay:sha-<commit>` (every event but a pull
  request), and the Release run only gives that digest its release tags
  (the release id `x.y.z-n`, the relay protocol's version, `latest`),
  records it in `relay-image.txt`, and attaches the `compose.yml` CI handed
  over. `release.sh` checks the release id's tag names the digest CI built.
  Notarization follows the same rule: `notarize.yml` (Notarize) runs when a
  Release run succeeds, downloads the macOS zip that run published, checks
  it against `SHA256SUMS.macos`, and changes only its signatures
  (`Scripts/notarize-mac-release.sh`: Developer ID inside out with the
  identifiers and empty entitlements kept, hardened runtime, notarytool,
  staple) before attaching `iGhostVT-x.y.z-n-macos-notarized.zip` beside the
  ad-hoc one and adding its line to `SHA256SUMS.macos`. It compiles nothing. The identity and the notarytool profile
  are one keychain held in two secrets, `NOTARY_TOOLBOX_ZIP_BASE64` (a zip
  holding the `.keychain-db`) and `NOTARY_TOOLBOX_PASSWORD`; the script reads
  the identity and the profile out of it and names neither. A release cut
  before this existed is notarized by dispatching Notarize with its tag, and
  the script runs on a Mac too (`KEYCHAIN_DB`, `KEYCHAIN_PASSWORD`,
  `NOTARIZE_UPLOAD=0` to keep the zip).
- **The relay never terminates TLS, and two devices talk only on the same
  release line.** The relay (`Relay/`) splices TCP and reads nothing but a
  ClientHello's SNI; the remote-access TLS-PSK runs end to end. The app and
  the helper stay on system frameworks only (Network.framework, CryptoKit,
  Security) — no Noise, no NIO, nothing that grows the bundle. A remote
  `hello` or `pairStart` from another major or minor version is refused
  (`unsupportedVersion`), so a new operation needs no compatibility path —
  and a **patch release may never add one**: every patch of a line talks to
  every other (`RemoteAccess.isCompatible`). On the wire a device says its
  line as `x.y.0` (`RemoteAccess.wireVersion`) — 1.4.0 compared the whole
  string, and `x.y.0` is what keeps a 1.4.1 acceptable to it. The build
  number is not part of the line, so a routine release (the build alone)
  talks to every other build of its version.
- **The release note is a file in the repo**,
  `Documents/Releases/<release id>.md` (`1.6.43-456.md`), written before the
  tag: one headline sentence, one bullet per user-visible
  change with the symptom first, and a closing line naming which package to
  choose and `SHA256SUMS`. Never `--generate-notes`; the compare link it
  produces says nothing, and this text is what the Pages depiction serves as
  the changelog.

Generated Ghostty configs live under `tmp/wiki.qaq.iGhostVT/`, using the
library's `TerminalController.managedConfigDirectory`. `AppDelegate` calls
`GhosttyAppConfiguration.removeTemporaryFiles()` before creating terminals
at launch and on termination. Startup handles leftovers from force-quits
that receive no termination callback. Controllers still remove their own
files on replacement and destruction; old loose configs in shared tmp are
left alone.

Settings is a sheet on iPhone and iPad and a window of its own on the
Mac. The sheet keeps to what people change, in four sections — Display,
Sessions, Keyboard, About — none named like a row inside it, and one footer
(the text size's): Display holds the appearance, the themes and the
terminal's text size; Sessions is Recent Directories, Background
Activities and the Remote Access link — in Ghost Remote, which has no
sessions of its own and so no Background Activities, Remote Access leads,
since it must show there without scrolling; Keyboard puts Accessory Keys before Shortcuts. Default Shell and New
Session at Launch (not in Ghost Remote, whose launch never starts a shell
on a paired device) sit under About ▸ Advanced, beside Experimental
Features — what works but is not yet on by default, each a switch that
starts off (today Smooth Scrolling, `SmoothScrolling`); the Mac's
Advanced pane has the same row — and there is no Interface
stepper — on iOS the chrome follows Dynamic Type, and a step stored by an
older build is ignored there (`InterfaceTextSizeModifier`); the Mac keeps
the stepper because Catalyst ignores Dynamic Type. The Mac's window
(`Interface/Settings/Mac/`) is a second scene configuration
(`Settings`, `SettingsSceneDelegate`, chosen by `AppDelegate` when the
activation carries `wiki.qaq.ighostvt.settings`) with a `.preference`
toolbar of panes. `CatalystWindowChrome` leaves that window alone, a
restored one closes itself at launch, and ⌘W closes it. Each pane is a
child `UIHostingController` laid out at the window's width and pinned
under the toolbar by Auto Layout; its preferred content size is the
window's height, set straight away (a spring was tried and read as
sluggish) and never from inside a layout pass — resizing there made
AppKit throw on the layout loop. No SwiftUI frame reader decides the
size. The app runs in the iPad idiom, so the system checkbox is out of
reach: `UISwitch.preferredStyle = .checkbox` and its `title` throw
outside the Mac idiom, and `MacCheckbox` draws AppKit's instead.

Settings ▸ Ghostty Configuration is the user's own ghostty lines
(`GhosttyAppConfiguration.customConfigurationKey`). They ride on the
*theme* (`GhosttyAppConfiguration.theme(custom:)`), not the overlay: the
library writes the theme after the overlay and a later line wins, so a
custom colour on the overlay would lose to the theme it was meant to
change. Each `TerminalTab` snapshots the text when it is made and a theme
change re-applies that snapshot, which is what keeps "open tabs keep the
configuration they were opened with" true. The field straightens smart
quotes and dashes as they are typed — ghostty reads neither as syntax.

Check for Updates (`UpdateCheck`) asks GitHub's API for the latest release
and, when that is newer than the installed release — the tag's version and
build against `CFBundleShortVersionString` and `CFBundleVersion`
(`ReleaseVersion`) — downloads the one asset that fits this install. On a device it is a button in Settings ▸
Advanced that runs under an `AlertViewController` of its own — live text
and a progress bar (`AlertViewController.Content`, `AlertCardView`'s
`progress`) over a Cancel that is always there to press — closed with
`close(then:)` once the check is done, so the next thing is not stacked on
it: the share sheet with the deb for this bootstrap, which a package
manager installs ahead of the APT repository, or an alert with any other
answer. The bootstrap is read off where the app sits (inside what `/var/jb`
resolves to is rootless, a jbroot's `Applications` is roothide; anywhere
else, the Simulator included, the button is hidden — Debug builds take
`UpdateCheck.packageArchitecture` from the defaults). On the Mac the only
way in is Check for Updates… under About in the application menu, whose
title is the progress (`AppDelegate.validate`, never a menu rebuild); the
notarized zip — never the ad-hoc one — lands in Downloads, quarantined as a
browser would so Gatekeeper's first-open check is the notarization check,
and is shown in the Finder — but only for a copy that cannot update itself
(below). Bytes are kept only when they match the SHA-256 GitHub reports for
the asset. The app installs nothing and spawns nothing.

**The Mac updates itself** (`hostUpdate`, op 16), and the work is the
helper's: `MacUpdater` in `ighostvtd-io`, because it takes processes. The
menu's Check for Updates… (`HostUpdateFlow` over `.local`), `ighostvt-cli
update [--check]`, and a paired device's Check for Update (Settings ▸
Remote Access ▸ the device, or the Mac's Remote pane) all send the same op;
the app's flow and the CLI poll it, since the op never waits — `updcheck`
starts a check, `updinstall` installs what it found (one sent during a
check is kept for it), `updcancel` stops either before the swap, and every
reply states `updstate` (`HostUpdateState`). An install can finish between
two polls — a local feed, or a fast download, swaps and restarts the helper
in under a second — so the poller never takes a lost link or a fresh
helper's `idle` as the answer: the app asks until the host reports the new
`appver`, and the CLI reads its own bundle's `Info.plist` off the disk. What goes in is the release's
notarized zip and nothing else: the GitHub SHA-256, `ditto -x`, `xattr -cr`
(a quarantine flag left on the bundle translocates the next launch, which
registers the helper from a mount that is gone by the one after), then a
`SecStaticCode` check of the bundle *and each helper binary* — valid,
Developer ID, `notarized`, `wiki.qaq.iGhostVT` at the release's version
and build, and the Team ID the installed copy carries. Same team is the whole point:
BTM's launch constraint and every TCC grant (Documents, Local Network…)
are keyed on it, so a same-team update keeps them and nothing re-prompts.
It is copied beside the old one (`/Applications/.iGhostVT.app.update-<pid>`,
swept at the next start if left), checked again there, and swapped in with
one `renamex_np(RENAME_SWAP)`; `installed` is said right then. A running
app is then asked to quit (`iGhostVTProtocol.updateQuitNotification`,
believed only when its own `Info.plist` on disk changed) and the helper
opens the new copy once the old process has exited (kqueue `NOTE_EXIT`,
then `open`, checked and retried while LaunchServices still counts the
old one) — Sparkle's order. Up to 1.6.29 the app relaunched itself with
`createsNewApplicationInstance`, a second instance beside the first, and
the Dock kept a tile for each. An app that has not quit within 20 s is
sent `updateInstalledNotification` instead, the only notice an app from
before 1.6.30 knows, which it answers by relaunching itself; should it
leave later with no copy running, the helper opens one then. An app that
was not running is opened with `open -g`. The app flushes its
preferences before it exits, or the remote-tab ledger it just wrote could
be lost. The new copy's launch-agent
rebind restarts the helper — which ends every session on the Mac, the
price of any helper update. A copy with
no Team ID (ad-hoc, a local build), one outside `/Applications`, or one
this user does not own is `unsupported`, and the menu falls back to the
download above; `mac-install.sh` therefore hands the bundle to the user.
`IGHOSTVT_UPDATE_FEED` (an https or file URL, set with `launchctl setenv`
before the helper starts) points the check at a document shaped like
GitHub's — the way an unreleased build is tested; every check above still
applies. A Mac signed with another team (`mac-update-from-github.sh`'s
local re-sign) never matches the release's team and updates by hand.

**A paired device says what it runs, and the Mac's list updates several
at once.** From 1.6.30 every remote `hello`'s reply carries the host's
whole release (`installedVersion`, stamped by `ighostvtd-remote` — from
1.6.43 the version and the build, `1.6.43-455`, the release id; never
`appVersion`, which another device reads as a release line) and whether
it updates itself (`selfUpdating`, from `MacUpdater.updatesItself`, read
once at the helper's start: a Developer ID copy of this user's in
`/Applications`; never a device). `RemoteDaemonLink` hands each hello's
answer to `RemoteHostVersions`, so the list fills in from the asks the
session catalog makes anyway; a host from before says neither, and the
list asks its updater instead (`probe`: a `hostUpdate` with no flag
states what is installed and starts nothing). The Mac's Accessible
Devices sheet selects the Finder's way (click, ⌘, ⇧ — modifiers read off
`NSEvent`, since a SwiftUI tap does not say) and its Check for Updates,
like each row's own button, runs `HostUpdateBatch`: every chosen device
checks, one alert confirms the install on all that found an update, and
each then downloads, verifies and installs on its own, its phase on its
row (a bar while it downloads). It outlives the sheet; a newer run
retires a host's run, whose asks then change nothing. The
iPhone and iPad keep `HostUpdateFlow`'s alerts for one device.

## The MCP server

`ighostvt-mcp` lets an AI app — on this device or another one on the local
network (FlowDown, say) — drive terminals over MCP: Streamable HTTP on port
`MCPConsent.port` (18765) at `/mcp`, OAuth 2.1 with dynamic client
registration and PKCE, and the tools `shell_exec` and `session_*`, which
reach only the sessions it opened (attribute `mcp=1`). Settings ▸ Advanced ▸
MCP (the Mac's Advanced pane) turns it on; it is off by default, and Ghost
Remote has none.

- **The daemon's child, nothing else.** `MCPSupervisor` in the proxy keeps
  the switch as a file only it can write, as remote access does, and spawns
  the server beside its own executable (`/usr/libexec` on the device,
  `Contents/MacOS` on the Mac). `PeerAuthenticator` admits it for being that
  child — pid and path — and never by its path or signing identifier, which
  `make check` holds: a copy run by hand reaches nothing. The server drops to
  mobile on the device before it reads a byte, keeps its OAuth state in the
  session user's `Library/Application Support/iGhostVT`, and holds one
  daemon connection for as long as it runs — that keeps the daemon resident,
  and its loss makes the server exit, so a daemon that comes back never
  meets an orphan on the port. `PeerRelay` lets it send the session
  operations, its two consent questions and its client count, never the
  management operations, `shutdown` or `hostUpdate`.
- **This device and the local network, by their own names.** Since 1.6.39
  the server listens on every address (it was loopback only), off tunnels
  and cellular, and serves a peer only when `RemoteNetwork.isLocal` says it
  is on the local network or this device — the rule remote access uses,
  which is why that file lives in `Shared/Network`, joined by the MCP
  target. OAuth discovery has to name the server the way the client reached
  it, so the issuer is `http://` plus each request's `Host` as sent
  (`MCPRouter`), and only a name the server is reached by on its own is
  taken — an IP address, `localhost`, or a `.local` name; any other `Host`
  (a DNS name pointed at the device: rebinding) is answered 421 before
  anything is read, and `Origin` is held to the same names. Settings hands
  out `http://<LocalHostName>.local:18765/mcp` (`MCPServerAddress`, read
  from configd by `dlsym`, since SystemConfiguration's header keeps it to
  macOS), falling back to the device's address on the network, beneath
  `http://127.0.0.1:18765/mcp` for an app on the device itself. The link is
  plain HTTP: a token crosses the network in the clear, and the consent
  below is what decides who gets one.
- **Settings shows the address and the count, and forgets all at once.**
  The server tells the proxy how many clients hold a token
  (`reportMCPClients`) as it starts and whenever that changes, and
  `mcpStatus` carries it. On iPhone and iPad the section lists the two
  addresses — a tap copies one, and the text can still be selected
  (`MCPAddressText`) — Authorized Apps with the count, and Forget All above
  zero; on the Mac the switch is followed by a button that opens the same in
  a sheet (`MacMCPServerSheet`), where a click copies. There is no forgetting one app: nothing
  tells one client from another. The switch reads MCP Server, and the
  footer names no client app.
- **Consent is the app's, while Settings is open.** The OAuth consent page
  is served on a port anything on the device or the local network can
  reach — an App Store app included — so a form there proves nothing: the
  first version of this server took `POST /authorize decision=approve`, and
  any local process registered itself, fetched the page, posted its own
  approval and had `shell_exec`. Now the server asks the proxy
  (`beginMCPConsent`) and polls (`mcpConsentState`); only the app may
  answer (`answerMCPConsent`), and only while its settings page is up,
  which holds the consent window (`setMCPConsentWindow`: renewed every
  30 s, lapsing three minutes after the last renewal — long enough to
  switch to the client and back — and closed, refusing what waits, as the
  page goes; the Mac's sheet is part of the page). With no window open a
  request is refused before anyone is asked, so nothing in the background
  can raise one. Each request carries a six-digit code that the consent
  page and the app's alert both show, so the person allows their client's
  request and not one raised beside it. The page polls `/authorize/status`
  with its own script (a CSP nonce) and is sent to the client's redirect
  with the code, or with `access_denied`; its Cancel is the only thing the
  form still posts. Its colours are custom properties on `:root`, which
  dark mode changes: a dark rule written before a base rule of the same
  specificity loses to it, and 1.6.38's page drew white text on a white
  card.
- `LocalHTTPServer` names the port once, in `NWListener(using:on:)`. The
  loopback-only listener named it in a required local endpoint instead;
  named in both places the listener failed with EINVAL, and the fixed port
  never bound.

## Ghost Remote

The `GhostRemote` target is a second app built from the same sources: the
remote-access client alone, for an iPhone or iPad without custom firmware.
It runs sandboxed, has no daemon, and ships as an ad-hoc signed `.ipa`
(`make ipa`) that whoever installs it re-signs — never through the App Store,
because pairing uses the system's private SPAKE2+ (`CoreCryptoShim`). It
shares `Version.xcconfig` with iGhostVT on purpose: a paired device must be
on the same release line (`RemoteAccess.isCompatible`), so the two apps are
cut from one tag.

- **One switch, `AppEdition.isRemoteOnly`** (`GHOST_REMOTE` in the target's
  `SWIFT_ACTIVE_COMPILATION_CONDITIONS`). Code reads the constant rather
  than `#if`, so both apps compile every branch. The local daemon is closed
  at its three doors — `XPCDaemonLink.init`, `oneShotRequest`,
  `closeSessionsForQuit` — and everything built on them fails soft.
- The target shares the `iGhostVT/` folder with its own exception set: it
  drops the app's `Info.plist` and `InfoPlist.xcstrings` (its own are in
  `GhostRemote/`) and the four Shortcuts intent files, which only speak to
  a local daemon. `ShortcutBridge` stays.
- Every tab is remote. `TabManager.newTab` sends an origin on this device
  to the active tab's device, else `RemoteTabDefaults.preferredHostID`, and
  with nothing paired opens Settings ▸ Remote Access and no tab — the `+`
  is the way to pair. The menus lose this device's rows.
- A cold launch reattaches through `RemoteTabLedger`, written whenever a
  window goes to the background (iOS kills a suspended app without a
  word), and a return to the foreground retries every tab's link at once.
  Leaving with a remote tab open — in either edition — holds a background
  task (`RemoteBackgroundGrace`, no `UIBackgroundModes`: none of them is
  this), so a short trip away keeps the links, a transfer included; it
  ends on return, when iOS calls time, or with the last remote tab.
- The Live Activity, and no other widget: `GhostRemoteWidgets` builds the
  `iGhostVTWidgets/` sources a second time (bundle id
  `wiki.qaq.GhostRemote.widgets`, a host's bundle id must prefix its
  extension's), named for this app through `WIDGETS_DISPLAY_NAME`, which
  each widget target sets and the extension's Info.plist reads. It asks
  for no entitlement — Live Activities need only `NSSupportsLiveActivities`
  — but it is one more App ID for whoever signs the .ipa, which a free
  account has few of; it was left out for that reason until people asked
  for the activity. A suspended app's links are down, so the activity
  shows the tabs as they were until the app comes back. The bundle id is
  rewritten by most signing tools, so nothing may depend on it.
- CI's `package-ipa` job builds `GhostRemote-<release id>.ipa` from the
  same commit, version and build as the debs (`make ipa` seals the extension first, then the
  app), refuses one carrying any extension but `GhostRemoteWidgets.appex`
  or any entitlement on either (a free
  certificate cannot grant it, and AltStore 2 refuses an app whose
  entitlements or usage descriptions differ from its source), and the
  Release run attaches it beside them. The AltStore source,
  `Documents/Web/altstore.json`, is checked in with only what never changes;
  the Pages run (`Scripts/update-altstore-source.py`) fills in each recent
  release's .ipa — version, build, minimum OS and usage descriptions read
  off the bundle itself — plus the pre-2.0 fields SideStore and older
  AltStore read. Never write a version into the checked-in file.

## Layout

FlowDown-style: `iGhostVT/main.swift` (manual `UIApplicationMain`, which on
iOS first deletes this bundle's `.savedState` through `SceneRestorationReset`
— never on the Mac, where that folder holds AppKit's window frames) +
`Application/` (delegates) + `Backend/` (sessions, theme, transport) +
`Interface/<feature>/` + `Resources/`. The daemon is two programs:

- `iGhostVTDaemon/` builds `ighostvtd`, the proxy: `main.swift` +
  `Server/` (`DaemonServer` listener, `PeerAuthenticator`, `PeerRelay` per
  connection, `IOSupervisor` owning the child and the socket).
- `iGhostVTIO/` builds `ighostvtd-io`, the session host: `main.swift` +
  `Link/` (`IOHost`, and `PeerSession` — the old connection handler, now
  reached over the socket) + `Session/` (registry, PTY) + `Shell/`.
- `iGhostVTDaemonShared/` is compiled into **both**: `System/`
  (`RuntimeEnvironment` bootstrap paths, `PrivateSystem` C shims, `DescriptorIO`,
  `DaemonError`), `Logging/`, and `Link/` — `IOWire` (the frame format and
  the XPC ⇄ bytes codec) and `IOChannel` (the framed non-blocking socket with
  the read-pause / write-backpressure hooks flow control needs).

`iGhostVTCLI/` builds `ighostvt-cli`, a second *client* of the daemon —
one-shot commands (`list`, `capture`, `send`, `new`, `kill`), never an
interactive attach, so it neither holds a session nor touches the terminal
it was run from. It compiles `Shared/Protocol/`, and `Shared/Remote/`,
`Shared/Network/` and `Shared/Wire/` for `--host` (below), and nothing else
the daemon uses: its
own XPC client (`DaemonClient`), the `capture` screen model
(`ScreenRenderer`), and the `send` key vocabulary (`KeyNames`). `ighostvtd`
depends on it, so every `-scheme ighostvtd` build produces it beside
`ighostvtd-io`. It ships *inside the app bundle* on both platforms
(`/Applications/iGhostVT.app/ighostvt-cli`, with a relative `/usr/bin`
symlink in the deb; `Contents/MacOS/ighostvt-cli` on the Mac) because the
daemon admits a peer by its executable path, and one rule then covers both
clients.

Shared XPC protocol in `Shared/Protocol/`, `ActivityAttributes` in
`Shared/Activity/`, the `TerminalTransport` seam in
`iGhostVT/Backend/Transport/` beside its XPC implementation (a plain file
in the app target — it was a local package once, and the module boundary
bought nothing). Prose lives in
`Documents/` — `ARCHITECTURE.md`, `Research/`, `CaseStudy/`, and `Web/`, which is the
GitHub Pages source: `.github/workflows/pages.yml` publishes `Web/`, so
the repo's Pages setting is **GitHub Actions**, not the legacy `/docs`
branch folder. Keep the site's `index.html` and `icon.png` at `Web/` root —
`manifest.json` and the AltStore-style clients fetch
`https://owngoal-dev.github.io/iGhostVT/icon.png`.

Settings ▸ About ▸ Licenses (`LicensesView`) is generated, not written: the
app target's **Collect Licenses** build phase runs
`Scripts/collect-licenses.py`, which writes `Licenses.json` into the bundle
from the repository's `LICENSE`, the vendored notices under `Licenses/`
(one folder per component, `LICENSE` + `notice.json`), and every package
pinned in `Package.resolved` — its checkout under DerivedData's
`SourcePackages` is walked for LICENSE / COPYING / NOTICE files, nested ones
included (that is how the iTerm2 color schemes and bash-preexec notices
inside libghostty-spm get in). `Licenses/ghostty/` exists because
libghostty-spm ships Ghostty as a prebuilt XCFramework and a binary carries
no license file; its version is read from the checkout's `Ghostty.ref` (the
pinned Ghostty commit — the package dropped `Ghostty.version` when it moved
to commit-only pins in 1.5.20260903).
A pin without a checkout, a checkout without a license, or GPL-family text
anywhere in the set fails the build — the .deb once shipped Ghostty's GPLv3
shell integration by accident, and this is the last check that it stays out.
The phase runs under Xcode's script sandbox, so every file it reads under
`SRCROOT` is a declared input; a new vendored folder must be added to the
phase's `inputPaths` in the pbxproj or an edit to it will not re-run the
phase. `make check` requires the phase and the Ghostty notice; both
packagers refuse a bundle without `Licenses.json`.

The `ighostvtd` target depends on `ighostvtd-io`, so `-scheme ighostvtd`
builds both and they land side by side (`/usr/libexec` on device,
`Contents/MacOS` in the Mac bundle); the proxy finds the child beside its own
executable. All three folders are file-system-synchronized groups, so a new
subfolder joins its target on its own — but `make harness` compiles by hand
and has to find them, so it globs `iGhostVTDaemonShared iGhostVTIO
iGhostVTDaemon` recursively; keep it that way.

The proxy ⇄ io wire: `[u32 len][u8 kind][u64 peer][u64 tag] payload`, kinds
request / reply / event / peerGone, payload a self-describing encoding of the
XPC types the protocol uses (a descriptor or mach port is refused, not
half-forwarded). `tag` 0 means a request that wants no reply, and every
event. The proxy stamps a unique peer id per connection; io makes a
`PeerSession` on first sight of one and retires it on `peerGone`.
When the proxy reports a peer gone, io drops every frame still queued for
it that has not begun to leave (`IOChannel.discardQueuedFrames`): the proxy
would only read them to throw them away, and while they sit there the
backlog keeps every other session's PTY paused. A frame already partly
written stays, so the stream keeps its framing.

The wire is protocol version 2 (`iGhostVTProtocol.version`) since 1.5.0,
which made every reply field the 1.4 line added (`fgshell`, `attrs`)
required and took out each fallback for a daemon that lacks one; the app,
the helpers and the CLI ship together, so a mismatch is only ever an
install caught halfway, and says so (`unsupportedVersion`).

Data flow: one `TabManager` per `UIWindowScene` (owned by `SceneDelegate`);
each `TerminalTab` owns a `TerminalSessionStore`, which drives a
`TerminalTransport`. Daemon sessions outlive the app —
`disconnect()` = detach, `closeSession()` = kill; `DaemonSessionLedger`
persists session IDs so a cold launch reattaches (256 KiB replay, below).
Those IDs never repeat across `ighostvtd-io` processes
(`SessionIDReservation`, a block counter kept beside the daemon log): after
io dies a kept ID must name nothing, so the attach fails and the tab opens a
fresh shell. A counter restarting at 1 handed a reconnecting tab whatever the
replacement had opened under its old number — a CLI `new` included.
SSH later = another `TerminalTransport` implementation; don't collapse the
seam.

**A replay is never the raw buffer.** The buffer is raw output trimmed from
the front, and a terminal fed it as it is starts mid-session: a cut CSI
prints its parameters, a cut character prints U+FFFD, every mode set before
the cut (the alternate screen, mouse reporting, bracketed paste, the kitty
keyboard flags, modifyOtherKeys, the scroll region, charsets, the pen) is
gone while the program still running expects it, and the history played
again is *acted on* again — its DA/DSR/DECRQM/XTVERSION/colour questions
answered into the program's input, an OSC 52 rewriting the clipboard, a
notification posted, a ZMODEM transfer drawn as a screen of binary (what
"reopening a terminal after sz shows garbage" was: the transfer's start had
been trimmed, so the app's scanner never found a header to cut from). So
`ighostvtd-io` keeps the buffer as a `SessionOutputLog`: the bytes, their
place in the session's whole output stream (`startOffset`, `endOffset`),
and the terminal state at their start, read off every byte once as it is
trimmed by `TerminalStreamTracker` — Ghostty's own parser (the
`Parser.zig` state table, `stream.zig`'s ground-state UTF-8, the parameter
and string-terminator rules) at the pinned commit, with the state model
(`TerminalReplayState`) following `Terminal.zig` and the termio stream
handler: which modes Ghostty keeps, 1049's cursor save, DECKPAM as mode 66,
the mouse event and format as one value each, DECSTR, RIS, the eight-entry
kitty stack per screen with its wrapping. An attach gets one of two replays
(`outputOffset` on the request, `outputResumed` on the reply):

- a **continuation**, when the client names how much of the stream it
  holds and everything after that is still buffered (and no more than a
  replay's worth): those bytes, unchanged. The tab keeps its position in a
  `SessionOutputPosition` across its transports (in memory only — a cold
  launch holds nothing), so a link that drops — a cut peer, an iOS
  suspension past the proxy's grace, a remote network change, a session
  taken back with Use Here — resumes with no gap and nothing printed twice.
  Nothing local may be written into the terminal between the two links: the
  store no longer prints "Connection lost. Reconnecting…" (the pill says
  it), because a line of ours would sit inside the program's output and move
  its cursor. Failures still print.
- a **rebuild** otherwise: a preamble written from the state at the replay's
  first byte (back to the primary screen, DECSTR as a baseline, then every
  setting the stream ever touched at its value there — touched *anywhere* in
  the buffer, since the reader may be a terminal that already showed the
  session further along), then the newest output from the first point
  Ghostty is between sequences, characters and transfers, with every
  question, OSC 52, notification, ENQ, answered kitty-graphics command and
  ZMODEM conversation left out. A stretch left out whose introducer also
  ended something kept is replaced by what ended it (ST for a string, CAN for
  an unfinished CSI or a half-read character or a transfer), or what came
  before would run on. A replay that ends inside a sequence begun before it
  ends with a prefix that puts Ghostty's parser in an equivalent state, so
  the live rest of it is not printed; one that ends inside a transfer says
  so (`transferUnderway`) and the app's engine, unless it is resuming its own
  download, swallows and cancels the sender's stream. Snapshots (the CLI's
  `capture`, the Shortcuts) get the rebuild too.

The client tells the two apart by the reply: `outputResumed` is a
continuation (fed as live output, through the ZMODEM engine); an
`outputOffset` without it is a rebuild, which brings its own clean slate; no
`outputOffset` at all is a host from before this, whose raw buffer still gets
the old `ESC[H ESC[2J` prefix. Both fields are optional both ways, so any
patch of the line talks to any other. `Tests/ReplayStream` (`make test`)
checks the boundaries, the exclusions, the continuation, the kitty stack,
and the property the rest serves — over thousands of random streams of
modes, screens, strings, fragments, C1 bytes and transfers, a fresh terminal
and one that already showed the session both end, after the rebuilt
replay, in the state the whole stream left. The PTY harness checks it on a
real session and over the proxy wire.

The CLI reaches those same sessions without disturbing them. Attach is
exclusive — one peer per session, a second gets `sessionBusy` — so
`ighostvt-cli` never attaches: `snapshotSession` (op 11) answers with the
size, the foreground process, and the replay buffer, exactly as an attach
reply does but leaving the attachment alone, and `injectInput` (op 12) is
`write` without the attachment gate. Neither is any new trust — every peer
is already past audit-token authentication and can `closeSession` anything
it can list. `listSessions` rows carry the live `proc`/`fgshell` and the
shell's `cwd` (the same kernel read `inheritDirectoryFrom` uses) so a
session can be named by something better than its id. The app sends neither
op; the daemon's `write` and attach paths are untouched.

`ighostvt-cli remote …` (`status`, `on`/`off`, `pair [--wait | --end]`,
`revoke`, `name`, `relay <file> | --remove`) sends the management ops
Settings ▸ Remote Access sends (20–26), and is no new trust either: the
CLI has the rights of whoever runs it, and any admitted local peer may
already send them. The pairing code alone goes to stdout; `--wait` ends the
window if interrupted. On the Mac it must run as the agent's user — root is
refused by the uid check, so the CLI says so before trying. `relay` is Mac
only and writes the *app's* file (`RelayConfiguration.macStoreSubpath`,
`mkstemp` 0600 then `rename`) as that user before handing the helper the
same bytes, then posts `RelayConfiguration.storeChangedNotification` so a
running app drops its cache: setting the helper alone would be undone by
the app's next reconcile, which sends the app's file — or none. `on` and
`pair` reconcile the same way once the helper listens. On the device
`relay` still refuses: the CLI may be root there, which never writes into
mobile's directories, and nothing tells a running app to read the file.

`ighostvt-cli --host <host> list|capture|send|new|kill` (or
`IGHOSTVT_HOST`) sends the same session commands to a paired host's
`ighostvtd-remote`, and `hosts [--nearby]` / `pair <host> [code]` list and
pair hosts. The CLI is *this device* to those hosts, not a device of its
own: it reads the app's pairings (`RemoteHosts.json`, the app's relay, and
`Remote.deviceID` / the device name from the app's preferences domain), so
every host the app paired with works at once, revoking the device revokes
both, and a host the CLI pairs shows up in the app. `RemoteDaemonClient` is
`RemoteDaemonLink` cut down to one command — the same TLS and the same
hello with the same proof, the remembered address, Bonjour and the relay
raced, no heartbeat or reconnect — and every op it sends is one the
helper's `sessionOperations` already admits, so the helper did not change.
A remote `new` detaches the session before it leaves: a host holds a lost
device's sessions for `reconnectGraceSeconds`, which would show the new
terminal as in use elsewhere for that long. Root is refused (it would read
another account's keys); on the device the app's home is found from the
CLI's own path — the jbroot's `var/mobile` under roothide, `/var/mobile`
under rootless. **Both processes write `RemoteHosts.json`**
(`PairedHostFile`): every change is a read-modify-write under `flock` on
the directory, reading the file afresh inside the lock, and the file is
replaced whole (`mkstemp` 0600, then `rename`), so a reader never sees half
of one. The app keeps it in a `PairedHostCache`: a change re-reads the file
first when its stamp (device, inode, size, mtime — every write is a new
inode) is not the one cached, and a dispatch source on the *directory*
(the file itself is replaced on every write) brings in the CLI's writes.
The watch ignores a stamp it wrote itself and announces only hosts that
differ, so what the app does in answer (`syncName` writes) cannot come back
as another change — `Tests/PairedHosts` (`make test`) runs real processes
against it: concurrent writers lose nothing, own writes are silent, an
external one is announced once, an answer that writes loops nothing. No
Darwin notification is posted. Every file in `Shared/Remote` joins the CLI.

**The drop zone is the relay's and the CLI's alone** (`ighostvt-cli drop
[--relay <file>] ls|put|get|rm`, `Relay/internal/relay/drop.go`, the
`drop` role in `Relay/PROTOCOL.md`): files a member of the relay leaves
there for any other member, so a file moves between devices as a TCP
stream instead of base64 typed into a shell. Nothing in the app, the
daemons or the remote wire knows about it, which is why it needed no
breaking release: the relay protocol stays version 1 with one more role,
and a relay that predates it answers the unknown role `invalid`, which the
CLI reports as "no drop zone". The relay makes each file's id, stores it
under that id only, keeps name / size / mode / mtime / SHA-256 in the
manifest (in memory, mirrored to `drop/manifest.json`), and never decodes
a byte. A file is held by every open connection that put or got it and
goes `DropTTL` (30 min) after the last one closed; `ls` holds nothing; the
zone is emptied when the relay starts and when it stops. The CLI
compresses with the vendored zstd (`Shared/Zstd`, compiled into the CLI
target alone, by name — see its README) on one thread at a fixed level, so
a cut-off upload is resumed by compressing again and skipping what the
relay already has; a download lands in a `.part` file beside its
destination, is decoded into a temporary file, checked against the
manifest's size and SHA-256, and only then renamed into place (with the
uploader's permission bits, never set-id ones, and its mtime). Names are
checked on both sides — one path component, no control or bidi/format
characters — and printed escaped, because a member chooses them and
another member's terminal shows them. **The drop zone is not encrypted**:
it rides the relay's plaintext control connection and sits on its disk as
zstd. That was the user's call (2026-10-17) — the relay is theirs — and the
README says so; don't describe it as end to end.

`Scripts/mac-install.sh` is the unattended Mac install built on it: root
copies the notarized bundle into `/Applications` (SHA256SUMS + `spctl`
checked, `xattr -cr`, owned by the user so it can update itself), and every other step — the open-at-login LaunchAgent
(`wiki.qaq.ighostvt.open-at-login`, plain `open -g -b`), the relay file,
`remote on`, `remote pair` — runs as the user through `launchctl asuser`.
What it cannot do is grant Local Network: that is no TCC entry, no MDM
payload exists for it, and TN3179 exempts launchd *daemons* and root, never
an agent — the helper's prompt is attributed to iGhostVT.app. Until someone
allows it the helper still accepts connections and registers with a relay
on the internet, but its Bonjour advertisement is blocked, so nearby
devices do not see the host. The app itself browses only when something is
paired or Settings ▸ Remote Access is open (`askRemoteDevices` uses
`startIfPaired`): the Mac's menu bar fills the New Tab on Device element
at launch, and browsing from there raised the prompt on a first launch with
nothing to find.

A session held by another device shows the tab's "In Use on …" card, and
Use Here takes it. Coming back to the app is taken as that answer once:
every scene arms its tabs as it enters the foreground
(`TerminalSessionStore.armForegroundTakeover`), and the first time a tab
is in front afterwards a session another *device* holds is taken back on
the spot — another window of this app (no holder name) never is. The arm is
spent by that takeover, by a fresh attach, or by five seconds in front
still connected (a link that looked alive on return may have died while
suspended, and its reconnect is what meets the holder); a later loss shows
the card. No two devices can trade a session on their own: each takes it
at most once per return to the foreground, and only a person brings an app
forward.

`setSessionAttributes` (op 14) is the one thing the app keeps *in* a
session: a string→string dictionary (`attrs`) that `ighostvtd-io` stores on
the `PTYSession`, never reads, and hands back in the open reply (empty),
every attach and snapshot reply, and every `listSessions` row. The request
replaces the dictionary whole — the key is required, empty clears it — and
anything past 16 keys or 4 KiB of UTF-8 (keys and values together), or a
non-string value, is `invalidRequest` with nothing applied. Same trust as
`closeSession`: any admitted peer, attached or not, but only on a live
session (`unknownSession` otherwise). The attributes die with the session,
and with an io crash, since every session does. The proxy forwards it like
any other op and did not change. The CLI's `list`
shows the `lock` key as a LOCK column. The `title` key is the title the tab
shows (its reported part, at most once a second, newest wins), so a paired
device's new-tab menu names the terminal word for word as this one does,
on one line — the process under it read as noise in a list of agents that
all run the same binary. Whenever a device holds a terminal, Open All
sits right under its New Terminal and attaches every one not already open
here — greyed once all are, gone when the device holds none. The
`fontoffset` key is the tab's own text size against the device's Settings
▸ Text Size, signed points (absent at zero): an offset, so a session
zoomed on the Mac opens on the phone as much bigger than the phone's
setting. It follows the lock's rules — taken on a reattach, the tab's sent
when it changed with no link — and a pinch reaches the session at most
twice a second. Since a request replaces the whole dictionary, a tab
keeps every key it does not own (`sessionOtherAttributes`) and sends it
back with its own; an app from before 1.6.36 does not, so a session held
by one loses its offset at the next retitle. That is a size, and accepted.

**Text size is the setting plus the tab's offset** (`TerminalFontSize`,
`TabFontSize`). Settings ▸ Text Size is every terminal's size and moves
every open tab when it changes; a pinch, ⌘+ / ⌘−, or the tab menu's Text
Size moves only that tab's offset, and Actual Size clears it — none of
them writes the setting. (Up to 1.6.35 ⌘+ stepped the setting from its
own value while the pinch did not, and ⌘0 put the tab at the size it was
opened at and the setting at the platform default.) A live surface is
only ever resized through `set_font_size`: the surface option's
`fontSize` is part of its identity, and changed on a mounted view it
rebuilds the surface, grid and scrollback gone — so the option is the
size the tab was made at, and a surface made later from it is brought to
the tab's size on its first report (`reportingSurface`). A zoom the
surface makes by itself — a pinch, or Ghostty's own binding when the
app's shortcut is off — is read back off the size it reports; the sizes
asked of it are remembered until they come back, because reports arrive
a turn late and coalesced, and the stepper tapped twice would otherwise
hear its first size as a zoom. A change of the setting also rewrites each
tab's generated config, so Ghostty's own `reset_font_size` lands on it.

`uploadFile` (op 15) puts a file on the daemon's device for a shell there
to read: what a drop on a *remote* tab pastes, since no path on the app's
device means anything to that shell. Begin (`fileName`, `fileSize`, and the
client's own `upload` id, so a begin resent after a lost answer finds the
same upload) answers the `path`; parts (`upload`, `offset`, `data`, at most
`uploadChunkByteCount`) follow; `upload` alone asks how much is there, and
with `cancel` gives it up. Every reply carries `offset`. The state lives in
`ighostvtd-io` (`FileUploadStore`), keyed by upload, never by peer: a weak
link drops mid-file, the client comes back as another peer, asks, and
carries on. An upload with no part written for fifteen minutes is given up
(asking does not count), and while one is pending the idle `shutdown` is
refused. A part may overlap what is there — an old link's parts can land
after the new link asked — and only its new end is written; one that would
leave a hole or run past the size is `invalidRequest`. **Offsets are the
client's: compare, never add before checking** — an overflow trap in io
kills every shell on the device. Files land in
`<bootstrap>/var/lib/ighostvt/upload/<id>/` (root-only, unlike `/var/tmp`,
where any user can take the name first; the user's temporary directory on
the Mac); begin refuses a file that would leave under a GiB free. The file
*and its id directory* are handed to the session user, so everything under
the root is treated as theirs: reached by descriptor, `O_NOFOLLOW`, removed
one `unlinkat` at a time, a day after it was made. The client
(`DaemonFileUpload`) uses a link of its own and sends parts *in file order
from one task* — sent from the group's child tasks they left in whatever
order the tasks ran, and the host saw holes — eight unanswered at most,
halving after a timeout. A request gives up only when the link has answered
*nothing* for 30 s (a part queued behind two megabytes on a slow link is
not dead), the upload after three minutes without progress. Cancel closes
the link at once and pastes nothing; every failure after begin, cancel
included, tells the host to remove the partial file over a fresh link. The
file's size and modification time are checked before and after, so an edit
during the copy fails it. `ighostvtd-remote` forwards the op like every
other session op.

The app's Shortcuts actions (`iGhostVT/Backend/Shortcuts/`, iOS 16+ behind
`#available`) are the CLI's verbs a third time. `ShortcutDaemonClient` is
the CLI's one-shot client with `async` in place of the semaphore — every
headless intent opens a connection, makes its requests, and cancels; none
attaches. One thing to know: the daemon attaches a *new* session to the
peer that opened it, so an intent that opens a session for a tab must
cancel its connection before `TabManager.openTab(attachingTo:)` — that is
why `OpenNewTabIntent` goes through `withConnection` first. Foreground
intents (`openAppWhenRun`) go through `ShortcutBridge`, which picks a
scene (the one showing the session, else the frontmost) because there is
one `TabManager` per window; it also answers `ighostvt://session/<id>` and
`ighostvt://new`, and `ighostvt://new?directory=<canonical-path>` for a local
folder. `TerminalLink` rejects commands, unknown or duplicated query fields,
relative paths, embedded NULs, missing folders and non-directories; it resolves
symlinks before handing the directory to `TabManager.newTab(.directory)`.
A folder's own `file://` URL is the same link, checked the same way, so a
folder opened with the app (`open -a iGhostVT <folder>`, a file manager's
"open in terminal") opens a tab there; the bundle declares no document type
for it.
A request that launches the Mac app reaches the window after it connected,
when a launch with nothing to resume would already have opened its fresh
tab. `LaunchRequest` tells such a launch apart before the first scene
connects (no `aevt/oapp` Apple event as AppKit finishes launching), and the
fresh tab waits for the request, opening only if the window is still empty
or after a second. Never open the fresh tab and close it for the request: a
zsh killed while it reads its history leaves `$HISTFILE.LOCK`, and the next
shell waits ten seconds on it.
Ghost Remote refuses this local-directory form. Nothing in a URL is typed into
a shell. `Tests/TerminalLink` covers this public navigation boundary. Run Terminal
Command decides "done" as *foreground is the shell again and the transcript
changed* — a fast command can finish between two polls, so the shell flag
alone would report the old prompt as the result. Intent strings live in
`Localizable.xcstrings` like every other string (keys are the English text;
parameter summaries keep their `${param}` placeholders);
`Scripts/xcstrings-dump.py` writes the catalog in Xcode's own layout so a
scripted edit diffs as its additions only. `ScreenRenderer` and `KeyNames`
moved to `Shared/Screen/` for this, synced into the app and the CLI.

`capture` renders the replay itself (`ScreenRenderer`): the daemon keeps
bytes, not a grid, and libghostty could only turn them into a screen through
a live surface with a renderer attached. It is the subset that decides where
text lands — cursor, scroll region, erase, insert/delete, alternate screen,
character width — with attributes parsed and dropped, no reflow, and a
resync at the first byte that cannot continue a sequence (a host from
before rebuilt replays sends its buffer trimmed from the front, so its
first bytes are routinely a fragment; a current host's snapshot starts on a
boundary). `Tests/CLIRenderer` is its own harness, run by `make test`.

Quitting is the app's decision, made in `applicationWillTerminate` from the
tabs of every connected scene (which is why the Mac app opts out of
automatic and sudden termination — `NSSupportsAutomaticTermination` and
`NSSupportsSuddenTermination` false in `Info.plist`: a quit that skipped the
callback would leave every idle shell behind, and one AppKit chose to
reclaim memory would do it without anyone asking): with Background
Activities on (`SessionKeepAlive`, the default) every session stays in the
daemon, idle shells included, and with it off the shells this app's own
tabs run on this device's daemon go (`TerminalTab.daemonSessionID`) —
never a remote tab's session, and never one a paired device opened here
or holds. Remote access holds the switch on — shown on and greyed out,
the stored choice back once remote access goes off — because a quit that
ended this device's shells would end what a paired device was using; the
app reads the helper's switch from the last `remoteStatus` it heard
(`HostSessionWatcher` mirrors it into `SessionKeepAlive.remoteAccessKey`),
so the quit asks the daemon nothing. The switch
was taken out after 1.6.5 as Keep Sessions Running and came back under
this name; Ghost Remote has none. The kills travel over one blocking
one-shot connection (`XPCDaemonTransport.closeSessionsForQuit`) — not the
tabs' transports, whose `closeSession` is fire-and-forget on a queue the
exit outruns — and the call polls `listSessions` until the closed sessions
are gone, because a close reply only says the SIGHUP was sent. A session
another device holds is that device's and is left alone. The next launch asks nothing: its first window adopts
every session no tab holds and reopens every remote tab the last run had
(`RemoteTabLedger`, written as a window goes to the background and again
at terminate, in both editions), each taken back from whoever holds it.
A question was tried in 1.4.17 (Restore / Discard) and taken out — the
answer was always Restore.

Opening is the other half, beside it in Settings ▸ Sessions (General on
the Mac): New Session
at Launch (`SessionLaunch`, on by default) decides whether a window with
nothing to resume starts a shell. It applies to a window the app opens with
no other terminal window up — a launch, or the first window back after the
last closed — and never to one opened beside another (⌘N, New Window),
which was asked for. Leftovers are resumed either way, and a window that
opens with nothing shows `EmptyTabsView`. The shell it starts is always
this device's (`newTab(.home)`, whatever reopened remote tab is in front);
Ghost Remote neither offers nor reads it — its launch opens nothing, and
only a window opened beside another gets a terminal on the preferred
device. `populate(movingSession:isOnlyWindow:)` is the one place it is read.

The app never asks the daemon to exit. **The daemon is demand-launched on
both platforms and leaves by itself**: `IOSupervisor` arms a timer whenever
no peer is connected (`idleExitDelay`, 30 s) and, when it fires, sends the
child a `shutdown` under its own reserved peer id (`supervisorPeerID`). The
child's `registry.isEmpty` guard refuses while a session is held — the
question is asked again a delay later, which is how the last shell exiting
is noticed — and grants it otherwise; the child exits 0 and the proxy
follows. A peer registering while that answer is in flight takes the exit
back (the child goes, a fresh one is spawned, the proxy stays); the client
is cut and reconnects as after any interruption. Both plists say
`RunAtLoad` + `KeepAlive = {SuccessfulExit = false}` + `MachServices`: a
crash restarts, the idle exit stands, the next lookup demand-launches, and
`make check` holds both to it. While remote access is on,
`ighostvtd-remote` keeps one connection open for as long as it runs (a
dormant one holds none), so the
daemon is resident exactly as long as the switch is on — the daemon itself
knows nothing about it. `shutdown` stays in the protocol for any client
that wants the same exit sooner.

**The relay** reaches a host that is not on the local network
(`Relay/PROTOCOL.md` is the wire contract; the server is Go, standard
library only, in a scratch image). Its server generates a P-256 key and keeps
only the public half; the private half goes into the `.vtrpsc` file
(`RelayConfiguration`) people import by opening it (`RelayImport`, the
`wiki.qaq.ighostvt.relay-config` document type). Opening one brings up
Settings ▸ Remote Access — the sheet, pushed to that page, on iPhone and
iPad; the settings window's Remote pane on the Mac — and the question is
asked there (`relayImportPrompt`), never over a terminal: alerts do not
stack, and one raised there took down whatever a tab was already asking as
if it had been refused. On iOS a window that is asking something waits for
the answer before Settings opens (`AlertViewController.isShowing`,
`didDisappear`). The app keeps the file (`RelayConfigurationStore`) and is
its one truth: it sends it to its own helper (`setRelayConfiguration`, op 26
— the payload holds the key, so nothing may log it) whenever the helper's
`relayFingerprint` in `remoteStatus` differs. The helper registers over a
plaintext control connection (`RelayLink`), signing with the relay key and
with a host key of its own that the relay binds the host id to on first
sight. An app connects to the relay with the same TLS it uses directly plus
an SNI of the host id (`RemoteTLS.parameters(serverName:)`, sent on the
direct path too); the relay asks the host to call back, and the helper
splices that call back into a second TLS listener on the loopback address,
so `RemoteClient` serves it like any other — counted apart from the local
network's unauthenticated slots, and taking a pairing through it only in a
window the app opened while it has a relay (it always asks for that; there
is no switch). `RemoteDaemonLink` races the paths:
direct first, the relay a moment later (1 s when Bonjour sees the host,
300 ms on a remembered address, at once when the direct one fails), first
TLS handshake wins, and the relay goes first only for five minutes after a
direct attempt *failed*, and never while Bonjour sees the host. Things
that bit:

- **A relay win is no evidence the local network is gone.** The race once
  remembered whichever path won and put it first for five minutes; a relay
  that went first won again, renewed the memory, and — with the list and
  the menus connecting every half minute — held a host on the local network
  behind the relay for good. `RemotePathMemory` now records only a direct
  attempt that failed on its own (a loser closed by the race does not
  count), a direct link clears it, and Bonjour seeing the host overrides it.
  A link already up stays on its path until it reconnects.
- **The path buffers more than the helper can see, so a link has a
  window.** The helper's pause band counts what the network stack has not
  taken, and the stack takes a lot: the host's TCP send buffer grows to
  4 MiB and the relay holds two more legs, so an `sz` put its whole 8 MiB
  file on the path within a second and every ZRPOS (a bad subpacket, a
  resumed download) waited for all of it to drain — half a minute of
  nothing on a slow link, then the transfer took off. The app reports
  what it received in a reply-less `ping` every 256 KiB
  (`iGhostVTWireKey.received`, `RemoteFrameConnection.acknowledgeReceived`)
  and says in its hello that it will; the helper then keeps at most
  `RemoteAccess.linkWindowByteCount` (1 MiB) past the last report in
  flight. A host before this ignores the field; an app before it sends
  none and is paced as before. `REORDER=N lab.sh sz …` swaps output
  chunks to measure the recovery: 8.5 MB and 11.5 s of stale stream
  before, 3.8 MB and 5.3 s after — the rest is the proxy's and io's own
  queues, upstream of the helper.
- **What a host sends a device is compressed; nothing else is.** A
  device's hello offers it (`iGhostVTWireKey.compression`), and the host
  turns it on for that link only once the proof has checked out
  (`RemoteFrameCompression`, LZFSE per frame, header padding byte 5 as
  the flag, frames of 1 KiB and up). A reattach's replay is the frame
  that matters: 256 KiB of scrollback goes over as 30–60 KiB. Each frame
  is compressed alone, so no frame's size depends on another's contents;
  within one frame it still can (BREACH) — text someone else chose beside
  a secret, the same frame sent again and again under someone watching
  record sizes — which a terminal, resending nothing on its own, does
  not make practical; that cost is accepted, and it is why the device's
  input and every small frame stay plain. The link window and its
  receipts count a compressed frame as the plain one it stands for, the
  device counting each frame as it decodes it: counted as wire bytes, a
  window of 16 KiB output events packed into 200 B each let ninety times
  the output it was there to bound into flight. The reader takes any length up
  to its frame limit, never the sender's threshold, so a later patch may
  compress more without cutting off this one. Measured with `remote-lab
  latency` on a VM over loopback through `netem-proxy.py` (attach of a
  full replay, median): wifi 265 → 145 ms, cellular 1105 → 540 ms, with
  the pipelined attach below.
- **A reattach leaves behind the hello, not after its answer.** On a
  remote link `XPCDaemonTransport` sends the attach right after the hello
  and holds its reply until the hello's (`repliesHeldForHello`), dropping
  it with a failed hello — the host reads a link's frames in order and a
  refused hello closes the link before the next is acted on, on every
  host of the line. Only the attach: an open sent ahead of a hello this
  side then gives up on would leave the host a shell no tab knows.
- **The direct path keeps off tunnels; the host takes its own link's
  IPv6.** A device on this network is dialled with `.other` and
  `.cellular` prohibited (`RemoteNetwork.keepOnLocalNetwork`, for a
  Bonjour service or a local address — never the relay), so a VPN or a
  proxy app's packet tunnel (Surge's `utun`) cannot carry it; a VM bridge
  is `.wiredEthernet` and stays allowed. Bonjour also resolves a host's
  global IPv6, and a host that refused it as "not a local network
  address" failed the attempt after TCP had connected — nothing tries the
  next address then — and the link went to the relay. `isLocal` now takes
  a global IPv6 inside a prefix the host holds on a broadcast interface.
- **A relayed connection must never touch `lastAddress`.** The address
  that answered is the relay's; remembered as the host's it sent every later
  direct attempt there. `noteReached(viaRelay:)` records only the time.
- **Relay hosts are not Bonjour hosts.** `RemoteHostDirectory.relayHosts`
  is kept apart from `hosts`/`endpoints`, or the direct path dials the relay
  without an SNI and the relay's hosts show up as "nearby".
- **A splice ends with `forceCancel`, never `cancel`.** A graceful close
  waits for its queued bytes to leave; when the side they are queued for is
  itself stuck writing back (a host echoing a flood), neither drains and
  the host's connection stays open for good. The stress run reproduced it
  one time in six before the change, never in a dozen after.
- **TCP keepalive proves a leg, not the path.** A proxy on the way — a
  published container port is one — answers keepalive for a relay that is
  gone, and a NAT forgets a quiet mapping without a word. So every link,
  direct or relayed, has an end-to-end heartbeat: the app pings a link
  quiet in either direction for 5 s (`linkPingInterval`; `ping`, op 32,
  answered by the helper itself) and gives it up after 20 s without a byte
  (`linkReplyLimit`); the helper drops a device silent for 30 s, direct
  or relayed (`deviceSilenceLimit`), and a splice idle for 45 s; the host's control
  connection pings every minute and registers again when no pong comes
  back in 20 s. With 15 s and 45 s a dead link sat on a frozen screen for
  most of a minute unless the person typed — a keystroke's unacknowledged
  bytes start TCP's drop timer — which read as output that only came back
  once input went out.
- **A window of tabs connects at once, so the helper queues handshakes
  instead of refusing them.** Each tab is its own link; a launch, a return
  to the foreground or the network coming back dials them all together,
  and past four connections still handshaking per path the helper used to
  refuse the rest ("too many connections still handshaking"), which a tab
  showed as "Unable to reach the other device". The rest now wait,
  unstarted, for a slot (`maximumWaitingConnections`, 32 per path, at most
  `handshakeTimeoutSeconds` each). `lab.sh scenario storm` dials ten.
- **A remote link is questioned when the network changes, not left to
  TCP.** Keepalive and the drop time notice a dead link in 25 s or more,
  and the tab's back-off used to spend its minute against no network at
  all — Wi-Fi coming back found the next try up to fifteen seconds away,
  or the tab failed. `NetworkPathWatcher` (an `NWPathMonitor`, the
  interfaces' names as the signature, settled for 0.4 s) posts each
  change; every live `RemoteDaemonLink` then gives up at once if there is
  no network, and otherwise pings the host and gives up a link it has not
  heard from in `pathChangeReplyLimit` (5 s). Every host on the line
  answers the ping, direct or relayed, so this is no compatibility path.
  When the path comes back, every remote tab tries again at once with a
  fresh minute (`TabManager.reconnectRemoteTabs`, also run as the app
  comes forward in both editions), a failed one included unless its shell
  ended. Time with no network does not count against the minute, and the
  patient back-off tops out at 5 s.
- **The relay rate-limits data connections per address** (60 per 10 s,
  `RELAY_RATE_PER_IP`, 0 off): a window restoring a dozen tabs, or several
  devices behind one NAT, must stay under it. The helper sets up at most
  four call backs at once and queues up to 32 more, matching the relay's 32
  pending tickets per host.

**A host stays awake while a device uses it.** `RemoteWakeLock` (in
`ighostvtd-remote`, IOKit reached by name so the device build links the
same code) holds `PreventUserIdleSystemSleep` — display sleep, the lid and
the Apple menu still work — from the first *use* until five minutes after
the last: input, a terminal opened or taken, a file sent; output counts
only within thirty minutes of the last input, so an `sz` or a build started
from a keystroke keeps it, while a tab left on `htop` by a device that
never sleeps does not keep a Mac up all night. Being connected is not use:
the links ping every few seconds. A refused assertion is asked for again
only after five minutes. The client's half is `TransferKeepAwake`: on iOS
the screen does not auto-lock while a ZMODEM transfer or a drop upload
runs, since a locked phone is soon a suspended app with its links down.

`make relay-harness` (part of `make test` where Go is installed) spawns the
real relay and drives the helper's own `RelayLink` against it;
`RELAY_HARNESS_FLAGS=--stress` adds bulk, parallel, churn, slow-reader,
vanishing-client and relay-death runs, and `make relay-weak-network` repeats
them over `tc netem` links (lossy, awful, flapping) with the relay in a
container.

The open request has two shapes and two keys. `cmd` is an argv run
verbatim — an absolute, executable path plus arguments, up to
`maximumCommandArgumentCount`, refused (`invalidRequest`) rather than
trimmed when longer — with the base environment (TERM, PATH, HOME, LC_CTYPE,
`SHELL` = the passwd shell) and no shell integration; this is what the
CLI's `new` and the Shortcuts send, and a one-word `cmd` is *that program*,
not a shell choice (`python3 -il` is not a session). `shell` is a bare path
naming the login shell to run interactively, with integration injected —
what the app sends for its Settings choice. Neither key is the default
shell.

A new tab opens where the current one is, and for a live session the
directory still never crosses the wire: `TabManager.newTab(.activeTab)`
names the active tab's daemon session (`inheritDirectoryFrom`, sent with the
open only — an attach reaches a shell that already sits somewhere), and
`SessionRegistry` reads *that shell's* current directory from the kernel
(`proc_pidinfo` / `PROC_PIDVNODEPATHINFO` on the child, not the foreground
program) and `chdir`s the new child there before `execve`. Nothing is typed
into a PTY, the app picks no path, it works for a shell with no OSC 7, and
the kernel's spelling is the one `chdir` wants, whatever vocabulary a
vroot-linked shell prints. A directory the session user can no longer enter
falls back to the plan's home, never to launchd's `/`. The iOS SDK ships no
`proc_info.h`, so the struct's ABI lives as constants in
`ProcVnodePathInfo`.

The new-tab menu needs the other half of that — a directory whose session is
long gone — so `startDirectory` names one outright. A path the daemon
itself reported goes there (`TerminalDirectory.path`, handed straight
back); the explicit public directory link is the other caller, after
`TerminalLink` validates and canonicalizes an existing directory. The app never
constructs a bootstrap path. `inheritDirectoryFrom` wins when both are
sent, and the registry checks it exactly as it checks an inherited one
(`enterableDirectory`: absolute, a directory right now), so a path that went
away means the home, never a failed open. That is also why the daemon
reports *two* spellings. `currentDirectory` is the kernel's path, the only
one `chdir` takes. `displayDirectory` is the same directory as a person
should read it: the session user's home as `~`, anything else inside the
bootstrap against `@jb` — nobody recognises
`/var/containers/Bundle/Application/<uuid>/usr/src`, and `@jb/usr/src` also
says which `/usr/src` it is — and absent for a path that is already its own
best spelling. Neither reading is the app's to make. **The home is not
`/var/mobile` under roothide**: the passwd entry says that, `resolve` finds
`<jbroot>/var/mobile`, and the shell starts there — so an app matching
`/var/mobile` renames iOS's own directory *and* misses the real home, which
is exactly what it did before `ShellLaunch.sessionHomeDirectory` existed.
`TerminalDirectory.label` therefore abbreviates nothing, and its `isHome`
is just `display == "~"`, which is what keeps the home off the menu's other
two groups.

Both spellings go through `RuntimeEnvironment.spelling(of:under:as:)`, and
it **canonicalises both sides**. `proc_pidinfo` answers `/var/mobile/…`
where `realpath` of the daemon's own executable — which is where
`Bootstrap.root` came from — gives `/private/var/mobile/…`; a plain prefix
test compares those two spellings of one directory and finds nothing, so
the marker never once appeared on a device. `Bootstrap.root` is the jbroot
under roothide and, under rootless, the *canonical* directory `/var/jb`
resolves to rather than the literal its binaries were built against, since
that may be a symlink to a randomly named one. None of this is the inverse
of `resolve`, and `~` and `@` begin no real path, so a display spelling can
never be mistaken for one.

Event 102 carries three things and fires when any of them moves: the
foreground process's name, whether that process is the session's own shell,
and where the shell is. The directory is read only while the shell *is* the
foreground — `cd` is a builtin, so nothing else can move it — and at most
once a second (`directoryPollInterval`), which is what notices a `cd` typed
at a prompt, since that changes no process at all. A client applies each
field on its own: an event may well say only that the directory moved.
`TerminalSessionStore` publishes it, `RecentDirectoryStore` counts it as one
visit (the transport emits changes only), and the Live Activity prefers it
over the shell's own OSC 7.

Tab titles have three sources. The daemon's is the one always there: each
session polls `tcgetpgrp` on its PTY (and re-checks as output drains, rate
limited — the drain sees one check per 64 KiB otherwise),
resolves the foreground process group leader's `proc_name`, and pushes it as
event 102 — also stated in every open/attach reply — and a session that
reports nothing is titled by it. It is never the dim line beside the title
(`TerminalTab.secondaryTitle`): some programs' binary is only a version
number (Claude Code's reads `2.1.304`), so that line is the last component
of the tab's directory (`displayDirectory`, the same one the Live Activity
lists, whose row reads title then that component too), plus the device's
name for a remote tab. Ghostty's shell integration is the
second: the daemon injects it (`ShellIntegration`) and the .deb ships
libghostty's own scripts to `/usr/share/ighostvt/shell-integration`, so the
shell reports OSC 2 (command), OSC 7 (cwd), OSC 133 (prompts) by itself.
That injection reaches zsh, fish, and bash (which gets `--posix` in argv —
the daemon always spawns the shell directly, see the pam_launchd gotcha
below); a shell invoked as `sh` gets none. For it, `CommandTitleTracker` infers a title
from the line the user typed, and only if it was echoed to the screen — the
check that keeps a password out of the tab bar. The reported (or inferred)
title, trailing whitespace trimmed, is the tab's *title*
(`TerminalTab.displayTitle`), over the process name. Because all of these
live on *other* observable objects, the tab has to republish their changes
or no SwiftUI view redraws.

**Nothing on the output path may queue main-thread work per event.** A
loop printing OSC 2 retitles tens of thousands of times a second; one
main-queue item per title (or per chunk) outran the main thread, the queue
grew to gigabytes and drained for minutes after the output stopped, with
^C and every click stuck behind it. The bounds: received bytes go into the
session on the transport's queue and the main actor hears of them through
at most one pending hop (`OutputSignal` in `TerminalSessionStore`); the
tab's retitle republish is throttled to one per 250 ms, newest wins, and
animates only when the previous one was a second ago
(`TerminalTab.animatesRetitle`). The library's own per-title publishes
and wakeups are coalesced in libghostty-spm (1.6.20261002). Under `yes`
or `base64` in three tabs the parser keeps up — the unparsed backlog never
grows — but where it does not (a flood of kitty images, a surface being
rebuilt) output is held back, never dropped: the session's
`setOutputBacklogHandler` (512 KiB high, 128 KiB low) pauses the transport
(`setReceivingPaused` — `xpc_connection_suspend` locally, frames left
unread and TCP undrained remotely, at once between two deliveries), and the
program blocks on its write as it would on a terminal that is not reading.
Below 1 MiB on purpose: with no surface attached the library keeps that
much and drops the oldest bytes past it, mid-sequence. A pause longer than
the proxy's 10 s grace gets the peer cut, and the reconnect's continuation
loses nothing.

**ZMODEM (`rz`/`sz`) is a clean-room client-side endpoint in
`iGhostVT/Backend/Zmodem/`** (no lrzsz — it is GPL). It adds no protocol op and
keeps no session state, so it is off by default (`ZmodemSetting`, Settings ▸
Advanced), built per connection, and leaves an older daemon, the CLI, or
another client untouched. `ZmodemEngine` interposes at the one
received-output choke point (`TerminalSessionStore`'s `.received` branch) on
its own serial queue: it detects the handshake iTerm2-style, passes other
output through, swallows a transfer, and replies via `transport.send` (the same
op as keystrokes). Files cross through `ZmodemFileBridge`, the only UIKit part —
temp files and the document pickers. The non-obvious bits are flagged in the
code: escape *all* control bytes or a PTY mangles a binary upload, window the
upload under the daemon's input cap, and throttle progress off the main thread
— with a trailing update, or the bar stands on a burst's first figure (it
stood on 0) until the next burst. A transfer never reaches the surface
outside an engine either: the attach replay (which skips the engine, so a
stale frame cannot start one) has every conversation cut out — by the
daemon's tracker, which sees each one begin however much of it was trimmed
since (from `rz\r` and the first hex header to the ZFIN exchange, a CAN run,
or the shell's next OSC 133 prompt mark when sz was killed), and again by
`ZmodemStreamScanner` for a host from before that. A link that drops mid-*download* keeps the engine
(`suspendForLostLink`): the next connect reuses it, and when that link
reaches the same session (`TerminalTransportEvent.sessionResumed(true)`)
it starts a fresh parser and sends ZRPOS for what arrived (`resume`,
repeated every 3 s until a ZDATA at that position comes back), so sz seeks
back and the file comes out whole; until then, and after any bad
subpacket, the receiver writes nothing but data at its own offset
(`isResynchronizing`). A fresh session instead ends it
(`abandonSuspended`). Anything else that drops mid-transfer — an upload —
leaves the next engine discarding (`discardInterruptedTransfer`): it
swallows the sender's stream, cancels it once it sees ZDLE, and draws again
after the sender's own CAN run, at once if the first thing back is plain
text. Over a congested relay sz can write the whole file into buffers,
give up waiting at its ZEOF and exit while the bytes are still arriving: a
download whose files all ended whole is done when the sender goes quiet
(10 s after the ZEOF, `senderWentQuiet`), and nothing is sent back into a
shell. A link that only receives — a download — must still talk: the
helper drops a device silent for `deviceSilenceLimit`, so `DaemonLink`
pings when *it* has sent nothing for `linkPingInterval`, not only when it
has heard nothing. `Scripts/remote-lab/` drives all of this against the
Mac's own host through a degraded relay path (`lab.sh matrix`,
`lab.sh scenario sz-drops`). The pure
core is tested in `Tests/Zmodem` (`make test`), sender and receiver driven
against each other.

Every presentation of a tab — strip chip, title capsule, sidebar row, switcher
card — carries the same `TabContextMenu` (copy the page as text or image,
export it, lock, close), except a strip chip on a touch screen, where a long
press is the reorder and only that (below); the ⋯ button has it there. Close asks first only when it would interrupt
something: event 102 also says whether the foreground process group *is* the
spawned shell (`tcgetpgrp == childPID`, `foregroundIsShell`), and a connected
tab whose shell is at its prompt closes on the spot (`hasRunningProgram`). A
detached tab's last report is stale, so it still asks; an unknown state reads
as running. On the regular-width bar the trailing ⋯ button opens this same
menu for the active tab with New Tab and New Window at its head, and
while the sidebar is hidden a `+` sits beside the sidebar toggle — on
every regular-width layout since 1.6.36 (the Mac's only, before, so an
iPad with its sidebar hidden had New Tab inside ⋯ alone).

A middle click on a sidebar row or a strip chip closes that tab
(`onMiddleClick`), through the same `requestClose`. Catalyst never turns
the middle button into a UIKit touch — a recognizer asking for
`.button(3)` does not fire there, and a terminal with mouse reporting on
reports nothing — so on the Mac it is an `NSEvent` local monitor reached
through the runtime, and the recognizer is iPadOS's. That recognizer
takes only `.indirectPointer` touches: `buttonMaskRequired = .button(3)`
does not stop a finger, on iPad or on an iPhone at regular width (the
Duo's inner display, a large iPhone sideways), and from 1.6.29 to 1.6.32
a tap on a sidebar row closed the tab — a shell at its prompt at once,
session and all; a running program, or a remote tab, behind the close
question. The reader is a view
behind the row that takes no touches: it answers for a point inside its
own bounds, inside every clipping ancestor and scroll view (a row scrolled
out of the list still lies, geometrically, under the footer), and under
nothing presented above the window's content.

That menu must not refresh while the terminal prints. UIKit rebuilds an
open menu whenever SwiftUI re-evaluates its content, and the tab
republishes on every retitle — so a menu that observed the tab flickered
grey and dropped taps under output. `TabContextMenu` therefore observes
only the tab's `TabAttributes`, and every view that hosts a `.contextMenu`
or the ⋯ `Menu` holds the tab as a plain reference; what changes with
output — title, subtitle, padlock, switcher picture — is a child view that
observes for itself (`TabLabels.swift`). Debug builds count those hosts'
body evaluations (`BodyTrace`, logged once a second under `tabs`); a line
during a flood of output is this regression back.

A tab moves to a window of its own by its daemon session, never by its
shell (`TabWindowMove`). The request is an `NSUserActivity`
(`wiki.qaq.ighostvt.move-tab`, declared in `NSUserActivityTypes`) naming
the session: the context menu's Move to New Window asks for a scene with
it, the drag item of a sidebar row carries it, so iPadOS turns a drop
beside the window into a new one while a drop on a slot still only
reorders, and a strip chip pulled out of the bar asks for it on release. The *new* scene does the hand-off as it connects
— the window holding the tab detaches it (`TabManager.handOff`:
`disconnect`, not `closeSession`) and drops it, and the new window attaches
to the session (`populate(movingSession:)`, which claims no resumable
sessions and opens no fresh tab) — so a drag that ends anywhere else moves
nothing. Attach is exclusive and the detach travels on the other window's
connection, so an attach answered `sessionBusy` is retried for two seconds
before the tab gives up and opens a fresh shell. The replay repaints the
output and the attach reply's attributes bring the lock. Offered only where
`supportsMultipleScenes` (never on a phone), and only for a tab that has a
session and is not its window's only tab — the menu item reads both off
`TabAttributes.sessionID` and the tab list, so it still observes nothing
output changes.

The top bar's strip picks a chip up with a long press and never with a
plain drag, which has another job on each platform: on the Mac the strip
*is* the title bar and a drag moves the window; on a touch screen it
scrolls the strip (a chip's system drag began as the finger moved, so a
swipe picked up a tab). The press lifts the chip onto an opaque capsule
of its own — bare text carried over another chip printed the two titles
over each other — and from there it reorders, or, pulled out of the bar,
its × turns into `arrow.up.right` and release opens it in a window of its
own (on the Mac placed so its chip lands under the pointer). On the Mac a
lifted chip over *another* window's bar turns into `arrow.down.left` and
joins that window (`TabWindowMove.merge`: the same detach-then-attach,
with no scene to create) — the way back from a torn-off window, whose only
tab may go and whose window then closes. Brought back into its own bar it
is only being reordered again. The Mac's press is a SwiftUI gesture
*simultaneous* with the chip's button (one that outranked the button
swallowed every click); a touch screen's is `ChipPressRecognizer`, a
UIKit recognizer on the strip's scroll view that every other recognizer
on the touch waits for — any SwiftUI gesture on a chip stopped the strip
scrolling. It decides a touch the way the Home Screen does: moved early
is a scroll, let go early a tap, held 0.3 s lifts, moved once lifted is
a carry, and let go unmoved settles it back. The chip had a context menu
there too, given the touch when the finger held still to 0.6 s, and on an
iPad it opened under a reorder that had not moved yet; it is gone, not
retimed.

⌘T copies the active tab — its device, and its directory (a remote tab
names its session to the far daemon and its last reported directory as
the fallback) — and goes right after it, as a browser's does. Every other
new tab — ⌘N (this device's home), a menu row, another device's terminal,
a Shortcut, a URL, a moved session — is appended, or with Group Tabs by
Device on goes to the end of its device's group
(`TabManager.newTab(_:besideActiveTab:)`).

**Group Tabs by Device** is the Mac's alone (General ▸ Tabs in its
Settings window, under Recent Directories in the same row; an iPhone or
iPad never groups, whatever is stored —
`TabGrouping.isAvailable`) and is off until someone turns it on, so the
tab list stays one freely ordered list by default (`TabGrouping.key`, read
through `TabGrouping.isEnabled`).
On, `TabManager.tabs` itself keeps each device's tabs together — this
device's first, then each paired device's by name (as Finder sorts), a
forgotten one last — so the sidebar, the strip, ⌘1–9, ⌃Tab, the switcher
and the Live Activity read one order. Every tab joins through
`TabManager.insert`, which arranges; a rename, pairing or forgetting
arranges again (`PairedRemoteHostStore.didChange`); `moveTab` refuses a
slot in another device's group, so a drag stops at its group's edge. A
device is its pairing id, never an address: LAN, Tailscale and the relay
reach one group. Turning it on arranges every window's open tabs at once
(`UserDefaults.didChangeNotification`); turning it off leaves them where
they are and lets them move freely. The sidebar heads each device only when the window holds
two or more, so one device looks as it always did: the name
(`SidebarGroupName`, observed on its own), a count when folded, a glyph
while a tab connects or has failed (`SidebarGroupStatus`), a click that
folds — per window on `WindowInterfaceState` (`SidebarState`), seeded from
and written back to `Sidebar.collapsedDevices` as the default for newly
opened windows, like `Sidebar.visible` and `Sidebar.width`, so open
windows never sync sidebar changes to each other — and a `+` that is a
`NewTabMenu` scoped
to the device (`NewTabMenuScope.device`), whose popover opens on that
device (`NewTabPicker`'s `scope`). Rows under a header leave the
device off their second line; the strip marks no groups. An `ssh` in a
local tab is this device's: nothing reads where it went.

Every `+` is a `NewTabMenu`: the only decision a new terminal has is where
its shell starts, so the control opens a menu of directories instead of a
tab. **On the Mac it opens a popover instead** (`NewTabPicker`, Catalyst
only): a dozen paired devices, a submenu each, made the menu taller than
the window. A search field over two columns — where to look (All Devices,
This Mac, each device with the number of terminals it holds) and what
opens there; with two devices or fewer there is no left column, one list
holds this Mac and each device under its name, and the panel is as tall
as what it lists. It is a view, so it observes the catalog and fills in as
devices answer — nothing is deferred, which is also why the late-fulfilment
crash below cannot reach it. Typing filters across the page showing (all
devices from the first page), ↑ ↓ move the highlight, Return opens, Tab
walks the left column, Escape closes; the field hands every one of those
keys back while an input method is composing. The sidebar's row opens it
beside itself (`popoverArrowEdge: .leading`), the ⋯ menu's New Tab is a
plain item that opens it from the ⋯ button (`NewTabMenuRows.isShowingPicker`),
and the strip's own `+` shows while the sidebar is hidden. The menu bar's
File ▸ New Tab on Device is still a menu. On iOS the menu is UIKit's, a `UIDeferredMenuElement.uncached`
built as it opens (`NewTabMenuElements`, over the SwiftUI label): this
device's rows at once, and each paired device's open terminals in a
deferred element of their own inside its submenu, which waits for that
device's answer (at most 1.5 s; one from the last five seconds counts) and
lists what is true then — a SwiftUI `Menu` listed what its view knew at
its last render, a device's terminals from the last poll and checkmarks
for tabs closed since. The opening asks every device at once
(`RemoteSessionCatalog.refresh(hostID:)` joins an ask already out), so a
submenu's answer is usually in before the pointer gets there; the menu
once waited for all of them, and a slow relay put Loading… over the whole
menu, local rows included. Only the ⋯ menu's entry (`NewTabSubmenu`, a menu
inside a SwiftUI menu) still renders from the catalog — on iOS from rows
taken as a finger touches ⋯ (`NewTabMenuRows`) and then left alone: a
remote device's terminal titles change by the second, and every rebuild
of the open menu closed the New Tab submenu as it opened. Three inline groups, in this order — the home; the directories this
window's own tabs are in, deduplicated and sorted by path, each naming a
live session (`inheritDirectoryFrom`) so the daemon re-reads it as the tab
opens; and the recent list, the most visited first. Neither of the last two ever repeats the home (`isHome`) or a
directory the other already offers — three rows opening the same shell in
the same place is two too many. `NewTabDirectoryChoices` works all of that out once, because the
same answer decides whether there is anything to choose at all: with
nothing but the home to offer — a first launch, a window whose tabs have
not reported yet — the control stays the plain button it replaced, and ⌘T
is always `.activeTab` regardless. The ⋯ menu's New Tab is the same view
with a `Label`, so it becomes a submenu; that matters because on a phone
with tabs open the bar shows the title capsule and ⋯ is the only new-tab
control on screen. The sidebar row, the compact bar's `+`, the strip's
`+` while the sidebar is hidden, the switcher's dashed card and that
entry are the five; a device group's `+` in the Mac's sidebar is the same
control, scoped to that device.

Paired devices (remote access) follow, each with New Terminal, the
terminals it has open, and the directories this app's tabs were in on that
device — the same order as this device's own rows — a submenu each, however few there are (listed inline, a device's
terminals made the menu long and read as this device's own). The Mac's File ▸ New Tab
on Device is the same list built in UIKit from an `uncached`
`UIDeferredMenuElement` — but the Mac's menu bar keeps a deferred element's
first answer regardless, so `RemoteSessionCatalog` calls
`UIMenuSystem.main.setNeedsRebuild()` whenever hosts, sessions or the
remote recents change; without it the first opening, made before Bonjour
answered, said No Paired Devices for the rest of the run. **On the Mac no
menu element is fulfilled late.** AppKit draws every UIKit menu as an
NSMenu, and a deferred element whose completion runs after that NSMenu was
rebuilt or closed crashes in UIKitMacHelper (`-[UINSMenuController
rebuildMenu:]`, a dangling `objc_retain`): 1.4.1 waited for each device's
answer inside its submenu, one device's answer rebuilt the menu bar, and a
slower one's landed on the thrown-away menu. So on Catalyst a device's
Open Terminals is the catalog's last answer, given as the menu opens — the
ask still goes out, and the rebuild brings its answer in. The catalog also
asks a device for its terminals the moment the browser finds it, not at the
next 30 s poll.

The recent list is `RecentDirectoryStore`, and it is the one thing about
sessions the app persists (`UserDefaults`): the daemon keeps no such record,
and the visit counts and the two spellings exist nowhere else. Every entry
came from event 102 — never from a shell's own OSC 7, which under roothide
is not a path anything can `chdir` to. Forty are kept, the least recently
visited evicted first however often it was visited; the menu lists the
most visited first — counts aged as zoxide does, every one shrunk by a
tenth whenever they add up past five per slot, so last month's project
sinks and this week's rises — and eight reach it, minus
any directory an open tab is already offering and minus the home, which is
the first row anyway. Recent Directories (Settings ▸ Sessions; General
▸ Tabs on the Mac) is the whole
of its configuration, local and remote lists alike: off, it hides the groups, stops recording
*and* clears what is stored — a switch that says the app is not keeping this
has to mean it, and there is no separate Clear. There is no sort choice: a
Last Visited order was offered beside it and taken out. A remote
tab's directories are kept apart, per host id (`remoteEntries`, twenty per
device, five in its menu group): a path on another device names nothing
here. They open with `startDirectory` on *that* device's daemon, which
checks them like any other, and unpairing a device drops its list.

The two locks are for touch. Some programs in a terminal take taps and
drags of their own, and a tab showing one of them — or just being watched —
should not have a stray touch raise the software keyboard, move the focus,
or start a selection. That is all they guard: hardware keys, paste and
drag and drop are allowed under both, by design, and neither lock is a
way to keep input away from the program. The program itself never
notices: output keeps flowing and the surface keeps rendering. They are
one choice (`TabAttributes.lock`, at most one of `.interaction` /
`.keyboard`): picking the other lock switches, picking the one that is on
clears it, and the `isLocked` / `isKeyboardLocked` flags the menus toggle
are views of that. `TabAttributes` is the tab's one home for what the user
sets on it, observed apart from the tab (above); `TerminalTab.lock` and
its flags forward to it. Every presentation wears a `TabLockBadge` off the
same lock — the filled padlock for both kinds, the phone's title capsule
included. Which freeze is on is said once, as the lock changes: a caption
over the surface that fades after a second and a half — one left there
for as long as the tab was locked covered the terminal's first rows. A sidebar row spends the close slot on that
padlock while locked (the × is gone, not a second glyph); close stays on
the context menu.
Both locks live on
`LockableTerminalView`, the app's `TerminalView` subclass installed through
the library's `makePlatformView` seam. The interaction lock refuses
`hitTest`, which keeps every touch off the surface at once — something
SwiftUI modifiers could not — and refuses first responder so a tap cannot
take the focus. It is not an input barrier and is not meant to be one:
with keyboard navigation on (the Mac's setting, or Full Keyboard Access)
the focus system still hands the locked view keys and the menu's Paste,
and that is fine. That
factory closure reads the tab, because a view is made whenever the surface
mounts and one born after the user locked the tab would otherwise come up
unlocked.

The lock outlives the app because it is stored in the daemon's session
(op 14, key `lock` = `interaction` / `keyboard`, absent when unlocked),
never in `UserDefaults` — a relaunch, or a `kill -9` that runs no
termination code, reattaches and the attach reply hands it back.
`TerminalTab` sends each change through `TerminalSessionStore` to the tab's
transport and remembers the value the session holds (`sessionLock`); a
restore sets that first, so the lock it then assigns is equal to it and
does not echo back as another request. A change made with no link to carry
it is marked unsent, and the next attach pushes the tab's lock instead of
adopting the session's older one; a freshly opened session holds nothing and
is given the tab's.

The keyboard lock has to be enforced at the *input view*, not at the tap that
toggles it. libghostty becomes first responder from several other places — the
long-press selection menu, a pointer click, and the host's own `requestFocus`
after any sheet dismisses — and each of those raised the keyboard again while
the lock was on. Handing UIKit an empty `inputView` (and a nil
`inputAccessoryView`) closes all of them at once and keeps first-responder
status, so hardware keys still arrive. Empty the `inputAssistantItem` groups
along with it: the iPad shortcuts bar is not part of `inputAccessoryView`, and
it stays floating over the terminal with a dictation button, costing 40pt of
grid. On the Mac the keyboard lock is **not offered at all** (context menu,
menu bar and ⌥⌘K are `#if !targetEnvironment(macCatalyst)`, and
`TerminalWindow` answers the selector as disabled): there is no software
keyboard there, and hardware keys — every key a Mac has — pass through the
empty `inputView` by design, so the lock read as broken. The `TabLock.keyboard`
state and the Shortcuts vocabulary stay, for iOS and for shortcuts that sync
across platforms.

A tab switch on iOS does not raise the software keyboard unless it was
already up (`KeyboardState.isVisible`; the switcher snapshots that as it
opens, because the cover resigns the terminal). `requestFocus` is
`becomeFirstResponder`, which pops it; the previous surface already
resigned when the user tapped it away. A tap on the new terminal still
toggles it. Catalyst always hands focus over — there is no software
keyboard.

The last tab gives the keyboard up before it goes (`TabManager.releaseKeyboard`,
from `remove(at:)` and `closeAll`): a first responder taken out of the window
mid-transition — the last shell exiting under the keyboard — lost it to UIKit
in pieces, keys first and the accessory bar a frame later, and the empty
state and the bottom bar re-laid out against each piece, so the screen
jumped. With a tab left, nothing is released; focus passes to it.

On the Mac only the key window takes first responder. Every window's
scene is `foregroundActive` at once, and each window hands focus out on
events of its own — its scene turning active, a tab whose shell exited, a
reconnect, the helper's status, a program's clipboard request — so a
window behind used to take the keyboard from the one being typed in (and
Return could answer its clipboard card, whose default is Allow).
`LockableTerminalView.becomeFirstResponder` and the alert card's claim
refuse outside the key window; `TerminalWindow.becomeKey` hands the active
tab its focus back as the window comes forward. "Frontmost" on the Mac is
the key window, never `activationState` (`ShortcutBridge`).

**Find searches with Ghostty's own engine; the app is the driver and the
bar.** libghostty-spm exposes the core's search as binding actions
(`search:<needle>`, `navigate_search:next|previous`, `end_search`,
`search_selection`), and `TerminalViewState.onSearch` hands back every
report the core makes, one call each and in order (`TerminalSearchEvent`,
since 2.2.2026111501; before it the app declared the delegate conformance
itself with `@retroactive`). `TerminalSearch` (one per tab) sets the hook.
What it relies on in the core, read from the Zig at the pinned commit and
measured by the library's `TerminalViewStateSearchTests` on a live surface:

- Match 0 is the newest; `next` goes to older output.
- The one matcher is an ASCII-case-insensitive substring. Regex and
  case-sensitive search need a change in the core.
- A report (`search_total`, `search_selected`) names no needle, and one for
  the previous needle can land after the next `search:`. Selecting the
  first match is therefore a request repeated until a selection is
  reported, never one sent once.
- The core calls `terminalDidEndSearch` on every Escape pressed in a
  terminal, search or not.
- A resize restarts the search with nothing selected; the driver asks for
  the selection again when that happens just after the bar opens.
- While a needle is set the search thread wakes forty times a second, so a
  tab that is not in front has its search stopped and run again on return.

The bar (`FindDock`) is at the bottom and never at the top: the core
scrolls a selected match to the viewport's top row. At regular width it
floats over the terminal column and resizes nothing; at compact width it
takes the bottom bar's place. There is no find while a status card covers
the tab — the card claims first responder for its Return.

Every keyboard shortcut is a `UIKeyCommand` in the main menu — `AppMenus`,
installed from `AppDelegate.buildMenu` — never a SwiftUI `keyboardShortcut`.
The chords themselves are `KeyShortcuts.all`, one list read by three
places: the menu, `LockableTerminalView`, and Settings ▸ Keyboard ▸
Shortcuts. The terminal view is where the app's keys are actually won:
libghostty's `pressesBegan` swallows every hardware key without calling
`super`, so with a terminal focused UIKit (iOS 15+: responder chain first,
key commands only for an unhandled press) never fires the menu's commands
— ⌘1, ⌘T, ⌘W all went to the shell. `LockableTerminalView.pressesBegan`
matches a press against the enabled shortcuts before the library sees it
and sends the action down the responder chain (`sendAction(to: nil)`, so
`TerminalWindow.canPerformAction` still greys it), swallowing the release
too. Escape is never in the list; the library claims it under every
non-⌘ modifier and it always reaches the terminal. The settings page has
one switch per shortcut (`Shortcut.<id>` in UserDefaults; a hidden alias
follows its listed twin), sectioned by `ShortcutGroup`: off, the
interceptor lets the key through to the program and `AppMenus` builds
the item as a keyless `UICommand` (the alias is dropped), rebuilt on
every flip; nothing is rebound. The menu titles live in the catalog too,
so a new command is one `listed(...)` line there and one `command(...)`
in the menu. ghostty's own bindings on the same chords (`goto_tab`,
`new_tab`, `close_surface`…) are actions the library does not surface, so
a key that is off is a dead key, not a ghostty feature — except font
size and clear screen, which ghostty performs itself either way (the app
fronts them so the tab's font offset follows), and the four find keys
(⌘F, ⌘G, ⇧⌘G, ⌘E), which are ghostty's own default bindings and reach the
same find bar through the search delegate.
One list feeds both the Mac's menu bar and the iPad's hold-⌘ overlay, and it
is where the system's own File ▸ New (⌘N, a window) and Close (⌘W, the
window) are replaced: in a tabbed terminal both keys belong to the tab.
`TerminalWindow` answers the commands, because the window is the one
responder every key passes through (sheets and the switcher included), and
its `canPerformAction` is what greys an item out — a command that would act
on whatever sits under a modal reads as disabled instead of failing quietly.
Bindings follow Terminal.app and Safari for tabs (⌃Tab, ⇧⌘\, ⌘1–9, ⌃⌘S for
the sidebar) and Ghostty for the terminal (⌘+ ⌘− ⌘0, ⌘K); where two
conventions coexist the second key is a hidden alias of the same action.
Close Tab is ⌘W alone — ⌘⌫ was tried as an alias and taken back, because in
a terminal it is delete-to-line-start (readline's ⌘⌫ on the Mac). On a
window with no tab left, ⌘W closes the window (the item retitles to Close
Window), and with the last window the app: the Mac goes through AppKit's
`terminate:` (`AppTermination`, the same call the relocation alert's Quit
makes) so `applicationWillTerminate` runs as for ⌘Q, iPad destroys the
scene, and a phone is sent home. The
font commands step the active tab's offset (`TabFontSize`), greyed at the
library's ends and Actual Size at zero — they pre-empt the ⌘+/⌘− press
the library would otherwise have forwarded to ghostty itself. Menu
titles are hand-entered in `Localizable.xcstrings` (eleven languages,
`extractionState: manual`), and two keys made of the same words collide in
the catalog's generated symbols, which is why the menu's entry is keyed
`Settings… (menu)`.

## Build & verify

- After each requested change, build the roothide package and install it on
  the already-mapped physical device for the user's inspection before handing
  back. Verify the mapped device and the installed build; report any blocker.
- `make check` — project/packaging validation
- `make build` bumps `CURRENT_PROJECT_VERSION` before xcodebuild, so
  `Version.xcconfig` comes out of a build dirty by design
- **Device builds compile against the iOS 27.1 SDK or later**
  (`IOS_SDK_MINIMUM`, enforced by `make ios-sdk-check` ahead of `build`
  and `ipa`; never part of `check`, which `make release` runs on a Mac
  that builds nothing for a device). The SDK, not the deployment target,
  is what iPhone Duo lays an app out by: built against 26 (1.6.20 was,
  on CI's Xcode 26.6) it sits centred on the inner display with empty
  space around it; against 27.0 it fills the display but keeps off the
  side the status bar runs down; against 27.1 it reaches every edge, and
  bars from navigation containers may go vertical. The floor stays iOS
  15. A Mac whose Xcode has an older SDK builds with `DEVELOPER_DIR`
  pointed at one that has it; CI's three iOS jobs run on the `xcode-27`
  image with Xcode 27.1 selected by name (the image also carries a 27.2
  release candidate, which "newest" would pick), and the macOS zip stays
  on `macos-26` — Catalyst compiles against the macOS SDK. A simulator
  build still uses whatever simulator SDK the Xcode has; the Duo
  simulator shows the 27.0 behaviour for a 27.0 one.
- `make test` — the PTY harness, the CLI's screen-renderer tests, the
  replay-stream tests, the remote and ZMODEM harnesses, and the relay harness where Go is installed
  (`make harness` builds `ighostvtd-io` and
  spawns it as the proxy's child over a real socket, then drives the whole
  stack — the codec, a session's lifecycle, output routing, the flow-control
  pause and peer-cut, an io crash → respawn, the shutdown-follow, and the
  idle exit — plus
  the daemon's spawn path; launchd and the mach service are the only
  device-only parts)
- `make deb` — unsigned iphoneos build, ldid ad-hoc sign, roothide
  `iphoneos-arm64e` package; `make deb-rootless` packages the same binaries
  under `/var/jb` as `iphoneos-arm64` (`PACKAGE_FLAVOR` picks the layout).
  Before the packager runs, an iOS `make deb` puts the app bundle (widget
  included), `ighostvtd`, `ighostvtd-io` and `ighostvt-cli` through
  `Scripts/audit-ios-floor.sh` at the lowest `IPHONEOS_DEPLOYMENT_TARGET` in
  the pbxproj, and a failure is no package — CI's too. It fails on a Swift
  library newer than the floor linked non-weakly (the libswiftXPC gotcha
  below), a binary built above the floor (an appex is allowed its own), and
  a Swift runtime symbol newer than the floor imported non-weakly: its own
  list (`_swift_initBorrow`, iOS 27, which Swift 6.4 can import strongly
  from code that never names it), and,
  where an iOS simulator runtime at or above the floor keeps its Swift
  libraries as files (18.x does, 26 does not), every import that runtime
  does not export. The script is the platformize-app-ios template's, copied
  verbatim; a fix goes there first. A dependency bump that follows the
  standard library closely is proven by launching the packaged Release
  build on a device below the newest iOS, not by the audit passing
- `make mac-run` — the whole stack on a Mac: builds `ighostvtd` for macOS and
  loads it as a per-user LaunchAgent (`make mac-daemon`, undone by
  `make mac-daemon-uninstall`; log in `~/Library/Logs/ighostvtd.log`), builds
  the app as Mac Catalyst (`make mac-app`), opens it. This is the off-device
  loop: the Simulator has no daemon, so nothing connects there. Device-only
  behaviour (the GPU entitlement, the bootstrap layouts, privilege drop,
  Live Activities, the software keyboard's accessory bar) is still debugged
  on a device running custom firmware, with the installed deb. `make mac-daemon` prints
  where it left `ighostvt-cli`; run it from there
  (`…/Debug/ighostvt-cli list`) — the daemon's DEBUG admission accepts the
  CLI built beside it, and the app itself only opens sessions from
  `/Applications`, so a CLI-opened session is the quickest way to have one.
- `make release` — the whole cut in one command (`Scripts/release.sh`):
  clean-tree/main/tag preflight, `set-version` (BUILD defaults to
  current+1, and the marketing version stays; `VERSION=x.y.z` is the
  marketing bump, above), `make check`, the `x.y.z-n` commit, the
  `vx.y.z-n` tag, the push, waiting out the GitHub Release run, checking
  all eleven assets, dispatching the APT repository build, and polling
  `https://apt.owngoal.dev/Packages` until the version is served — that
  poll is the acceptance test, because the APT run's own verify step has
  raced the CDN cache and reported failure after a successful deploy —
  then waiting for the notarized Mac zip Notarize attaches. The relay
  image is checked against the tag's commit, never HEAD: a commit pushed
  to main during the wait once made a good release fail that check.
  `INSTALL=1` ends with `make mac-update-from-github` (Touch ID).
- `make mac-zip` — the *distributable* Mac build, a separate path from
  `make mac-run` (`mac-zip-check` validates its inputs; `Scripts/package-mac.sh`
  stages, signs, zips). Universal Release, ad-hoc signed by default, a
  Developer ID signature optional via `MAC_ZIP_IDENTITY`. Nothing here
  notarizes: the release's notarized zip is the Notarize workflow's.
  It deliberately does **not** depend on `make check`: that target requires the
  bootstrap toolchain, and a Mac with only Xcode has to be able to cut this zip.

The macOS product is one bundle carrying both programs — `Contents/MacOS/`
holds the Catalyst GUI and `ighostvtd`, and
`Contents/Library/LaunchAgents/wiki.qaq.ighostvtd.plist` (`BundleProgram`, not
`ProgramArguments`) is registered on first launch by `MacLaunchAgent` through
`SMAppService`. The two agent plists in `Packaging/macOS/` are not
interchangeable: the `@DAEMON@` one is the harness sidecar `make mac-run`
installs into `~/Library/LaunchAgents`, the `.agent.` one ships inside the
bundle. They share the label `wiki.qaq.ighostvtd`, so a stale harness job makes
`SMAppService` answer `kSMErrorInvalidSignature` — run
`make mac-daemon-uninstall` before testing a zip.

Gotchas that bit us:

- **The Mac app cannot be sandboxed, and neither can its helper.** macOS 14.2's
  Background Task Management refuses to let a sandboxed app register an
  unsandboxed `SMAppService` job, and the helper cannot be sandboxed either —
  it `forkpty`/`execve`s the user's shell, and children inherit the job's
  sandbox, so every command the user ran would inherit it too. This is not a
  flag to flip if something breaks; it is unsupported. Both
  `Packaging/macOS/*.entitlements` are empty dicts, `mac-zip-check` fails if
  `com.apple.security.app-sandbox` appears in either, and the hardening comes
  from Hardened Runtime (`codesign --options runtime`) instead.
- **Login Items binds to the path the app registered from.** A first launch out
  of Downloads registers a Gatekeeper-translocated mount that is gone by the
  next launch. `MacLaunchAgent` refuses to register outside `/Applications`
  and the window's alert offers to move the app there itself (Move or Quit;
  `moveToApplications()` moves or copies the translocation *original*,
  strips its quarantine flag so the copy is not translocated again, and
  launches it through `NSWorkspace` with `createsNewApplicationInstance`
  before this instance exits) — do not "fix" that by registering anyway.
  Dragging the app to the Trash does not unregister the agent either; the
  app offers no Turn Off of its own (registration is automatic on every
  launch) and Settings ▸ Advanced points at Login Items in System Settings,
  the system's own control, for removal. **Replacing the bundle in place (an
  update, a reinstall) breaks the registration, and `register()` alone
  cannot mend it.** Background Task Management stores a launch constraint
  with the item, and for an ad-hoc signed helper (no Team ID) it pins that
  build's cdhash. The next spawn of the new helper — at login, or from the
  updated app's own `register()`, which reuses the item — dies to AMFI
  (`Launch Constraint Violation`, an `ighostvtd` crash report with
  `SIGKILL (Code Signature Invalid)`), launchd removes the service, and
  BTM's `invalidateLaunchItem` ten seconds later leaves a job whose program
  is the unresolved relative `Contents/MacOS/ighostvtd`, retried every ten
  seconds ("Could not find and/or execute program") until something
  discards the item; a relaunch changes nothing. `SMAppService.status`
  reads `.enabled` throughout. `MacLaunchAgent` therefore fingerprints the
  bundled helper (SHA-256) and *rebinds* whenever the helper in the bundle
  is not the one whose registration last held — a missing record counts,
  so an update from a build without the check repairs itself once. Do not
  replace this with a plain re-register, and do not key it on the version:
  a locally cut zip can carry the same version as the one it replaces. The
  rebind (`MacLaunchAgent.rebind`, status `.rebinding`, "Updating Terminal
  Helper…" pill) is what the SDK header prescribes for a changed executable
  — unregister, then register — done the way the unified log says it has
  to be (`smd`, `backgroundtaskmanagementd`, `launchd`, read on
  2026-09-02 with an ad-hoc build over a Team-signed one). **`unregister()`
  does not remove the BTM item; it disables it**, and the `register()`
  after it logs `found existing item` and re-enables that same item with
  the constraint recorded for the *old* helper — so unregister → register
  alone can never mend a stale pin, and the old `try? unregister();
  register()` re-armed the same dead item on every launch. The fresh item
  comes from launchd: the re-enabled job spawns, AMFI kills the helper,
  launchd schedules a "repair LWCR update" spawn ten seconds out, and
  *that* spawn has BTM `invalidateLaunchItem` and create a new item. For
  an ad-hoc helper the repair itself then fails (`Unable to update LWCR
  with smd: 22`, "executable doesn't have a Team ID") and the job is left
  with the unresolved `Contents/MacOS/ighostvtd` — but an unregister →
  register *after* that point binds the new item to the helper on disk
  and it runs. So the rebind's rounds are: await the async `unregister`
  (its completion fires after the kill), poll `status` until BTM stops
  reporting the item, `register()` retried through BTM's settling window,
  then *ask the helper* (`XPCDaemonTransport.listSessions` over a one-shot
  connection, which demand-launches the job — the only test that means
  anything, since `status` says `.enabled` for a stale item too); no
  answer means **wait until twelve seconds after that register** and go
  again, three rounds, then `.failed` with Turn On Helper, which is the
  same rebind by hand. A round fired earlier "cancel[s] the throttled
  spawn" and re-enables the stale item once more — the first version of
  this did exactly that, three times in eighteen seconds, and never
  recovered. The digest is recorded only when the helper answered, so a
  rebind that did not take is retried at the next launch, never remembered
  as done. `refresh()` is a no-op while a rebind runs, so a scene
  activation cannot flip the status to the stale item's `.enabled` and
  start tabs connecting mid-sequence. After the fact, `launchctl bootout
  gui/$UID/wiki.qaq.ighostvtd`, delete the
  `MacLaunchAgent.registeredHelperDigest` default, and relaunch still
  works; `mac-update-from-github.sh` only waits for the helper now and
  must not bootout or relaunch inside the rebind's window. The whole
  class disappears with a Team ID: BTM keys a Developer ID signature's
  constraint on the team, not the cdhash, so
  `Scripts/mac-update-from-github.sh` re-signs the downloaded bundle with a
  local Developer ID Application identity when the keychain holds one
  (metadata preserved — the CLI's identifier stays the daemon's contract),
  and an update signed by the same team replaces the helper cleanly.
  **Never hardcode a Team ID or a person's Developer ID anywhere in the
  repo** — not in the update script, the packagers, the Makefile, or an
  entitlements file. The identity is always *discovered*: the keychain
  (`security find-identity`, matched by the certificate-type prefix
  `Developer ID Application:` only), the installed bundle's own
  `TeamIdentifier` (read with `codesign -dv` at run time, to prefer the
  team the app already carries), or the `MAC_ZIP_IDENTITY` /
  `MAC_UPDATE_IDENTITY` environment overrides. A literal identity would
  pin the repo to one person's certificate and silently break every other
  machine's build and update. `make check` rejects any `Name (TEAMID)`
  shaped literal in `Scripts/`, the `Makefile`, and `Packaging/` — keep it
  that way.
- **A Mac launch brings back one window.** macOS restores every window
  the last run had open (after a crash too), but tabs live only in the
  daemon and the first window claims every unattached session; the others
  came up with one fresh shell each, and a tab looked lost in whichever
  window was checked. `SceneDelegate` records the scene sessions that
  exist as the first window connects and closes any later window whose
  session is one of them — timing cannot tell them apart, since macOS
  connects a restored window after the first is already active — and the
  first ignores a restored move request: every leftover is its tab. A claim the daemon did not
  answer stays open and is retried when the Mac's helper comes up.
- **A drop pastes a path the shell can use, and where that path comes from
  depends on where the item lives.** `TerminalDropDelegate` replaces the
  library's drop interaction on both platforms (it has to *replace* the
  interaction rather than override the method: `dropInteraction(_:performDrop:)`
  is `public`, not `open`). A Finder drag on Catalyst pastes the item's own
  path, opened in place — a folder as readily as a file. A Files drag on iOS
  has no path a shell in another process could open, so the item (folder
  included) is copied under `TerminalFileStaging.directory` and that path
  is pasted. Data with no file behind it (Photos, a Mail attachment, an image
  off a web page) is written there too, named for its UTType so the path
  carries a real extension. Links and text snippets paste as text. The
  library's own staging API is internal, so the copy lives in the app; only
  the directory and the stale sweep are shared with pastes. Whatever a drop
  ends up pasting goes through `pasteWithProtection(text:)`, never
  `paste(text:)`: nobody has read it, so line breaks for a program without
  bracketed paste raise the card a clipboard paste raises. A real drag from
  Safari onto a dash tab ran every line before that. On a **remote**
  tab every resolved file is then copied to the other device
  (`uploadFile`, above) and *that* path is pasted, the transfer pill showing
  progress and cancel; a folder is left out. A *paste* there goes the same
  way when the pasteboard holds a file (a screenshot, a copied file):
  `LockableTerminalView` takes `paste(_:)`, ⌘V and the touch menu's Paste
  and hands the pasteboard's providers to `TerminalDropDelegate.deliver`;
  text stays ghostty's paste. The accessory bar's Paste key calls the
  library's internal paste directly and still stages locally. UIKit
  registers `public.url` beside any text that starts like a scheme
  (`Worker: 04`, `C:\path`), percent-encoded since iOS 17, so a link
  whose percent-decoded spelling is the item's own text pastes the text
  (`TerminalDropDelegate.isReading`; the library's paste has the same rule
  since 2.2.2026102101) — `Worker:%2004%0A…` once reached Codex that way.
  A drag from elsewhere resting 0.4 s on a tab — a sidebar row or a strip
  chip — brings that tab forward (`TabDragHover`), and that is all: the tab
  takes nothing, and the drop is still made on the terminal. The sidebar
  row's reorder delegate answers both kinds of drag, since a second
  `onDrop` on the row would compete with it. The Mac's title-bar band,
  which never hands a drop to the content, still reports the hover — a
  chip there switches like a row.
- **The Mac window's chrome is AppKit's, reached through the ObjC runtime.**
  `CatalystWindowChrome.install()` (called from `main.swift`, before any
  scene) hooks `UINSApplicationDelegate didCreateUIScene:`. The sidebar has
  no blur on the Mac — a behind-window `NSVisualEffectView`/`NSGlassEffectView`
  was tried and taken out (glass under the bar's glass controls, and the
  toggle transitions across it rendered as black discs): `RootView` paints
  the theme's background under the whole window, so the sidebar is the
  terminal's own colour — and the iPad's sidebar is the same, its
  `.regularMaterial` gone (it tinted the theme into a third colour neither
  column had). The title bar is hidden and `RootView` ignores the top safe area,
  so the top bar rides the window's edge and is the title bar now: the
  traffic lights are moved to its vertical centre (`standardWindowButton:`,
  re-done on every `NSWindowDidResizeNotification`, since AppKit re-tiles
  them), the sidebar keeps a strip of the bar's height above its list, and
  the bar beside a hidden sidebar starts after `windowControlsEnd`, its own
  8pt padding being the gap to the lights. The
  lights' geometry is *screen* points and gets converted: the iPad-idiom
  Catalyst app draws at 77%, so a UIKit inset sized in the app's own points
  lands 23% short of the lights. `WindowDragRegion`,
  behind the bar, its capsule and the sidebar's strip and footer, moves the
  window from bare chrome (`performWindowDragWithEvent:` on
  `NSApp.currentEvent`) and answers a double-click as a title bar would.
  AppKit still keeps a title bar's band over the window's top ~30pt, and
  in a movable window it moves the window from *any* drag starting there —
  a chip pressed to reorder took the window with it — so the window is
  kept not movable and `WindowDragRegion` makes it movable for its own
  drag only. That band also never hands a system drag to the content as a
  drop target, movable or not, which is why the strip reorders its chips
  with a gesture of its own (long press to lift; a plain drag moves the
  window) while the sidebar uses `onDrag`/`onDrop`. A `ScrollView` in that band draws Tahoe's scroll
  edge effect over its own content — the chips came up frosted — so the
  strip's scroller hides it (`scrollEdgeEffectHidden`). The sidebar's
  trailing edge shows the column-resize pointer (`MacCursor`: an
  `NSCursor` set from the hover and again from the drag) — UIKit's pointer
  shapes have no resize.
- **A windowed iPad's red, yellow and green buttons sit over the content,
  outside the safe area.** `WindowControlsInsetReader` reads iOS 26's
  corner-adapted safe area (`.safeArea(cornerAdaptation:)`) off a view that
  spans the window: the phone layout starts *under* them (vertical), the
  sidebar layout's top row moves *past* them (horizontal, the sidebar title
  or the strip's toggle), so a maximized window, whose controls hide until
  asked for, keeps its full height. Zero on the Mac, which places its own
  traffic lights, and before iOS 26.
- **The Mac window can be see-through, by two defaults and nothing else**
  (`WindowTranslucency`): `Window.backgroundOpacity` (0.1–1; absent is an
  opaque window) and `Window.blurRadius` (0–64, 20 when absent), read once
  at launch. The `NSWindow` goes non-opaque over a near-clear white (a
  clear one draws a dark rim) and the window server blurs what is behind it
  (`CGSSetWindowBackgroundBlurRadius`, found with `dlsym`); `RootView`
  paints the theme's background at that opacity and the terminal's own is
  turned off (`background-opacity = 0`). **Such a surface must blend
  natively** (`alpha-blending = native`): on Catalyst ghostty defaults to
  `linear-corrected`, which weights each glyph's edge for the cell's
  background — black, once that opacity is 0 — and leaves premultiplied
  colour in linear light for a compositor that blends it gamma-encoded.
  Pure black text is the one colour that hides it; grey and coloured text
  lost 12–39 % of its weight and grew a pale outline over a dark desktop.
  Glass and materials sample only the app's own layers, so chrome sitting
  on the bare background (the title capsule, ⋯, a sidebar row's slab) is a
  flat tint there, and only what floats over the terminal — the find dock
  — stays Liquid Glass.
- **Regular width is not an iPad, and an inset has a side.** The window's
  layout follows its horizontal size class alone (`RootView.isRegularWidth`):
  the sidebar and the strip wherever the width is regular — an iPad, the
  Mac, a large iPhone held sideways, iPhone Duo's inner display either way
  up — and the bottom bar wherever it is compact, the Duo's outer display
  included. Nothing hung off either layout may ask the idiom instead: the
  sidebar's rows reordered on an iPad only (`TabReorder`, `.pad`), so a Duo
  opened to its inner display showed a sidebar whose rows would not move.
  Insets are read edge by edge and never mirrored, and a directional one
  is compared with a directional one: the Duo's status bar runs down one
  side, and `WindowControlsInset` took a right-to-left layout's leading
  inset — the right edge's — less the *left* edge's plain one, so in
  Arabic a right-hand inset read as window controls and pushed the
  sidebar's top row along. The keyboard is measured on the screen its
  window is on (`KeyboardState`), never `UIScreen.main`, which on a phone
  with two displays can be the other one. Open: the Duo simulator (27.1
  runtime) draws the status bar across the top of the inner display held
  sideways, over the strip, while the same scene reports a top inset of
  zero, a 2 pt `statusBarManager` frame, and the status bar as an
  occlusion region down the trailing column (84 × 120 pt) — the device
  decides which is true. Were it the top, `UIView.LayoutRegion.bar(onEdge:
  .top, extent:)` (iOS 27.1) says where a top bar goes, 20 pt down for
  the strip's height, which is where a system navigation bar sits there. Nothing reads the hinge or the
  fold's reserved region: the terminal is scrolling text, which may run
  under the fold, and its grid already follows every resize, a fold
  included (the winsize gotcha below).
- **The bottom content ends one top gap above the bottom safe area, and
  nothing else.** The bottom safe area is taken as the Home indicator's —
  UIKit says nothing public about the indicator itself — and the content
  keeps out of it; above it stands only the gap the top keeps, the
  capsule's below the status bar: 16 pt on an iPad, whose status bar draws
  in the top 24 of its 32 pt and the capsule stands 8 below that
  (`TabStripBar`), 8 pt where no status bar crosses the top (a landscape
  iPhone, the Duo). `BottomEdgeInset.contentGap` is that number, in the
  one place. An iPad held sideways had stacked more on it: the gear's
  40 pt target stood 8 pt off the safe area with the glyph centred in it,
  and the terminal left the part of a row its grid did not fill under the
  last row, so the gear drew 39–45 pt above the edge and the last row
  33–47, against 20 pt of safe area. Now the gear's glyph and the last row
  both end `contentGap` above it, 36 pt on that iPad, and the part of a
  row goes above the first row (`gridInsets`), never under the last.
  `gridInsets` counts in pixels as Ghostty does: its 2 pt of
  `window-padding-y` is counted at 96 dpi and floored, 5 px at 2× and 8 at
  3×, and the grid is moved a pixel short of its leftover, so rounding
  never costs it a row; a tab whose own lines set `window-padding-y` or
  `window-padding-balance` is only moved off the bottom. The phone's
  bottom bar is the exception (next entry). With a keyboard or accessory
  bar up the layout is the safe area's, since the keys, the bar and
  `KeyboardState.overlap` are all measured against it.
- **The phone's bottom bar ends 8 pt above the Home indicator, inside
  the safe area.** An iPhone's 34 pt bottom safe area reaches 21 pt above
  the indicator: on the Duo's outer display the indicator's top was
  measured 13 pt above the screen's edge (`HomeIndicator.zone`, the one
  place that number lives). Laid 4 pt off the safe area, the bar's
  capsule and buttons stood 38 pt above the edge, 26 above the indicator.
  Now `bottomScreenMargin(_:minimum:aboveHomeIndicator:)` ends them
  `zone` + 8 = 21 pt above it, a negative bottom padding the safe-area
  inset absorbs, so the terminal above gains the 17 pt and still ends at
  the bar's top less its 8; nothing that takes a touch reaches into the
  13 pt under the indicator's top. Only on an iPhone with a bottom safe
  area (an iPhone with a Home button keeps its 16 pt off the edge; an
  iPad's indicator was never measured, so its Split View bar keeps the
  4 pt), and only with nothing under the bar: on an accessory bar it
  keeps 4 pt above it, and under the software keyboard it is hidden. An
  indicator that hides itself leaves the safe area, and the bar, where
  they were. Sideways, the bar stands 16 pt off the screen's left edge
  and 16 short of where the active tab's grid ends on the right
  (`BottomEdgeInset.gridTrailing`): Ghostty leaves the part of a column
  the width does not fill on the right, and measured from the terminal's
  bare edge the bar stood 12 pt from the end of a rule drawn across the
  terminal against 15.3 from the screen's edge on the left. A tab whose
  own lines set `window-padding-x` or `window-padding-balance` is
  measured from the bare edge.
- **The Duo's inner display held sideways keeps a bottom inset nothing is
  in.** Its status bar and camera stand in a column down one side and it
  has no Home indicator, yet the window reports 34 pt at the bottom: the
  sidebar's gear stood 62 pt above the edge and the terminal's last row
  about 45, against a title 28 pt and a capsule 8 pt below the top.
  `BottomEdgeInset.unusedSafeArea` is that inset wherever the window has a
  vertical bar (`verticalBarEdge`, iOS 27.1) and is wider than tall, and
  zero everywhere else — a landscape iPhone's Home indicator does sit in
  its inset, and the Duo's outer display and its inner one upright are
  taller than wide. There the sidebar runs to the bottom edge (the gear
  28 pt above it, level with the title below the top), and the terminal
  column to 6 pt above it (`terminalMargin`) while no keyboard or
  accessory bar is up: with Ghostty's `window-padding-y` the last row ends
  8 pt above the edge at the least, like the capsule below the top. 8 pt
  cost the inner display its 34th row at the default size, by 0.4 pt.
- `SMAppService` is `macCatalyst(16.0)`, above this app's iOS 15 deployment
  target, so every call sits behind `#available`. The packager raises the
  staged bundle's `LSMinimumSystemVersion` to 13.0, since a Catalyst app built
  for iOS 15 otherwise advertises macOS 12, where none of this exists and the
  terminal would simply never connect.
- **Before iOS 26 the phone's bottom bar lays out the ⋯ label itself, and
  the SwiftUI `Menu` is only the touch target over it.** There a `Menu`
  is a `UIButton` (`PlatformViewHost` ▸ `ViewBasedUIButton` ▸
  `UIKitButtonContentHost`) that lays its label out inside the window's
  safe area and takes the inset on top of the label's height. In the bar,
  which ends 13 pt inside the bottom safe area (above), the ⋯ stayed at
  the safe area's edge in a menu 57 pt tall, and the title capsule and
  the switcher, centred on that height, stood 6.5 pt lower than it
  (iPhone 15 Pro, iOS 17.3.1; a view-hierarchy dump on the device).
  `ignoresSafeArea` on the label or on the menu, `fixedSize`, and the
  plain button and button menu styles changed nothing; a fixed 44 pt
  frame put the neighbours right and left the button 70 pt tall around
  it, the ⋯ 13 pt above them. So the label is a plain view in the bar's
  row and the menu, with a clear label, is overlaid on it from the
  bottom (`BottomBar.overflowMenu`), as `NewTabMenu`'s `+` is under its
  UIKit anchor: the button stands 57 pt tall from the label's bottom up,
  13 pt past its top, and no size of the menu's reaches the bar's layout.
  That last is what iOS 15 needed too: its `Menu` can come back from a
  re-render taking every point it is offered, and under the keyboard the
  bar's inset is offered most of the window — the bar grew to 320 pt, the
  terminal ended 52 pt above the keys, and SwiftUI moved the whole window
  up 20 pt to fit, the first line under the status bar. iOS 26 lays a
  menu's label out with the views around it and keeps the label inside
  the menu.

- **The PTY's winsize must be the *last* grid the surface reported, and
  only the relay's record of that grid may ever be re-sent.** Reports come
  off ghostty's IO thread; the transport queue, the main actor (`Task`), and
  the daemon's open/attach reply each see them at their own pace.
  `TransportRelay` keeps the record under the lock the reports take, primes a
  freshly installed transport with it, and replays it from the transport's
  `.connected` event — synchronously, on the transport's queue, before the
  hop to the main actor — so a size reported during the round trip lands
  behind the open or attach. The transport itself never replays a size; it
  only dedupes against what the daemon already holds. Never re-send a
  main-actor copy: at cold launch that copy trails the IO thread, lands after
  the settled grid, and — because the library reports only *changes* — leaves
  a 49×16 PTY under a 93×32 surface until the next real resize. That 49×16 is
  the surface's birth size before its first `setSize`, not a transient layout.
- **A PTY master takes about a kilobyte and no more, so input is buffered,
  never truncated.** XNU accepts up to `TTYHOG - 2` (~1022 bytes) ahead of
  the program reading the terminal and answers `EAGAIN` for the rest — and a
  paste is one write of the whole clipboard. `PTYSession.write` used to hand
  that to `writeFully` and drop whatever the kernel refused, so a 13 KB paste
  reached the shell as its first 1022 bytes, cut mid-character, with the
  bracketed-paste terminator lost behind it: the program stayed in paste mode
  and ate every key after. It now queues the remainder in `pendingInput` and
  feeds it from a `DispatchSourceWrite` on the master (a PTY reports writable
  exactly when the slave's input queue has room), bounded by
  `sessionPendingInputByteCount` — a request that would pass the cap is
  refused whole as `inputBacklog`, never trimmed. **Nothing on this path may
  block**: it runs on the io side's one control queue, so a blocking write is
  the whole daemon stalled behind a program that is not reading.
  Correspondingly, every client sends input in `inputChunkByteCount` (512
  KiB) messages — a single message may only carry
  `maximumMessageDataByteCount`, and the daemon refuses more outright, which
  is how a large paste used to vanish entirely. The chunks are **not**
  acknowledged and must not be: XPC drains one connection's messages FIFO,
  the proxy forwards frames in the order it reads them, and the session
  appends them in the order it is handed them, so order is already
  guaranteed — waiting for a reply per chunk would only pace every paste at a
  round trip. The harness proves both halves (26 KB byte-for-byte through a
  raw-mode `cat`, and a chunked paste through the real proxy).
- **Root never opens a file in mobile's directories by its path.** The log
  and the session-id store live in `/var/mobile/Library/Logs`, which mobile
  owns, and a plain `open(O_CREAT)` there followed whatever mobile left at
  the name — a symlink to `sudoers` was truncated as root. Every such open
  goes through `ConfinedFile` (no untrusted symlink on the way, `O_NOFOLLOW`,
  a plain file this process owns with one link), and anything whose mere
  presence is a decision — the remote-access switch — lives in a directory
  only root can write (`<bootstrap>/var/lib/ighostvt`), never beside the log.
- A shell inherits both the daemon's resource limits and every descriptor
  that survives `execve`. Keep an explicit launchd `NumberOfFiles` soft limit
  sized for user workloads, and mark every daemon-owned session descriptor
  `FD_CLOEXEC` as soon as it is acquired; otherwise later shells retain older
  PTYs and lose capacity from their own per-process fd limit. The harness
  proves it with `lsof` on a spawned shell.
- **A child forked on a dispatch queue inherits its blocked signals.**
  libdispatch's worker threads block every signal they can, the mask
  survives `fork` and `execve`, and `forkpty` runs on io's control queue:
  a `cmd` session came up with SIGINT, SIGHUP and SIGWINCH pending for
  good (^C did nothing, a close waited for the SIGKILL, no resize
  reached it). A shell clears its own mask, which is why nothing typed
  into one showed it. The child sets an empty mask before `execve`; the
  harness checks ^C and the redraw on a verbatim command.
- **Every attach asks the foreground for a full redraw** (SIGWINCH to
  `tcgetpgrp`, `PTYSession.redrawForeground`). A rebuilt replay puts back
  the modes but not the screen the trimmed output drew, and a TUI that redraws by difference (Claude Code)
  keeps painting onto the screen it thinks it left — a return to the
  foreground left "esc to interrupt" half under "still thinking". An
  unchanged `TIOCSWINSZ` sends no signal, so it is sent outright.
- **XNU posts `NOTE_EXIT` before the child is waitable.** `proc_exit` fires
  the kqueue note, *then* marks the process `SZOMB` and signals `SIGCHLD`. A
  process dispatch source that reaps exactly once can therefore see
  `waitpid(WNOHANG) == 0` and never try again — a zombie shell and a tab
  that never learns it died. `PTYSession` polls until reaped on every exit
  signal (the note and the PTY's EOF), and `SessionRegistry` sweeps every
  session on `SIGCHLD`, the one notice sent after `SZOMB`. `SIGCHLD` stays
  `SIG_DFL`: `SIG_IGN` auto-reaps and a `waitpid` racing that can block.
- **The CLI's macOS signing identifier is a contract with the daemon.** A
  bare Mach-O is signed under its file name unless told otherwise, and
  `MacPeerPolicy` requires `identifier "wiki.qaq.ighostvt-cli"` — so
  `package-mac.sh` signs it with an explicit `--identifier`, and `make check`
  fails if the two strings drift apart. Each client is judged against *its
  own* identifier-and-sibling pair, never the union, so a binary signed as
  one and placed where the other belongs satisfies neither. On the device the
  rule has the same shape: a second entry in `clientPaths`. The deb's
  `/usr/bin/ighostvt-cli` must stay a **relative** symlink — under roothide
  an absolute `/Applications/...` resolves against iOS's filesystem, not the
  bootstrap's — and `proc_pidpath` reports the target it executed, so
  admission sees the bundle path either way.
- **A Catalyst app cannot carry the client entitlement.** It is an
  iOS-family binary, and macOS refuses to launch one with an entitlement no
  provisioning profile granted ("Launchd job spawn failed"), ad-hoc signed
  or not. The Mac build is signed with no entitlements and the macOS daemon
  authenticates it by uid and `iGhostVT.app/Contents/MacOS/iGhostVT` path
  instead (`PeerAuthenticator`, `#if os(macOS)` only — the device policy is
  untouched).
- libghostty asks the host before a protected clipboard operation (an OSC 52
  read, a write under `clipboard-write = ask`, a paste that paste protection
  flagged) and **denies it silently when nobody answers**. `RootView` attaches
  `ClipboardConfirmation`, which presents each request as an alert; do not
  remove it or programs' clipboard reads and multi-line pastes into
  non-bracketed programs vanish without a trace.
- **Never spawn sessions through the bootstrap's `login`.** Procursus's
  `/etc/pam.d/login` runs `pam_launchd.so`, which moves the session into a
  per-user bootstrap namespace that cannot reach `com.apple.dnssd.service`;
  iOS has no `/etc/resolv.conf` fallback, so the session keeps TCP but loses
  DNS entirely — `curl` says "Could not resolve host" while
  `curl --dns-servers 8.8.8.8` works. Procursus comments that module out of
  `pam.d/sshd`, which is why ssh sessions resolve. The daemon spawns shells
  directly (no PAM) and supplies the env/uid `login` would have.
- Never redeclare C-variadic functions (e.g. `ioctl`) via `@_silgen_name`
  with fixed arity — arm64 puts variadic args on the stack and the call
  silently misbehaves. Use the Darwin overlay.
- **Never name an SDK `XPC_*` macro in Swift.** `XPC_TYPE_DICTIONARY` and its
  siblings are libSystem globals that have existed since iOS 8, but the iOS 27
  SDK also ships a Swift overlay for XPC, and in Swift those spellings resolve
  to accessors exported by `/usr/lib/swift/libswiftXPC.dylib`. The overlay's
  `.tbd` carries no back-deployment metadata, so ld links that dylib
  **non-weakly** however low `IPHONEOS_DEPLOYMENT_TARGET` is — and the dylib
  does not exist on iOS 15. dyld kills the process before `main`: "Library not
  loaded: /usr/lib/swift/libswiftXPC.dylib". It is present from iOS 17.3.1;
  iOS 16 is unverified. Reading the macros through C keeps them the old
  globals, and with no overlay symbol used the linker marks libswiftXPC weak by
  itself (only the weak `_swift_FORCE_LOAD_$_swiftXPC` reference is left).
  `import XPC` alone is harmless. So the constants live in
  `Shared/XPCShim/shim.h` as static inline C, reached through the
  `CiGhostVTXPC` module (`SWIFT_INCLUDE_PATHS` in `Configuration/Base.xcconfig`,
  `-I` in the harness), and Swift says `iGhostVTXPC.typeDictionary`
  (`Shared/Protocol/iGhostVTXPC.swift`, compiled into all four targets).
  `make check` fails on a Swift file that spells one; the folder is
  deliberately not a synchronized group, so it joins no target's sources.
  After a change here, prove it: `otool -L` must show libswiftXPC as
  `, weak)` or absent on every product.
- **Never hardcode a bootstrap path.** `RuntimeEnvironment` detects the layout
  from the daemon's own executable path and exposes the three vocabularies:
  `bootstrapPath()` (a file the bootstrap installed), `systemPath()` (a file
  on the untouched iOS filesystem), `resolve()` (either one, as a syscall
  wants it). roothide's programs are vroot-linked so their paths stay
  unprefixed and iOS's are reached via `/rootfs`; rootless programs have
  `/var/jb` compiled in and speak real paths. Prefixing the wrong one is
  *the* bug this type exists to prevent.
- When the sandboxed app offers bootstrap executables, let the daemon test a
  small fixed candidate list through `RuntimeEnvironment` and return stable,
  unprefixed paths. Do not enumerate binary directories or persist a resolved
  install root; the custom path covers tools outside the common list.
- **A connected terminal with nothing on it is not necessarily broken —
  the first shell after a userspace reboot takes ~30 s to print a byte.**
  Measured on the iPad (0.5.0, load average 300–500 in the minute after
  `launchctl reboot userspace`): the daemon reads the session's first
  bytes 27–32 s after `forkpty`, the app's XPC handler has them 1 ms
  later, and a session opened by `ighostvt-cli new` at the same moment
  (no app involved) is just as late. The shell spends that time in its rc
  files — `listSessions` shows the foreground cycling through `git`,
  `mkdir`, `grep`, `ls` — on cold caches, and, on custom firmware, on the
  first exec of every binary the rc runs (trustcache / AMFI work that a
  later shell no longer pays). The surface, the session binding, the
  display link, and the transport were all verified fine throughout; what
  was wrong was the *presentation*: the "Connecting…" pill left the moment
  the daemon answered `openSession`, so for half a minute there was an
  empty pane and no hint that anything was coming, and a second tab
  opened afterwards "rendered fine" only because the first shell had
  warmed everything. The fix is `TerminalSessionStore.isAwaitingFirstOutput`
  ("Starting shell…" pill after a second of silence, cleared by the first
  byte) plus an explicit `cursor-style-blink = true`. Two lessons for the
  next "first terminal sits blank" report: (1) check `ighostvt-cli
  capture` *with a timestamp* before touching the view stack — an empty
  replay buffer means the shell hasn't spoken, and no surface fix will
  draw what does not exist; (2) the unified-log relay (`log stream`,
  Console.app, `pymobiledevice3 syslog`) drops most of the app's lines
  while the device is that busy, and a userspace reboot kills the tunnel
  anyway — turn on Settings ▸ Advanced ▸ Detailed Terminal Log and read
  the app's journal instead (Settings ▸ Advanced ▸ Logs, or
  `Documents/wiki.qaq.iGhostVT/Journal/Dog_*.log` in the app's home), beside the
  daemon's own `/var/mobile/Library/Logs/ighostvtd.log`, which now stamps
  each session's first output.
- **The app's data folder is `~/Documents/<bundle id>`, and the package
  makes it.** The device app has no container, so its home is mobile's —
  `<jbroot>/var/mobile` on roothide, `/var/mobile` on rootless — shared with
  every other app without one. Anything it keeps there goes in a folder named
  for its bundle id, the isolation a container would give, inside a
  `Documents` mobile owns, which a container would have had too. The postinst
  (dpkg, as root) makes each missing level — home, `Documents`, the folder —
  and hands it to mobile on its own, leaves a level that exists alone, and
  never follows a symlink. Never `mkdir -p` as root: Irisin 4.3.4–4.5.25 did,
  and on a roothide bootstrap with no `Documents` it left `Documents` root's,
  so this app could make nothing there and wrote no journal. The same block is
  in every sibling's postinst and in the platformize-app-ios template.
- **Every line the app logs goes through `AppLog`** (`Backend/Logging/`):
  Dog's journal on disk — one `Journal/Dog_<date>_<id>.log` per launch
  in the app's data folder on the device, `Documents/<bundle id>/Journal`
  (`Library/Logs/iGhostVT/Journal` should that be out of reach), and under
  `~/Library/Logs/iGhostVT` on the Mac (the Catalyst app is unsandboxed,
  so its Documents is the user's own), the last 32 kept, opened first
  thing in `didFinishLaunching` —
  and the unified log (`wiki.qaq.iGhostVT`, one category per
  `AppLog.Category`). No `os.Logger` of its own anywhere else, no `print`:
  the file is what survives a busy device, and the viewer reads only it.
  Settings ▸ Advanced ▸ Logs (`LogViewerView`, `LogReader`) shows that
  journal or the daemon's file, switched from its ⋯ menu; the daemon's
  path is `iGhostVTProtocol.daemonLogPath` because the app reads what
  `DaemonFileLog` writes, and `LogReader.parseDaemonLine` mirrors that
  line format — change one, change the other. The Detailed Terminal Log
  switch decides whether *any* verbose line reaches the journal
  (`AppLog.writesVerbose`) — libghostty's `TerminalDebugLog`, which it
  turns on and off with it (under the `ghostty` tag), and the app's own
  per-chunk lines (output received, ZMODEM blocks). Off, the journal has
  info and up only; it used to keep the verbose lines anyway, and a
  download filled it with eighty thousand of them. The unified log has
  them either way.
- A GUI app ad-hoc signed with ldid MUST carry
  `com.apple.security.iokit-user-client-class` (with `IOUserClient` / the
  AGX + IOGPU + IOSurface + IOAccel leaves, see
  `Packaging/iGhostVT.entitlements`). This is a property of iOS on custom
  firmware, not a roothide one — the rootless package needs it just the same. Without it
  the kernel denies the GPU's IOKit user client — `no-sandbox` does NOT cover
  this — Metal can't create a device, and the symptom is a silent black
  terminal: no crash, ghostty logs `error.MetalFailed` / "surface rebuild
  failed", the kernel logs `deny(1) iokit-open-user-client
  AGXDeviceUserClient`. A vphone guest uses the same gate with the exact
  class `AppleParavirtDeviceUserClient`; keep it in that allowlist or the
  daemon and CLI will work while the app never creates a surface or sends an
  `openSession` request.
- **The app opens its own network; nothing else will.** CoreTelephony's
  per-app data policy (Wireless Data; WLAN & Cellular on a device sold in
  China, where it holds Wi-Fi too) binds apps by bundle id, never the
  daemon, its helpers or a shell, and no prompt ever asks about an app a
  package manager installed — so where the system holds it denied, the app
  dials nothing (a paired device direct or through the relay, Check for
  Updates) while this device's own host side and `ighostvt-cli --host` work
  as ever. At launch the app reads its policy and, unless Wi-Fi and
  cellular are both allowed, allows both (`NetworkAccess`, off the main
  thread; the journal says what it found), as Apelin and Irisin do and as
  icli's `app network repair` does for another app, with
  `com.apple.CommCenter.fine-grained` `spi` and `data-allowed-write`, which
  the packager requires. Never on the Mac or in Ghost Remote: a sideloaded
  app gets the system's own question, and its CI refuses any entitlement.

## RootHide runtime dependency policy

Evaluate official `libroothide`/`libvroot` before adding a new bootstrap path
shim. This native app/daemon currently keeps a physical-path contract: process
identity, filesystem decisions and Foundation must refer to the same path.
Do not apply `symredirect` to only one side of that boundary. Packaging rejects
an accidental vroot dependency on the native daemon. Both package layouts may
reuse these native binaries; `libvroot` itself is RootHide-specific and is not
made rootless-compatible by changing the Debian architecture label.
References: `roothide/Developer`'s `vroot.md`, and `roothide/libroothide`'s
`init.c` and `stub.h`. `libroot` is a separate Rootless v2 path API.

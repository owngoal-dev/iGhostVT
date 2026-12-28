<p align="center">
  <a href="README.md">English</a> |
  <a href="README_zh-Hans.md">简体中文</a>
</p>

# iGhostVT

A real terminal on iPhone, iPad, and Mac, drawn by the same engine as [Ghostty](https://ghostty.org) on the desktop. Start a command, leave the app, and come back — the shell is still running.

![Preview](./Documents/screenshots.png)

## Install

On a device running custom firmware, add the OwnGoal Studio repository in your preferred package manager:

**[apt.owngoal.dev](https://apt.owngoal.dev/)**

Packages are also on [GitHub Releases](https://github.com/owngoal-dev/iGhostVT/releases). Choose the file that matches your device. File names carry the version and the build, as in `GhostRemote-1.6.43-456.ipa`.

| Device | Package |
| --- | --- |
| iPhone or iPad on custom firmware, [roothide](https://github.com/roothide) | `iphoneos-arm64e` |
| iPhone or iPad on custom firmware, rootless (`/var/jb`) | `iphoneos-arm64` |
| Mac | `iGhostVT-<version>-<build>-macos-notarized.zip` |
| iPhone or iPad without custom firmware, to reach the devices above | `GhostRemote-<version>-<build>.ipa` (see [Ghost Remote](#ghost-remote)) |

Requires iOS 15 or later, or macOS 13 or later.

### Mac

Unzip the archive, drag `iGhostVT.app` into **Applications**, then open it from there. The app uses a background helper to run your sessions. If approval is requested, follow the app’s prompt to enable it in System Settings.

This build is signed and notarized, so it opens without extra steps, and it updates itself: choose **Check for Updates…** in the iGhostVT menu. Releases also include `iGhostVT-<version>-<build>-macos.zip`, which is ad-hoc signed and does not update itself. If macOS refuses to open that one:

```sh
xattr -dr com.apple.quarantine /Applications/iGhostVT.app
```

### Ghost Remote

Ghost Remote is iGhostVT's remote access on its own, for an iPhone or iPad without custom firmware: it opens terminals on your devices running iGhostVT and runs none of its own. Add this source to AltStore or SideStore:

**`https://owngoal-dev.github.io/iGhostVT/altstore.json`**

or install `GhostRemote-<version>-<build>.ipa` from [GitHub Releases](https://github.com/owngoal-dev/iGhostVT/releases) with Sideloadly or your own certificate. Turn on remote access on the other device, then tap **+** in Ghost Remote and pair with the code it shows. Both need the same release line: the first two numbers of the version match.

## Features

- **Ghostty’s engine**: GPU-drawn terminal, the Ghostty theme catalog, and extra keys on the software keyboard.
- **Persistent Sessions**: With **Background Activities** on (the default), programs keep running after you quit the app, and every session reopens as a tab on the next launch. Turn it off in **Settings → Sessions** to end your tabs’ shells on this device when the app quits; terminals on paired devices keep running.
- **Tabs and Windows**: Open multiple sessions, use the tab switcher, lock a tab to prevent accidental input, and open multiple windows on iPad and Mac.
- **Copy and share**: Copy Text, Copy as Image, or Export Text.
- **Compose**: On iPhone and iPad, tap the pencil button at the left end of the key bar to write a message of several lines, add photos and files with **+**, and send it to the terminal in one go. Works with Claude Code and other programs that attach pasted image paths.
- **Attach**: On iPhone and iPad, touch and hold the terminal or open the tab menu, then choose **Attach** to pick photos or files. Their paths are typed into the terminal; on a paired device’s terminal the files are copied there first.
- **Find**: Search a terminal’s screen and scrollback with ⌘F or **Find…** in the tab menu. Matches are highlighted as you type; ⌘G and ⇧⌘G step through them, newest first.
- **Shortcuts**: Run a command, open a tab, or read terminal output from the Shortcuts app. Use `ighostvt://session/<id>` to open a specific session from another app.
- **Live Activities**: View session status on the Lock Screen on supported devices with iOS 16.2 or later, and in the Dynamic Island on supported iPhone models.
- **Command line**: `ighostvt-cli` talks to the same sessions the app is showing, without taking them over.
- **Remote access**: Pair your devices with a six-digit code and open terminals on each other — on the same network, or from anywhere through a relay you run yourself (`docker compose up -d`, then import the `.vtrpsc` file it writes; see [Relay](Relay/README.md)). Both devices need the same release line (matching major.minor version).

## Command Line

List sessions, capture terminal output, send input, or create and close sessions. Each command runs once and disconnects. Use `ighostvt-cli list` to find a session ID, then replace `1` in the examples below. The `kill` command closes that session.

```sh
ighostvt-cli list
ighostvt-cli capture 1
ighostvt-cli capture 1 --full
ighostvt-cli send 1 text "ls -la" key Enter
ighostvt-cli send 1 key C-c
ighostvt-cli new
ighostvt-cli new -- /bin/sh -l
ighostvt-cli kill 1
```

On a Mac the tool is `/Applications/iGhostVT.app/Contents/MacOS/ighostvt-cli`.

The same commands work on a paired device. Name it with `--host` (or set `IGHOSTVT_HOST`): the command line uses the devices iGhostVT is paired with, and a device it pairs with shows up in iGhostVT too.

```sh
ighostvt-cli hosts                       # the paired devices
ighostvt-cli hosts --nearby              # devices offering remote access nearby or at the relay
ighostvt-cli pair my-mac                 # pair, with the code `ighostvt-cli remote pair` shows there
ighostvt-cli --host my-mac list
ighostvt-cli --host my-mac send 1 text "make test" key Enter
```

## Build from Source

```sh
make deb              # iOS, roothide
make deb-rootless     # iOS, rootless
make mac-zip          # Mac
make test
```

Contributor notes are in [AGENTS.md](AGENTS.md).

## License

iGhostVT is available under the [MIT License](LICENSE).

The iOS app requires custom firmware. They are not for the App Store. The Mac app does not require custom firmware.

Join the community on [Discord](https://discord.gg/vqhDEep2mN).

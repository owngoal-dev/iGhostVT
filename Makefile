# iGhostVT Xcode build and jailbreak Debian packaging (roothide, rootless)

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

ROOT_DIR            := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
PROJECT             := $(ROOT_DIR)/iGhostVT.xcodeproj
SCHEME              := iGhostVT
CONFIGURATION       ?= Release
DERIVED_DATA        ?= /private/tmp/ighostvt-deriveddata

DEVICE_DESTINATION  := generic/platform=iOS
PRODUCTS_SDK        := iphoneos
DEB_ARCH_OS         := iphoneos
# uikittools' triggers register the app; the maintainer scripts run icli
# and killall, and killall ships in shell-cmds. icli 1.2.0 is the first that
# launchd lets load a system job on iOS 27.3.
DEB_DEPENDS         := firmware (>= 15.0), uikittools, com.icli.icli (>= 1.2.0), shell-cmds
PRODUCTS_DIR        := $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)-$(PRODUCTS_SDK)
APP_BUNDLE          := $(PRODUCTS_DIR)/iGhostVT.app
DAEMON_BINARY       := $(PRODUCTS_DIR)/ighostvtd
DAEMON_IO_BINARY    := $(PRODUCTS_DIR)/ighostvtd-io
CLI_BINARY          := $(PRODUCTS_DIR)/ighostvt-cli
DAEMON_SCHEME       := ighostvtd
PACKAGE_ID          ?= wiki.qaq.ighostvt
BUNDLE_ID           := wiki.qaq.iGhostVT
PROJECT_OBJECT_VERSION := 77

# Which jailbreak layout the .deb is built for. roothide relocates the package
# into the jbroot it picked this boot, so its paths ship unprefixed; a rootless
# bootstrap lives at a fixed /var/jb that every path in the package has to
# name. The binaries are identical — only the layout and the architecture
# label differ.
PACKAGE_FLAVOR      ?= roothide
ifeq ($(PACKAGE_FLAVOR),roothide)
PACKAGE_PREFIX      :=
PACKAGE_ARCHITECTURE ?= $(DEB_ARCH_OS)-arm64e
else ifeq ($(PACKAGE_FLAVOR),rootless)
PACKAGE_PREFIX      := /var/jb
PACKAGE_ARCHITECTURE ?= $(DEB_ARCH_OS)-arm64
else
$(error PACKAGE_FLAVOR must be roothide or rootless, got '$(PACKAGE_FLAVOR)')
endif
# The clang module holding the SDK's XPC_TYPE_* macros as C functions. Xcode
# reaches it through SWIFT_INCLUDE_PATHS in Configuration/Base.xcconfig; the
# hand-rolled harness compile needs the same -I.
XPC_SHIM_DIR        := $(ROOT_DIR)/Shared/XPCShim
# The system's SPAKE2+, declared by this project (remote-access pairing).
CORECRYPTO_SHIM_DIR := $(ROOT_DIR)/Shared/CoreCryptoShim
# p256-m, which Ghost Remote runs the same exchange on.
P256_DIR            := $(ROOT_DIR)/Shared/P256
CONFIG_DIR          := $(ROOT_DIR)/Configuration
VERSION_CONFIG      := $(CONFIG_DIR)/Version.xcconfig
xcconfig_setting     = $(strip $(shell awk -F= '$$1 ~ /^[[:space:]]*$(1)[[:space:]]*$$/ { gsub(/[[:space:]]/, "", $$2); print $$2; exit }' "$(VERSION_CONFIG)"))
APP_VERSION         := $(call xcconfig_setting,MARKETING_VERSION)
BUILD_NUMBER        := $(call xcconfig_setting,CURRENT_PROJECT_VERSION)
# The release id, <MARKETING_VERSION>-<CURRENT_PROJECT_VERSION> (1.6.43-456):
# the tag is v<id>, every asset is named with it, and it is the package's
# Debian Version. A routine release raises the build alone (AGENTS.md,
# "Versions"), so the marketing version cannot tell two releases apart.
# Read when a recipe runs, not when the Makefile is: `build` bumps the build
# first (bump-build), and a package is named for the build it carries.
RELEASE_ID           = $(call xcconfig_setting,MARKETING_VERSION)-$(call xcconfig_setting,CURRENT_PROJECT_VERSION)
DEB_OUTPUT          ?= $(ROOT_DIR)/build/Packages/$(PACKAGE_ID)_$(RELEASE_ID)_$(PACKAGE_ARCHITECTURE).deb
# Ghost Remote: the remote-only client for devices without custom firmware.
GHOST_REMOTE_SCHEME := GhostRemote
GHOST_REMOTE_APP    := $(PRODUCTS_DIR)/GhostRemote.app
IPA_OUTPUT          ?= $(ROOT_DIR)/build/Packages/GhostRemote-$(RELEASE_ID).ipa

XCODEBUILD_WRAPPER  := $(ROOT_DIR)/Scripts/run-xcodebuild.sh
DEB_PACKAGER        := $(ROOT_DIR)/Scripts/package-deb.sh
VERSION_APPLIER     := $(ROOT_DIR)/Scripts/apply-version.sh
LICENSE_COLLECTOR   := $(ROOT_DIR)/Scripts/collect-licenses.py
ACCESSIBILITY_CHECK := $(ROOT_DIR)/Scripts/check-accessibility.py
STALE_STRINGS_CHECK := $(ROOT_DIR)/Scripts/check-stale-strings.py
FORMAT_STRINGS_CHECK := $(ROOT_DIR)/Scripts/check-format-strings.py
REPO_INVARIANTS_CHECK := $(ROOT_DIR)/Scripts/check-repo-invariants.py
GHOST_REMOTE_CHECK  := $(ROOT_DIR)/Scripts/check-ghost-remote.py
FLOOR_AUDIT         := $(ROOT_DIR)/Scripts/audit-ios-floor.sh
# The oldest iOS the package claims: the lowest IPHONEOS_DEPLOYMENT_TARGET in
# the project, which is the app's and the daemon's (the widget's is higher and
# only keeps the widget off an older system). `check` reads the same number.
IOS_DEPLOYMENT_FLOOR := $(shell sed -n 's/.*IPHONEOS_DEPLOYMENT_TARGET = \([0-9.]*\);.*/\1/p' "$(PROJECT)/project.pbxproj" | sort -V | head -1)
# The oldest iphoneos SDK a device build may compile against. The SDK, not
# the deployment target, decides how iPhone Duo lays the app out: built
# against iOS 27.1 or later the app reaches every edge of both displays,
# against 27.0 it still keeps off the side the status bar runs down, and
# against 26 it sits centred on the inner display with empty space round
# it. A Mac whose Xcode has an older SDK builds with DEVELOPER_DIR pointed
# at one that has it; the deployment floor above is untouched by this.
IOS_SDK_MINIMUM     := 27.1
MAC_DAEMON_LOADER   := $(ROOT_DIR)/Scripts/mac-daemon.sh
MAC_PACKAGER        := $(ROOT_DIR)/Scripts/package-mac.sh
MAC_UPDATE_FROM_GITHUB := $(ROOT_DIR)/Scripts/mac-update-from-github.sh
RELEASE_SH          := $(ROOT_DIR)/Scripts/release.sh
CONTROL_TEMPLATE    := $(ROOT_DIR)/Packaging/DEBIAN/control
ENTITLEMENTS        := $(ROOT_DIR)/Packaging/iGhostVT.entitlements
DAEMON_ENTITLEMENTS := $(ROOT_DIR)/Packaging/iGhostVTDaemon.entitlements
CLI_ENTITLEMENTS    := $(ROOT_DIR)/Packaging/iGhostVTCLI.entitlements
APPEX_ENTITLEMENTS  := $(ROOT_DIR)/Packaging/iGhostVTWidgets.entitlements
LAUNCH_DAEMON       := $(ROOT_DIR)/Packaging/wiki.qaq.ighostvtd.plist

XCODEBUILD := $(XCODEBUILD_WRAPPER) \
	-project "$(PROJECT)" \
	-derivedDataPath "$(DERIVED_DATA)" \
	-skipMacroValidation \
	-skipPackagePluginValidation

UNSIGNED_XCODEBUILD := $(XCODEBUILD) \
	CODE_SIGNING_ALLOWED=NO \
	CODE_SIGNING_REQUIRED=NO \
	CODE_SIGN_IDENTITY=""

DEVICE_XCODEBUILD := $(UNSIGNED_XCODEBUILD) \
	ARCHS=arm64 \
	ONLY_ACTIVE_ARCH=YES \
	ENABLE_DEBUG_DYLIB=NO

ifeq ($(APP_VERSION),)
$(error MARKETING_VERSION is missing from Configuration/Version.xcconfig)
endif
ifeq ($(BUILD_NUMBER),)
$(error CURRENT_PROJECT_VERSION is missing from Configuration/Version.xcconfig)
endif

.PHONY: all help print-version print-build-number print-release-id print-deb-path print-mac-zip-path set-version bump-build ios-sdk-check check test harness relay-harness relay-weak-network build deb deb-roothide deb-rootless ipa mac-app mac-daemon mac-daemon-uninstall mac-run mac-build mac-zip-check mac-zip mac-update-from-github release clean

all: deb

help:
	@echo "iGhostVT:"
	@echo "  build       Build the unsigned iGhostVT.app and daemon"
	@echo "  deb         Build, ad-hoc sign, and package the .deb (PACKAGE_FLAVOR=$(PACKAGE_FLAVOR))"
	@echo "  deb-roothide  Package for roothide (unprefixed, iphoneos-arm64e)"
	@echo "  deb-rootless  Package for a rootless bootstrap (/var/jb, iphoneos-arm64)"
	@echo "  ipa         Build and package the Ghost Remote .ipa (ad-hoc signed; re-signed by whoever installs it)"
	@echo "  test        Run the PTY harness"
	@echo "  harness     Run the daemon on macOS: proxy, ighostvtd-io, and the PTY spawn tests"
	@echo "  relay-harness       The relay end to end (needs go; RELAY_HARNESS_FLAGS=--stress for the long runs)"
	@echo "  relay-weak-network  The relay stress runs over netem-degraded links (needs docker)"
	@echo "  check       Validate the project and packaging inputs"
	@echo "  ios-sdk-check  Refuse a device build below the iOS $(IOS_SDK_MINIMUM) SDK (DEVELOPER_DIR picks the Xcode)"
	@echo "  mac-run     Build the Mac Catalyst app, load ighostvtd as a LaunchAgent, open the app"
	@echo "  mac-app     Build the Mac Catalyst app only"
	@echo "  mac-build   Compile the native AppKit app only, unsigned and unregistered"
	@echo "  mac-daemon  Build ighostvtd for macOS and (re)load it as a per-user LaunchAgent"
	@echo "  mac-daemon-uninstall  Unload and remove the macOS LaunchAgent"
	@echo "  mac-zip     Build, sign, and zip the distributable macOS app (MAC_ZIP_IDENTITY=$(MAC_ZIP_IDENTITY))"
	@echo "  mac-zip-check  Validate the macOS packaging inputs"
	@echo "  mac-update-from-github  Download a GitHub macOS zip, re-sign it with a local Developer ID if one exists, and replace /Applications/iGhostVT.app (TAG=vX.Y.Z-N)"
	@echo "  release     Raise the build, tag v<x.y.z>-<build>, wait for the GitHub Release, dispatch and verify the APT repo ([BUILD=n] [VERSION=x.y.z, only for a marketing bump] [INSTALL=1])"
	@echo "  set-version Write [VERSION=x.y.z] [BUILD=n] into Configuration/Version.xcconfig"
	@echo "  print-release-id  The release id the tag and every asset carry: <MARKETING_VERSION>-<CURRENT_PROJECT_VERSION>"
	@echo "  clean       Remove derived data and generated packages"

print-version:
	@echo "$(APP_VERSION)"

print-build-number:
	@echo "$(BUILD_NUMBER)"

print-release-id:
	@echo "$(RELEASE_ID)"

print-deb-path:
	@echo "$(DEB_OUTPUT)"

print-mac-zip-path:
	@echo "$(MAC_ZIP_OUTPUT)"

# VERSION defaults to the marketing version already there: a routine release
# writes the build alone (`make set-version BUILD=456`).
set-version:
	@test -n "$(VERSION)$(BUILD)" || { echo "usage: make set-version [VERSION=1.2.3] [BUILD=42]" >&2; exit 64; }
	@"$(VERSION_APPLIER)" "$(or $(VERSION),$(APP_VERSION))" $(BUILD)

# Every local build gets its own number, so a device can say which build it
# runs. CI is exempt: it builds the number the commit carries — the release
# commit's is the release's (v<x.y.z>-<build>) — and a bump there would ship
# an artifact that disagrees with the tag.
bump-build:
	@if [ -n "$${CI:-}" ]; then echo "==> CI: keeping build $(BUILD_NUMBER)"; else \
		"$(VERSION_APPLIER)" "$(APP_VERSION)" $$(( $(BUILD_NUMBER) + 1 )) >/dev/null; \
		echo "==> build $$(( $(BUILD_NUMBER) + 1 ))"; fi

# Device builds only: `check` also runs where nothing is built for a device
# (`make release` on a Mac whose Xcode is older — CI builds the packages).
ios-sdk-check:
	@sdk="$$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || true)"; \
	[[ -n "$$sdk" ]] || { echo "error: no iphoneos SDK — select an Xcode (xcode-select -s, or DEVELOPER_DIR)" >&2; exit 69; }; \
	[[ "$$(printf '%s\n%s\n' "$(IOS_SDK_MINIMUM)" "$$sdk" | sort -V | head -n1)" == "$(IOS_SDK_MINIMUM)" ]] \
		|| { echo "error: device builds need the iOS $(IOS_SDK_MINIMUM) SDK or later, and $$(xcrun --sdk iphoneos --show-sdk-path) is iOS $$sdk — below it iPhone Duo keeps the app off the screen's edges. Point DEVELOPER_DIR at an Xcode that has it." >&2; exit 69; }; \
	echo "==> iphoneos SDK $$sdk"

check:
	@command -v xcodebuild >/dev/null || { echo "error: xcodebuild is required" >&2; exit 69; }
	@command -v ldid >/dev/null || { echo "error: ldid is required" >&2; exit 69; }
	@command -v dpkg-deb >/dev/null || { echo "error: dpkg-deb is required" >&2; exit 69; }
	@test -d "$(PROJECT)" || { echo "error: iGhostVT.xcodeproj is missing" >&2; exit 66; }
	@"$(ROOT_DIR)/Scripts/check-gpu-entitlements.py" "$(ROOT_DIR)/Packaging/iGhostVT.entitlements"
	@"$(ROOT_DIR)/Scripts/check-launchd-paths.py" "$(LAUNCH_DAEMON)" --substituted-by "$(ROOT_DIR)/Scripts/package-deb.sh"
	@objver="$$(sed -n 's/^[[:space:]]*objectVersion = \([0-9]*\);.*/\1/p' "$(PROJECT)/project.pbxproj")"; \
		[[ "$$objver" == "$(PROJECT_OBJECT_VERSION)" ]] || { echo "error: project.pbxproj objectVersion must stay $(PROJECT_OBJECT_VERSION), got '$$objver'" >&2; exit 65; }
	@grep -qE '^[[:space:]]*(MARKETING_VERSION|CURRENT_PROJECT_VERSION) =' "$(PROJECT)/project.pbxproj" \
		&& { echo "error: versions must live in Configuration/Version.xcconfig, not project.pbxproj — a target-level value shadows the xcconfig and ships the wrong build number" >&2; exit 65; } || true
	@test -f "$(CONTROL_TEMPLATE)" || { echo "error: Debian control template is missing" >&2; exit 66; }
	@test -x "$(DEB_PACKAGER)" || { echo "error: package-deb.sh is not executable" >&2; exit 66; }
	@test -x "$(VERSION_APPLIER)" || { echo "error: apply-version.sh is not executable" >&2; exit 66; }
	@test -x "$(MAC_DAEMON_LOADER)" || { echo "error: mac-daemon.sh is not executable" >&2; exit 66; }
	@test -x "$(LICENSE_COLLECTOR)" || { echo "error: collect-licenses.py is not executable" >&2; exit 66; }
	@test -x "$(ACCESSIBILITY_CHECK)" || { echo "error: check-accessibility.py is not executable" >&2; exit 66; }
	@test -x "$(FLOOR_AUDIT)" || { echo "error: audit-ios-floor.sh is not executable" >&2; exit 66; }
	@grep -qF 'collect-licenses.py' "$(PROJECT)/project.pbxproj" \
		|| { echo "error: the Collect Licenses build phase is missing from the iGhostVT target — Settings ▸ About ▸ Licenses would be empty" >&2; exit 65; }
	@test -f "$(ROOT_DIR)/Licenses/ghostty/LICENSE" -a -f "$(ROOT_DIR)/Licenses/ghostty/notice.json" \
		|| { echo "error: Licenses/ghostty must carry Ghostty's LICENSE and notice.json — the XCFramework ships no license file" >&2; exit 66; }
	@for xcconfig in Version Base Development Release; do \
		test -f "$(CONFIG_DIR)/$$xcconfig.xcconfig" || { echo "error: Configuration/$$xcconfig.xcconfig is missing" >&2; exit 66; }; \
	done
	@[[ "$(APP_VERSION)" =~ ^[0-9]+\.[0-9]+\.[0-9]+$$ ]] || { echo "error: MARKETING_VERSION must look like 1.2.3, got '$(APP_VERSION)'" >&2; exit 65; }
	@[[ "$(BUILD_NUMBER)" =~ ^[1-9][0-9]{0,8}$$ ]] || { echo "error: CURRENT_PROJECT_VERSION must be a positive integer of at most nine digits (ReleaseVersion reads no more), got '$(BUILD_NUMBER)'" >&2; exit 65; }
	@# The .deb is <Package>_<release id>_<Architecture>.deb and its control
	@# file's Version is the same release id: package-deb.sh fills @VERSION@
	@# with the id it is handed and refuses a name that says otherwise.
	@grep -qxF 'Version: @VERSION@' "$(CONTROL_TEMPLATE)" \
		|| { echo "error: Packaging/DEBIAN/control must say 'Version: @VERSION@' — the release id ($(RELEASE_ID)) the package is named for" >&2; exit 65; }
	@for script in postinst prerm postrm; do \
		sh -n "$(ROOT_DIR)/Packaging/DEBIAN/$$script" || { echo "error: Packaging/DEBIAN/$$script does not parse" >&2; exit 65; }; \
	done
	@! grep -nE '[A-Za-z0-9_@]2>' "$(ROOT_DIR)"/Packaging/DEBIAN/* \
		|| { echo "error: a redirect is glued to the word before it above — icli would be handed '<label>2' and its errors would show" >&2; exit 65; }
	@! grep -nE '^[^#]*launchctl' "$(ROOT_DIR)"/Packaging/DEBIAN/* \
		|| { echo "error: the maintainer scripts go through icli; the package does not depend on launchctl" >&2; exit 65; }
	@plutil -lint "$(ENTITLEMENTS)"
	@plutil -lint "$(DAEMON_ENTITLEMENTS)" "$(CLI_ENTITLEMENTS)" "$(APPEX_ENTITLEMENTS)" "$(LAUNCH_DAEMON)" "$(ROOT_DIR)/Packaging/iGhostVTRemote.entitlements"
	@[[ "$$(/usr/libexec/PlistBuddy -c 'Print :SoftResourceLimits:NumberOfFiles' "$(LAUNCH_DAEMON)")" == "10240" ]] || { echo "error: the daemon and its shells require a 10240 soft file-descriptor limit" >&2; exit 65; }
	@# Demand-launched: the daemon's idle exit has to stand, and a crash
	@# has to come back.
	@[[ "$$(/usr/libexec/PlistBuddy -c 'Print :KeepAlive:SuccessfulExit' "$(LAUNCH_DAEMON)")" == "false" ]] || { echo "error: the launch daemon's KeepAlive must be { SuccessfulExit = false }" >&2; exit 65; }
	@targets="$$(xcodebuild -project "$(PROJECT)" -list)"; \
		grep -F "iGhostVTMac" <<<"$$targets" >/dev/null || { echo "error: the iGhostVTMac target is missing from the project" >&2; exit 65; }; \
		grep -F "ighostvtd" <<<"$$targets" >/dev/null || { echo "error: the ighostvtd target is missing from the project" >&2; exit 65; }; \
		grep -F "ighostvtd-io" <<<"$$targets" >/dev/null || { echo "error: the ighostvtd-io target is missing from the project" >&2; exit 65; }; \
		grep -F "ighostvt-cli" <<<"$$targets" >/dev/null || { echo "error: the ighostvt-cli target is missing from the project" >&2; exit 65; }; \
		grep -F "ighostvt-mcp" <<<"$$targets" >/dev/null || { echo "error: the ighostvt-mcp target is missing from the project" >&2; exit 65; }; \
		grep -F "ighostvtd-remote" <<<"$$targets" >/dev/null || { echo "error: the ighostvtd-remote target is missing from the project" >&2; exit 65; }
	@grep -qF 'wiki.qaq.ighostvt-cli' "$(ROOT_DIR)/iGhostVTDaemon/Server/PeerAuthenticator.swift" \
		&& grep -qF 'wiki.qaq.ighostvt-cli' "$(MAC_PACKAGER)" \
		|| { echo "error: the CLI's signing identifier must match in PeerAuthenticator.swift and package-mac.sh" >&2; exit 65; }
	@# The MCP server is admitted for being the daemon's child (MCPSupervisor),
	@# never by its path or signature: anything that admitted a copy run by hand
	@# would let a client in without the app's consent.
	@! grep -qF -e 'wiki.qaq.ighostvt-mcp' -e 'iGhostVT.app/ighostvt-mcp' "$(ROOT_DIR)/iGhostVTDaemon/Server/PeerAuthenticator.swift" "$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		|| { echo "error: ighostvt-mcp must not be admitted by path or signing identifier (PeerAuthenticator.swift, iGhostVTProtocol.clientPaths)" >&2; exit 65; }
	@! grep -rnE '[A-Za-z0-9] \([A-Z0-9]{10}\)' "$(ROOT_DIR)/Scripts" "$(ROOT_DIR)/Makefile" "$(ROOT_DIR)/Packaging" \
		|| { echo "error: a signing identity ('Name (TEAMID)') is hardcoded above — identities come from the keychain or MAC_ZIP_IDENTITY/MAC_UPDATE_IDENTITY, never the repo" >&2; exit 65; }
	@test -f "$(XPC_SHIM_DIR)/module.modulemap" -a -f "$(XPC_SHIM_DIR)/shim.h" \
		|| { echo "error: Shared/XPCShim is missing — the XPC_TYPE_* macros are read through the CiGhostVTXPC module" >&2; exit 66; }
	@grep -qF 'SWIFT_INCLUDE_PATHS' "$(CONFIG_DIR)/Base.xcconfig" \
		|| { echo "error: Configuration/Base.xcconfig must add Shared/XPCShim to SWIFT_INCLUDE_PATHS" >&2; exit 65; }
	@floor="$$(sed -n 's/.*IPHONEOS_DEPLOYMENT_TARGET = \([0-9.]*\);.*/\1/p' "$(PROJECT)/project.pbxproj" | sort -V | head -1)"; \
	if (( $${floor%%.*} < 16 )); then \
		hits="$$(grep -rnE '\bXPC_(TYPE|ERROR|ARRAY_APPEND)[A-Z_0-9]*' --include='*.swift' \
			"$(ROOT_DIR)/iGhostVT" "$(ROOT_DIR)/iGhostVTMac" "$(ROOT_DIR)/iGhostVTDaemon" "$(ROOT_DIR)/iGhostVTDaemonShared" \
			"$(ROOT_DIR)/iGhostVTIO" "$(ROOT_DIR)/iGhostVTCLI" "$(ROOT_DIR)/iGhostVTMCP" "$(ROOT_DIR)/iGhostVTWidgets" \
			"$(ROOT_DIR)/Shared" "$(ROOT_DIR)/Tests" || true)"; \
		if [[ -n "$$hits" ]]; then \
			echo "error: an SDK XPC macro is named in Swift below — that links /usr/lib/swift/libswiftXPC.dylib, which iOS $$floor does not have, and dyld kills the process at launch. Use iGhostVTXPC (Shared/Protocol/iGhostVTXPC.swift):" >&2; \
			echo "$$hits" >&2; \
			exit 65; \
		fi; \
	fi
	@# IOCodec carries uint64, int64, bool, string, data, array and
	@# dictionary, and nothing else: a message holding any other type is
	@# dropped whole between io and the proxy (and on a remote link), so
	@# 1.6.0–1.6.2 answered nothing while an update downloaded.
	@hits="$$(grep -rnE 'xpc_(dictionary|array)_set_(double|date|uuid|fd)|xpc_(double|date|uuid|fd|shmem)_create' --include='*.swift' \
		"$(ROOT_DIR)/iGhostVT" "$(ROOT_DIR)/iGhostVTMac" "$(ROOT_DIR)/iGhostVTDaemon" "$(ROOT_DIR)/iGhostVTDaemonShared" \
		"$(ROOT_DIR)/iGhostVTIO" "$(ROOT_DIR)/iGhostVTCLI" "$(ROOT_DIR)/iGhostVTMCP" "$(ROOT_DIR)/Shared" || true)"; \
	if [[ -n "$$hits" ]]; then \
		echo "error: an XPC type IOCodec does not carry is put into a message below — the frame is dropped whole between io and the proxy:" >&2; \
		echo "$$hits" >&2; \
		exit 65; \
	fi
	@# UIKit reads an accessibilityLabel only off a view that is itself an
	@# accessibility element, so a container that sets one without
	@# isAccessibilityElement is walked past and its sentence never spoken.
	@# Only the app and the widget import UIKit or SwiftUI; nothing else does.
	@"$(ACCESSIBILITY_CHECK)" "$(ROOT_DIR)/iGhostVT" "$(ROOT_DIR)/iGhostVTWidgets"
	@# The menu titles and the intent strings are `extractionState: manual` on
	@# purpose — nothing extracts them. `stale` is different: Xcode writes it
	@# during a build, into a twelve-thousand-line file, and it rides into a
	@# commit as one green line. One did. And it matters more here than
	@# anywhere else, because one catalog serves iOS and macOS: an
	@# iOS build marks every Mac-only string stale while all of them are live,
	@# so the answer is never a bulk delete. Scripts/prune-xcstrings.py keeps
	@# what it cannot account for and needs every target's sources.
	@test -x "$(STALE_STRINGS_CHECK)" || { echo "error: check-stale-strings.py is not executable" >&2; exit 66; }
	@"$(STALE_STRINGS_CHECK)" "$(ROOT_DIR)/iGhostVT" "$(ROOT_DIR)/iGhostVTMac" "$(ROOT_DIR)/iGhostVTWidgets" "$(ROOT_DIR)/GhostRemote"
	@# A translation that reorders a key's arguments without positions reads a
	@# number as an object and crashes, in that language only.
	@test -x "$(FORMAT_STRINGS_CHECK)" || { echo "error: check-format-strings.py is not executable" >&2; exit 66; }
	@"$(FORMAT_STRINGS_CHECK)" "$(ROOT_DIR)/iGhostVT" "$(ROOT_DIR)/iGhostVTMac" "$(ROOT_DIR)/iGhostVTWidgets" "$(ROOT_DIR)/GhostRemote"
	@test -x "$(REPO_INVARIANTS_CHECK)" || { echo "error: check-repo-invariants.py is not executable" >&2; exit 66; }
	@"$(REPO_INVARIANTS_CHECK)" "$(ROOT_DIR)"

# No XCTest bundle: the suite is the harness — the daemon end to end, then
# the swiftc-built checks of the shared code (the CLI renderer, replay,
# remote access, Zmodem, ReleaseVersion's update ordering, …) — and the relay.
test: harness

# The daemon on the host, where launchd and the mach service are out of
# reach but everything else is real: `ighostvtd-io` is built and spawned as
# the proxy's child, the socket between them carries the protocol, and
# forkpty/execve, the read loop, exit decoding, and TIOCSWINSZ behave
# exactly as they do on device. The path-memory checks dial a paired host's
# last address, at RemoteAccess.port: they are built with a free port in its
# place, never the one this Mac's own daemon may hold, and from the range
# Tests/Common/ListenerPort.swift takes the others from. The defaults
# observer is built in Swift 6 mode, as the app is: only there does a
# main-actor closure that runs off the main thread trap.
harness:
	@harness_dir="$$(mktemp -d /tmp/ighostvt-harness.XXXXXX)"; \
	trap 'rm -rf "$$harness_dir"' EXIT; \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		"$(ROOT_DIR)/Shared/Protocol/ReleaseVersion.swift" \
		$$(find "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/iGhostVTDaemonShared" "$(ROOT_DIR)/iGhostVTIO" -name '*.swift' | sort) \
		-o "$$harness_dir/ighostvtd-io" && \
	xcrun --sdk macosx swiftc -swift-version 5 -DDEBUG -I "$(XPC_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		"$(ROOT_DIR)/Shared/Protocol/ReleaseVersion.swift" \
		$$(find "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/iGhostVTDaemonShared" "$(ROOT_DIR)/iGhostVTIO" "$(ROOT_DIR)/iGhostVTDaemon" -name '*.swift' ! -name 'main.swift' | sort) \
		$$(find "$(ROOT_DIR)/Tests/PTYHarness" -name '*.swift' | sort) \
		-o "$$harness_dir/harness" && \
	IGHOSTVT_IO_BINARY="$$harness_dir/ighostvtd-io" \
	IGHOSTVT_SESSION_ID_STORE="$$harness_dir/session-ids" \
	IGHOSTVT_DAEMON_LOG="$$harness_dir/ighostvtd.log" "$$harness_dir/harness" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Screen/ScreenRenderer.swift" \
		"$(ROOT_DIR)/Shared/Screen/KeyNames.swift" \
		$$(find "$(ROOT_DIR)/Tests/CLIRenderer" -name '*.swift' | sort) \
		-o "$$harness_dir/cli-renderer" && \
	"$$harness_dir/cli-renderer" && \
	xcrun --sdk macosx swiftc -O -swift-version 5 \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/iGhostVTIO/Session/TerminalStreamTracker.swift" \
		"$(ROOT_DIR)/iGhostVTIO/Session/TerminalReplayState.swift" \
		"$(ROOT_DIR)/iGhostVTIO/Session/SessionOutputLog.swift" \
		$$(find "$(ROOT_DIR)/Tests/ReplayStream" -name '*.swift' | sort) \
		-o "$$harness_dir/replay-stream" && \
	"$$harness_dir/replay-stream" && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" -I "$(CORECRYPTO_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		$$(find "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/Shared/Network" "$(ROOT_DIR)/Shared/Remote" "$(ROOT_DIR)/Tests/Common" "$(ROOT_DIR)/Tests/RemoteHarness" -name '*.swift' | sort) \
		-o "$$harness_dir/remote-harness" && \
	"$$harness_dir/remote-harness" && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" -I "$(CORECRYPTO_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		"$(ROOT_DIR)/Shared/Protocol/ReleaseVersion.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/RemoteClient.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/RemoteLog.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/RelayLink.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/ParkedLeg.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/RelaySplice.swift" \
		"$(ROOT_DIR)/Tests/RemoteLabHost/LabService.swift" \
		$$(find "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/Shared/Network" "$(ROOT_DIR)/Shared/Remote" "$(ROOT_DIR)/iGhostVTDaemonShared" "$(ROOT_DIR)/Tests/Common" "$(ROOT_DIR)/Tests/RemoteSpareHost" -name '*.swift' | sort) \
		-o "$$harness_dir/remote-spare" && \
	"$$harness_dir/remote-spare" && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" -I "$(CORECRYPTO_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		$$(find "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/Shared/Network" "$(ROOT_DIR)/Shared/Remote" "$(ROOT_DIR)/Tests/PairedHosts" -name '*.swift' | sort) \
		-o "$$harness_dir/paired-hosts" && \
	"$$harness_dir/paired-hosts" && \
	xcrun --sdk macosx clang -c -O2 "$(ROOT_DIR)/GhostRemote/P256Group.c" -o "$$harness_dir/P256Group.o" && \
	xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -emit-library -static -emit-module -enable-testing \
		-module-name GhostPairing -I "$(P256_DIR)" \
		"$(ROOT_DIR)/GhostRemote/PairingExchange.swift" \
		"$(ROOT_DIR)/GhostRemote/PairingSPAKE2Plus.swift" \
		"$(ROOT_DIR)/Shared/Remote/PairingExchange+Keys.swift" \
		-emit-module-path "$$harness_dir/GhostPairing.swiftmodule" -o "$$harness_dir/libGhostPairing.a" && \
	xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -emit-library -static -emit-module -enable-testing \
		-module-name SystemPairing -I "$(CORECRYPTO_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Remote/PairingExchange.swift" \
		"$(ROOT_DIR)/Shared/Remote/PairingExchange+Keys.swift" \
		-emit-module-path "$$harness_dir/SystemPairing.swiftmodule" -o "$$harness_dir/libSystemPairing.a" && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$$harness_dir" -L "$$harness_dir" -I "$(P256_DIR)" -I "$(CORECRYPTO_SHIM_DIR)" \
		-lGhostPairing -lSystemPairing "$$harness_dir/P256Group.o" \
		"$(ROOT_DIR)/Tests/PairingInterop/main.swift" \
		-o "$$harness_dir/pairing-interop" && \
	"$$harness_dir/pairing-interop" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Zmodem/ZmodemCRC.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Zmodem/ZmodemFrame.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Zmodem/ZmodemTransfer.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Zmodem/ZmodemEngine.swift" \
		"$(ROOT_DIR)/Shared/Remote/AppEdition.swift" \
		$$(find "$(ROOT_DIR)/Tests/Zmodem" -name '*.swift' | sort) \
		-o "$$harness_dir/zmodem" && \
	"$$harness_dir/zmodem" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/OneLineText.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TitleGlyphs.swift" \
		$$(find "$(ROOT_DIR)/Tests/OneLineText" -name '*.swift' | sort) \
		-o "$$harness_dir/one-line" && \
	"$$harness_dir/one-line" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/DropContent.swift" \
		"$(ROOT_DIR)/Tests/DropContent/main.swift" \
		-o "$$harness_dir/drop-content" && \
	"$$harness_dir/drop-content" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/FolderArchive.swift" \
		"$(ROOT_DIR)/Tests/FolderArchive/main.swift" \
		-o "$$harness_dir/folder-archive" && \
	"$$harness_dir/folder-archive" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/ThemeReportMode.swift" \
		"$(ROOT_DIR)/Tests/ThemeReports/main.swift" \
		-o "$$harness_dir/theme-reports" && \
	"$$harness_dir/theme-reports" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Shortcuts/TerminalLink.swift" \
		"$(ROOT_DIR)/Tests/TerminalLink/main.swift" \
		-o "$$harness_dir/terminal-link" && \
	"$$harness_dir/terminal-link" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Search/FindQueryPacer.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Search/FindHistory.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Search/FindTerm.swift" \
		"$(ROOT_DIR)/Tests/FindQuery/main.swift" \
		-o "$$harness_dir/find-query" && \
	"$$harness_dir/find-query" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabGrouping.swift" \
		"$(ROOT_DIR)/Tests/TabGrouping/main.swift" \
		-o "$$harness_dir/tab-grouping" && \
	"$$harness_dir/tab-grouping" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabDrop.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabGrouping.swift" \
		"$(ROOT_DIR)/Tests/TabDrop/main.swift" \
		-o "$$harness_dir/tab-drop" && \
	"$$harness_dir/tab-drop" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Remote/RemoteTabRecord.swift" \
		"$(ROOT_DIR)/Tests/RemoteTabRecord/main.swift" \
		-o "$$harness_dir/remote-tab-record" && \
	"$$harness_dir/remote-tab-record" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/LinkDoubt.swift" \
		"$(ROOT_DIR)/Tests/LinkDoubt/main.swift" \
		-o "$$harness_dir/link-doubt" && \
	"$$harness_dir/link-doubt" && \
	xcrun --sdk macosx swiftc -swift-version 6 \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/UserDefaults+ObserveChanges.swift" \
		"$(ROOT_DIR)/Tests/DefaultsObserver/main.swift" \
		-o "$$harness_dir/defaults-observer" && \
	"$$harness_dir/defaults-observer" && \
	mkdir "$$harness_dir/session-store-modules" && \
	for module in GhosttyTerminal; do \
		xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -emit-library -static -emit-module \
			-module-name "$$module" "$(ROOT_DIR)/Tests/SessionStore/Modules/$$module.swift" \
			-emit-module-path "$$harness_dir/session-store-modules/$$module.swiftmodule" \
			-o "$$harness_dir/session-store-modules/lib$$module.a" || exit 1; \
	done && \
	xcrun --sdk macosx swiftc -swift-version 6 -I "$$harness_dir/session-store-modules" -L "$$harness_dir/session-store-modules" \
		-lGhosttyTerminal \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TerminalSessionStore.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TerminalDirectory.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/CommandTitleTracker.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/FolderArchive.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/ThemeReportMode.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/TerminalTransport.swift" \
		"$(ROOT_DIR)/Shared/Remote/AppEdition.swift" \
		"$(ROOT_DIR)/Tests/SessionStore/AppTypes.swift" \
		"$(ROOT_DIR)/Tests/SessionStore/main.swift" \
		-o "$$harness_dir/session-store" && \
	"$$harness_dir/session-store" && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" -I "$(CORECRYPTO_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/DaemonLink.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/DaemonEndpoint.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/RemoteDaemonLink.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/XPCDaemonLink.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/XPCWire.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/LinkDoubt.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/RemotePathMemory.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/RemoteSpareLinks.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/XPCDaemonTransport.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/XPCDaemonTransport+DaemonRequests.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/TerminalTransport.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/SessionOutputPosition.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TerminalDirectory.swift" \
		$$(find "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/Shared/Network" "$(ROOT_DIR)/Shared/Remote" "$(ROOT_DIR)/Tests/Common" "$(ROOT_DIR)/Tests/LinkSwitch" -name '*.swift' | sort) \
		-o "$$harness_dir/link-switch" && \
	"$$harness_dir/link-switch" && \
	path_memory_port="$$(python3 -I -c 'import random, socket; print(next(p for p in random.sample(range(30000, 45000), 100) if socket.socket().connect_ex(("127.0.0.1", p))))')" && \
	sed "s/static let port: UInt16 = [0-9]*/static let port: UInt16 = $$path_memory_port/" \
		"$(ROOT_DIR)/Shared/Remote/RemoteAccess.swift" >"$$harness_dir/RemoteAccess.swift" && \
	grep -qF "static let port: UInt16 = $$path_memory_port" "$$harness_dir/RemoteAccess.swift" && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" -I "$(CORECRYPTO_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/DaemonLink.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/DaemonEndpoint.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/RemoteDaemonLink.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/XPCDaemonLink.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/XPCWire.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/LinkDoubt.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/RemotePathMemory.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Transport/RemoteSpareLinks.swift" \
		"$$harness_dir/RemoteAccess.swift" \
		$$(find "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/Shared/Network" "$(ROOT_DIR)/Shared/Remote" "$(ROOT_DIR)/Tests/Common" "$(ROOT_DIR)/Tests/PathMemory/Common" "$(ROOT_DIR)/Tests/PathMemory/App" -name '*.swift' ! -name RemoteAccess.swift | sort) \
		-o "$$harness_dir/path-memory" && \
	"$$harness_dir/path-memory" && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" -I "$(CORECRYPTO_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		"$(ROOT_DIR)/Shared/Client/RemoteDaemonClient.swift" \
		"$(ROOT_DIR)/Shared/Client/DaemonClient.swift" \
		"$$harness_dir/RemoteAccess.swift" \
		$$(find "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/Shared/Network" "$(ROOT_DIR)/Shared/Remote" "$(ROOT_DIR)/Tests/Common" "$(ROOT_DIR)/Tests/PathMemory/Common" "$(ROOT_DIR)/Tests/PathMemory/CLI" -name '*.swift' ! -name RemoteAccess.swift | sort) \
		-o "$$harness_dir/path-memory-cli" && \
	"$$harness_dir/path-memory-cli" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/App/KeyChord.swift" \
		"$(ROOT_DIR)/Tests/KeyChord/main.swift" \
		-o "$$harness_dir/key-chord" && \
	"$$harness_dir/key-chord" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVT/Backend/App/SidebarState.swift" \
		"$(ROOT_DIR)/Tests/SidebarState/main.swift" \
		-o "$$harness_dir/sidebar-state" && \
	"$$harness_dir/sidebar-state" && \
	xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -emit-library -static -emit-module -module-name GhosttyTerminal \
		"$(ROOT_DIR)/Tests/WindowPrompts/GhosttyTerminal/ClipboardRequest.swift" \
		-emit-module-path "$$harness_dir/GhosttyTerminal.swiftmodule" -o "$$harness_dir/libGhosttyTerminal.a" && \
	xcrun --sdk macosx swiftc -swift-version 6 -I "$$harness_dir" -L "$$harness_dir" -lGhosttyTerminal \
		"$(ROOT_DIR)/iGhostVT/Backend/Presentation/WindowPrompts.swift" \
		"$(ROOT_DIR)/Tests/WindowPrompts/main.swift" \
		-o "$$harness_dir/window-prompts" && \
	"$$harness_dir/window-prompts" && \
	xcrun --sdk macosx swiftc -swift-version 6 -I "$$harness_dir" -L "$$harness_dir" -lGhosttyTerminal \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabManager.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabManager+LaunchAgent.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/DaemonSessionDirectory.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/SessionLaunch.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabDrop.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabGrouping.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/UserDefaults+ObserveChanges.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/App/LaunchRequest.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/App/Welcome.swift" \
		"$(ROOT_DIR)/Tests/LaunchAgentResume/StandIns.swift" \
		"$(ROOT_DIR)/Tests/LaunchAgentResume/main.swift" \
		-o "$$harness_dir/launch-agent-resume" && \
	"$$harness_dir/launch-agent-resume" && \
	xcrun --sdk macosx swiftc -swift-version 6 -I "$$harness_dir" -L "$$harness_dir" -lGhosttyTerminal \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabManager.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabManager+LaunchAgent.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/DaemonSessionDirectory.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/SessionLaunch.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabDrop.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/TabGrouping.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Session/UserDefaults+ObserveChanges.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/App/LaunchRequest.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/App/Welcome.swift" \
		"$(ROOT_DIR)/Tests/LaunchAgentResume/StandIns.swift" \
		"$(ROOT_DIR)/Tests/DuplicateTab/main.swift" \
		-o "$$harness_dir/duplicate-tab" && \
	"$$harness_dir/duplicate-tab" && \
	xcrun --sdk macosx swiftc -swift-version 6 \
		"$(ROOT_DIR)/iGhostVT/Backend/Remote/RemoteSessionCatalog.swift" \
		"$(ROOT_DIR)/Tests/RemoteSessionCatalog/main.swift" \
		-o "$$harness_dir/remote-session-catalog" && \
	"$$harness_dir/remote-session-catalog" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		$$(find "$(ROOT_DIR)/iGhostVT/Backend/Presentation/Rules" "$(ROOT_DIR)/Tests/InterfaceRules" -name '*.swift' | sort) \
		"$(ROOT_DIR)/iGhostVT/Backend/Presentation/DesignTokens.swift" "$(ROOT_DIR)/iGhostVTMac/Window/WindowLayout.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/App/KeyChord.swift" \
		-o "$$harness_dir/interface-rules" && \
	"$$harness_dir/interface-rules" && \
	xcrun --sdk macosx swiftc -swift-version 6 \
		"$(ROOT_DIR)/iGhostVTMac/Window/TerminalWindow.swift" \
		$$(find "$(ROOT_DIR)/Tests/WindowButtons" -name '*.swift' | sort) \
		-o "$$harness_dir/window-buttons" && \
	"$$harness_dir/window-buttons" && \
	xcrun --sdk macosx swiftc -swift-version 6 \
		"$(ROOT_DIR)/iGhostVT/Backend/Presentation/AlertAction.swift" "$(ROOT_DIR)/iGhostVTMac/Overlays/SystemAlert.swift" \
		"$(ROOT_DIR)/Shared/Remote/AppEdition.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Presentation/Rules/WindowOrder.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Presentation/Rules/AlertReading.swift" \
		$$(find "$(ROOT_DIR)/Tests/SystemAlerts" -name '*.swift' | sort) \
		-o "$$harness_dir/system-alerts" && \
	"$$harness_dir/system-alerts" && \
	xcrun --sdk macosx swiftc -swift-version 6 \
		"$(ROOT_DIR)/iGhostVTMac/Terminal/BlankFrame.swift" \
		$$(find "$(ROOT_DIR)/Tests/BlankFrame" -name '*.swift' | sort) \
		-o "$$harness_dir/blank-frame" && \
	"$$harness_dir/blank-frame" && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		"$(ROOT_DIR)/Shared/Protocol/ReleaseVersion.swift" \
		$$(find "$(ROOT_DIR)/iGhostVTDaemonShared/System" "$(ROOT_DIR)/iGhostVTDaemonShared/Logging" -name '*.swift' | sort) \
		"$(ROOT_DIR)/iGhostVTDaemon/Server/BundleMirrorVerifier.swift" \
		"$(ROOT_DIR)/iGhostVTDaemon/Server/PeerAuthenticator.swift" \
		"$(ROOT_DIR)/Tests/ContainerMirror/main.swift" \
		-o "$$harness_dir/container-mirror" && \
	"$$harness_dir/container-mirror" && \
	xcrun --sdk macosx swiftc -swift-version 6 \
		"$(ROOT_DIR)/iGhostVT/Backend/Update/PackageArchitecture.swift" \
		"$(ROOT_DIR)/Tests/PackageArchitecture/main.swift" \
		-o "$$harness_dir/package-architecture" && \
	"$$harness_dir/package-architecture" && \
	xcrun --sdk macosx swiftc -swift-version 6 \
		"$(ROOT_DIR)/iGhostVT/Backend/Theme/ChineseRanges.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Theme/FontPackage.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Theme/TerminalFonts.swift" \
		"$(ROOT_DIR)/Tests/TerminalFonts/main.swift" \
		-o "$$harness_dir/terminal-fonts" && \
	"$$harness_dir/terminal-fonts" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/Shared/Protocol/ReleaseVersion.swift" \
		"$(ROOT_DIR)/Tests/ReleaseVersion/main.swift" \
		-o "$$harness_dir/release-version" && \
	"$$harness_dir/release-version" && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		"$(ROOT_DIR)/Shared/Remote/RemoteAccess.swift" \
		"$(ROOT_DIR)/iGhostVT/Backend/Update/HostUpdateStatus.swift" \
		"$(ROOT_DIR)/Tests/HostUpdate/main.swift" \
		-o "$$harness_dir/host-update" && \
	"$$harness_dir/host-update" && \
	xcrun --sdk macosx swiftc -swift-version 6 \
		"$(ROOT_DIR)/iGhostVT/Backend/Mac/HelperSessionKeeping.swift" \
		"$(ROOT_DIR)/Tests/HelperSessionKeeping/main.swift" \
		-o "$$harness_dir/helper-session-keeping" && \
	"$$harness_dir/helper-session-keeping" && \
	xcrun --sdk macosx swiftc -swift-version 5 \
		"$(ROOT_DIR)/iGhostVTWidgets/Spacing.swift" \
		"$(ROOT_DIR)/iGhostVTWidgets/SessionRowMetrics.swift" \
		"$(ROOT_DIR)/Tests/SessionRowLayout/main.swift" \
		-o "$$harness_dir/session-row-layout" && \
	"$$harness_dir/session-row-layout" && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" -I "$(CORECRYPTO_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		"$(ROOT_DIR)/Shared/Screen/ScreenRenderer.swift" \
		"$(ROOT_DIR)/Shared/Screen/KeyNames.swift" \
		$$(find "$(ROOT_DIR)/Shared/Client" "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/Shared/Network" "$(ROOT_DIR)/Shared/Remote" -name '*.swift' | sort) \
		$$(find "$(ROOT_DIR)/iGhostVTMCP" -name '*.swift' ! -name 'main.swift' | sort) \
		"$(ROOT_DIR)/Tests/MCPHarness/main.swift" \
		-o "$$harness_dir/mcp-harness" && \
	"$$harness_dir/mcp-harness" && \
	$(MAKE) --no-print-directory relay-harness

# The relay end to end (Tests/RelayHarness): the Go server under Relay/ built
# and spawned on loopback, the helper's own RelayLink registering a stand-in
# host, clients reaching it by SNI. Skipped, saying so, where there is no Go
# toolchain; CI always has one. RELAY_HARNESS_FLAGS=--stress adds the long
# runs (bulk, parallel, churn, a slow reader, vanishing clients, the relay
# dying under load).
RELAY_HARNESS_FLAGS ?=

relay-harness:
	@command -v go >/dev/null || { echo "relay harness skipped: no go toolchain"; exit 0; }; \
	harness_dir="$$(mktemp -d /tmp/ighostvt-relay-harness.XXXXXX)"; \
	trap 'rm -rf "$$harness_dir"' EXIT; \
	(cd "$(ROOT_DIR)/Relay" && go build -o "$$harness_dir/ighostvt-relay" ./cmd/ighostvt-relay) && \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" -I "$(CORECRYPTO_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		$$(find "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/Shared/Network" "$(ROOT_DIR)/Shared/Remote" "$(ROOT_DIR)/Tests/Common" "$(ROOT_DIR)/Tests/RelayHarness" -name '*.swift' | sort) \
		"$(ROOT_DIR)/iGhostVTRemote/RelayLink.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/ParkedLeg.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/RelaySplice.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/RemoteLog.swift" \
		-o "$$harness_dir/relay-harness" && \
	"$$harness_dir/relay-harness" "$$harness_dir/ighostvt-relay" $(RELAY_HARNESS_FLAGS)

# The same harness with --stress against a relay in a container whose link
# is degraded with tc netem: lossy, awful, and flapping. Needs docker.
relay-weak-network:
	@command -v docker >/dev/null || { echo "error: docker is required" >&2; exit 69; }
	@docker build -q -t ighostvt-relay:dev "$(ROOT_DIR)/Relay" >/dev/null
	@harness_dir="$$(mktemp -d /tmp/ighostvt-relay-harness.XXXXXX)"; \
	trap 'rm -rf "$$harness_dir"' EXIT; \
	xcrun --sdk macosx swiftc -swift-version 5 -I "$(XPC_SHIM_DIR)" -I "$(CORECRYPTO_SHIM_DIR)" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTProtocol.swift" \
		"$(ROOT_DIR)/Shared/Protocol/iGhostVTXPC.swift" \
		$$(find "$(ROOT_DIR)/Shared/Wire" "$(ROOT_DIR)/Shared/Network" "$(ROOT_DIR)/Shared/Remote" "$(ROOT_DIR)/Tests/Common" "$(ROOT_DIR)/Tests/RelayHarness" -name '*.swift' | sort) \
		"$(ROOT_DIR)/iGhostVTRemote/RelayLink.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/ParkedLeg.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/RelaySplice.swift" \
		"$(ROOT_DIR)/iGhostVTRemote/RemoteLog.swift" \
		-o "$$harness_dir/relay-harness" && \
	"$(ROOT_DIR)/Scripts/relay-weak-network.sh" "$$harness_dir/relay-harness"

build: ios-sdk-check check test bump-build
	XCBUILD_LABEL=build-ios $(DEVICE_XCODEBUILD) \
		-configuration "$(CONFIGURATION)" \
		-scheme "$(SCHEME)" \
		-destination "$(DEVICE_DESTINATION)" \
		build
	XCBUILD_LABEL=build-daemon-ios $(DEVICE_XCODEBUILD) \
		-configuration "$(CONFIGURATION)" \
		-scheme "$(DAEMON_SCHEME)" \
		-destination "$(DEVICE_DESTINATION)" \
		build

deb: build
	@# A clean build says nothing about the floor: the linker trusts the SDK's
	@# availability metadata, and where that is wrong the process dies in dyld
	@# before main on the old device — libswiftXPC did it to this app on iOS
	@# 15 before 0.9.0. Every binary the package ships is audited against the
	@# floor before anything is packaged.
	@test -n "$(IOS_DEPLOYMENT_FLOOR)" || { echo "error: no IPHONEOS_DEPLOYMENT_TARGET in project.pbxproj" >&2; exit 65; }
	"$(FLOOR_AUDIT)" "$(IOS_DEPLOYMENT_FLOOR)" \
		"$(APP_BUNDLE)" \
		"$(DAEMON_BINARY)" \
		"$(DAEMON_IO_BINARY)" \
		"$(PRODUCTS_DIR)/ighostvtd-remote" \
		"$(CLI_BINARY)" \
		"$(PRODUCTS_DIR)/ighostvt-mcp"
	CONFIGURATION="$(CONFIGURATION)" "$(DEB_PACKAGER)" \
		"$(APP_BUNDLE)" \
		"$(DAEMON_BINARY)" \
		"$(DAEMON_IO_BINARY)" \
		"$(CLI_BINARY)" \
		"$(CONTROL_TEMPLATE)" \
		"$(ENTITLEMENTS)" \
		"$(DAEMON_ENTITLEMENTS)" \
		"$(CLI_ENTITLEMENTS)" \
		"$(APPEX_ENTITLEMENTS)" \
		"$(LAUNCH_DAEMON)" \
		"$(DEB_OUTPUT)" \
		"$(PACKAGE_ID)" \
		"$(RELEASE_ID)" \
		"$(PACKAGE_ARCHITECTURE)" \
		"$(PACKAGE_PREFIX)" \
		"$(DEB_DEPENDS)"

# Ghost Remote, ad-hoc signed with no entitlements: whatever installs it on a
# device without custom firmware (AltStore, SideStore, Sideloadly, a developer
# certificate) re-signs it with that person's identity. The ad-hoc seal only
# gives those tools a well-formed bundle to start from; an entitlement here
# would be one the installer's profile cannot grant, and AltStore checks the
# ones it finds against its source. The Live Activity extension is sealed
# first, inside out, with none either. Like mac-zip it needs nothing but
# Xcode, so it neither needs nor runs `check`.
ipa: ios-sdk-check
	XCBUILD_LABEL=build-ghost-remote $(DEVICE_XCODEBUILD) \
		-configuration "$(CONFIGURATION)" \
		-scheme "$(GHOST_REMOTE_SCHEME)" \
		-destination "$(DEVICE_DESTINATION)" \
		build
	"$(FLOOR_AUDIT)" "$(IOS_DEPLOYMENT_FLOOR)" "$(GHOST_REMOTE_APP)"
	"$(GHOST_REMOTE_CHECK)" "$(GHOST_REMOTE_APP)"
	@staging="$$(mktemp -d)"; trap 'rm -rf "$$staging"' EXIT; \
	mkdir -p "$$staging/Payload" "$$(dirname "$(IPA_OUTPUT)")"; \
	ditto "$(GHOST_REMOTE_APP)" "$$staging/Payload/GhostRemote.app"; \
	for appex in "$$staging"/Payload/GhostRemote.app/PlugIns/*.appex; do \
		codesign --force --sign - --timestamp=none "$$appex"; \
	done; \
	codesign --force --sign - --timestamp=none "$$staging/Payload/GhostRemote.app"; \
	rm -f "$(IPA_OUTPUT)"; \
	(cd "$$staging" && zip -qry "$(IPA_OUTPUT)" Payload); \
	echo "$(IPA_OUTPUT)"

# Both layouts share the build; only the packaging step differs, so these are
# the same recipe with the flavour switched.
deb-roothide:
	@$(MAKE) --no-print-directory PACKAGE_FLAVOR=roothide deb

deb-rootless:
	@$(MAKE) --no-print-directory PACKAGE_FLAVOR=rootless deb

# Mac Catalyst development harness: the whole stack off-device (AGENTS.md,
# "make mac-run"). The app is signed with *no* entitlements — a Catalyst app
# cannot carry the client one — so the daemon authenticates it by uid and
# bundle path, which only a Debug macOS daemon does; that is why the
# configuration is not a knob.
#
# Ad-hoc by default, since that is what every checkout can do. To sign as
# yourself, pass a Developer ID identity — it needs no provisioning profile,
# which an iOS-family binary would otherwise demand before macOS will launch
# it:
#
#   make mac-run MAC_SIGN_IDENTITY="Developer ID Application: NAME (TEAMID)"
MAC_CONFIGURATION   := Debug
MAC_SIGN_IDENTITY   ?= -
# Which of the two Mac apps the targets below build: `catalyst`, or `appkit`,
# the native one that is to replace it.
MAC_UI              ?= catalyst
ifeq ($(MAC_UI),appkit)
MAC_SCHEME          := iGhostVTMac
MAC_DESTINATION     := platform=macOS
MAC_PRODUCTS_SUFFIX :=
else
MAC_SCHEME          := $(SCHEME)
MAC_DESTINATION     := platform=macOS,variant=Mac Catalyst
MAC_PRODUCTS_SUFFIX := -maccatalyst
endif
MAC_APP_BUNDLE      := $(DERIVED_DATA)/Build/Products/$(MAC_CONFIGURATION)$(MAC_PRODUCTS_SUFFIX)/iGhostVT.app
MAC_DAEMON_BINARY   := $(DERIVED_DATA)/Build/Products/$(MAC_CONFIGURATION)/ighostvtd
MAC_DAEMON_IO_BINARY := $(DERIVED_DATA)/Build/Products/$(MAC_CONFIGURATION)/ighostvtd-io
MAC_DAEMON_CLI_BINARY := $(DERIVED_DATA)/Build/Products/$(MAC_CONFIGURATION)/ighostvt-cli
MAC_LAUNCH_AGENT    := $(ROOT_DIR)/Packaging/macOS/wiki.qaq.ighostvtd.plist

mac-app:
	XCBUILD_LABEL=build-mac-app $(UNSIGNED_XCODEBUILD) \
		-configuration "$(MAC_CONFIGURATION)" \
		-scheme "$(MAC_SCHEME)" \
		-destination "$(MAC_DESTINATION)" \
		build
	@test -d "$(MAC_APP_BUNDLE)" || { echo "error: $(MAC_APP_BUNDLE) was not built" >&2; exit 66; }
	@# Nested code first (any embedded framework or bundle), then the app.
	@find "$(MAC_APP_BUNDLE)/Contents" -type d \( -name '*.framework' -o -name '*.appex' \) -print0 2>/dev/null \
		| xargs -0 -n1 -I{} codesign --force --sign "$(MAC_SIGN_IDENTITY)" --timestamp=none "{}"
	codesign --force --sign "$(MAC_SIGN_IDENTITY)" --timestamp=none "$(MAC_APP_BUNDLE)"
	@# A bundle rebuilt and re-signed in place can leave LaunchServices with
	@# a stale registration, and `open` then fails with "Launchd job spawn
	@# failed" while running the executable directly works. Re-register it.
	@/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$(MAC_APP_BUNDLE)"
	@echo "Built and signed $(MAC_APP_BUNDLE)"

mac-daemon:
	XCBUILD_LABEL=build-mac-daemon $(XCODEBUILD) \
		-configuration "$(MAC_CONFIGURATION)" \
		-scheme "$(DAEMON_SCHEME)" \
		-destination "platform=macOS" \
		build
	@test -x "$(MAC_DAEMON_IO_BINARY)" || { echo "error: $(MAC_DAEMON_IO_BINARY) was not built; ighostvtd spawns it from beside itself" >&2; exit 66; }
	@test -x "$(MAC_DAEMON_CLI_BINARY)" || { echo "error: $(MAC_DAEMON_CLI_BINARY) was not built; ighostvtd depends on it" >&2; exit 66; }
	"$(MAC_DAEMON_LOADER)" install "$(MAC_DAEMON_BINARY)" "$(MAC_LAUNCH_AGENT)"
	@echo "Command line: $(MAC_DAEMON_CLI_BINARY) list"

mac-daemon-uninstall:
	"$(MAC_DAEMON_LOADER)" uninstall

mac-run: mac-daemon mac-app
	open "$(MAC_APP_BUNDLE)"

# ---------------------------------------------------------------------------
# Distributable macOS build (`make mac-zip`)
#
# A different path from `make mac-run` on purpose. The harness above loads a
# DerivedData binary through a sidecar plist in ~/Library/LaunchAgents; this
# one produces a self-contained app that carries its helper inside the bundle
# and registers it with SMAppService on first launch. The two must never both
# be loaded — they share the label wiki.qaq.ighostvtd, and SMAppService answers
# kSMErrorInvalidSignature when it finds a job it does not own. Run
# `make mac-daemon-uninstall` before testing a zip.
#
# Signing is ad-hoc by default, which is what an unattended build (and every
# checkout without a certificate) can do. An ad-hoc bundle is not
# Gatekeeper-clean: whoever downloads it has to clear the quarantine bit once.
# The release's Developer ID, notarized copy is not made here: the Notarize
# workflow re-signs the zip CI built and notarizes that
# (Scripts/notarize-mac-release.sh). A local Developer ID signature is still
# one variable away:
#
#   make mac-zip MAC_ZIP_IDENTITY="Developer ID Application: NAME (TEAMID)"
MAC_RELEASE_CONFIGURATION := Release
# Universal by default. libghostty-spm ships both slices, and an Intel Mac is
# still the machine a lot of people keep a terminal on.
MAC_ARCHS           ?= arm64 x86_64
MAC_ZIP_IDENTITY    ?= -
MAC_APP_ENTITLEMENTS    := $(ROOT_DIR)/Packaging/macOS/iGhostVT.entitlements
MAC_DAEMON_ENTITLEMENTS := $(ROOT_DIR)/Packaging/macOS/iGhostVTDaemon.entitlements
MAC_AGENT_PLIST     := $(ROOT_DIR)/Packaging/macOS/wiki.qaq.ighostvtd.agent.plist
MAC_ZIP_APP_BUNDLE  := $(DERIVED_DATA)/Build/Products/$(MAC_RELEASE_CONFIGURATION)$(MAC_PRODUCTS_SUFFIX)/iGhostVT.app
MAC_ZIP_DAEMON      := $(DERIVED_DATA)/Build/Products/$(MAC_RELEASE_CONFIGURATION)/ighostvtd
MAC_ZIP_DAEMON_IO   := $(DERIVED_DATA)/Build/Products/$(MAC_RELEASE_CONFIGURATION)/ighostvtd-io
MAC_ZIP_CLI         := $(DERIVED_DATA)/Build/Products/$(MAC_RELEASE_CONFIGURATION)/ighostvt-cli
MAC_ZIP_OUTPUT      ?= $(ROOT_DIR)/build/Packages/iGhostVT-$(RELEASE_ID)-macos.zip

MAC_XCODEBUILD := $(UNSIGNED_XCODEBUILD) \
	ARCHS="$(MAC_ARCHS)" \
	ONLY_ACTIVE_ARCH=NO

# Deliberately *not* a dependency of `check`, and it does not depend on it
# either: `check` requires the jailbreak toolchain (ldid, dpkg-deb), and a Mac
# with nothing but Xcode has to be able to produce this zip.
mac-zip-check:
	@command -v xcodebuild >/dev/null || { echo "error: xcodebuild is required" >&2; exit 69; }
	@command -v codesign >/dev/null || { echo "error: codesign is required" >&2; exit 69; }
	@command -v ditto >/dev/null || { echo "error: ditto is required" >&2; exit 69; }
	@test -x "$(MAC_PACKAGER)" || { echo "error: package-mac.sh is not executable" >&2; exit 66; }
	@plutil -lint "$(MAC_AGENT_PLIST)" "$(MAC_APP_ENTITLEMENTS)" "$(MAC_DAEMON_ENTITLEMENTS)"
	@# BundleProgram is how the agent finds the helper inside the bundle, and
	@# the label is what SMAppService and mac-daemon.sh both address.
	@[[ "$$(/usr/libexec/PlistBuddy -c 'Print :BundleProgram' "$(MAC_AGENT_PLIST)")" == "Contents/MacOS/ighostvtd" ]] \
		|| { echo "error: the bundled agent's BundleProgram must be Contents/MacOS/ighostvtd" >&2; exit 65; }
	@[[ "$$(/usr/libexec/PlistBuddy -c 'Print :Label' "$(MAC_AGENT_PLIST)")" == "wiki.qaq.ighostvtd" ]] \
		|| { echo "error: the bundled agent's Label must be wiki.qaq.ighostvtd" >&2; exit 65; }
	@[[ "$$(/usr/libexec/PlistBuddy -c 'Print :SoftResourceLimits:NumberOfFiles' "$(MAC_AGENT_PLIST)")" == "10240" ]] \
		|| { echo "error: the daemon and its shells require a 10240 soft file-descriptor limit" >&2; exit 65; }
	@# The helper exits by itself once idle (IOSupervisor); a KeepAlive that
	@# restarts every exit would bring it straight back, and one that never
	@# restarts would leave a crash dead.
	@[[ "$$(/usr/libexec/PlistBuddy -c 'Print :KeepAlive:SuccessfulExit' "$(MAC_AGENT_PLIST)")" == "false" ]] \
		|| { echo "error: the bundled agent's KeepAlive must be { SuccessfulExit = false }" >&2; exit 65; }
	@# The App Sandbox is unsupported here, not merely unused: Background Task
	@# Management refuses a sandboxed app's unsandboxed SMAppService job, and a
	@# sandboxed helper would hand its container to every shell it spawns.
	@for ent in "$(MAC_APP_ENTITLEMENTS)" "$(MAC_DAEMON_ENTITLEMENTS)"; do \
		if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$$ent" >/dev/null 2>&1; then \
			echo "error: $$ent declares com.apple.security.app-sandbox; the helper cannot be sandboxed" >&2; \
			exit 65; \
		fi; \
	done
	@test -x "$(REPO_INVARIANTS_CHECK)" || { echo "error: check-repo-invariants.py is not executable" >&2; exit 66; }
	@"$(REPO_INVARIANTS_CHECK)" "$(ROOT_DIR)"

# The native app alone, as `mac-zip MAC_UI=appkit` would build it, neither
# signed nor registered with LaunchServices: `mac-app` makes its copy the one
# that opens ighostvt:// links.
mac-build:
	XCBUILD_LABEL=build-mac-native $(MAC_XCODEBUILD) \
		-configuration "$(MAC_RELEASE_CONFIGURATION)" \
		-scheme iGhostVTMac \
		-destination "platform=macOS" \
		build

mac-zip: mac-zip-check
	XCBUILD_LABEL=build-mac-zip-app $(MAC_XCODEBUILD) \
		-configuration "$(MAC_RELEASE_CONFIGURATION)" \
		-scheme "$(MAC_SCHEME)" \
		-destination "$(MAC_DESTINATION)" \
		build
	XCBUILD_LABEL=build-mac-zip-daemon $(MAC_XCODEBUILD) \
		-configuration "$(MAC_RELEASE_CONFIGURATION)" \
		-scheme "$(DAEMON_SCHEME)" \
		-destination "platform=macOS" \
		build
	"$(MAC_PACKAGER)" \
		"$(MAC_ZIP_APP_BUNDLE)" \
		"$(MAC_ZIP_DAEMON)" \
		"$(MAC_ZIP_DAEMON_IO)" \
		"$(MAC_ZIP_CLI)" \
		"$(MAC_AGENT_PLIST)" \
		"$(MAC_APP_ENTITLEMENTS)" \
		"$(MAC_DAEMON_ENTITLEMENTS)" \
		"$(MAC_ZIP_OUTPUT)" \
		"$(RELEASE_ID)" \
		"$(MAC_ZIP_IDENTITY)"

# Install the GitHub Release macOS zip over /Applications/iGhostVT.app.
# TAG defaults to the latest release. Needs `gh` and sudo (Touch ID here).
# The script quits the running app, boots out wiki.qaq.ighostvtd — including
# a leftover `make mac-run` sidecar — then copies the new bundle without
# xattrs so SIP-protected provenance from the download does not follow it.
mac-update-from-github:
	@test -x "$(MAC_UPDATE_FROM_GITHUB)" || { echo "error: mac-update-from-github.sh is not executable" >&2; exit 66; }
	@"$(MAC_UPDATE_FROM_GITHUB)" $(TAG)

# The whole cut, end to end: build bump → commit → tag v<x.y.z>-<build> →
# the GitHub Release run → all six assets → the APT repository actually
# serving the release (the APT run's own conclusion is advisory — its verify
# step has raced the CDN cache). A routine release is `make release`: the
# marketing version stays, the build goes up by one (BUILD=n to pick it).
# VERSION=x.y.z is the marketing bump, which is rare and never lower
# (AGENTS.md, "Versions"). INSTALL=1 finishes by replacing
# /Applications/iGhostVT.app with the published zip (Touch ID).
release:
	@test -x "$(RELEASE_SH)" || { echo "error: release.sh is not executable" >&2; exit 66; }
	@INSTALL="$(INSTALL)" "$(RELEASE_SH)" "$(or $(VERSION),$(APP_VERSION))" $(BUILD)

clean:
	rm -rf "$(DERIVED_DATA)"
	rm -rf "$(ROOT_DIR)/build/Packages"

#!/bin/bash
# Replaces /Applications/iGhostVT.app with the macOS zip from a GitHub Release.
# Usage: mac-update-from-github.sh [tag]  (defaults to latest; MAC_UPDATE_IDENTITY=- keeps ad-hoc)
set -euo pipefail

repo="${GITHUB_REPOSITORY:-owngoal-dev/iGhostVT}"
dest="/Applications/iGhostVT.app"
installed_binary="$dest/Contents/MacOS/iGhostVT"
label="wiki.qaq.ighostvtd"
bundle_id="wiki.qaq.iGhostVT"
digest_key="MacLaunchAgent.registeredHelperDigest"
domain="gui/$(id -u)"
harness_plist="$HOME/Library/LaunchAgents/$label.plist"

die() {
    echo "error: $*" >&2
    exit 65
}

command -v gh >/dev/null || die "gh is required"
command -v ditto >/dev/null || die "ditto is required"
command -v sudo >/dev/null || die "sudo is required"

tag="${1:-}"
if [[ -z "$tag" ]]; then
    tag="$(gh release view -R "$repo" --json tagName --jq .tagName)"
    [[ -n "$tag" ]] || die "could not resolve the latest GitHub release of $repo"
fi
version="${tag#v}"
asset="iGhostVT-${version}-macos.zip"

echo "==> authenticating as root (Touch ID)"
sudo -v || die "sudo authentication failed"

workdir="$(mktemp -d "${TMPDIR:-/tmp}/ighostvt-update.XXXXXX")"
trap 'rm -rf "$workdir"' EXIT

echo "==> downloading $repo $tag ($asset)"
gh release download "$tag" -R "$repo" -p "$asset" -D "$workdir"
zip="$workdir/$asset"
test -f "$zip" || die "release $tag has no $asset"

# Clear quarantine before extract; SIP-protected provenance xattrs are stripped by ditto below.
echo "==> clearing xattrs on the zip"
xattr -cr "$zip"

echo "==> extracting"
ditto -x -k "$zip" "$workdir"
app="$workdir/iGhostVT.app"
test -d "$app" || die "the zip did not contain iGhostVT.app"
test -x "$app/Contents/MacOS/iGhostVT" || die "the app binary is missing"
test -x "$app/Contents/MacOS/ighostvtd" || die "the helper is missing"
test -f "$app/Contents/Library/LaunchAgents/$label.plist" \
    || die "the bundled agent plist is missing"
xattr -cr "$app"

# Re-sign with Developer ID when available so BTM keys launch constraints on Team ID instead of ad-hoc cdhash.
# Preserve metadata: ighostvt-cli's identifier is required by PeerAuthenticator, and empty entitlements are deliberate.
identity="${MAC_UPDATE_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    identities="$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -o '"Developer ID Application: [^"]*"' | tr -d '"' || true)"
    if [[ -n "$identities" ]]; then
        # Prefer the installed app's team so existing BTM constraints keep matching.
        installed_team="$(codesign -dv "$dest" 2>&1 | sed -n 's/^TeamIdentifier=//p' || true)"
        if [[ -n "$installed_team" && "$installed_team" != "not set" ]]; then
            identity="$(grep -F "($installed_team)" <<<"$identities" | head -n 1 || true)"
        fi
        [[ -n "$identity" ]] || identity="$(head -n 1 <<<"$identities")"
    fi
fi
if [[ -n "$identity" && "$identity" != "-" ]]; then
    echo "==> re-signing as $identity"
    resign() {
        codesign --force --sign "$identity" --options runtime --timestamp \
            --preserve-metadata=entitlements,identifier,flags "$1"
    }
    # Inside out, the order package-mac.sh seals them.
    while IFS= read -r -d '' nested; do
        resign "$nested"
    done < <(find "$app/Contents" \
        \( -name '*.framework' -o -name '*.appex' -o -name '*.bundle' -o -name '*.dylib' \) \
        -print0 2>/dev/null)
    resign "$app/Contents/MacOS/ighostvtd-io"
    [[ ! -e "$app/Contents/MacOS/ighostvtd-remote" ]] || resign "$app/Contents/MacOS/ighostvtd-remote"
    resign "$app/Contents/MacOS/ighostvtd"
    resign "$app/Contents/MacOS/ighostvt-cli"
    [[ ! -e "$app/Contents/MacOS/ighostvt-mcp" ]] || resign "$app/Contents/MacOS/ighostvt-mcp"
    resign "$app"
    codesign --verify --deep --strict "$app"
else
    echo "==> no Developer ID Application identity; keeping the ad-hoc signature"
fi

echo "==> quitting the installed app"
# Path-scoped: a plain killall iGhostVT would also take down the Simulator.
osascript -e "tell application id \"$bundle_id\" to quit" >/dev/null 2>&1 || true
for _ in $(seq 1 20); do
    pgrep -f "$installed_binary" >/dev/null || break
    sleep 0.25
done
if pgrep -f "$installed_binary" >/dev/null; then
    echo "    force-quitting (a dialog was probably up)"
    pkill -f "$installed_binary" || true
    sleep 0.5
fi

echo "==> unloading $label"
launchctl bootout "$domain/$label" 2>/dev/null || true
# Remove any make mac-run harness plist sharing the label (otherwise kSMErrorInvalidSignature).
rm -f "$harness_plist"
pkill -x ighostvtd 2>/dev/null || true
pkill -x ighostvtd-io 2>/dev/null || true
pkill -x ighostvtd-remote 2>/dev/null || true
pkill -x ighostvt-mcp 2>/dev/null || true
defaults delete "$bundle_id" "$digest_key" 2>/dev/null || true

echo "==> replacing $dest"
# Single sudo call for Touch ID; ditto without xattrs drops SIP-protected provenance.
sudo /bin/bash -c '
    set -euo pipefail
    dest="$1"
    src="$2"
    owner="$3"
    rm -rf "$dest"
    ditto --norsrc --noextattr --noqtn "$src" "$dest"
    xattr -cr "$dest"
    chown -R "$owner:staff" "$dest"
' bash "$dest" "$app" "$(id -un)"

lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$lsregister" ]]; then
    "$lsregister" -f "$dest"
fi

echo "==> launching"
open "$dest"

# Wait for MacLaunchAgent.rebind (~15s across launchd repair rounds);
# do not bootout or relaunch in this window or it cancels the repair.
echo "==> waiting for the helper"
for _ in $(seq 1 20); do
    pgrep -x ighostvtd >/dev/null && break
    sleep 2
done
if pgrep -x ighostvtd >/dev/null; then
    echo "    helper is running"
else
    echo "    helper still not running; approve it in Login Items, then relaunch the app" >&2
fi

echo "installed $tag at $dest"
echo "allow the helper in Login Items if macOS asks; the app registers it on launch"

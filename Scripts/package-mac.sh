#!/bin/bash
# Stages, signs (Hardened Runtime, unsandboxed), and zips the macOS app bundle.
# Usage: package-mac.sh <app-bundle> <daemon> <daemon-io> <cli> <agent-plist> \
#                       <app-entitlements> <daemon-entitlements> <output-zip> <release-id> <sign-identity>
# Neither Mach-O is sandboxed: BTM rejects a sandboxed app registering an unsandboxed
# SMAppService helper, and the helper must forkpty/execve the user's shell unsandboxed.
set -euo pipefail

repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"

app_bundle="${1:?usage: $0 <app-bundle> <daemon> <daemon-io> <cli> <agent-plist> <app-ents> <daemon-ents> <output-zip> <release-id> <identity>}"
daemon_binary="${2:?missing daemon binary}"
daemon_io_binary="${3:?missing daemon io binary}"
# Built beside io by the ighostvtd scheme, which depends on both.
remote_binary="$(dirname "$daemon_io_binary")/ighostvtd-remote"
mcp_binary="$(dirname "$daemon_io_binary")/ighostvt-mcp"
cli_binary="${4:?missing cli binary}"
agent_plist="${5:?missing agent plist}"
app_entitlements="${6:?missing app entitlements}"
daemon_entitlements="${7:?missing daemon entitlements}"
output_zip="${8:?missing output zip}"
version="${9:?missing version}"
sign_identity="${10:?missing signing identity}"

# Must match PeerAuthenticator's macOS branch (bare Mach-Os default to filename).
cli_identifier="wiki.qaq.ighostvt-cli"
mcp_identifier="wiki.qaq.ighostvt-mcp"

agent_plist_name="wiki.qaq.ighostvtd.plist" # Must match MacLaunchAgent.swift
# Override Catalyst's default macOS 12 floor: SMAppService and BundleProgram require 13.0.
minimum_system_version="13.0"

die() {
    echo "error: $*" >&2
    exit 65
}

test -d "$app_bundle" || die "$app_bundle is not an app bundle"
test -f "$app_bundle/Contents/Resources/Licenses.json" || die "$app_bundle has no Licenses.json — the Collect Licenses build phase did not run"
test -f "$daemon_binary" || die "$daemon_binary was not built"
test -f "$daemon_io_binary" || die "$daemon_io_binary was not built"
test -f "$remote_binary" || die "$remote_binary was not built"
test -f "$mcp_binary" || die "$mcp_binary was not built"
test -f "$cli_binary" || die "$cli_binary was not built"
test -f "$agent_plist" || die "$agent_plist is missing"
test -f "$app_entitlements" || die "$app_entitlements is missing"
test -f "$daemon_entitlements" || die "$daemon_entitlements is missing"
command -v codesign >/dev/null || die "codesign is required"
command -v ditto >/dev/null || die "ditto is required"

for entitlements in "$app_entitlements" "$daemon_entitlements"; do
    if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$entitlements" >/dev/null 2>&1; then
        die "$entitlements declares com.apple.security.app-sandbox; see the header of this script"
    fi
done

staging="$(mktemp -d "${TMPDIR:-/tmp}/ighostvt-mac-package.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

staged_app="$staging/$(basename "$app_bundle")"
ditto "$app_bundle" "$staged_app"

# Clear any stale signature from an earlier local make mac-app.
rm -rf "$staged_app/Contents/_CodeSignature"

echo "==> staging the helper"
install -m 0755 "$daemon_binary" "$staged_app/Contents/MacOS/ighostvtd"
install -m 0755 "$daemon_io_binary" "$staged_app/Contents/MacOS/ighostvtd-io"
install -m 0755 "$remote_binary" "$staged_app/Contents/MacOS/ighostvtd-remote"
install -m 0755 "$cli_binary" "$staged_app/Contents/MacOS/ighostvt-cli"
install -m 0755 "$mcp_binary" "$staged_app/Contents/MacOS/ighostvt-mcp"
install -d -m 0755 "$staged_app/Contents/Library/LaunchAgents"
install -m 0644 "$agent_plist" "$staged_app/Contents/Library/LaunchAgents/$agent_plist_name"
plutil -lint "$staged_app/Contents/Library/LaunchAgents/$agent_plist_name" >/dev/null

# Strip debug/private build paths from every staged Mach-O before signing.
while IFS= read -r -d '' candidate; do
    if file "$candidate" | grep -F 'Mach-O' >/dev/null; then
        /usr/bin/strip -xS "$candidate"
        for private_path in "$repository_root" "${GITHUB_WORKSPACE:-}" \
            "${RUNNER_TEMP:-}" /Users/runner/work /home/runner/work; do
            [[ -z "$private_path" || "$private_path" == / ]] && continue
            if LC_ALL=C grep -aF "$private_path" "$candidate" >/dev/null; then
                die "${candidate#"$staged_app"/} embeds a private build path"
            fi
        done
    fi
done < <(find "$staged_app/Contents" -type f -print0)

info_plist="$staged_app/Contents/Info.plist"
[[ "$version" =~ ^([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)$ ]] \
    || die "the release id must look like 1.6.43-456 (got '$version')"
bundle_release="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info_plist")-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$info_plist")"
[[ "$bundle_release" == "$version" ]] \
    || die "the app is $bundle_release, not release $version"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $minimum_system_version" "$info_plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :LSMinimumSystemVersion string $minimum_system_version" "$info_plist"

# Strip XML comments via plutil: AMFI's XML parser fails on comments in entitlements.
normalized_entitlements() {
    local source="$1" destination="$staging/$(basename "$1")"
    plutil -convert xml1 -o "$destination" "$source" \
        || die "$source is not a readable property list"
    echo "$destination"
}
app_entitlements="$(normalized_entitlements "$app_entitlements")"
daemon_entitlements="$(normalized_entitlements "$daemon_entitlements")"

echo "==> signing as ${sign_identity} (hardened runtime)"
# Ad-hoc signatures cannot be timestamped.
timestamp_flag="--timestamp"
if [[ "$sign_identity" == "-" ]]; then
    timestamp_flag="--timestamp=none"
fi

sign() {
    local target="$1"
    shift
    codesign --force --sign "$sign_identity" --options runtime "$timestamp_flag" "$@" "$target"
}

# Sign inside out so outer bundles seal final nested Mach-Os.
while IFS= read -r -d '' nested; do
    echo "    nested: ${nested#"$staged_app"/}"
    sign "$nested"
done < <(find "$staged_app/Contents" \
    \( -name '*.framework' -o -name '*.appex' -o -name '*.bundle' -o -name '*.dylib' \) \
    -print0 2>/dev/null)

# Helpers carry daemon entitlements; remote/cli/mcp carry none (cli/mcp use explicit identifiers).
sign "$staged_app/Contents/MacOS/ighostvtd-io" --entitlements "$daemon_entitlements"
sign "$staged_app/Contents/MacOS/ighostvtd-remote"
sign "$staged_app/Contents/MacOS/ighostvtd" --entitlements "$daemon_entitlements"
sign "$staged_app/Contents/MacOS/ighostvt-cli" --identifier "$cli_identifier"
sign "$staged_app/Contents/MacOS/ighostvt-mcp" --identifier "$mcp_identifier"
sign "$staged_app" --entitlements "$app_entitlements"

echo "==> verifying"
codesign --verify --deep --strict --verbose=2 "$staged_app"
codesign --display --entitlements - "$staged_app/Contents/MacOS/ighostvtd" >/dev/null
codesign --display --entitlements - "$staged_app/Contents/MacOS/ighostvtd-io" >/dev/null
# Avoid grep -q: under pipefail its early exit sends SIGPIPE to codesign.
codesign --display --verbose=2 "$staged_app/Contents/MacOS/ighostvt-cli" 2>&1 \
    | grep -x "Identifier=$cli_identifier" >/dev/null || {
    echo "error: ighostvt-cli was not signed as $cli_identifier; the daemon will refuse it" >&2
    exit 65
}
codesign --display --verbose=2 "$staged_app/Contents/MacOS/ighostvt-mcp" 2>&1 \
    | grep -x "Identifier=$mcp_identifier" >/dev/null || {
    echo "error: ighostvt-mcp was not signed as $mcp_identifier" >&2
    exit 65
}

if [[ "$sign_identity" == "-" ]]; then
    echo "    ad-hoc signed: recipients must run"
    echo "    xattr -dr com.apple.quarantine /Applications/iGhostVT.app"
fi

mkdir -p "$(dirname "$output_zip")"
rm -f "$output_zip"
# ditto preserves symlinks and xattrs required by signed bundles.
ditto -c -k --sequesterRsrc --keepParent "$staged_app" "$output_zip"

echo "==> iGhostVT $version"
echo "    $output_zip"
ls -lh "$output_zip" | awk '{ print "    " $5 }'

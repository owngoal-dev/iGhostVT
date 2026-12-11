#!/usr/bin/env bash

set -Eeuo pipefail

repository_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"

if [[ "$#" -ne 16 ]]; then
    echo "usage: $0 <app> <daemon> <daemon-io> <cli> <control> <app-entitlements> <daemon-entitlements> <cli-entitlements> <appex-entitlements> <launch-plist> <output-deb> <package-id> <version> <architecture> <install-prefix> <depends>" >&2
    exit 64
fi

app_bundle="$1"
daemon_binary="$2"
daemon_io_binary="$3"
remote_binary="$(dirname "$daemon_io_binary")/ighostvtd-remote"
mcp_binary="$(dirname "$daemon_io_binary")/ighostvt-mcp"
remote_entitlements="$repository_root/Packaging/iGhostVTRemote.entitlements"
cli_binary="$4"
control_template="$5"
app_entitlements="$6"
daemon_entitlements="$7"
cli_entitlements="$8"
appex_entitlements="$9"
launch_plist="${10}"
output_deb="${11}"
package_id="${12}"
version="${13}"
architecture="${14}"
install_prefix="${15}" # "" for roothide, "/var/jb" for rootless
depends="${16}"

[[ -d "$app_bundle" && -f "$app_bundle/Info.plist" ]] || { echo "error: incomplete app bundle" >&2; exit 66; }
[[ -x "$daemon_binary" ]] || { echo "error: daemon binary is missing" >&2; exit 66; }
[[ -x "$daemon_io_binary" ]] || { echo "error: daemon io binary is missing" >&2; exit 66; }
[[ -x "$remote_binary" ]] || { echo "error: remote helper binary is missing" >&2; exit 66; }
[[ -x "$mcp_binary" ]] || { echo "error: mcp binary is missing" >&2; exit 66; }
[[ -x "$cli_binary" ]] || { echo "error: cli binary is missing" >&2; exit 66; }
for input in "$control_template" "$app_entitlements" "$daemon_entitlements" \
    "$cli_entitlements" "$appex_entitlements" "$launch_plist" "$remote_entitlements"; do
    [[ -f "$input" ]] || { echo "error: missing packaging input: $input" >&2; exit 66; }
done
[[ "$output_deb" == *.deb ]] || { echo "error: output must end in .deb" >&2; exit 64; }
[[ "$package_id" =~ ^[a-z0-9][a-z0-9+.-]+$ ]] || { echo "error: invalid package id" >&2; exit 64; }
# Debian version <upstream>-<build> so build-only bumps sort monotonically.
[[ "$version" =~ ^([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)$ ]] || {
    echo "error: version must be the release id <x.y.z>-<build>, like 1.6.43-456 (got '$version')" >&2
    exit 64
}
marketing_version="${BASH_REMATCH[1]}"
build_number="${BASH_REMATCH[2]}"
[[ "$architecture" =~ ^[A-Za-z0-9][A-Za-z0-9-]+$ ]] || { echo "error: invalid architecture" >&2; exit 64; }
[[ "$install_prefix" =~ ^(/[A-Za-z0-9][A-Za-z0-9._-]*)*$ ]] || { echo "error: invalid install prefix" >&2; exit 64; }
case "$architecture:$install_prefix" in
iphoneos-arm64:/var/jb | iphoneos-arm64e:) ;;
*) echo "error: architecture and install prefix name different bootstrap layouts" >&2; exit 64 ;;
esac

depends_pattern='^[A-Za-z0-9][-A-Za-z0-9+.,()~<>= _]*$'
[[ "$depends" =~ $depends_pattern ]] || { echo "error: invalid Depends: $depends" >&2; exit 64; }

for native_binary in "$daemon_binary" "$daemon_io_binary" "$remote_binary" "$cli_binary" "$mcp_binary"; do
    native_dependencies="$(otool -L "$native_binary")"
    if grep -q 'libvroot' <<<"$native_dependencies"; then
        echo "error: native daemon/client already resolves physical paths; unexpected vroot dependency" >&2
        exit 65
    fi
done

app_executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app_bundle/Info.plist")"
bundle_identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_bundle/Info.plist")"
[[ "$bundle_identifier" == wiki.qaq.iGhostVT && -x "$app_bundle/$app_executable" ]] || {
    echo "error: unexpected app identity" >&2
    exit 65
}

app_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_bundle/Info.plist")"
[[ "$app_version" == "$marketing_version" ]] || {
    echo "error: app version '$app_version' does not match package version '$version'" >&2
    exit 65
}
app_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app_bundle/Info.plist")"
[[ "$app_build" == "$build_number" ]] || {
    echo "error: app build '$app_build' does not match package version '$version'" >&2
    exit 65
}

[[ -f "$app_bundle/Licenses.json" ]] || {
    echo "error: $app_bundle has no Licenses.json — the Collect Licenses build phase did not run" >&2
    exit 65
}

output_name="$(basename "$output_deb")"
[[ "$output_name" == "${package_id}_${version}_${architecture}.deb" ]] || {
    echo "error: $output_name is not named ${package_id}_${version}_${architecture}.deb, as its control file will say" >&2
    exit 64
}
mkdir -p "$(dirname "$output_deb")"
output_directory="$(cd "$(dirname "$output_deb")" && pwd -P)"
output_deb="$output_directory/$output_name"
staging="$(mktemp -d "${TMPDIR:-/tmp}/ighostvt-deb.XXXXXX")"
temporary_deb="$output_directory/.$output_name.tmp.$$"
# macOS mktemp only expands trailing Xs, so use a scratch dir for suffixed files.
scratch="$(mktemp -d "${TMPDIR:-/tmp}/ighostvt-deb-scratch.XXXXXX")"
trap 'rm -rf "$staging" "$scratch"; rm -f "$temporary_deb"' EXIT
app_signed_entitlements="$scratch/app-entitlements.plist"
daemon_signed_entitlements="$scratch/daemon-entitlements.plist"
appex_signed_entitlements="$scratch/appex-entitlements.plist"
cli_signed_entitlements="$scratch/cli-entitlements.plist"
remote_signed_entitlements="$scratch/remote-entitlements.plist"
chmod 0755 "$staging"

debian="$staging/DEBIAN"
installed_root="$staging$install_prefix"
installed_app="$installed_root/Applications/iGhostVT.app"
installed_daemon="$installed_root/usr/libexec/ighostvtd"
installed_daemon_io="$installed_root/usr/libexec/ighostvtd-io"
installed_remote="$installed_root/usr/libexec/ighostvtd-remote"
installed_cli="$installed_app/ighostvt-cli"
installed_cli_link="$installed_root/usr/bin/ighostvt-cli"
# Spawned beside the daemon (admitted as child, not by path); no /usr/bin link.
installed_mcp="$installed_root/usr/libexec/ighostvt-mcp"
installed_plist="$installed_root/Library/LaunchDaemons/wiki.qaq.ighostvtd.plist"
mkdir -p "$debian" "$(dirname "$installed_app")" "$(dirname "$installed_daemon")" "$(dirname "$installed_plist")"
/usr/bin/ditto "$app_bundle" "$installed_app"
/usr/bin/ditto "$daemon_binary" "$installed_daemon"
/usr/bin/ditto "$daemon_io_binary" "$installed_daemon_io"
/usr/bin/ditto "$remote_binary" "$installed_remote"
/usr/bin/ditto "$cli_binary" "$installed_cli"
/usr/bin/ditto "$mcp_binary" "$installed_mcp"
# Must stay relative so roothide resolves inside jbroot instead of iOS /Applications.
mkdir -p "$(dirname "$installed_cli_link")"
ln -sfn ../../Applications/iGhostVT.app/ighostvt-cli "$installed_cli_link"
sed -e "s|@PREFIX@|$install_prefix|g" "$launch_plist" >"$installed_plist"
# Daemon derives its install root by stripping /usr/libexec/ighostvtd from ProgramArguments[0].
[[ "$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$installed_plist")" == "$install_prefix/usr/libexec/ighostvtd" ]] || {
    echo "error: the launch daemon does not point at the installed ighostvtd" >&2
    exit 65
}
rm -rf "$installed_app/_CodeSignature"
rm -f "$installed_app/embedded.mobileprovision"
chmod 0755 "$installed_daemon" "$installed_daemon_io" "$installed_remote" "$installed_cli" "$installed_mcp"
chmod 0644 "$installed_plist"

strip_and_check_private_paths() {
    local binary="$1"
    local private_path
    /usr/bin/strip -xS "$binary"
    # Debug diagnostics may retain source paths; only shipped builds forbid them.
    if [[ "${CONFIGURATION:-Release}" == Debug ]]; then
        return
    fi
    for private_path in "$repository_root" "${GITHUB_WORKSPACE:-}" "${RUNNER_TEMP:-}"; do
        [[ -z "$private_path" || "$private_path" == / ]] && continue
        if LC_ALL=C grep -aF "$private_path" "$binary" >/dev/null; then
            echo "error: $(basename "$binary") embeds a private build path" >&2
            exit 65
        fi
    done
}

strip_and_check_private_paths "$installed_app/$app_executable"
strip_and_check_private_paths "$installed_daemon"
strip_and_check_private_paths "$installed_daemon_io"
strip_and_check_private_paths "$installed_remote"
strip_and_check_private_paths "$installed_cli"
strip_and_check_private_paths "$installed_mcp"

# Copy MIT shell-integration scripts to a daemon-owned path (reject GPL files);
# missing scripts are non-fatal (daemon checks before injecting).
installed_integration="$installed_root/usr/share/ighostvt/shell-integration"
integration_source="$(/usr/bin/find "$installed_app" -type d -name shell-integration -print -quit)"
if [[ -n "$integration_source" ]]; then
    if grep -rqi "General Public License" "$integration_source"; then
        echo "error: GPL-licensed file in $integration_source; refusing to package it" >&2
        grep -rli "General Public License" "$integration_source" >&2
        exit 65
    fi
    mkdir -p "$(dirname "$installed_integration")"
    /usr/bin/ditto "$integration_source" "$installed_integration"
    # The session runs as mobile, so every script has to be readable by it.
    chmod -R a+rX "$installed_integration"
else
    echo "warning: no shell-integration in the app bundle; sessions will report no title" >&2
fi

ldid -S"$app_entitlements" -Cadhoc "$installed_app/$app_executable"
ldid -S"$daemon_entitlements" -Cadhoc "$installed_daemon"
ldid -S"$daemon_entitlements" -Cadhoc "$installed_daemon_io"
ldid -S"$cli_entitlements" -Cadhoc "$installed_cli"
ldid -S"$cli_entitlements" -Cadhoc "$installed_mcp"
ldid -S"$remote_entitlements" -Cadhoc "$installed_remote"
ldid -e "$installed_app/$app_executable" >"$app_signed_entitlements"

shopt -s nullglob
appexes=("$installed_app/PlugIns"/*.appex)
shopt -u nullglob
for appex in ${appexes[@]+"${appexes[@]}"}; do
    appex_executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$appex/Info.plist")"
    [[ -f "$appex/$appex_executable" ]] || {
        echo "error: appex $(basename "$appex") has no executable" >&2
        exit 65
    }
    rm -rf "$appex/_CodeSignature"
    strip_and_check_private_paths "$appex/$appex_executable"
    ldid -S"$appex_entitlements" -Cadhoc "$appex/$appex_executable"
done

require_true() {
    local plist="$1"
    local key="$2"
    [[ "$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null || true)" == true ]] || {
        echo "error: signed executable is missing entitlement: $key" >&2
        exit 65
    }
}

require_false() {
    local plist="$1"
    local key="$2"
    [[ "$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null || true)" == false ]] || {
        echo "error: signed executable is missing entitlement: $key = false" >&2
        exit 65
    }
}

# Assert complete absence: container-required=false itself disables the container.
require_unprivileged() {
    local plist="$1"
    local label="$2"
    local key
    for key in platform-application \
        com.apple.private.security.no-sandbox \
        com.apple.private.security.no-container \
        com.apple.private.security.container-required \
        com.apple.private.security.storage.AppDataContainers \
        com.apple.private.skip-library-validation; do
        [[ -z "$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null || true)" ]] || {
            echo "error: $label must stay sandboxed and unprivileged: remove $key" >&2
            exit 65
        }
    done
}

# App entitlements (rationale for GPU/no-sandbox/AppDataContainers in Packaging/iGhostVT.entitlements).
require_true "$app_signed_entitlements" wiki.qaq.ighostvt.client
require_true "$app_signed_entitlements" com.apple.private.security.no-sandbox
require_true "$app_signed_entitlements" com.apple.private.security.storage.AppDataContainers
[[ -n "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.iokit-user-client-class:0' "$app_signed_entitlements" 2>/dev/null || true)" ]] || {
    echo "error: app is missing the GPU iokit-user-client-class list" >&2
    exit 65
}
for key in platform-application \
    com.apple.private.security.no-container \
    com.apple.private.security.container-required \
    com.apple.private.skip-library-validation; do
    [[ -z "$(/usr/libexec/PlistBuddy -c "Print :$key" "$app_signed_entitlements" 2>/dev/null || true)" ]] || {
        echo "error: the app must not carry $key" >&2
        exit 65
    }
done
[[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.exception.mach-lookup.global-name:0' "$app_signed_entitlements")" == wiki.qaq.ighostvt.service ]] || {
    echo "error: app is missing the daemon mach lookup entitlement" >&2
    exit 65
}
# Required by NetworkAccess.swift so CoreTelephony allows writing data policy.
for value in spi data-allowed-write; do
    /usr/libexec/PlistBuddy -c 'Print :com.apple.CommCenter.fine-grained' "$app_signed_entitlements" 2>/dev/null \
        | grep -Eq "^[[:space:]]*$value\$" || {
        echo "error: app is missing com.apple.CommCenter.fine-grained $value" >&2
        exit 65
    }
done

# Assert every declared data-vault storage class survives signing (data vaults EPERM even root without it).
storage_classes="$(sed -n 's|.*<key>\(com\.apple\.private\.security\.storage\.[^<]*\)</key>.*|\1|p' "$daemon_entitlements" | sort -u)"
[[ -n "$storage_classes" ]] || { echo "error: $daemon_entitlements declares no storage class" >&2; exit 65; }

for signed_binary in "$installed_daemon" "$installed_daemon_io"; do
    ldid -e "$signed_binary" >"$daemon_signed_entitlements"
    for entitlement in platform-application com.apple.private.security.no-sandbox $storage_classes; do
        require_true "$daemon_signed_entitlements" "$entitlement"
    done
    require_false "$daemon_signed_entitlements" com.apple.private.security.container-required
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :wiki.qaq.ighostvt.client' "$daemon_signed_entitlements" 2>/dev/null || true)" != true ]] || {
        echo "error: $(basename "$signed_binary") must not carry the client entitlement" >&2
        exit 65
    }
done

ldid -e "$installed_cli" >"$cli_signed_entitlements"
require_true "$cli_signed_entitlements" wiki.qaq.ighostvt.client
[[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.exception.mach-lookup.global-name:0' "$cli_signed_entitlements")" == wiki.qaq.ighostvt.service ]] || {
    echo "error: the CLI is missing the daemon mach lookup entitlement" >&2
    exit 65
}
require_unprivileged "$cli_signed_entitlements" ighostvt-cli
mcp_signed_entitlements="$scratch/mcp-entitlements.plist"
ldid -e "$installed_mcp" >"$mcp_signed_entitlements"
require_true "$mcp_signed_entitlements" wiki.qaq.ighostvt.client
[[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.exception.mach-lookup.global-name:0' "$mcp_signed_entitlements")" == wiki.qaq.ighostvt.service ]] || {
    echo "error: ighostvt-mcp is missing the daemon mach lookup entitlement" >&2
    exit 65
}
require_unprivileged "$mcp_signed_entitlements" ighostvt-mcp
ldid -e "$installed_remote" >"$remote_signed_entitlements"
require_true "$remote_signed_entitlements" wiki.qaq.ighostvt.client
require_unprivileged "$remote_signed_entitlements" ighostvtd-remote
[[ -z "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.iokit-user-client-class' "$cli_signed_entitlements" 2>/dev/null || true)" ]] || {
    echo "error: the CLI must not carry the GPU iokit-user-client-class list" >&2
    exit 65
}

# Verify signed appexes stay unprivileged and cannot reach the daemon.
for appex in ${appexes[@]+"${appexes[@]}"}; do
    appex_executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$appex/Info.plist")"
    ldid -e "$appex/$appex_executable" >"$appex_signed_entitlements"
    require_unprivileged "$appex_signed_entitlements" "$(basename "$appex")"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :wiki.qaq.ighostvt.client' "$appex_signed_entitlements" 2>/dev/null || true)" != true ]] || {
        echo "error: $(basename "$appex") must not carry the client entitlement" >&2
        exit 65
    }
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.exception.mach-lookup.global-name' "$appex_signed_entitlements" 2>/dev/null || true)" != *ighostvt* ]] || {
        echo "error: $(basename "$appex") must not reach the daemon's mach service" >&2
        exit 65
    }
done

installed_size="$(du -sk "$installed_root/Applications" "$installed_root/usr" "$installed_root/Library" | awk '{total += $1} END {print total}')"
sed \
    -e "s/@PACKAGE_ID@/$package_id/g" \
    -e "s/@VERSION@/$version/g" \
    -e "s/@ARCHITECTURE@/$architecture/g" \
    -e "s/@INSTALLED_SIZE@/$installed_size/g" \
    -e "s/@DEPENDS@/$depends/g" \
    "$control_template" >"$debian/control"

packaging_root="$(cd "$(dirname "$control_template")/.." && pwd -P)"
for script in postinst prerm postrm; do
    sed -e "s|@PREFIX@|$install_prefix|g" "$packaging_root/DEBIAN/$script" >"$debian/$script"
done
chmod 0644 "$debian/control"
chmod 0755 "$debian/postinst" "$debian/prerm" "$debian/postrm"
for script in postinst prerm postrm; do
    sh -n "$debian/$script"
done
if grep -nE '@[A-Z_]+@' "$debian/control" "$debian/postinst" "$debian/prerm" "$debian/postrm" "$installed_plist"; then
    echo "error: an unsubstituted placeholder is left in the package (above)" >&2
    exit 65
fi

dpkg-deb --root-owner-group -Zzstd -b "$staging" "$temporary_deb"
[[ "$(dpkg-deb -f "$temporary_deb" Package)" == "$package_id" ]]
[[ "$(dpkg-deb -f "$temporary_deb" Version)" == "$version" ]]
[[ "$(dpkg-deb -f "$temporary_deb" Architecture)" == "$architecture" ]]
[[ "$(dpkg-deb -f "$temporary_deb" Depends)" == "$depends" ]]
contents="$(dpkg-deb --contents "$temporary_deb")"
grep -F ".$install_prefix/Applications/iGhostVT.app/$app_executable" <<<"$contents" >/dev/null
grep -F ".$install_prefix/usr/libexec/ighostvtd" <<<"$contents" >/dev/null
grep -F ".$install_prefix/usr/libexec/ighostvtd-io" <<<"$contents" >/dev/null
grep -F ".$install_prefix/usr/libexec/ighostvtd-remote" <<<"$contents" >/dev/null
grep -F ".$install_prefix/Applications/iGhostVT.app/ighostvt-cli" <<<"$contents" >/dev/null
grep -F ".$install_prefix/usr/bin/ighostvt-cli -> ../../Applications/iGhostVT.app/ighostvt-cli" <<<"$contents" >/dev/null
grep -F ".$install_prefix/usr/libexec/ighostvt-mcp" <<<"$contents" >/dev/null
if grep -F "/Applications/iGhostVT.app/ighostvt-mcp" <<<"$contents" >/dev/null; then
    echo "error: ighostvt-mcp belongs beside the daemon, not in the app bundle" >&2
    exit 65
fi
grep -F ".$install_prefix/Library/LaunchDaemons/wiki.qaq.ighostvtd.plist" <<<"$contents" >/dev/null
[[ -z "$integration_source" ]] || grep -F ".$install_prefix/usr/share/ighostvt/shell-integration/zsh/.zshenv" <<<"$contents" >/dev/null

mv -f "$temporary_deb" "$output_deb"
echo "Packaged iGhostVT: $output_deb"
shasum -a 256 "$output_deb"

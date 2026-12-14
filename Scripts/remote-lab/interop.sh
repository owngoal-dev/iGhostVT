#!/usr/bin/env bash
# Remote access across releases, on loopback, with nothing installed: the
# devices and hosts of release tags against this checkout's.
#
#   Scripts/remote-lab/interop.sh [TAG ...]        (make remote-interop)
#
# Without tags: v1.6.0, v1.6.44-461 and v1.7.0-462 — the oldest and newest
# 1.6, and the 1.7 before devices stated a floor. NEW=DIR puts another
# checkout's side against them instead of this one's (origin/main, to watch
# it fail).
#
# A device is a release's Tests/RemoteLab, built as that release's lab.sh
# builds it: it pairs and connects as the app does, with the same pairStart
# and hello. A host is a release's ighostvtd-remote client (RemoteClient),
# ighostvtd and ighostvtd-io, run by this checkout's Tests/RemoteLabHost,
# with the version that release names in the executable's embedded
# Info.plist, where the helper would read its app's. For each tag:
#   - its device pairs with the new host, then receives a file with sz
#     through it;
#   - the new device does the same with its host, where its sources build
#     one;
#   - its own gate (`RemoteAccess.isCompatible`, which its app and CLI apply
#     to Bonjour's `av` and the relay's list before they pair or connect)
#     accepts what the new host advertises there.
# Then the new device with the new host, and a device that says 1.5.0,
# which the new host refuses.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
NEW="$(cd "${NEW:-$ROOT}" && pwd)"
SZ="${SZ:-$(command -v sz || echo /opt/homebrew/bin/sz)}"
[[ -x "$SZ" ]] || { echo "error: sz is required (SZ=PATH)" >&2; exit 69; }
(($#)) || set -- v1.6.0 v1.6.44-461 v1.7.0-462
CODE=246810

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ighostvt-interop.XXXXXX")"
hosts=()
cleanup() {
    for pid in "${hosts[@]+"${hosts[@]}"}"; do
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    done
    rm -rf "${WORK:?}"
}
trap cleanup EXIT

failures=0
report() { # ok|FAIL text
    echo "  $1  $2"
    [[ "$1" == ok ]] || failures=$((failures + 1))
}

setting() { # xcconfig key
    sed -n "s/^$2 *= *//p" "$1/Configuration/Version.xcconfig"
}

# The device: as the release's own lab.sh builds it.
build_device() { # src out
    mkdir -p "$2"
    REMOTE_LAB_DIR="$2" bash "$1/Scripts/remote-lab/lab.sh" build >/dev/null
}

# The host: the release's helper, daemon and io, run by this checkout's
# Tests/RemoteLabHost, saying the version in its embedded Info.plist.
build_host() { # src out version build
    local src="$1" out="$2" dirs=()
    mkdir -p "$out"
    cat >"$out/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleShortVersionString</key><string>$3</string>
<key>CFBundleVersion</key><string>$4</string>
</dict></plist>
PLIST
    for dir in Shared/Wire Shared/Network Shared/Remote iGhostVTDaemonShared iGhostVTDaemon/Server; do
        [[ -d "$src/$dir" ]] && dirs+=("$src/$dir")
    done
    xcrun --sdk macosx swiftc -swift-version 5 -O -I "$src/Shared/XPCShim" \
        $(find "$src/Shared/Protocol" "$src/Shared/Wire" "$src/iGhostVTDaemonShared" "$src/iGhostVTIO" -name '*.swift' | sort) \
        -o "$out/ighostvtd-io" &&
        xcrun --sdk macosx swiftc -swift-version 5 -O \
            -I "$src/Shared/XPCShim" -I "$src/Shared/CoreCryptoShim" \
            $(find "$src/Shared/Protocol" "${dirs[@]}" "$ROOT/Tests/RemoteLabHost" -name '*.swift' | sort) \
            "$src/iGhostVTRemote/RemoteClient.swift" \
            "$src/iGhostVTRemote/RemoteLog.swift" \
            -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$out/Info.plist" \
            -o "$out/remote-lab-host"
}

# The release's own check of another device's version.
build_gate() { # src out
    mkdir -p "$2/gate"
    cat >"$2/gate/main.swift" <<'SWIFT'
// gate OURS THEIRS: exit 0 when the release would let the two talk.
import Foundation

exit(RemoteAccess.isCompatible(CommandLine.arguments[2], with: CommandLine.arguments[1]) ? 0 : 1)
SWIFT
    xcrun --sdk macosx swiftc -swift-version 5 -I "$1/Shared/XPCShim" \
        $(find "$1/Shared/Protocol" -name '*.swift' | sort) \
        "$1/Shared/Remote/RemoteAccess.swift" "$2/gate/main.swift" \
        -o "$2/gate/gate"
}

# Starts a host; sets PORT and ADVERTISED.
start_host() { # out state
    mkdir -p "$2"
    "$1/remote-lab-host" --state "$2" --io "$1/ighostvtd-io" --port 0 --pair-code "$CODE" >"$2/host.log" 2>&1 &
    hosts+=($!)
    for _ in $(seq 100); do
        grep -q '^listening on' "$2/host.log" 2>/dev/null && break
        sleep 0.1
    done
    PORT="$(sed -n 's/^listening on //p' "$2/host.log")"
    ADVERTISED="$(sed -n 's/^runs .*, advertises //p' "$2/host.log")"
    [[ -n "$PORT" ]] || { cat "$2/host.log" >&2; echo "error: the host did not start" >&2; exit 1; }
    echo "  host on $PORT $(grep -m1 '^runs ' "$2/host.log")"
}

# A device pairs with a host, then receives a file through it.
pairs_and_connects() { # device version host-state port log
    "$1/remote-lab" pair --state "$WORK/paired-$RANDOM" --host-id remote-lab-host --address "127.0.0.1:$4" \
        --code "$CODE" --version "$2" --name Interop >"$5" 2>&1 || return 1
    "$1/remote-lab" sz --state "$3" --file "$WORK/payload" --direct "127.0.0.1:$4" --version "$2" \
        --sz "$SZ" --timeout 60 >>"$5" 2>&1
}

head -c 262144 /dev/urandom >"$WORK/payload"

new_version="$(setting "$NEW" MARKETING_VERSION)"
echo "building $NEW ($new_version)"
build_device "$NEW" "$WORK/new"
build_host "$NEW" "$WORK/new" "$new_version" "$(setting "$NEW" CURRENT_PROJECT_VERSION)"
start_host "$WORK/new" "$WORK/new/host"
new_port="$PORT"
new_advertised="$ADVERTISED"

for tag in "$@"; do
    release="${tag#v}"
    version="${release%%-*}"
    build="${release#*-}"
    [[ "$build" == "$release" ]] && build=0
    src="$WORK/src-$tag"
    mkdir -p "$src"
    git -C "$ROOT" archive "$tag" | tar -x -C "$src"
    echo "$tag ($version)"
    build_device "$src" "$WORK/$tag"
    build_gate "$src" "$WORK/$tag" >/dev/null

    if "$WORK/$tag/gate/gate" "$version" "$new_advertised"; then
        report ok "its app and CLI accept the new host's advertised $new_advertised"
    else
        report FAIL "its app and CLI refuse the new host's advertised $new_advertised"
    fi
    if pairs_and_connects "$WORK/$tag" "$version" "$WORK/new/host" "$new_port" "$WORK/$tag/to-new.log"; then
        report ok "its device pairs with the new host and connects"
    else
        report FAIL "its device pairs with the new host and connects ($WORK/$tag/to-new.log)"
        tail -3 "$WORK/$tag/to-new.log" | sed 's/^/        /'
    fi

    if ! build_host "$src" "$WORK/$tag" "$version" "$build" >"$WORK/$tag/build-host.log" 2>&1; then
        echo "  skip  its host: its sources do not fit Tests/RemoteLabHost ($(grep -m1 'error:' "$WORK/$tag/build-host.log" | sed 's|.*/src-[^/]*/||'))"
        continue
    fi
    start_host "$WORK/$tag" "$WORK/$tag/host"
    if pairs_and_connects "$WORK/new" "$new_version" "$WORK/$tag/host" "$PORT" "$WORK/$tag/from-new.log"; then
        report ok "the new device pairs with its host and connects"
    else
        report FAIL "the new device pairs with its host and connects"
        tail -3 "$WORK/$tag/from-new.log" | sed 's/^/        /'
    fi
done

echo "$new_version"
if pairs_and_connects "$WORK/new" "$new_version" "$WORK/new/host" "$new_port" "$WORK/new/to-new.log"; then
    report ok "the new device pairs with the new host and connects"
else
    report FAIL "the new device pairs with the new host and connects"
    tail -3 "$WORK/new/to-new.log" | sed 's/^/        /'
fi
old_device="$WORK/${1}"
if ! "$old_device/remote-lab" pair --state "$WORK/paired-old" --host-id remote-lab-host --address "127.0.0.1:$new_port" \
    --code "$CODE" --version 1.5.0 >"$WORK/old.log" 2>&1 &&
    grep -q 'refused .*: it runs iGhostVT 1.5.0' "$WORK/new/host/host.log"; then
    report ok "a device that says 1.5.0 is refused"
else
    report FAIL "a device that says 1.5.0 is refused"
fi

if ((failures)); then
    echo "$failures failed"
    exit 1
fi
echo "all passed"

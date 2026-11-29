#!/bin/bash
# One-command release: build bump → commit → tag → GitHub Release run →
# asset check (Ghost Remote's .ipa included, which the Pages run then lists
# in the AltStore source) → relay image check → APT repository build → the
# repo actually serving it → the notarized Mac zip Notarize attaches.
#
#   release.sh <x.y.z> [build]
#
# A release is <x.y.z>-<build>, 1.6.43-456: the tag is v1.6.43-456, every
# asset and the .deb's Version carry 1.6.43-456, the note is
# Documents/Releases/1.6.43-456.md, and the GitHub Release is titled
# "1.6.43 (456)". A routine release keeps <x.y.z> — `make release` passes
# the current MARKETING_VERSION — and raises the build alone; the App Store
# build uploads the same number under its own, pinned marketing version.
# <x.y.z> moves rarely and never down (AGENTS.md, "Versions"), and the
# builds go on rising across it. 1.6.43 (build 455) was the last release
# without the build in its id, tagged v1.6.43 for the clients before it.
#
# Build defaults to the current build number plus one, and has to be above
# it: the committed number is the one that ships — CI builds it as it is.
# INSTALL=1 finishes by replacing /Applications/iGhostVT.app with the
# freshly published zip (`make mac-update-from-github`, Touch ID for sudo).
#
# The APT run's own conclusion is advisory — a run can fail on a trailing
# step after deploying, and another run can have deployed first — so the
# acceptance test is what https://apt.owngoal.dev/Packages actually serves.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
apt_repo="owngoal-dev/owngoal-packages"
apt_workflow="Build and Deploy APT Repository"
apt_index="https://apt.owngoal.dev/Packages"
relay_repo="owngoal-dev/ighostvt-relay"

die() {
    echo "error: $*" >&2
    exit 65
}

command -v gh >/dev/null || die "gh is required"
gh auth status >/dev/null 2>&1 || die "gh is not authenticated"

version="${1:-}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "usage: release.sh <x.y.z> [build]"
build="${2:-}"
[[ -z "$build" || "$build" =~ ^[1-9][0-9]{0,8}$ ]] || die "the build must be a positive integer (got '$build')"

cd "$root"
[[ -z "$(git status --porcelain)" ]] || die "the tree is dirty; commit or stash first"
branch="$(git rev-parse --abbrev-ref HEAD)"
[[ "$branch" == "main" ]] || die "release from main (this is $branch)"
git fetch origin
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] \
    || die "main and origin/main differ; pull or push first"

current="$(make -s print-build-number)"
[[ "$current" =~ ^[0-9]+$ ]] || die "could not read the current build number"
[[ -n "$build" ]] || build=$((current + 1))
# A build is never reused or lowered: the App Store takes each number once,
# and LaunchServices keeps the highest build it has seen of a bundle.
(( build > current )) || die "build $build is not above the current build, $current"
current_version="$(make -s print-version)"
if [[ "$version" != "$current_version" ]]; then
    # Never lower (AGENTS.md, "Versions").
    [[ "$(printf '%s\n%s\n' "$current_version" "$version" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n1)" == "$version" ]] \
        || die "$version is below the current MARKETING_VERSION, $current_version"
    echo "==> marketing version $current_version → $version (the App Store build keeps its own, pinned by its sync)"
fi

# The release id the tag, the assets, the note and the .deb's Version carry.
id="$version-$build"
tag="v$id"
git rev-parse -q --verify "refs/tags/$tag" >/dev/null \
    && die "tag $tag already exists"
# release.yml publishes this file as the release notes and the Pages
# depiction serves it as the changelog; without it the release goes out with
# a one-paragraph fallback and the depiction says nothing about $id.
[[ -f "Documents/Releases/$id.md" ]] \
    || die "Documents/Releases/$id.md is missing; write the release note before cutting"

echo "==> $id ($version, build $build)"
make set-version VERSION="$version" BUILD="$build"
make check
[[ "$(make -s print-release-id)" == "$id" ]] || die "Version.xcconfig does not say $id"
git add Configuration/Version.xcconfig
# The commit's title is the id: it is what the Release run is found by.
git commit -m "$id"
git tag "$tag"
git push origin main "$tag"

echo "==> waiting for the Release workflow"
run_id=""
for _ in $(seq 1 30); do
    # `|| true`: under `set -e` a failing substitution ends the script, and a
    # transient API error must fall through to the next poll instead.
    run_id="$(gh run list --workflow Release --limit 5 \
        --json databaseId,displayTitle \
        --jq ".[] | select(.displayTitle == \"$id\") | .databaseId" 2>/dev/null | head -n 1 || true)"
    [[ -n "$run_id" ]] && break
    sleep 5
done
[[ -n "$run_id" ]] || die "the Release run for $id never appeared"
# Polled, not `gh run watch`: that asks for the jobs every three seconds and
# exits non-zero on the first API error, and a 403 from GitHub's rate limit
# once ended a cut whose tag was already pushed, with its Release run going
# on to succeed. Only the run's own conclusion decides.
while :; do
    state="$(gh run view "$run_id" --json status,conclusion \
        --jq '"\(.status) \(.conclusion)"' 2>/dev/null || true)"
    case "$state" in
        "completed success") break ;;
        completed*) die "Release run $run_id ended ${state#completed }" ;;
    esac
    sleep 30
done
echo "    run $run_id succeeded"

echo "==> verifying the release assets"
assets="$(gh release view "$tag" --json assets --jq '.assets[].name')"
for want in \
    "iGhostVT-$id-macos.zip" \
    "wiki.qaq.ighostvt_${id}_iphoneos-arm64.deb" \
    "wiki.qaq.ighostvt_${id}_iphoneos-arm64e.deb" \
    "iGhostVT-$id-roothide-dSYMs.zip" \
    "iGhostVT-$id-rootless-dSYMs.zip" \
    "iGhostVT-$id-macos-dSYMs.zip" \
    "GhostRemote-$id.ipa" \
    "compose.yml" \
    "relay-image.txt" \
    "SHA256SUMS" \
    "SHA256SUMS.macos"; do
    grep -qxF "$want" <<<"$assets" || die "release $tag is missing $want"
done
title="$(gh release view "$tag" --json name --jq .name)"
[[ "$title" == "$version ($build)" ]] || echo "    warning: release $tag is titled '$title', not '$version ($build)'" >&2
echo "    all release assets present"

# The Release run retagged the image CI built for this commit; the release
# id's tag has to name that very digest. Asked of the registry's HTTP API with an
# anonymous pull token (the package is public), so neither docker nor a
# registry login is needed; gh's token is the fallback for a private one.
echo "==> verifying ghcr.io/$relay_repo:$id"
relay_digest() {
    local tag="$1" token
    token="$(curl -fsSL "https://ghcr.io/token?scope=repository:$relay_repo:pull" 2>/dev/null \
        | sed -n 's/.*"token":"\([^"]*\)".*/\1/p' || true)"
    if [[ -z "$token" ]]; then
        token="$(curl -fsSL -u "x:$(gh auth token 2>/dev/null)" \
            "https://ghcr.io/token?scope=repository:$relay_repo:pull" 2>/dev/null \
            | sed -n 's/.*"token":"\([^"]*\)".*/\1/p' || true)"
    fi
    [[ -n "$token" ]] || return 1
    curl -fsSI \
        -H "Authorization: Bearer $token" \
        -H "Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json" \
        "https://ghcr.io/v2/$relay_repo/manifests/$tag" 2>/dev/null \
        | tr -d '\r' | awk 'tolower($1) == "docker-content-digest:" { print $2 }'
}
# The tag's commit, not HEAD: a commit pushed to main while this waited on the
# Release run moved HEAD, and its own image is not the one the tag published.
commit="$(git rev-parse "$tag^{commit}")"
built="$(relay_digest "sha-$commit" || true)"
tagged="$(relay_digest "$id" || true)"
recorded="$(gh release download "$tag" --pattern relay-image.txt --output - 2>/dev/null || true)"
if [[ -z "$built" || -z "$tagged" ]]; then
    # Not a reason to stop: the release is out, and the Release run already
    # compared the tags itself. Say what could not be checked.
    echo "    warning: could not read the image from ghcr.io (is the package public?);" >&2
    echo "    check by hand: docker buildx imagetools inspect ghcr.io/$relay_repo:$id" >&2
else
    [[ "$tagged" == "$built" ]] \
        || die "ghcr.io/$relay_repo:$id is $tagged, but CI built $built for $commit"
    [[ "$recorded" == "ghcr.io/$relay_repo@$built" ]] \
        || die "relay-image.txt says '$recorded', not ghcr.io/$relay_repo@$built"
    echo "    $id is $built, the image CI built"
fi

echo "==> dispatching the APT repository build"
gh -R "$apt_repo" workflow run "$apt_workflow"
sleep 10
apt_run="$(gh -R "$apt_repo" run list --workflow "$apt_workflow" --limit 1 \
    --json databaseId --jq '.[0].databaseId')"
if [[ -n "$apt_run" ]]; then
    gh -R "$apt_repo" run watch "$apt_run" --exit-status >/dev/null \
        || echo "    note: APT run $apt_run did not succeed; checking what the repo serves anyway" >&2
fi

# The package's Version is the release id too: dpkg reads the build as the
# revision, so 1.6.43-456 sorts above 1.6.43-455 and above a plain 1.6.43.
echo "==> verifying $apt_index serves $id"
served=""
for _ in $(seq 1 30); do
    # Same `|| true`: one 404/5xx from the CDN is the race this poll exists
    # for, not a reason to abandon a release that has already been served.
    served="$(curl -fsSL "$apt_index" 2>/dev/null \
        | awk '/^Package: wiki.qaq.ighostvt$/{p=1} p&&/^Version:/{print $2; p=0}' \
        | sort -u || true)"
    # The repository keeps earlier versions beside the new one.
    grep -qxF "$id" <<<"$served" && break
    sleep 10
done
grep -qxF "$id" <<<"$served" \
    || die "the APT repository serves '$(tr '\n' ' ' <<<"$served")', not $id"
echo "    served"

# Notarize follows a successful Release run on its own: the zip above, signed
# with Developer ID and notarized, attached beside it. Apple usually answers
# within minutes; a failure is the Notarize run's to explain.
echo "==> waiting for the notarized Mac zip"
notarized="iGhostVT-$id-macos-notarized.zip"
for _ in $(seq 1 90); do
    gh release view "$tag" --json assets --jq '.assets[].name' 2>/dev/null \
        | grep -qxF "$notarized" && break
    sleep 20
done
gh release view "$tag" --json assets --jq '.assets[].name' | grep -qxF "$notarized" \
    || die "$notarized never arrived; see: gh run list --workflow Notarize"
echo "    $notarized attached"

echo "==> released $id ($version, build $build)"
if [[ "${INSTALL:-0}" == "1" ]]; then
    make mac-update-from-github TAG="$tag"
else
    echo "    install locally with: make mac-update-from-github TAG=$tag"
fi

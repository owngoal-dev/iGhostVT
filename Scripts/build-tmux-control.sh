#!/bin/bash
set -euo pipefail

archive="${DERIVED_FILE_DIR}/libighostvt_tmux_control.a"
case "$PLATFORM_NAME" in
    iphoneos|iphonesimulator) ;;
    *) exit 0 ;;
esac

export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
if ! command -v cargo >/dev/null; then
    echo "error: Rust and Cargo are required to build the iOS tmux parser." >&2
    exit 1
fi

export CARGO_TARGET_DIR="${DERIVED_FILE_DIR}/tmux-rust"
# Rust records source locations in panic messages even after stripping.
# Keep local checkout and Cargo cache paths out of the device binary.
if [[ -z ${CARGO_ENCODED_RUSTFLAGS:-} && -n ${RUSTFLAGS:-} ]]; then
    read -r -a rust_flags <<< "$RUSTFLAGS"
    printf -v CARGO_ENCODED_RUSTFLAGS '%s\037' "${rust_flags[@]}"
    CARGO_ENCODED_RUSTFLAGS="${CARGO_ENCODED_RUSTFLAGS%$'\037'}"
fi
for mapping in "$SRCROOT=/source/ighostvt" "${CARGO_HOME:-$HOME/.cargo}=/source/cargo" "$CARGO_TARGET_DIR=/source/build"; do
    CARGO_ENCODED_RUSTFLAGS="${CARGO_ENCODED_RUSTFLAGS:+${CARGO_ENCODED_RUSTFLAGS}$'\037'}--remap-path-prefix=$mapping"
done
export CARGO_ENCODED_RUSTFLAGS
# Xcode otherwise passes a device SDK to the host-side proc-macro linker.
unset SDKROOT ARCHFLAGS
export IPHONEOS_DEPLOYMENT_TARGET
archives=()
for architecture in $ARCHS; do
    case "$PLATFORM_NAME:$architecture" in
        iphoneos:arm64) target=aarch64-apple-ios ;;
        iphonesimulator:arm64) target=aarch64-apple-ios-sim ;;
        iphonesimulator:x86_64) target=x86_64-apple-ios ;;
        *) echo "error: Unsupported iOS Rust architecture $PLATFORM_NAME:$architecture" >&2; exit 1 ;;
    esac
    cargo build --locked --release --target "$target" --manifest-path "$SRCROOT/TmuxControl/Cargo.toml"
    archives+=("$CARGO_TARGET_DIR/$target/release/libighostvt_tmux_control.a")
done
if [[ ${#archives[@]} == 1 ]]; then
    cp "${archives[0]}" "$archive"
else
    xcrun lipo -create "${archives[@]}" -output "$archive"
fi

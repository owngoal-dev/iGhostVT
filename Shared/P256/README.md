# P256 — p256-m, vendored for Ghost Remote's pairing

Ghost Remote runs the pairing's SPAKE2+ itself (`GhostRemote/PairingSPAKE2Plus.swift`),
on public API only. CryptoKit has SHA-256, HMAC and HKDF but no point
addition or multiplication of arbitrary points, so the curve arithmetic
comes from here. iGhostVT and its helpers run the same exchange with the
system's corecrypto (`Shared/CoreCryptoShim`); the two are byte-compatible.

| File | Origin |
| --- | --- |
| `p256-m.c`, `p256-m.h`, `LICENSE` (its `apache-2.0.txt`) | [mpg/p256-m](https://github.com/mpg/p256-m) at `44af59e0cff5d3b1d653bc333814077ef830e1bd` (Apache-2.0), **unmodified**. The same code ships in Mbed TLS as its P-256 driver. |
| `p256_group.h`, `module.modulemap` | This project: the `CP256` module Swift imports. |
| `../../GhostRemote/P256Group.c` | This project: the group operations, compiled together with `p256-m.c` as one translation unit. |

This folder is not a synchronized group. Only the GhostRemote target
compiles it (through `GhostRemote/P256Group.c`), has it on
`SWIFT_INCLUDE_PATHS`, and lists its license (`notice.json`, see
`Licenses/README.md`).

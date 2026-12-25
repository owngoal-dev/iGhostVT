// P-256 group operations for Ghost Remote's SPAKE2+ (GhostRemote/PairingSPAKE2Plus.swift),
// built on p256-m (p256-m.c, Apache-2.0). Implemented in
// GhostRemote/P256Group.c, which compiles p256-m into the same translation
// unit so these functions can use its internal field and point arithmetic.
//
// Encodings:
//   point  - 64 bytes, x || y, big-endian affine coordinates: an uncompressed
//            SEC1 point without its 0x04 prefix.
//   scalar - 32 bytes, big-endian, in [1, n - 1].
// Every function returns 0 on success and non-zero when an input is not a
// valid point or scalar, or the result would be the point at infinity.
// Scalar multiplication is constant time in the scalar.

#ifndef P256_GROUP_H
#define P256_GROUP_H

#include <stddef.h>
#include <stdint.h>

/// s = (input mod (n - 1)) + 1, input big-endian, 1 ... 128 bytes. This is
/// FIPS 186-4's "extra random bits" mapping (B.4.1); with 8 bytes more than
/// the order the bias is below 2^-64.
int p256_group_scalar_reduce(uint8_t s[32], const uint8_t *input, size_t input_len);

/// 0 if s is in [1, n - 1].
int p256_group_scalar_check(const uint8_t s[32]);

/// 0 if p's coordinates are below the field prime and (x, y) is on the curve.
int p256_group_point_check(const uint8_t p[64]);

/// r = s * G
int p256_group_mul_base(uint8_t r[64], const uint8_t s[32]);

/// r = s * p
int p256_group_mul(uint8_t r[64], const uint8_t s[32], const uint8_t p[64]);

/// r = a + b
int p256_group_add(uint8_t r[64], const uint8_t a[64], const uint8_t b[64]);

/// r = a - b
int p256_group_sub(uint8_t r[64], const uint8_t a[64], const uint8_t b[64]);

#endif

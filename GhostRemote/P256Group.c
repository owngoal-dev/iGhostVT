// P-256 group operations for the pairing SPAKE2+ (see Shared/P256/p256_group.h).
//
// p256-m keeps its field and point arithmetic static, so it is compiled
// here, in this translation unit, rather than on its own: the functions
// below are thin wrappers over its scalar_mult (constant time in the
// scalar), point_add_or_double_leaky and the encoding helpers.

// p256-m's optional assembly is 32-bit Arm only (UMAAL / Thumb), but its
// guard tests just __ARM_ARCH and __ARM_ARCH_PROFILE, which arm64 compilers
// define as well. Hiding the profile on arm64 sends it down its portable C
// path (Mbed TLS's copy adds `!defined(__aarch64__)` to that guard instead),
// so p256-m.c stays exactly as upstream ships it.
#if defined(__aarch64__)
#undef __ARM_ARCH_PROFILE
#endif

#include "../Shared/P256/p256-m.c"
#include "../Shared/P256/p256_group.h"

// p256-m's key generation and ECDSA signing draw from this. The pairing
// never calls those (it brings its own scalars, from SecRandomCopyBytes),
// so this fails closed instead of handing out randomness.
int p256_generate_random(uint8_t *output, unsigned output_size)
{
    (void)output;
    (void)output_size;
    return P256_RANDOM_FAILED;
}

int p256_group_scalar_reduce(uint8_t s[32], const uint8_t *input, size_t input_len)
{
    if (input_len == 0 || input_len > 128) {
        return -1;
    }

    // m = n - 1 (n is odd)
    uint32_t m[8], r[8], t[8], one[8];
    for (unsigned j = 0; j < 8; j++) {
        m[j] = p256_n.m[j];
    }
    m[0] &= ~(uint32_t)1;
    u256_set32(r, 0);

    // r = input mod m, one bit at a time from the most significant: r stays
    // below m, so 2r + bit < 2m and one conditional subtraction reduces it.
    for (size_t i = 0; i < input_len; i++) {
        for (int bit = 7; bit >= 0; bit--) {
            uint32_t in = (input[i] >> bit) & 1;
            uint32_t carry = r[7] >> 31;
            for (unsigned j = 7; j > 0; j--) {
                r[j] = (r[j] << 1) | (r[j - 1] >> 31);
            }
            r[0] = (r[0] << 1) | in;
            uint32_t borrow = u256_sub(t, r, m);
            u256_cmov(r, t, carry | (1 - borrow));
        }
    }

    // r + 1 is in [1, n - 1]
    u256_set32(one, 1);
    (void)u256_add(r, r, one);
    u256_to_bytes(s, r);

    zeroize(r, sizeof r);
    zeroize(t, sizeof t);
    return 0;
}

int p256_group_scalar_check(const uint8_t s[32])
{
    uint32_t k[8];
    int ret = scalar_from_bytes(k, s);
    zeroize(k, sizeof k);
    return ret;
}

int p256_group_point_check(const uint8_t p[64])
{
    uint32_t x[8], y[8];
    return point_from_bytes(x, y, p) == 0 ? 0 : -1;
}

int p256_group_mul_base(uint8_t r[64], const uint8_t s[32])
{
    uint32_t k[8], rx[8], ry[8];
    int ret = -1;
    if (scalar_from_bytes(k, s) != 0) {
        goto cleanup;
    }
    scalar_mult(rx, ry, p256_gx, p256_gy, k);
    point_to_bytes(r, rx, ry);
    zeroize(rx, sizeof rx);
    zeroize(ry, sizeof ry);
    ret = 0;
cleanup:
    zeroize(k, sizeof k);
    return ret;
}

int p256_group_mul(uint8_t r[64], const uint8_t s[32], const uint8_t p[64])
{
    uint32_t k[8], px[8], py[8], rx[8], ry[8];
    int ret = -1;
    if (scalar_from_bytes(k, s) != 0 || point_from_bytes(px, py, p) != 0) {
        goto cleanup;
    }
    // n is prime and the point is valid, so s * P is never the infinity.
    scalar_mult(rx, ry, px, py, k);
    point_to_bytes(r, rx, ry);
    zeroize(rx, sizeof rx);
    zeroize(ry, sizeof ry);
    ret = 0;
cleanup:
    zeroize(k, sizeof k);
    return ret;
}

// (x3, y3) = (x1, y1) + (x2, y2), all valid affine points; -1 at infinity,
// which point_add_or_double_leaky returns as (0, 0). Its branches only tell
// P = Q and P = -Q apart from the general case.
static int group_add(uint8_t r[64],
                     const uint32_t x1[8], const uint32_t y1[8],
                     const uint32_t x2[8], const uint32_t y2[8])
{
    uint32_t x3[8], y3[8];
    int ret = -1;
    point_add_or_double_leaky(x3, y3, x1, y1, x2, y2);
    if ((u256_diff0(x3) | u256_diff0(y3)) != 0) {
        point_to_bytes(r, x3, y3);
        ret = 0;
    }
    zeroize(x3, sizeof x3);
    zeroize(y3, sizeof y3);
    return ret;
}

int p256_group_add(uint8_t r[64], const uint8_t a[64], const uint8_t b[64])
{
    uint32_t ax[8], ay[8], bx[8], by[8];
    if (point_from_bytes(ax, ay, a) != 0 || point_from_bytes(bx, by, b) != 0) {
        return -1;
    }
    return group_add(r, ax, ay, bx, by);
}

int p256_group_sub(uint8_t r[64], const uint8_t a[64], const uint8_t b[64])
{
    uint32_t ax[8], ay[8], bx[8], by[8], zero[8], negated[8];
    if (point_from_bytes(ax, ay, a) != 0 || point_from_bytes(bx, by, b) != 0) {
        return -1;
    }
    // -(x, y) = (x, p - y)
    u256_set32(zero, 0);
    m256_sub_p(negated, zero, by);
    // b is w0·M or w0·N in the pairing: drop the copies with the result.
    int ret = group_add(r, ax, ay, bx, negated);
    zeroize(bx, sizeof bx);
    zeroize(by, sizeof by);
    zeroize(negated, sizeof negated);
    return ret;
}

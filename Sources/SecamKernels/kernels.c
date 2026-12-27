#include "SecamKernels.h"

#pragma STDC FP_CONTRACT OFF

#define INLINE static inline __attribute__((always_inline))

// Two registers of NEON or SSE, one of AVX2. Unaligned.
typedef float Floats __attribute__((ext_vector_type(8), aligned(4), may_alias));
typedef int32_t Ints __attribute__((ext_vector_type(8), aligned(4), may_alias));
typedef uint8_t Bytes __attribute__((ext_vector_type(8), aligned(1), may_alias));

#define AT(p) (*(const Floats *)(p))
#define PUT(p, v) (*(Floats *)(p) = (v))
#define SELECT(mask, a, b) ((Floats)(((Ints)(a) & (mask)) | ((Ints)(b) & ~(mask))))
#define MIN(a, b) SELECT((a) < (b), a, b)
#define MAX(a, b) SELECT((a) > (b), a, b)

/// Defines `name` from `name_body`, compiled for each instruction set. SECAM_NO_AVX2 makes a recent Intel processor work like an old one, for tests.
#if defined(__x86_64__) && !defined(SECAM_NO_AVX2)
#define KERNEL(result, name, parameters, arguments) \
    __attribute__((target("avx2"))) static result name##_avx2 parameters { return name##_body arguments; } \
    result name parameters { return __builtin_cpu_supports("avx2") ? name##_avx2 arguments : name##_body arguments; }
#else
#define KERNEL(result, name, parameters, arguments) result name parameters { return name##_body arguments; }
#endif

// Sums stay in registers from the first term to the last: 32 samples at a time, then 8.
#define SUM_BLOCK(width, term) \
    for (; x + 8 * width <= n; x += 8 * width) { \
        Floats sum[width]; \
        for (int i = 0; i < width; i++) sum[i] = 0; \
        for (int k = 0; k < count; k++) { \
            Floats weight = weights[k]; \
            for (int i = 0; i < width; i++) sum[i] += weight * (term); \
        } \
        for (int i = 0; i < width; i++) PUT(out + x + 8 * i, sum[i]); \
    }
#define SUM(term) int x = 0; SUM_BLOCK(4, term) SUM_BLOCK(1, term)

INLINE void secam_combine_bytes_body(const uint8_t *rows, long stride, const float *weights, int count, float *out, int n) {
    SUM(__builtin_convertvector(*(const Bytes *)(rows + k * stride + x + 8 * i), Floats))
}
KERNEL(void, secam_combine_bytes, (const uint8_t *rows, long stride, const float *weights, int count, float *out, int n),
       (rows, stride, weights, count, out, n))

INLINE void secam_combine_body(const float *rows, long stride, const float *weights, int count, float *out, int n) {
    SUM(AT(rows + k * stride + x + 8 * i))
}
KERNEL(void, secam_combine, (const float *rows, long stride, const float *weights, int count, float *out, int n),
       (rows, stride, weights, count, out, n))

INLINE void secam_fir_body(const float *in, const float *weights, int count, float *out, int n) {
    SUM(AT(in + x + k + 8 * i))
}
KERNEL(void, secam_fir, (const float *in, const float *taps, int count, float *out, int n), (in, taps, count, out, n))

INLINE void secam_bell_body(const float *i, const float *q, const float *tapsRe, const float *tapsIm, int count,
                            float *re0, float *im0, float *re1, float *im1, int n) {
    for (int x = 0; x < n; x += 8) {
        Floats r0 = 0, i0 = 0, r1 = 0, i1 = 0;
        for (int k = 0; k < count; k++) {
            Floats a = tapsRe[k], b = tapsIm[k], pi = AT(i + x - k), pq = AT(q + x - k);
            // Inverting V only changes the sign of its two products.
            Floats ai = a * pi, bi = b * pi, aq = a * pq, bq = b * pq;
            r0 += ai - bq; i0 += bi + aq;
            r1 += ai + bq; i1 += bi - aq;
        }
        PUT(re0 + x, r0); PUT(im0 + x, i0); PUT(re1 + x, r1); PUT(im1 + x, i1);
    }
}
KERNEL(void, secam_bell, (const float *i, const float *q, const float *tapsRe, const float *tapsIm, int count,
                          float *re0, float *im0, float *re1, float *im1, int n),
       (i, q, tapsRe, tapsIm, count, re0, im0, re1, im1, n))

INLINE void secam_medians24_body(float *values, float *out) {
    // Batcher's odd-even merge sort of 32 values, the last 8 being infinite.
    for (int p = 1; p < 32; p *= 2) for (int k = p; k >= 1; k /= 2) for (int j = k % p; j + k < 24; j += 2 * k)
        for (int i = j; i < j + k && i + k < 24; i++) {
            if (i / (2 * p) != (i + k) / (2 * p)) continue;
            float *low = values + 16 * i, *high = low + 16 * k;
            for (int half = 0; half < 16; half += 8) {
                Floats a = AT(low + half), b = AT(high + half);
                PUT(low + half, MIN(a, b)); PUT(high + half, MAX(a, b));
            }
        }
    for (int half = 0; half < 16; half += 8) PUT(out + half, (AT(values + 16 * 11 + half) + AT(values + 16 * 12 + half)) / 2);
}
KERNEL(void, secam_medians24, (float *values, float *out), (values, out))

INLINE float secam_stretch_error_body(const float *rows, const float *lines, const float *position, int count, float *square) {
    for (int r = 0; r < count; r++) {
        int i = (int)position[r];
        float f = position[r] - (float)i;
        for (int half = 0; half < 16; half += 8) {
            const float *line = lines + 16 * i + half;
            Floats e = AT(rows + 16 * r + half) - (AT(line) * (1 - f) + AT(line + 16) * f);
            PUT(square + 16 * r + half, e * e);
        }
    }
    float sum = 0;
    for (int c = 0; c < 16; c++) for (int r = 0; r < count; r++) sum += square[16 * r + c];
    return sum;
}
KERNEL(float, secam_stretch_error, (const float *rows, const float *lines, const float *position, int count, float *square),
       (rows, lines, position, count, square))

INLINE void secam_distance_body(const float *a0, const float *b0, const float *a1, const float *b1, const float *a2, const float *b2,
                                float middle, int r, float *scratch, float *out, int n) {
    float *square = scratch + r;
    for (int x = 0; x < n; x += 8) {
        Floats d0 = AT(a0 + x) - AT(b0 + x), d1 = AT(a1 + x) - AT(b1 + x), d2 = AT(a2 + x) - AT(b2 + x);
        PUT(square + x, d0 * d0 + middle * d1 * d1 + d2 * d2);
    }
    for (int x = 0; x < r; x++) scratch[x] = square[0];
    for (int x = n; x < n + r + 16; x++) square[x] = square[n - 1];
    // Adding threes, then every third of these, takes fewer additions.
    if (r == 2) {
        for (int x = 0; x < n; x += 8) PUT(out + x, AT(scratch + x) + AT(scratch + x + 1) + AT(scratch + x + 2) + AT(scratch + x + 3) + AT(scratch + x + 4));
        return;
    }
    for (int x = 0; x < n + 2 * r - 2; x += 8) PUT(scratch + x, AT(scratch + x) + AT(scratch + x + 1) + AT(scratch + x + 2));
    for (int x = 0; x < n; x += 8) {
        Floats sum = AT(scratch + x) + AT(scratch + x + 3) + AT(scratch + x + 6);
        if (r == 7) sum += AT(scratch + x + 9) + AT(scratch + x + 12);
        PUT(out + x, sum);
    }
}
KERNEL(void, secam_distance, (const float *a0, const float *b0, const float *a1, const float *b1, const float *a2, const float *b2,
                              float middle, int r, float *scratch, float *out, int n),
       (a0, b0, a1, b1, a2, b2, middle, r, scratch, out, n))

INLINE void secam_add_alike_body(const float *source, const float *a, float scaleA, float startA, float slopeA,
                                 const float *b, float scaleB, float startB, float slopeB, float *sum, float *weights, int n) {
    const Floats zero = 0;
    for (int x = 0; x < n; x += 8) {
        Floats da = AT(a + x) * scaleA - startA, u = slopeA * MAX(da, zero);
        if (b) {
            Floats db = AT(b + x) * scaleB - startB;
            u += slopeB * MAX(db, zero);
        }
        Floats w = 1 - u / 16;
        w = MAX(w, zero);
        w *= w; w *= w; w *= w; w *= w;
        PUT(sum + x, AT(sum + x) + w * AT(source + x));
        PUT(weights + x, AT(weights + x) + w);
    }
}
KERNEL(void, secam_add_alike, (const float *source, const float *a, float scaleA, float startA, float slopeA,
                               const float *b, float scaleB, float startB, float slopeB, float *sum, float *weights, int n),
       (source, a, scaleA, startA, slopeA, b, scaleB, startB, slopeB, sum, weights, n))

INLINE Ints legal(Floats v) {
    const Floats lowest = 1, highest = 254;
    v = MIN(v, highest);
    return __builtin_convertvector(MAX(v, lowest), Ints);
}

INLINE void secam_compose_body(const float *y0, const float *y1, float yPart, const float *cb0, const float *cb1, float cbPart, float cbScale,
                               const float *cr0, const float *cr1, float crPart, float crScale, float saturation, uint8_t *out, int n) {
    const Floats one = 1, most = saturation;
    for (int x = 0; x < n; x += 8) {
        Floats first = AT(y0 + 2 * x), second = AT(y0 + 2 * x + 8);
        Ints left = legal(first + (AT(y1 + 2 * x) - first) * yPart + 0.5f), right = legal(second + (AT(y1 + 2 * x + 8) - second) * yPart + 0.5f);
        Floats cb = cbScale * (AT(cb0 + x) + (AT(cb1 + x) - AT(cb0 + x)) * cbPart);
        Floats cr = crScale * (AT(cr0 + x) + (AT(cr1 + x) - AT(cr0 + x)) * crPart);
        Floats sizeB = (Floats)((Ints)cb & 0x7fffffff), sizeR = (Floats)((Ints)cr & 0x7fffffff);
        Floats gain = 112 / MAX(sizeB, sizeR);
        gain = MIN(gain, most);
        gain = MAX(gain, one);
        *(Ints *)(out + 4 * x) = __builtin_shufflevector(left, right, 0, 2, 4, 6, 8, 10, 12, 14)
            | legal(128.5f + gain * cb) << 8
            | __builtin_shufflevector(left, right, 1, 3, 5, 7, 9, 11, 13, 15) << 16
            | legal(128.5f + gain * cr) << 24;
    }
}
KERNEL(void, secam_compose, (const float *y0, const float *y1, float yPart, const float *cb0, const float *cb1, float cbPart, float cbScale,
                             const float *cr0, const float *cr1, float crPart, float crScale, float saturation, uint8_t *out, int n),
       (y0, y1, yPart, cb0, cb1, cbPart, cbScale, cr0, cr1, crPart, crScale, saturation, out, n))

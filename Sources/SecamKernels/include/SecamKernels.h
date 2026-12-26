#ifndef SECAM_KERNELS_H
#define SECAM_KERNELS_H

#include <stdint.h>

// The loops where the decoder spends its time, for one line. NEON on Apple Silicon; on Intel, AVX2 if the processor has it, or else SSE.
// All give the same bits: additions are done in the order of the arguments, and never fused with multiplications.
// `n` is a multiple of 8.

#pragma clang assume_nonnull begin

/// out[x] = sum of weights[k] * rows[k * stride + x]
void secam_combine_bytes(const uint8_t *rows, long stride, const float *weights, int count, float *out, int n);
void secam_combine(const float *rows, long stride, const float *weights, int count, float *out, int n);

/// out[x] = sum of taps[k] * in[x + k], reading n + count - 1 samples.
void secam_fir(const float *in, const float *taps, int count, float *out, int n);

/// Filters i + jq, then i - jq, with complex taps: sum of taps[k] * in[x - k], reading from in[1 - count].
void secam_bell(const float *i, const float *q, const float *tapsRe, const float *tapsIm, int count,
                float *re0, float *im0, float *re1, float *im1, int n);

/// Medians of 16 groups of 24 values: values[16 * k + g] is the k-th of group g. Reorders the values.
void secam_medians24(float *values, float *out);

/// Sum over the rows, then over the 16 columns, of the squares of what linear interpolation between lines does not explain.
/// `rows` and `lines` have 16 columns; `square` holds as much as `rows`.
float secam_stretch_error(const float *rows, const float *lines, const float *position, int count, float *square);

/// Squares of the differences between three pairs of rows, the middle one multiplied by `middle`,
/// summed over 2r + 1 samples; the ends are repeated. `r` is 2, 4 or 7. `scratch` holds n + 2r + 16 values.
void secam_distance(const float *a0, const float *b0, const float *a1, const float *b1, const float *a2, const float *b2,
                    float middle, int r, float *scratch, float *out, int n);

/// Adds `source` to `sum` and 1 to `weights`, multiplied by about exp(-u), where
/// u = slopeA * max(0, a * scaleA - startA) + slopeB * max(0, b * scaleB - startB), without the second term if there is no `b`.
void secam_add_alike(const float *source, const float *a, float scaleA, float startA, float slopeA,
                     const float *_Nullable b, float scaleB, float startB, float slopeB, float *sum, float *weights, int n);

/// One row of the picture, Y0 Cb Y1 Cr, from 2n samples of luma and n of each colour, interpolated between two lines.
/// Colours are multiplied by their scale, then by `saturation` or what keeps both within 112.
void secam_compose(const float *y0, const float *y1, float yPart, const float *cb0, const float *cb1, float cbPart, float cbScale,
                   const float *cr0, const float *cr1, float crPart, float crScale, float saturation, uint8_t *out, int n);

#pragma clang assume_nonnull end

#endif

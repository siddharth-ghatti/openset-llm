// ptq1-neon: the PTQ1_0 ternary matmul for ARM CPUs (AArch64 NEON with the dot-product extension: Apple M1 and newer,
// Cortex-A76 / Neoverse N1 and newer). Included by ptq1-avx2.inc on such a build and driven by the same scheduler
// (ptq1a_mul_mat), so it presents the same ptq1a_* functions as the 256-bit x86 kernels.
// On by default on macOS only, where it is what `./serve --cpu` runs (measured on an M2). On other ARM systems it is
// built but off until it has been measured there: GGML_PTQ1_NEON=1 turns it on. GGML_PTQ1_NEON=0 or GGML_PTQ1_FAST=0
// leaves the matmul to the fork's own kernel.
//
// Layout: 2 bits per trit. NEON has no cheap unsigned 16-bit multiply-high and no vpermb, so the base-9 words of
// ptq1-avx2.inc cost 11 instructions per 32 trits here; measured on an M2 (8 threads, weights the size of the 27B)
// that reads 26 GB/s, against 58 GB/s for plain 2-bit fields, with the CPU's memory limit at 62 GB/s. The 2-bit layout
// is 14 % more bytes (the repacked 27B is ~6.3 GiB) and still more than twice as fast, so that is what this uses.
//
// Panels of 4 rows (one q register of int32 sums = 4 rows x 4 k). A panel is kpad / 16 units of 16 bytes, then the
// fp16 scales, 4 per 128-k group. Byte i of unit u belongs to row i / 4, j = i % 4, and its field n (bits 2n, 2n + 1)
// is the trit code {0, 1, 2} of k = 16u + 4n + j. So (v >> 2n) & 3 is a full code vector laid out as SDOT wants it:
// lane l = row l, 4 consecutive k per lane, against 4 activations broadcast to every lane.
//
// Dot product: SDOT (codes 0..2 times int8 activations), int32 sums per 32-k block starting at -sum(q), then the
// per-block float flush (cvt, dx * dy, fma, in block order from 0) of the x86 kernels. Every block sum is an exact
// int32, so the outputs are bit-identical to those kernels and to the scalar reference (tests/kernel_neon.c).
//
// Paths: M = 1  ptq1a_panels: two panels interleaved per call, two int chains each, software prefetch.
//        M >= 2 ptq1a_panels_m: two panels x up to 4 tokens per pass, decoded once per pass. A panel is k bytes
//               (at most 17 KB), so the passes of a longer batch re-read it from L1.
#if defined(__aarch64__) && defined(__ARM_NEON) && defined(__ARM_FEATURE_DOTPROD)
#define PTQ1A_OK 1
#define PTQ1A_NEON 1
#define PTQ1A_VNNI 1
#include <arm_neon.h>
#include "ptq1-os.h"

#define PTQ1A_ROWS 4
#define PTQ1A_UNIT 16                // k per 16-byte unit
#ifndef PTQ1A_NP
#define PTQ1A_NP 2                   // panels interleaved per kernel call
#endif
#ifndef PTQ1A_PF
#define PTQ1A_PF 768                 // prefetch distance (bytes ahead per stream); 0 = none
#endif
#ifndef PTQ1A_NT
#define PTQ1A_NT 4                   // tokens per pass in ptq1a_panels_m
#endif

static int ptq1a_on_cache = -1;
static inline int ptq1a_on(void) {
    if (ptq1a_on_cache < 0) {
        const char * s = getenv("GGML_PTQ1_NEON");
#if defined(__APPLE__)
        int on = s ? atoi(s) != 0 : 1;
#else
        int on = s ? atoi(s) != 0 : 0;
#endif
        const char * f = getenv("GGML_PTQ1_FAST");          // GGML_PTQ1_FAST=0 means the fork's own kernel on every build
        if (f && atoi(f) == 0) on = 0;
        ptq1a_on_cache = on;
    }
    return ptq1a_on_cache;
}

static void ptq1a_init_entry(ptq1p_entry * e, const void * src, int64_t rows, int64_t k) {
    e->src = src; e->rows = rows; e->k = k; e->nsb = 0; e->n36 = 0;
    e->kpad = (k + PTQ1P_KPAD - 1) / PTQ1P_KPAD * PTQ1P_KPAD;
    e->npanel = (rows + PTQ1A_ROWS - 1) / PTQ1A_ROWS;
    e->nck = e->kpad / PTQ1A_UNIT;
    e->ngp = (e->kpad + 127) / 128;
    e->panel_stride = (e->nck * 16 + e->ngp * PTQ1A_ROWS * 2 + 63) / 64 * 64;
}
static inline int64_t ptq1a_data_bytes(const ptq1p_entry * e) { return e->nck * 16; }

// codes: PTQ1A_ROWS rows of kpad trits {0,1,2} (row stride kpad) -> the panel's units at dst
static void ptq1a_pack_codes(const uint8_t * codes, int64_t kpad, uint8_t * dst) {
    for (int64_t u = 0; u < kpad / PTQ1A_UNIT; ++u)
        for (int i = 0; i < 16; ++i) {
            const uint8_t * row = codes + (i / 4) * kpad + u * PTQ1A_UNIT + (i % 4);
            dst[u * 16 + i] = (uint8_t) (row[0] | row[4] << 2 | row[8] << 4 | row[12] << 6);
        }
}

static void ptq1a_repack_panels(ptq1p_entry * e, int64_t p0, int64_t p1) {
    const int64_t nb = e->k / 128;
    uint8_t * codes = malloc((size_t) (PTQ1A_ROWS * e->kpad));
    for (int64_t p = p0; p < p1; ++p) {
        memset(codes, 1, (size_t) (PTQ1A_ROWS * e->kpad));             // trit 1 == weight 0
        uint8_t * dst = e->packed + p * e->panel_stride;
        ggml_half * sc = (ggml_half *) (dst + ptq1a_data_bytes(e));
        memset(sc, 0, (size_t) (e->ngp * PTQ1A_ROWS * 2));
        for (int r = 0; r < PTQ1A_ROWS; ++r) {
            const int64_t row = p * PTQ1A_ROWS + r;
            if (row >= e->rows) continue;
            const block_ptq1_0 * src = (const block_ptq1_0 *) e->src + row * nb;
            for (int64_t b = 0; b < nb; ++b) {
                ptq1f_unpack_block(src + b, codes + r * e->kpad + b * 128);
                sc[b * PTQ1A_ROWS + r] = src[b].d;
            }
        }
        ptq1a_pack_codes(codes, e->kpad, dst);
    }
    free(codes);
}

// The Q8_0 quantizer of ptq1p_quantize_col_part_kp in NEON: same q, same -sum(q), same fp16-rounded d per block.
// vrndaq_f32 rounds half away from zero, which is roundf.
static void ptq1a_quantize_part(const float * x, int64_t k, int64_t kpad, uint8_t * out, int64_t b0, int64_t b1, int neg_asum) {
    int8_t * q = (int8_t *) out;
    float * dy = (float *) (out + kpad);
    int32_t * asum = (int32_t *) (dy + kpad / 32);
    if (b0 == 0) {
        memset(q + k, 0, (size_t) (kpad - k));
        for (int64_t b = k / 32; b < kpad / 32; ++b) { dy[b] = 0.0f; asum[b] = 0; }
    }
    for (int64_t b = b0; b < b1; ++b) {
        float32x4_t xv[8], am = vdupq_n_f32(0.0f);
        for (int h = 0; h < 8; ++h) { xv[h] = vld1q_f32(x + b * 32 + 4 * h); am = vmaxq_f32(am, vabsq_f32(xv[h])); }
        const float amax = vmaxvq_f32(am);
        const float d = amax / ((1 << 7) - 1);
        const float id = d ? 1.0f / d : 0.0f;
        int32x4_t qi[8], sv = vdupq_n_s32(0);
        for (int h = 0; h < 8; ++h) { qi[h] = vcvtq_s32_f32(vrndaq_f32(vmulq_n_f32(xv[h], id))); sv = vaddq_s32(sv, qi[h]); }
        for (int h = 0; h < 2; ++h) {
            const int16x8_t lo = vcombine_s16(vqmovn_s32(qi[4 * h]), vqmovn_s32(qi[4 * h + 1]));
            const int16x8_t hi = vcombine_s16(vqmovn_s32(qi[4 * h + 2]), vqmovn_s32(qi[4 * h + 3]));
            vst1q_s8(q + b * 32 + 16 * h, vcombine_s8(vqmovn_s16(lo), vqmovn_s16(hi)));
        }
        const int s = vaddvq_s32(sv);
        dy[b] = GGML_CPU_FP16_TO_FP32(GGML_CPU_FP32_TO_FP16(d));
        asum[b] = neg_asum ? -s : s;
    }
}

#define PTQ1A_Q4(p)     vreinterpretq_s8_s32(vld1q_dup_s32((const int32_t *) (p)))       // 4 activations to every lane
#define PTQ1A_DX(sc, g) vcvt_f32_f16(vreinterpret_f16_u16(vld1_u16((const uint16_t *) (sc) + (g) * PTQ1A_ROWS)))
#define PTQ1A_DECODE(v, c0, c1, c2, c3) do {                                                                       \
        (c0) = vreinterpretq_s8_u8(vandq_u8((v), m3));                 (c1) = vreinterpretq_s8_u8(vandq_u8(vshrq_n_u8((v), 2), m3)); \
        (c2) = vreinterpretq_s8_u8(vandq_u8(vshrq_n_u8((v), 4), m3)); (c3) = vreinterpretq_s8_u8(vshrq_n_u8((v), 6));               \
    } while (0)

static inline void ptq1a_store(float * dst, int64_t row0, int64_t rows, float32x4_t v) {
    const int64_t nr = rows - row0 < PTQ1A_ROWS ? rows - row0 : PTQ1A_ROWS;
    if (nr == PTQ1A_ROWS) vst1q_f32(dst + row0, v);
    else if (nr > 0) { float tmp[4]; vst1q_f32(tmp, v); memcpy(dst + row0, tmp, (size_t) nr * 4); }
}

// M = 1: NP panels (panel, panel + stride) x one token, each panel 2 int chains. Per panel per 32-k block:
// 2 loads, 6 decode, 8 dot, 3 flush instructions; int sums exact, flush in block order.
static inline __attribute__((always_inline)) void ptq1a_panel_np(
        const ptq1p_entry * e, const uint8_t * panel, const uint8_t * acts, const int NP, const int PF, float * dst, int64_t row0) {
    const int64_t kpad = e->kpad;
    const int8_t * q = (const int8_t *) acts; const float * dy = (const float *) (acts + kpad); const int32_t * as = (const int32_t *) (dy + kpad / 32);
    const uint8x16_t m3 = vdupq_n_u8(3);
    const uint8_t * P[PTQ1A_NP]; const ggml_half * sc[PTQ1A_NP];
    float32x4_t accf[PTQ1A_NP], dxv[PTQ1A_NP];
    for (int p = 0; p < NP; ++p) {
        P[p] = panel + p * e->panel_stride; sc[p] = (const ggml_half *) (P[p] + ptq1a_data_bytes(e));
        accf[p] = vdupq_n_f32(0.0f); dxv[p] = accf[p];
    }
    for (int64_t b = 0; b < kpad / 32; ++b) {
        int32x4_t a0[PTQ1A_NP], a1[PTQ1A_NP];
        for (int p = 0; p < NP; ++p) {
            if ((b & 3) == 0) dxv[p] = PTQ1A_DX(sc[p], b >> 2);
            a0[p] = vdupq_n_s32(as[b]); a1[p] = vdupq_n_s32(0);
        }
#pragma GCC unroll 2
        for (int h = 0; h < 2; ++h) {
            const int64_t u = b * 2 + h;
            const int8x16_t q0 = PTQ1A_Q4(q + u * 16), q1 = PTQ1A_Q4(q + u * 16 + 4), q2 = PTQ1A_Q4(q + u * 16 + 8), q3 = PTQ1A_Q4(q + u * 16 + 12);
            for (int p = 0; p < NP; ++p) {
                if (PF) __builtin_prefetch(P[p] + u * 16 + PF);
                const uint8x16_t v = vld1q_u8(P[p] + u * 16);
                int8x16_t c0, c1, c2, c3;
                PTQ1A_DECODE(v, c0, c1, c2, c3);
                a0[p] = vdotq_s32(a0[p], c0, q0); a1[p] = vdotq_s32(a1[p], c1, q1);
                a0[p] = vdotq_s32(a0[p], c2, q2); a1[p] = vdotq_s32(a1[p], c3, q3);
            }
        }
        const float32x4_t dyv = vdupq_n_f32(dy[b]);
        for (int p = 0; p < NP; ++p) accf[p] = vfmaq_f32(accf[p], vcvtq_f32_s32(vaddq_s32(a0[p], a1[p])), vmulq_f32(dxv[p], dyv));
    }
    for (int p = 0; p < NP; ++p) ptq1a_store(dst, row0 + p * PTQ1A_ROWS, e->rows, accf[p]);
}
// panels [p0, p1) in groups of PTQ1A_NP, the rest one at a time
static void ptq1a_panels(const ptq1p_entry * e, const uint8_t * acts, float * dst, int64_t p0, int64_t p1) {
    int64_t p = p0;
    for (; p + PTQ1A_NP <= p1; p += PTQ1A_NP) ptq1a_panel_np(e, e->packed + p * e->panel_stride, acts, PTQ1A_NP, PTQ1A_PF, dst, p * PTQ1A_ROWS);
    for (; p < p1; ++p) ptq1a_panel_np(e, e->packed + p * e->panel_stride, acts, 1, PTQ1A_PF, dst, p * PTQ1A_ROWS);
}

// M >= 2: NP panels x NT <= 4 tokens. Each unit is decoded once and every token adds its four dots to one int
// accumulator per panel. Same exact int32 block sums and the same per-block flush as the M = 1 kernel.
static inline __attribute__((always_inline)) void ptq1a_panel_nt(
        const ptq1p_entry * e, const uint8_t * panel, const uint8_t * acts, size_t cb, const int NP, const int NT, const int PF, float * dst, int64_t ld, int64_t row0) {
    const int64_t kpad = e->kpad;
    const int8_t * q[PTQ1A_NT]; const float * dy[PTQ1A_NT]; const int32_t * as[PTQ1A_NT];
    for (int t = 0; t < NT; ++t) {
        const uint8_t * base = acts + (size_t) t * cb;
        q[t] = (const int8_t *) base; dy[t] = (const float *) (base + kpad); as[t] = (const int32_t *) (dy[t] + kpad / 32);
    }
    const uint8x16_t m3 = vdupq_n_u8(3);
    const uint8_t * P[PTQ1A_NP]; const ggml_half * sc[PTQ1A_NP];
    float32x4_t accf[PTQ1A_NP][PTQ1A_NT], dxv[PTQ1A_NP];
    for (int p = 0; p < NP; ++p) {
        P[p] = panel + p * e->panel_stride; sc[p] = (const ggml_half *) (P[p] + ptq1a_data_bytes(e));
        dxv[p] = vdupq_n_f32(0.0f);
        for (int t = 0; t < NT; ++t) accf[p][t] = vdupq_n_f32(0.0f);
    }
    for (int64_t b = 0; b < kpad / 32; ++b) {
        int32x4_t acc[PTQ1A_NP][PTQ1A_NT];
        for (int p = 0; p < NP; ++p) {
            if ((b & 3) == 0) dxv[p] = PTQ1A_DX(sc[p], b >> 2);
            for (int t = 0; t < NT; ++t) acc[p][t] = vdupq_n_s32(as[t][b]);
        }
#pragma GCC unroll 2
        for (int h = 0; h < 2; ++h) {
            const int64_t u = b * 2 + h;
            int8x16_t c[PTQ1A_NP][4];
            for (int p = 0; p < NP; ++p) {
                if (PF) __builtin_prefetch(P[p] + u * 16 + PF);
                const uint8x16_t v = vld1q_u8(P[p] + u * 16);
                PTQ1A_DECODE(v, c[p][0], c[p][1], c[p][2], c[p][3]);
            }
            for (int t = 0; t < NT; ++t) {
                const int8_t * qq = q[t] + u * 16;
                const int8x16_t q0 = PTQ1A_Q4(qq), q1 = PTQ1A_Q4(qq + 4), q2 = PTQ1A_Q4(qq + 8), q3 = PTQ1A_Q4(qq + 12);
                for (int p = 0; p < NP; ++p)
                    acc[p][t] = vdotq_s32(vdotq_s32(vdotq_s32(vdotq_s32(acc[p][t], c[p][0], q0), c[p][1], q1), c[p][2], q2), c[p][3], q3);
            }
        }
        for (int t = 0; t < NT; ++t) {
            const float32x4_t dyv = vdupq_n_f32(dy[t][b]);
            for (int p = 0; p < NP; ++p) accf[p][t] = vfmaq_f32(accf[p][t], vcvtq_f32_s32(acc[p][t]), vmulq_f32(dxv[p], dyv));
        }
    }
    for (int p = 0; p < NP; ++p) for (int t = 0; t < NT; ++t) ptq1a_store(dst + t * ld, row0 + p * PTQ1A_ROWS, e->rows, accf[p][t]);
}
#define PTQ1A_NT_CALL(NP_) switch (m - t0 < PTQ1A_NT ? (int) (m - t0) : PTQ1A_NT) {                              \
        case 1:  ptq1a_panel_nt(e, panel, a, cb, NP_, 1, PTQ1A_PF, d, ld, p * PTQ1A_ROWS); break;              \
        case 2:  ptq1a_panel_nt(e, panel, a, cb, NP_, 2, PTQ1A_PF, d, ld, p * PTQ1A_ROWS); break;              \
        case 3:  ptq1a_panel_nt(e, panel, a, cb, NP_, 3, PTQ1A_PF, d, ld, p * PTQ1A_ROWS); break;              \
        default: ptq1a_panel_nt(e, panel, a, cb, NP_, PTQ1A_NT, PTQ1A_PF, d, ld, p * PTQ1A_ROWS); break; }
// panels [p0, p1) x m tokens in passes of up to PTQ1A_NT tokens
static void ptq1a_panels_m(const ptq1p_entry * e, const uint8_t * acts, size_t cb, int64_t m, int64_t p0, int64_t p1, float * dst, int64_t ld) {
    int64_t p = p0;
    for (; p + PTQ1A_NP <= p1; p += PTQ1A_NP) {
        const uint8_t * panel = e->packed + p * e->panel_stride;
        for (int64_t t0 = 0; t0 < m; t0 += PTQ1A_NT) { const uint8_t * a = acts + (size_t) t0 * cb; float * d = dst + t0 * ld; PTQ1A_NT_CALL(PTQ1A_NP) }
    }
    for (; p < p1; ++p) {
        const uint8_t * panel = e->packed + p * e->panel_stride;
        for (int64_t t0 = 0; t0 < m; t0 += PTQ1A_NT) { const uint8_t * a = acts + (size_t) t0 * cb; float * d = dst + t0 * ld; PTQ1A_NT_CALL(1) }
    }
}
// every batch size goes through the in-register kernel here (a panel stays in L1 across the passes of a long batch)
static void ptq1a_gemm(const ptq1p_entry * e, const uint8_t * acts, size_t cb, int64_t m, int64_t p0, int64_t p1, float * dst, int64_t ld) {
    ptq1a_panels_m(e, acts, cb, m, p0, p1, dst, ld);
}
#else
#define PTQ1A_OK 0
#endif

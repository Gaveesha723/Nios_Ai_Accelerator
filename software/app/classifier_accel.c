/* classifier_accel.c - Nios V/g digit classifier: CPU vs hardware accelerator.
 *
 * For every 8x8 image typed into the JTAG UART terminal it:
 *   1. VERIFIES the accelerator against the C reference: all 64 Dense 1 raw
 *      sums, all 64 hidden values, all 10 Dense 2 scores and the digit
 *      ("raw equality first", Report 1 section 13);
 *   2. TIMES 100 back-to-back inferences of each implementation and divides,
 *      so the ~115-tick timer overhead does not distort short intervals
 *      (plan section 5):
 *        - CPU baseline : same C loop as classifier.c's predict_digit, -O2
 *        - CPU tuned    : Method A (4 neurons per pass, x8 unrolled)
 *        - Accelerator  : write 16 image words + START + poll + read digit
 *      and reports speedups against BOTH software versions.  The honest
 *      headline is accelerator vs. the best software (plan section 5).
 *
 * At start-up it also checks the 10 built-in sample images.
 *
 * classifier.c is left unchanged as the frozen baseline (Report 1, step 1).
 * Select which program is built with the CMake option DIGIT_ACCEL_APP.
 *
 * Host check without hardware (baseline vs tuned C only):
 *   gcc -O2 -DDIGIT_HOST_TEST classifier_accel.c -o host && ./host
 */
#include <stdint.h>
#include <stdio.h>
#include "digit_model.h"
#include "digit_samples.h"

#define TIMING_RUNS 100

#define NOINLINE __attribute__((noinline))

/* ------------------------------------------------------------------------ */
/* Shared pieces                                                             */
/* ------------------------------------------------------------------------ */
static inline uint8_t activation(int32_t acc)
{
    if (acc <= 0)
        return 0;                                    /* ReLU */
    int32_t scaled = (acc + (1 << (DIGIT_HIDDEN_SHIFT - 1))) >> DIGIT_HIDDEN_SHIFT;
    return (uint8_t)(scaled > 255 ? 255 : scaled);
}

/* ------------------------------------------------------------------------ */
/* 1. CPU baseline: the same arithmetic and loop structure as predict_digit  */
/*    in classifier.c (without its timestamps).                              */
/* ------------------------------------------------------------------------ */
static NOINLINE int predict_baseline(const uint8_t pixels[DIGIT_PIXELS])
{
    uint8_t hidden[DIGIT_HIDDEN];
    for (int n = 0; n < DIGIT_HIDDEN; ++n) {
        int32_t acc = digit_b1[n];
        const int8_t *weights = &digit_w1[n * DIGIT_PIXELS];
        for (int i = 0; i < DIGIT_PIXELS; ++i)
            acc += (int32_t)pixels[i] * (int32_t)weights[i];
        hidden[n] = activation(acc);
    }
    int best = 0;
    int32_t best_score = INT32_MIN;
    for (int n = 0; n < DIGIT_CLASSES; ++n) {
        int32_t score = digit_b2[n];
        const int8_t *weights = &digit_w2[n * DIGIT_HIDDEN];
        for (int i = 0; i < DIGIT_HIDDEN; ++i)
            score += (int32_t)hidden[i] * (int32_t)weights[i];
        if (score > best_score) {
            best_score = score;
            best = n;
        }
    }
    return best;
}

/* Reference with every intermediate value kept, for verification only. */
typedef struct {
    int32_t z[DIGIT_HIDDEN + DIGIT_CLASSES];   /* z1[0..63] then z2[0..9] */
    uint8_t hidden[DIGIT_HIDDEN];
    int     digit;
} reference_trace;

static void predict_reference(const uint8_t pixels[DIGIT_PIXELS], reference_trace *t)
{
    for (int n = 0; n < DIGIT_HIDDEN; ++n) {
        int32_t acc = digit_b1[n];
        for (int i = 0; i < DIGIT_PIXELS; ++i)
            acc += (int32_t)pixels[i] * (int32_t)digit_w1[n * DIGIT_PIXELS + i];
        t->z[n] = acc;
        t->hidden[n] = activation(acc);
    }
    t->digit = 0;
    int32_t best_score = INT32_MIN;
    for (int n = 0; n < DIGIT_CLASSES; ++n) {
        int32_t score = digit_b2[n];
        for (int i = 0; i < DIGIT_HIDDEN; ++i)
            score += (int32_t)t->hidden[i] * (int32_t)digit_w2[n * DIGIT_HIDDEN + i];
        t->z[DIGIT_HIDDEN + n] = score;
        if (score > best_score) {
            best_score = score;
            t->digit = n;
        }
    }
}

/* ------------------------------------------------------------------------ */
/* 2. Method A: tuned software.                                              */
/*    - 4 neurons per pass: each input byte is loaded once and used 4 times  */
/*      (Dense 1 pixel loads drop from 4,096 to 1,024).                      */
/*    - inner loop unrolled x8 with immediate offsets: pointer updates and   */
/*      the branch are paid once per 8 inputs instead of once per input.     */
/*    Same integer arithmetic, so results are bit-identical.                 */
/* ------------------------------------------------------------------------ */
/* GCC's first scheduling pass hoists all 32 weight loads of the unrolled
 * body and runs out of registers (about 39 spills per 32 terms on RV32).
 * Disabling only that pass for these two helpers gives a spill-free loop:
 * 107 instructions per 32 multiply-adds, vs 7 per term in the baseline.
 * The baseline itself is still compiled with plain -O2. */
#if defined(__GNUC__) && !defined(__clang__)
#define TUNED_LOOP __attribute__((noinline, optimize("no-schedule-insns")))
#else
#define TUNED_LOOP __attribute__((noinline))
#endif

#define TERM4(j)                                     \
    do {                                             \
        int32_t xv = x[j];                           \
        a0 += xv * w0[j];                            \
        a1 += xv * w1[j];                            \
        a2 += xv * w2[j];                            \
        a3 += xv * w3[j];                            \
    } while (0)

#define TERM2(j)                                     \
    do {                                             \
        int32_t xv = x[j];                           \
        a0 += xv * w0[j];                            \
        a1 += xv * w1[j];                            \
    } while (0)

/* out[k] = bias[k] + sum_i x[i] * w[k*64 + i]  for k = 0..3 */
static TUNED_LOOP void dot64_x4(const uint8_t *x, const int8_t *w,
                            const int32_t *bias, int32_t out[4])
{
    const int8_t *w0 = w, *w1 = w + 64, *w2 = w + 128, *w3 = w + 192;
    int32_t a0 = bias[0], a1 = bias[1], a2 = bias[2], a3 = bias[3];
    for (int i = 0; i < 64; i += 8) {
        TERM4(0); TERM4(1); TERM4(2); TERM4(3);
        TERM4(4); TERM4(5); TERM4(6); TERM4(7);
        x += 8; w0 += 8; w1 += 8; w2 += 8; w3 += 8;
    }
    out[0] = a0; out[1] = a1; out[2] = a2; out[3] = a3;
}

/* out[k] = bias[k] + sum_i x[i] * w[k*64 + i]  for k = 0..1 */
static TUNED_LOOP void dot64_x2(const uint8_t *x, const int8_t *w,
                            const int32_t *bias, int32_t out[2])
{
    const int8_t *w0 = w, *w1 = w + 64;
    int32_t a0 = bias[0], a1 = bias[1];
    for (int i = 0; i < 64; i += 8) {
        TERM2(0); TERM2(1); TERM2(2); TERM2(3);
        TERM2(4); TERM2(5); TERM2(6); TERM2(7);
        x += 8; w0 += 8; w1 += 8;
    }
    out[0] = a0; out[1] = a1;
}

static NOINLINE int predict_tuned(const uint8_t pixels[DIGIT_PIXELS])
{
    uint8_t hidden[DIGIT_HIDDEN];
    int32_t acc[4];

    /* Dense 1: 16 passes of 4 neurons */
    for (int n = 0; n < DIGIT_HIDDEN; n += 4) {
        dot64_x4(pixels, &digit_w1[n * DIGIT_PIXELS], &digit_b1[n], acc);
        hidden[n]     = activation(acc[0]);
        hidden[n + 1] = activation(acc[1]);
        hidden[n + 2] = activation(acc[2]);
        hidden[n + 3] = activation(acc[3]);
    }

    /* Dense 2: 10 neurons = 4 + 4 + 2, argmax with the same tie rule */
    int32_t score[DIGIT_CLASSES];
    dot64_x4(hidden, &digit_w2[0 * DIGIT_HIDDEN], &digit_b2[0], &score[0]);
    dot64_x4(hidden, &digit_w2[4 * DIGIT_HIDDEN], &digit_b2[4], &score[4]);
    dot64_x2(hidden, &digit_w2[8 * DIGIT_HIDDEN], &digit_b2[8], &score[8]);

    int best = 0;
    for (int n = 1; n < DIGIT_CLASSES; ++n)
        if (score[n] > score[best])
            best = n;                       /* first maximum wins, as in C ref */
    return best;
}

#if (DIGIT_PIXELS != 64) || (DIGIT_HIDDEN != 64) || (DIGIT_CLASSES != 10)
#error "predict_tuned and the accelerator are written for a 64-64-10 network"
#endif

/* ======================================================================== */
#ifdef DIGIT_HOST_TEST
/* Host-only self-check: baseline == tuned == reference on many images.     */
/* ======================================================================== */
#include <stdlib.h>

int main(void)
{
    uint8_t img[DIGIT_PIXELS];
    unsigned mismatches = 0, correct = 0;
    reference_trace t;
    for (int d = 0; d < DIGIT_CLASSES; ++d) {
        const uint8_t *s = &digit_test_images[d * DIGIT_PIXELS];
        predict_reference(s, &t);
        int b = predict_baseline(s), u = predict_tuned(s);
        printf("sample %d: baseline=%d tuned=%d reference=%d\n", d, b, u, t.digit);
        mismatches += (b != u) + (b != t.digit);
        correct += (u == d);
    }
    srand(12345);
    for (int r = 0; r < 200000; ++r) {
        unsigned max = (r & 1) ? 16u : 255u;   /* classifier range and full byte range */
        for (int i = 0; i < DIGIT_PIXELS; ++i)
            img[i] = (uint8_t)(rand() % (max + 1));
        predict_reference(img, &t);
        int b = predict_baseline(img), u = predict_tuned(img);
        mismatches += (b != u) + (b != t.digit);
    }
    printf("samples correct: %u/10; random images: 200000; mismatches: %u\n",
           correct, mismatches);
    puts(mismatches == 0 ? "HOST TEST PASS" : "HOST TEST FAIL");
    return mismatches != 0;
}

#else
/* ======================================================================== */
/* Nios V program                                                            */
/* ======================================================================== */
#include "system.h"
#include "sys/alt_timestamp.h"
#include "nios_ai_accel.h"

static volatile int result_sink;        /* keeps timed loops from being removed */
static uint32_t timer_hz;

static uint32_t now(void)
{
    __asm__ volatile ("" ::: "memory");
    uint32_t t = (uint32_t)alt_timestamp();
    __asm__ volatile ("" ::: "memory");
    return t;
}

/* Integer-only printing helpers (no floating-point printf needed). */
static void print_cycles(const char *label, uint32_t cycles)
{
    uint64_t ns = ((uint64_t)cycles * UINT64_C(1000000000)) / timer_hz;
    printf("  %-44s %7lu cycles  %5lu.%03lu us\n", label, (unsigned long)cycles,
           (unsigned long)(ns / 1000), (unsigned long)(ns % 1000));
}

static void print_ratio(const char *label, uint32_t num, uint32_t den)
{
    if (den == 0) den = 1;
    uint32_t x100 = (uint32_t)(((uint64_t)num * 100u + den / 2) / den);
    printf("  %-44s %5lu.%02lu x\n", label,
           (unsigned long)(x100 / 100), (unsigned long)(x100 % 100));
}

/* Compare every intermediate value; print the first few differences. */
static unsigned verify_accelerator(const uint8_t img[DIGIT_PIXELS], int quiet)
{
    reference_trace t;
    predict_reference(img, &t);
    int hw_digit = accel_classify(img);

    unsigned bad_z = 0, bad_h = 0, shown = 0;
    for (unsigned k = 0; k < DIGIT_HIDDEN + DIGIT_CLASSES; ++k) {
        int32_t z = accel_z(k);
        if (z != t.z[k]) {
            ++bad_z;
            if (shown++ < 4)
                printf("    z[%u]: accelerator %ld, C %ld\n", k, (long)z, (long)t.z[k]);
        }
    }
    for (unsigned i = 0; i < DIGIT_HIDDEN; ++i) {
        uint8_t h = accel_hidden(i);
        if (h != t.hidden[i]) {
            ++bad_h;
            if (shown++ < 8)
                printf("    hidden[%u]: accelerator %u, C %u\n", i, h, t.hidden[i]);
        }
    }
    unsigned errors = bad_z + bad_h + (hw_digit != t.digit);
    if (!quiet || errors) {
        printf("  Verification: digit C=%d accel=%d | raw sums %u/74 | hidden %u/64 -> %s\n",
               t.digit, hw_digit, 74 - bad_z, 64 - bad_h, errors ? "FAIL" : "PASS");
    }
    return errors;
}

static void benchmark(const uint8_t img[DIGIT_PIXELS])
{
    uint32_t t0, t1;
    int sink = 0;

    t0 = now();
    for (unsigned r = 0; r < TIMING_RUNS; ++r)
        sink += predict_baseline(img);
    t1 = now();
    uint32_t base = (t1 - t0) / TIMING_RUNS;

    t0 = now();
    for (unsigned r = 0; r < TIMING_RUNS; ++r)
        sink += predict_tuned(img);
    t1 = now();
    uint32_t tuned = (t1 - t0) / TIMING_RUNS;

    t0 = now();
    for (unsigned r = 0; r < TIMING_RUNS; ++r)
        sink += accel_classify(img);              /* 16 writes + START + poll */
    t1 = now();
    uint32_t accel = (t1 - t0) / TIMING_RUNS;

    t0 = now();
    for (unsigned r = 0; r < TIMING_RUNS; ++r)
        sink += accel_run();                      /* image already loaded */
    t1 = now();
    uint32_t accel_run_only = (t1 - t0) / TIMING_RUNS;

    uint32_t hw = accel_cycles();
    result_sink = sink;

    printf("  Mean of %u runs each (1 tick = 1 CPU clock at %lu Hz):\n",
           TIMING_RUNS, (unsigned long)timer_hz);
    print_cycles("CPU baseline (classifier.c loop, -O2)", base);
    print_cycles("CPU tuned (Method A)", tuned);
    print_cycles("Accelerator: write image + START + poll", accel);
    print_cycles("Accelerator: START + poll only", accel_run_only);
    print_cycles("Accelerator hardware START->DONE (CYCLES)", hw);
    print_ratio("Speedup vs CPU baseline", base, accel);
    print_ratio("Speedup vs CPU tuned (headline)", tuned, accel);
    print_ratio("Method A vs baseline", base, tuned);
}

/* Read one 8x8 image as 64 numbers 0..16 (same parser as classifier.c). */
static int read_image(uint8_t image[DIGIT_PIXELS])
{
    unsigned count = 0, value = 0;
    int reading_number = 0, bad_input = 0;
    while (count < DIGIT_PIXELS) {
        int ch = getchar();
        if (ch == EOF) {
            clearerr(stdin);
            continue;
        }
        if (ch >= '0' && ch <= '9') {
            reading_number = 1;
            value = value <= 16 ? value * 10 + (unsigned)(ch - '0') : 17;
        } else if (ch == ',' || ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') {
            if (reading_number) {
                if (value > 16)
                    bad_input = 1;
                image[count++] = (uint8_t)(value <= 16 ? value : 0);
                value = 0;
                reading_number = 0;
            }
        } else {
            bad_input = 1;
        }
    }
    return bad_input ? 0 : 1;
}

int main(void)
{
    uint8_t image[DIGIT_PIXELS];

    puts("Nios V/g digit classifier: CPU vs nios_ai_accel");
    if (alt_timestamp_start() < 0) {
        puts("Error: HAL timestamp timer could not start.");
        return 1;
    }
    timer_hz = (uint32_t)alt_timestamp_freq();
    printf("CPU %lu Hz, timestamp %lu Hz.\n",
           (unsigned long)ALT_CPU_FREQ, (unsigned long)timer_hz);

    unsigned lanes = accel_lanes();
    if (lanes == 0) {
        printf("Error: no accelerator at 0x%08lx (INFO = 0x%08lx).\n",
               (unsigned long)NIOS_AI_ACCEL_0_BASE, (unsigned long)ACCEL_REG(ACCEL_INFO));
        puts("Program the FPGA with the bitstream that contains nios_ai_accel_0.");
        return 1;
    }
    printf("Accelerator found at 0x%08lx with P = %u lanes.\n",
           (unsigned long)NIOS_AI_ACCEL_0_BASE, lanes);

    /* Start-up self-test on the 10 built-in samples. */
    unsigned failures = 0;
    for (int d = 0; d < DIGIT_CLASSES; ++d)
        failures += verify_accelerator(&digit_test_images[d * DIGIT_PIXELS], 1) != 0;
    printf("Self-test on 10 built-in samples: %s (%u failing)\n",
           failures ? "FAIL" : "PASS", failures);
    puts("Benchmark on built-in sample 0:");
    benchmark(&digit_test_images[0]);

    for (;;) {
        puts("\nEnter 64 pixels (0..16), separated by commas or spaces:");
        if (!read_image(image)) {
            puts("Invalid image. Each of the 64 pixels must be from 0 to 16.");
            continue;
        }
        printf("Predicted digit (accelerator): %d\n", accel_classify(image));
        verify_accelerator(image, 0);
        benchmark(image);
    }
    return 0;
}
#endif

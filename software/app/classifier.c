/* Nios V/g CPU-only digit classifier; receives images via JTAG UART stdin. */
#include <stdint.h>
#include <stdio.h>
#include "digit_model.h"
#ifdef DIGIT_HOST_TEST
#include "digit_samples.h"
#endif


/* Stage diagnostic v2 (2026-11-19):
 * - Keep the fused implementation and its existing two-section measurements.
 * - Add a diagnostic with four separately timed loops: Dense 1, activation,
 *   Dense 2, and argmax. Dense 1 writes an int32_t intermediate buffer;
 *   Dense 2 writes scores. These extra memory operations and timestamps mean
 *   split timings are NOT an exact decomposition of the fused implementation.
 * - Check all split intermediate results against a separate fused reference
 *   AFTER measurement. Compare every split prediction to the fused prediction.
 * - Per image: eleven fused inferences, then eleven split inferences, then
 *   one untimed reference validation. No terminal printing during these runs.
 *
 * Original profiling additions:
 * - Existing HAL timestamp timer; no new hardware or BSP settings.
 * - Three snapshots around the original, fused inference loops.
 * - One first run and ten immediate repeat runs per entered image.
 * - Integer-only reporting after all measurements; interrupts remain enabled.
 * - Raw timings include measurement overhead and any interrupt servicing.
 * - Only the low 32 timestamp bits are used: EACH inference must take less
 *   than 2^32 / timestamp_hz seconds (85.90 seconds at 50 MHz).
 * - Set DIGIT_PROFILE=0 to recover the original interactive behavior.
 *   DIGIT_HOST_TEST and DIGIT_STOP_ON_EOF default to profiling disabled,
 *   so the existing Colab/host checks do not require Nios HAL headers.
 */
#ifndef DIGIT_PROFILE
#if defined(DIGIT_HOST_TEST) || defined(DIGIT_STOP_ON_EOF)
#define DIGIT_PROFILE 0
#else
#define DIGIT_PROFILE 1
#endif
#endif

#if DIGIT_PROFILE && defined(DIGIT_HOST_TEST)
#error "Use DIGIT_PROFILE=0 for the built-in host sample check."
#endif

#if DIGIT_PROFILE
#include "system.h"
#include "sys/alt_timestamp.h"

#define PROFILE_REPEAT_RUNS 10

typedef struct {
    uint32_t layer1;  /* Dense 1 + ReLU + rounding/saturation. */
    uint32_t layer2;  /* Dense 2 + best-score selection. */
    uint32_t total;   /* Sum of the two instrumented intervals. */
} profile_counts;

static profile_counts last_profile;
static uint32_t profile_hz;
static uint32_t profile_read_overhead;

/* GNU compiler barriers keep image/hidden memory accesses inside the
 * measurement boundaries. They generate no RISC-V fence instruction.
 * The result operand at the last boundary also requires 'best' to be ready.
 */
#define PROFILE_MEMORY_BARRIER() __asm__ volatile ("" ::: "memory")
#define PROFILE_USE_RESULT(x) __asm__ volatile ("" : : "r" (x) : "memory")
#define PROFILE_NOINLINE __attribute__((noinline))

static uint32_t profile_now(void)
{
    PROFILE_MEMORY_BARRIER();
    uint32_t ticks = (uint32_t)alt_timestamp();
    PROFILE_MEMORY_BARRIER();
    return ticks;
}

static int profile_init(void)
{
    if (alt_timestamp_start() < 0) {
        puts("Profiling error: HAL timestamp timer could not start.");
        return 0;
    }
    profile_hz = (uint32_t)alt_timestamp_freq();
    if (profile_hz == 0) {
        puts("Profiling error: timestamp frequency is zero.");
        return 0;
    }
    profile_read_overhead = UINT32_MAX;
    for (unsigned i = 0; i < 32; ++i) {
        uint32_t a = profile_now();
        uint32_t b = profile_now();
        uint32_t delta = b - a;
        if (delta < profile_read_overhead)
            profile_read_overhead = delta;
    }
    if (profile_read_overhead == 0) {
        puts("Profiling error: timestamp did not advance at cycle resolution.");
        return 0;
    }
    printf("CPU: %lu Hz; timestamp: %lu Hz.\n",
           (unsigned long)ALT_CPU_FREQ, (unsigned long)profile_hz);
    if (profile_hz == (uint32_t)ALT_CPU_FREQ)
        puts("One timestamp tick equals one CPU clock cycle.");
    else
        puts("Timer/CPU rates differ: counts below are timer ticks, not CPU cycles.");
    printf("Minimum back-to-back timestamp interval: %lu ticks.\n",
           (unsigned long)profile_read_overhead);
    puts("Raw elapsed timings include instrumentation and interrupts.");
    return 1;
}

static void profile_print_row(const char *label, uint32_t ticks)
{
    /* Calculate only AFTER measurement; avoid floating-point printf. */
    uint64_t ns = ((uint64_t)ticks * UINT64_C(1000000000)) / profile_hz;
    printf("  %s: %lu %s, %lu.%03lu us\n", label,
           (unsigned long)ticks,
           profile_hz == (uint32_t)ALT_CPU_FREQ ? "cycles" : "ticks",
           (unsigned long)(ns / 1000), (unsigned long)(ns % 1000));
}
#else
#define PROFILE_NOINLINE
#endif

/* Input is one row-major 8x8 grayscale digit, with pixels from 0 to 16. */
static PROFILE_NOINLINE int predict_digit(const uint8_t pixels[DIGIT_PIXELS])
{
    uint8_t hidden[DIGIT_HIDDEN];
#if DIGIT_PROFILE
    uint32_t t0 = profile_now();
#endif
    for (int n = 0; n < DIGIT_HIDDEN; ++n) {
        int32_t acc = digit_b1[n];
        const int8_t *weights = &digit_w1[n * DIGIT_PIXELS];
        for (int i = 0; i < DIGIT_PIXELS; ++i)
            acc += (int32_t)pixels[i] * (int32_t)weights[i];
        if (acc <= 0)
            hidden[n] = 0;                  /* ReLU */
        else {
            int32_t scaled = (acc + (1 << (DIGIT_HIDDEN_SHIFT - 1)))
                             >> DIGIT_HIDDEN_SHIFT;
            hidden[n] = (uint8_t)(scaled > 255 ? 255 : scaled);
        }
    }

#if DIGIT_PROFILE
    /* Make all hidden outputs available before taking the split timestamp. */
    PROFILE_USE_RESULT(hidden);
    uint32_t t1 = profile_now();
#endif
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
#if DIGIT_PROFILE
    PROFILE_USE_RESULT(best);
    uint32_t t2 = profile_now();
    last_profile.layer1 = t1 - t0;
    last_profile.layer2 = t2 - t1;
    last_profile.total = t2 - t0;
#endif
    return best;
}


#if DIGIT_PROFILE
enum { SPLIT_DENSE1, SPLIT_ACTIVATION, SPLIT_DENSE2, SPLIT_ARGMAX,
       SPLIT_TOTAL, SPLIT_METRICS };

typedef struct {
    int32_t raw[DIGIT_HIDDEN];
    uint8_t hidden[DIGIT_HIDDEN];
    int32_t scores[DIGIT_CLASSES];
} split_trace;

typedef struct {
    uint32_t first[SPLIT_METRICS];
    uint64_t sum[SPLIT_METRICS];
    uint32_t min_total;
    uint32_t max_total;
    unsigned disagreements;
    unsigned trace_errors;
} split_summary;

/* Diagnostic only: identical arithmetic, separated into four whole loops.
 * Timer reads stay OUTSIDE the per-neuron and per-product loops.
 * Each section includes loop overhead and the buffer accesses shown here.
 */
static PROFILE_NOINLINE int predict_digit_split(
    const uint8_t pixels[DIGIT_PIXELS], split_trace *trace,
    uint32_t counts[SPLIT_METRICS])
{
    uint32_t t0 = profile_now();
    for (int n = 0; n < DIGIT_HIDDEN; ++n) {
        int32_t acc = digit_b1[n];
        const int8_t *weights = &digit_w1[n * DIGIT_PIXELS];
        for (int i = 0; i < DIGIT_PIXELS; ++i)
            acc += (int32_t)pixels[i] * (int32_t)weights[i];
        trace->raw[n] = acc;
    }
    PROFILE_USE_RESULT(trace);
    uint32_t t1 = profile_now();

    for (int n = 0; n < DIGIT_HIDDEN; ++n) {
        int32_t acc = trace->raw[n];
        if (acc <= 0)
            trace->hidden[n] = 0;
        else {
            int32_t scaled = (acc + (1 << (DIGIT_HIDDEN_SHIFT - 1)))
                             >> DIGIT_HIDDEN_SHIFT;
            trace->hidden[n] = (uint8_t)(scaled > 255 ? 255 : scaled);
        }
    }
    PROFILE_USE_RESULT(trace);
    uint32_t t2 = profile_now();

    for (int n = 0; n < DIGIT_CLASSES; ++n) {
        int32_t score = digit_b2[n];
        const int8_t *weights = &digit_w2[n * DIGIT_HIDDEN];
        for (int i = 0; i < DIGIT_HIDDEN; ++i)
            score += (int32_t)trace->hidden[i] * (int32_t)weights[i];
        trace->scores[n] = score;
    }
    PROFILE_USE_RESULT(trace);
    uint32_t t3 = profile_now();

    int best = 0;
    int32_t best_score = INT32_MIN;
    for (int n = 0; n < DIGIT_CLASSES; ++n) {
        if (trace->scores[n] > best_score) {
            best_score = trace->scores[n];
            best = n;
        }
    }
    PROFILE_USE_RESULT(best);
    uint32_t t4 = profile_now();

    counts[SPLIT_DENSE1] = t1 - t0;
    counts[SPLIT_ACTIVATION] = t2 - t1;
    counts[SPLIT_DENSE2] = t3 - t2;
    counts[SPLIT_ARGMAX] = t4 - t3;
    counts[SPLIT_TOTAL] = t4 - t0;
    return best;
}

/* Untimed reference validation. Checking intermediates is stronger than
 * checking only the predicted digit: different scores can have the same argmax.
 * Deliberately recompute the original fused arithmetic here.
 */
static unsigned validate_split_trace(const uint8_t pixels[DIGIT_PIXELS],
                                     const split_trace *trace, int expected)
{
    uint8_t hidden[DIGIT_HIDDEN];
    unsigned errors = 0;
    for (int n = 0; n < DIGIT_HIDDEN; ++n) {
        int32_t acc = digit_b1[n];
        const int8_t *weights = &digit_w1[n * DIGIT_PIXELS];
        for (int i = 0; i < DIGIT_PIXELS; ++i)
            acc += (int32_t)pixels[i] * (int32_t)weights[i];
        errors += (acc != trace->raw[n]);
        if (acc <= 0)
            hidden[n] = 0;
        else {
            int32_t scaled = (acc + (1 << (DIGIT_HIDDEN_SHIFT - 1)))
                             >> DIGIT_HIDDEN_SHIFT;
            hidden[n] = (uint8_t)(scaled > 255 ? 255 : scaled);
        }
        errors += (hidden[n] != trace->hidden[n]);
    }
    int best = 0;
    int32_t best_score = INT32_MIN;
    for (int n = 0; n < DIGIT_CLASSES; ++n) {
        int32_t score = digit_b2[n];
        const int8_t *weights = &digit_w2[n * DIGIT_HIDDEN];
        for (int i = 0; i < DIGIT_HIDDEN; ++i)
            score += (int32_t)hidden[i] * (int32_t)weights[i];
        errors += (score != trace->scores[n]);
        if (score > best_score) {
            best_score = score;
            best = n;
        }
    }
    return errors + (best != expected);
}

static void measure_split(const uint8_t image[DIGIT_PIXELS], int expected,
                          split_summary *summary)
{
    split_trace trace;
    uint32_t counts[SPLIT_METRICS];
    *summary = (split_summary){0};
    summary->min_total = UINT32_MAX;
    for (unsigned run = 0; run <= PROFILE_REPEAT_RUNS; ++run) {
        int predicted = predict_digit_split(image, &trace, counts);
        summary->disagreements += (predicted != expected);
        for (unsigned k = 0; k < SPLIT_METRICS; ++k) {
            if (run == 0)
                summary->first[k] = counts[k];
            else
                summary->sum[k] += counts[k];
        }
        if (run > 0) {
            if (counts[SPLIT_TOTAL] < summary->min_total)
                summary->min_total = counts[SPLIT_TOTAL];
            if (counts[SPLIT_TOTAL] > summary->max_total)
                summary->max_total = counts[SPLIT_TOTAL];
        }
    }
    /* All timing has finished before this extra reference inference. */
    summary->trace_errors = validate_split_trace(image, &trace, expected);
}

static void print_split(const split_summary *summary, uint64_t fused_total_sum)
{
    static const char *const labels[SPLIT_METRICS] = {
        "Dense 1 (bias + dot products + raw stores)",
        "ReLU + rounding/shift + saturation",
        "Dense 2 (bias + dot products + score stores)",
        "Argmax (digit selection)",
        "Total split diagnostic"
    };
    puts("SPLIT DIAGNOSTIC -- extra buffers and timer reads affect timing.");
    puts("First split run (after the fused batch; not a cold-cache test):");
    for (unsigned k = 0; k < SPLIT_METRICS; ++k)
        profile_print_row(labels[k], summary->first[k]);
    printf("Mean of %u immediate split repeats (rounded down):\n",
           (unsigned)PROFILE_REPEAT_RUNS);
    for (unsigned k = 0; k < SPLIT_METRICS; ++k)
        profile_print_row(labels[k],
                          (uint32_t)(summary->sum[k] / PROFILE_REPEAT_RUNS));
    profile_print_row("Split repeat minimum total", summary->min_total);
    profile_print_row("Split repeat maximum total", summary->max_total);
    uint64_t group1 = summary->sum[SPLIT_DENSE1] + summary->sum[SPLIT_ACTIVATION];
    if (group1 != 0) {
        uint32_t dense_share = (uint32_t)(10000 * summary->sum[SPLIT_DENSE1] / group1);
        uint32_t activation_share = 10000 - dense_share;
        printf("Within split first layer: Dense 1 %lu.%02lu%%; activation %lu.%02lu%%.\n",
               (unsigned long)(dense_share / 100), (unsigned long)(dense_share % 100),
               (unsigned long)(activation_share / 100), (unsigned long)(activation_share % 100));
    }
    if (fused_total_sum != 0) {
        uint32_t ratio = (uint32_t)(1000 * summary->sum[SPLIT_TOTAL] / fused_total_sum);
        printf("Split/fused mean total ratio: %lu.%03lu x (not a speedup claim).\n",
               (unsigned long)(ratio / 1000), (unsigned long)(ratio % 1000));
    }
    if (summary->disagreements == 0 && summary->trace_errors == 0)
        puts("Validation PASS: all split predictions match; last split raw sums, hidden values and scores match the reference.");
    else
        printf("ERROR: split prediction mismatches=%u; reference-value mismatches=%u.\n",
               summary->disagreements, summary->trace_errors);
    puts("Raw timings include instrumentation; short-stage overhead can be significant.");
}

static void profile_image(const uint8_t image[DIGIT_PIXELS])
{
    /* No UART reads or prints between these runs. The input is reused. */
    int predicted = predict_digit(image);
    profile_counts first = last_profile;
    uint64_t sum1 = 0, sum2 = 0, sum_total = 0;
    uint32_t min_total = UINT32_MAX, max_total = 0;
    unsigned disagreements = 0;
    for (unsigned run = 0; run < PROFILE_REPEAT_RUNS; ++run) {
        int repeated = predict_digit(image);
        if (repeated != predicted)
            ++disagreements;
        sum1 += last_profile.layer1;
        sum2 += last_profile.layer2;
        sum_total += last_profile.total;
        if (last_profile.total < min_total)
            min_total = last_profile.total;
        if (last_profile.total > max_total)
            max_total = last_profile.total;
    }

    split_summary split;
    measure_split(image, predicted, &split);

    printf("Predicted digit: %d\n", predicted);
    puts("FUSED BASELINE -- original calculation order:");
    puts("First run for this entered image (cache state uncontrolled):");
    profile_print_row("Dense 1 + ReLU/scaling", first.layer1);
    profile_print_row("Dense 2 + digit selection", first.layer2);
    profile_print_row("Total instrumented inference", first.total);
    printf("Mean of %u immediate repeat runs (rounded down):\n",
           (unsigned)PROFILE_REPEAT_RUNS);
    profile_print_row("Dense 1 + ReLU/scaling",
                      (uint32_t)(sum1 / PROFILE_REPEAT_RUNS));
    profile_print_row("Dense 2 + digit selection",
                      (uint32_t)(sum2 / PROFILE_REPEAT_RUNS));
    profile_print_row("Total instrumented inference",
                      (uint32_t)(sum_total / PROFILE_REPEAT_RUNS));
    profile_print_row("Repeat minimum total", min_total);
    profile_print_row("Repeat maximum total", max_total);
    if (sum_total != 0) {
        printf("Repeat measured time share: first section %lu%%, second %lu%%.\n",
               (unsigned long)((100 * sum1) / sum_total),
               (unsigned long)((100 * sum2) / sum_total));
    }
    if (disagreements != 0)
        printf("ERROR: %u repeat predictions differed from the first.\n",
               disagreements);
    print_split(&split, sum_total);
}
#endif

#ifndef DIGIT_HOST_TEST
/* Read one 8x8 image as 64 numbers in the range 0..16. Commas and white
   space (including newlines between image rows) separate the numbers. */
static int read_image(uint8_t image[DIGIT_PIXELS])
{
    unsigned count = 0;
    unsigned value = 0;
    int reading_number = 0;
    int bad_input = 0;

    while (count < DIGIT_PIXELS) {
        int ch = getchar();
        if (ch == EOF) {
#ifdef DIGIT_STOP_ON_EOF
            return -1;  /* Convenient when testing from a PC file or pipe. */
#else
            clearerr(stdin);
            continue;
#endif
        }

        if (ch >= '0' && ch <= '9') {
            reading_number = 1;
            /* Saturate invalid numbers, rather than allowing integer overflow. */
            value = value <= 16 ? value * 10 + (unsigned)(ch - '0') : 17;
        } else if (ch == ',' || ch == ' ' || ch == '\t' ||
                   ch == '\r' || ch == '\n') {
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
#endif

int main(void)
{
#ifdef DIGIT_HOST_TEST
    /* Built-in sample check when compiling this source on a host PC. */
    int correct = 0;
    puts("Nios V/g CPU-only handwritten digit classifier (8x8)");
    for (int d = 0; d < DIGIT_CLASSES; ++d) {
        const uint8_t *image = &digit_test_images[d * DIGIT_PIXELS];
        int predicted = predict_digit(image);
        printf("expected=%d predicted=%d\n", d, predicted);
        correct += (predicted == d);
    }
    printf("Correct: %d/10\n", correct);
#else
    uint8_t image[DIGIT_PIXELS];
#if DIGIT_PROFILE
    if (!profile_init())
        return 1;
#endif
    puts("Nios V/g digit classifier: ready for an 8x8 image.");
    for (;;) {
        puts("Enter 64 pixels (0..16), separated by commas or spaces:");
        int status = read_image(image);
        if (status < 0)
            break;
        if (status == 0)
            puts("Invalid image. Each of the 64 pixels must be from 0 to 16.");
        else {
#if DIGIT_PROFILE
            profile_image(image);
#else
            printf("Predicted digit: %d\n", predict_digit(image));
#endif
        }
    }
#endif
    return 0;
}

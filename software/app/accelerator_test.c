/* Accelerator inference using the SAME JTAG UART getchar input as classifier.c.
 * Input is 64 decimal pixels in 0..16, separated by whitespace or commas.
 * Keep the HAL stdin/stdout mappings at /dev/jtag_uart_0 and sim optimize off.
 * Profiling: existing HAL timestamp around the driver call, hardware counters
 * for overlapping accelerator stages. One inference per entered image.
 * No I prefix or semicolon protocol. No software dense-layer computation.
 */
#include <stdint.h>
#include <stdio.h>
#include "digit_accelerator.h"
#include "sys/alt_timestamp.h"
#define DIGIT_PIXELS 64

static uint32_t profile_hz;
static uint32_t timer_overhead;

static uint32_t profile_now(void)
{
    __asm__ volatile ("" ::: "memory");
    uint32_t ticks = (uint32_t)alt_timestamp();
    __asm__ volatile ("" ::: "memory");
    return ticks;
}

static int profile_init(void)
{
    if (alt_timestamp_start() < 0 ||
        (profile_hz = (uint32_t)alt_timestamp_freq()) == 0) {
        puts("ERROR: enable the HAL timestamp timer in the copied BSP.");
        return 0;
    }
    timer_overhead = UINT32_MAX;
    for (unsigned i = 0; i < 32; ++i) {
        uint32_t a = profile_now();
        uint32_t b = profile_now();
        if (b - a < timer_overhead) timer_overhead = b - a;
    }
    printf("CPU clock: %lu Hz; timestamp: %lu Hz.\n",
           (unsigned long)ALT_CPU_FREQ, (unsigned long)profile_hz);
    printf("Minimum timestamp-read interval: %lu ticks (not subtracted).\n",
           (unsigned long)timer_overhead);
    puts("Hardware stage windows overlap; do not add them.");
    return 1;
}

static void print_profile(const accelerator_profile *p, uint32_t cpu_ticks)
{
    uint64_t ns = (uint64_t)cpu_ticks * UINT64_C(1000000000) / profile_hz;
    printf("CPU driver elapsed: %lu %s, %lu.%03lu us\n",
           (unsigned long)cpu_ticks,
           profile_hz == (uint32_t)ALT_CPU_FREQ ? "cycles" : "timer ticks",
           (unsigned long)(ns / 1000), (unsigned long)(ns % 1000));
    puts("  Includes pixel packing/loading, START, polling and result read;");
    puts("  includes timestamp overhead/interrupts; excludes input and printing.");
    puts("Hardware elapsed windows (accelerator clock cycles):");
    printf("  Dense 1: dot products + bias, 64 neurons: %lu\n", (unsigned long)p->dense1);
    printf("  ReLU + rounding/shift + saturation, 64 values: %lu\n", (unsigned long)p->activation);
    printf("  Dense 2: dot products + bias, 10 neurons: %lu\n", (unsigned long)p->dense2);
    printf("  Argmax, 10 scores to digit: %lu\n", (unsigned long)p->argmax);
    printf("  TOTAL: accepted START to latched result: %lu\n", (unsigned long)p->total);
    puts("Per-item pipeline latency / finalization (cycles):");
    printf("  Dense 1 first neuron: %lu; activation first value: %lu\n",
           (unsigned long)p->dense1_latency, (unsigned long)p->activation_latency);
    printf("  Dense 2 first neuron: %lu; argmax after last score: %lu\n",
           (unsigned long)p->dense2_latency, (unsigned long)p->argmax_tail);
}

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

int main(void)
{
    uint8_t image[DIGIT_PIXELS], predicted;
    setvbuf(stdout, NULL, _IONBF, 0);
    if (accelerator_read(ACCELERATOR_ID) != 0x46454544u) {
        puts("ERROR: accelerator ID mismatch.");
        accelerator_write(ACCELERATOR_REPORT, 0xe0000001u);
        for (;;) {}
    }
    if (accelerator_read(ACCELERATOR_PROFILE_ID) != ACCELERATOR_PROFILE_MAGIC) {
        puts("ERROR: FPGA has old hardware. Generate/compile/program the profiling SOF.");
        accelerator_write(ACCELERATOR_REPORT, 0xe0000002u);
        for (;;) {}
    }
    if (!profile_init()) {
        accelerator_write(ACCELERATOR_REPORT, 0xe0000003u);
        for (;;) {}
    }
    puts("Nios V/g + accelerator: ready for an 8x8 image.");
    accelerator_write(ACCELERATOR_REPORT, 0x52445900u);
    for (;;) {
        puts("Enter 64 pixels (0..16), separated by commas or spaces:");
        int status = read_image(image);
        if (status < 0) break;
        if (status == 0) {
            puts("Invalid image. Each of the 64 pixels must be from 0 to 16.");
            accelerator_write(ACCELERATOR_REPORT, 0x42414400u);
            continue;
        }
        accelerator_write(ACCELERATOR_REPORT, 0x42555359u);
        uint32_t t0 = profile_now();
        int error = digit_accelerator_predict(image, 1000000u, &predicted);
        uint32_t t1 = profile_now();
        if (error) {
            printf("ERROR: accelerator returned %d; reset before retrying.\n", error);
            accelerator_write(ACCELERATOR_REPORT, 0xe1000000u | (uint32_t)(-error));
            for (;;) {}
        }
        accelerator_profile profile;
        error = digit_accelerator_read_profile(&profile);
        if (error) {
            printf("ERROR: hardware profiling registers invalid (%d).\n", error);
            accelerator_write(ACCELERATOR_REPORT, 0xe2000000u | (uint32_t)(-error));
            for (;;) {}
        }
        printf("Predicted digit: %u\n", (unsigned)predicted);
        fflush(stdout);
        accelerator_write(ACCELERATOR_REPORT, 0x444f4e00u | predicted);
        print_profile(&profile, t1 - t0);
    }
    return 0;
}

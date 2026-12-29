#ifndef DIGIT_ACCELERATOR_H
#define DIGIT_ACCELERATOR_H
#include <stdint.h>
#include "system.h"
#include "io.h"

#define ACCELERATOR_BASE FEEDER_CPU_TEST_0_BASE
#define ACCELERATOR_CONTROL 0x00u
#define ACCELERATOR_STATUS  0x04u
#define ACCELERATOR_REPORT  0x08u
#define ACCELERATOR_ID      0x0cu
#define ACCELERATOR_RESULT  0x10u
#define ACCELERATOR_PIXELS  0x40u
#define ACCELERATOR_SCORES  0x80u

static inline void accelerator_write(uint32_t offset, uint32_t value)
{
    __asm__ volatile ("fence iorw, iorw" ::: "memory");
    IOWR_32DIRECT(ACCELERATOR_BASE, offset, value);
    __asm__ volatile ("fence iorw, iorw" ::: "memory");
}

static inline uint32_t accelerator_read(uint32_t offset)
{
    uint32_t value;
    __asm__ volatile ("fence iorw, iorw" ::: "memory");
    value = IORD_32DIRECT(ACCELERATOR_BASE, offset);
    __asm__ volatile ("fence iorw, iorw" ::: "memory");
    return value;
}

// Call from one CPU thread. Pixels must use the model's original preprocessing.
// Returns 0 on success, -1 if busy, -2 on protocol error, -3 on timeout,
// and -4 if a completion has no valid digit. Timeout leaves hardware running.
static inline int digit_accelerator_predict(const uint8_t pixels[64],
                                            uint32_t poll_limit,
                                            uint8_t *digit)
{
    if (accelerator_read(ACCELERATOR_STATUS) & 1u)
        return -1;
    accelerator_write(ACCELERATOR_CONTROL, 6u);
    for (uint32_t word = 0; word < 16; ++word) {
        uint32_t i = 4u * word;
        uint32_t packed = (uint32_t)pixels[i] |
                          ((uint32_t)pixels[i + 1] << 8) |
                          ((uint32_t)pixels[i + 2] << 16) |
                          ((uint32_t)pixels[i + 3] << 24);
        accelerator_write(ACCELERATOR_PIXELS + 4u * word, packed);
    }
    accelerator_write(ACCELERATOR_CONTROL, 1u);
    for (uint32_t poll = 0; poll < poll_limit; ++poll) {
        uint32_t status = accelerator_read(ACCELERATOR_STATUS);
        if (status & 32u)
            return -2;
        if (status & 16u) {
            uint32_t result = accelerator_read(ACCELERATOR_RESULT);
            if (!(result & 0x80000000u) || (result & 15u) > 9u)
                return -4;
            *digit = (uint8_t)(result & 15u);
            return 0;
        }
    }
    return -3;
}
/* Profiling ABI PRF1. Byte offsets; hardware address translates to words.
 * All stage values are elapsed accelerator clock periods. Windows OVERLAP.
 * Read after successful inference, before clearing status/starting another job.
 */
#define ACCELERATOR_PROFILE_ID      0x14u
#define ACCELERATOR_PROFILE_FLAGS   0x18u
#define ACCELERATOR_PROFILE_TOTAL   0x1cu
#define ACCELERATOR_PROFILE_DENSE1  0x20u
#define ACCELERATOR_PROFILE_ACT     0x24u
#define ACCELERATOR_PROFILE_DENSE2  0x28u
#define ACCELERATOR_PROFILE_ARGMAX  0x2cu
#define ACCELERATOR_PROFILE_D1_LAT  0x30u
#define ACCELERATOR_PROFILE_ACT_LAT 0x34u
#define ACCELERATOR_PROFILE_D2_LAT  0x38u
#define ACCELERATOR_PROFILE_ARG_TAIL 0x3cu
#define ACCELERATOR_PROFILE_COUNTS  0xa8u
#define ACCELERATOR_PROFILE_MAGIC   0x50524631u

typedef struct {
    uint32_t total, dense1, activation, dense2, argmax;
    uint32_t dense1_latency, activation_latency, dense2_latency, argmax_tail;
} accelerator_profile;

static inline int digit_accelerator_read_profile(accelerator_profile *p)
{
    if (accelerator_read(ACCELERATOR_PROFILE_ID) != ACCELERATOR_PROFILE_MAGIC)
        return -5; // old hardware, no profiling registers
    if (accelerator_read(ACCELERATOR_PROFILE_FLAGS) != 1u ||
        accelerator_read(ACCELERATOR_PROFILE_COUNTS) != 0x0a0a4040u)
        return -6; // incomplete, running, overflowed, or wrong output counts
    p->total = accelerator_read(ACCELERATOR_PROFILE_TOTAL);
    p->dense1 = accelerator_read(ACCELERATOR_PROFILE_DENSE1);
    p->activation = accelerator_read(ACCELERATOR_PROFILE_ACT);
    p->dense2 = accelerator_read(ACCELERATOR_PROFILE_DENSE2);
    p->argmax = accelerator_read(ACCELERATOR_PROFILE_ARGMAX);
    p->dense1_latency = accelerator_read(ACCELERATOR_PROFILE_D1_LAT);
    p->activation_latency = accelerator_read(ACCELERATOR_PROFILE_ACT_LAT);
    p->dense2_latency = accelerator_read(ACCELERATOR_PROFILE_D2_LAT);
    p->argmax_tail = accelerator_read(ACCELERATOR_PROFILE_ARG_TAIL);
    return 0;
}

#endif

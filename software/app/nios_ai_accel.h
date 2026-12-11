/* nios_ai_accel.h - driver for the digit accelerator (nios_ai_accel_0).
 *
 * The accelerator holds all weights and biases in on-chip ROM and runs both
 * dense layers, the activation and the argmax in hardware.  Software only:
 *   1. writes the 64-pixel image as 16 packed 32-bit words,
 *   2. writes START with a token,
 *   3. polls STATUS until that token is reported done, and reads the digit.
 *
 * Register map: see "MAC Accelerator/nios_ai_accel.sv".
 * The component sits at 0x8000_1000, inside the Nios V/g peripheral region
 * (0x8000_0000 - 0x800F_FFFF), which bypasses the data cache, so plain
 * volatile loads and stores always reach the hardware.
 */
#ifndef NIOS_AI_ACCEL_H
#define NIOS_AI_ACCEL_H

#include <stdint.h>

#if __has_include("system.h")
#include "system.h"
#endif

/* system.h defines NIOS_AI_ACCEL_0_BASE after the BSP is regenerated from
 * the new .sopcinfo.  Until then, fall back to the address the qsys script
 * assigns. */
#ifndef NIOS_AI_ACCEL_0_BASE
#define NIOS_AI_ACCEL_0_BASE 0x80001000u
#endif

#define ACCEL_IMAGE        0x000u  /* 16 words, pixel 4k+j = byte j of word k */
#define ACCEL_CTRL         0x040u  /* bit 0 START, bits 15:8 token          */
#define ACCEL_STATUS       0x044u  /* 0 BUSY, 1 DONE, 15:8 token, 19:16 digit */
#define ACCEL_RESULT       0x048u  /* bits 3:0 digit                         */
#define ACCEL_CYCLES       0x04Cu  /* clocks from START to DONE              */
#define ACCEL_INFO         0x050u  /* 0x4E41_PP_01                           */
#define ACCEL_Z            0x200u  /* 74 signed words: z1[0..63], z2[0..9]   */
#define ACCEL_HIDDEN       0x400u  /* 64 words, hidden value in bits 7:0     */

#define ACCEL_INFO_MAGIC   0x4E41u /* 'NA' in INFO bits 31:16 */
#define ACCEL_STATUS_BUSY  0x1u
#define ACCEL_STATUS_DONE  0x2u

#define ACCEL_REG(off) \
    (*(volatile uint32_t *)((uintptr_t)NIOS_AI_ACCEL_0_BASE + (off)))

/* Lane count P built into the hardware, or 0 if the INFO word is wrong. */
static inline unsigned accel_lanes(void)
{
    uint32_t info = ACCEL_REG(ACCEL_INFO);
    return ((info >> 16) == ACCEL_INFO_MAGIC) ? (unsigned)((info >> 8) & 0xFFu) : 0u;
}

/* Write the 8x8 image (64 bytes, row-major). */
static inline void accel_write_image(const uint8_t pixels[64])
{
    for (unsigned k = 0; k < 16; ++k) {
        const uint8_t *p = &pixels[4 * k];
        ACCEL_REG(ACCEL_IMAGE + 4u * k) = (uint32_t)p[0]
                                        | ((uint32_t)p[1] << 8)
                                        | ((uint32_t)p[2] << 16)
                                        | ((uint32_t)p[3] << 24);
    }
}

/* Start one inference on the image already written and wait for it.
 * The token makes the wait immune to read/write reordering on the bus: a
 * STATUS read that overtakes the START write still shows the OLD token. */
static inline int accel_run(void)
{
    static uint8_t token;
    token = (uint8_t)(token + 1u);
    ACCEL_REG(ACCEL_CTRL) = 1u | ((uint32_t)token << 8);
    uint32_t s;
    do {
        s = ACCEL_REG(ACCEL_STATUS);
    } while (((s >> 8) & 0xFFu) != token || !(s & ACCEL_STATUS_DONE));
    return (int)((s >> 16) & 0xFu);
}

/* Complete inference: image in, digit out. */
static inline int accel_classify(const uint8_t pixels[64])
{
    accel_write_image(pixels);
    return accel_run();
}

static inline uint32_t accel_cycles(void)        { return ACCEL_REG(ACCEL_CYCLES); }
static inline int32_t  accel_z(unsigned k)       { return (int32_t)ACCEL_REG(ACCEL_Z + 4u * k); }
static inline uint8_t  accel_hidden(unsigned i)  { return (uint8_t)ACCEL_REG(ACCEL_HIDDEN + 4u * i); }

#endif /* NIOS_AI_ACCEL_H */

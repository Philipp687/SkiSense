#ifndef SKISENSE_FIFO_FRAME_H
#define SKISENSE_FIFO_FRAME_H

#include "wire.h"

#define SK_FIFO_TICK_MASK UINT32_C(0xffffff)
enum { SK_FIFO_WORDS = 9, SK_FIFO_FRAME_BYTES = SK_FIFO_WORDS * 2, SK_FIFO_TICK_US = 25 };

static inline uint32_t sk_fifo_ticks(const uint8_t bytes[SK_FIFO_FRAME_BYTES])
{
    /* Gyro XYZ, accel XYZ, then AN5130 table 73: middle, high, unused, low, steps. */
    return ((uint32_t)bytes[13] << 16) | ((uint32_t)bytes[12] << 8) | bytes[15];
}

static inline int16_t sk_fifo_count(const uint8_t bytes[2])
{
    int32_t value = bytes[0] | ((int32_t)bytes[1] << 8);

    return (int16_t)(value > INT16_MAX ? value - 65536 : value);
}

static inline void sk_fifo_counts(struct sk_sample *sample,
                                  const uint8_t bytes[SK_FIFO_FRAME_BYTES])
{
    for (size_t axis = 0; axis < 3; ++axis) {
        sample->gyro[axis] = sk_fifo_count(bytes + axis * 2);
        sample->accel[axis] = sk_fifo_count(bytes + 6 + axis * 2);
    }
}

#endif

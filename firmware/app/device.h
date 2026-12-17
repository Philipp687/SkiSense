#ifndef SKISENSE_DEVICE_H
#define SKISENSE_DEVICE_H

#include "calibration.h"

#include <zephyr/kernel.h>

extern struct k_sem sk_wake;

/* The Nordic 32-bit cycle counter rolls over at exactly 2^37 microseconds. */
BUILD_ASSERT(CONFIG_SYS_CLOCK_HW_CYCLES_PER_SEC == 32768);

static inline uint32_t sk_clock_us(void)
{
    return (uint32_t)k_cyc_to_us_floor64(k_cycle_get_32());
}

int sk_storage_load(struct sk_info *info, struct sk_cal *cal);
int sk_storage_side(uint8_t side);
int sk_storage_cal(const struct sk_cal *cal, uint8_t bits);

enum { SK_IMU_BURST = 16 };

int sk_imu_start(void);
int sk_imu_stop(void);
int sk_imu_read(struct sk_sample out[SK_IMU_BURST]);
int sk_imu_temperature(int16_t *value);

struct sk_link_state {
    uint32_t stream;
    uint32_t stream_since_us;
    uint32_t capture_ticket;
    bool streaming;
};

struct sk_request {
    uint32_t ticket;
    uint32_t received_us;
    uint8_t face;
};

int sk_ble_start(const struct sk_info *info, const struct sk_cal *cal);
struct sk_link_state sk_ble_state(void);
bool sk_ble_request(struct sk_request *out);
void sk_ble_progress(const struct sk_request *request, uint8_t percent, uint8_t status);
void sk_ble_samples(const struct sk_sample *samples, size_t count, uint32_t stream,
                    int16_t temperature);
void sk_ble_error(uint8_t set, uint8_t clear);
void sk_ble_battery(uint16_t mv);
void sk_ble_cal(const struct sk_cal *cal, uint8_t bits);

#endif

#ifndef SKISENSE_WIRE_H
#define SKISENSE_WIRE_H

#include <stddef.h>
#include <stdint.h>

enum {
    SK_VERSION = 1,
    SK_RATE = 208,
    SK_DATA_HEADER = 16,
    SK_SAMPLE_BYTES = 16,
    SK_MAX_SAMPLES = 10,
    SK_TARGET_SAMPLES = 8,
    SK_DATA_BYTES = SK_DATA_HEADER + SK_SAMPLE_BYTES * SK_MAX_SAMPLES,
    SK_INFO_BYTES = 20,
    SK_CAL_BYTES = 40,
    SK_TEMP_MISSING = INT16_MIN,
};

enum sk_error {
    SK_ERR_SENSOR = 1, SK_ERR_FIFO = 2, SK_ERR_QUEUE = 4,
    SK_ERR_FLASH = 8, SK_ERR_LINK = 16, SK_ERR_CAL = 32,
};

enum sk_cal_bit { SK_CAL_ACCEL = 1, SK_CAL_GYRO = 2, SK_CAL_VALIDATED = 4 };

struct sk_sample {
    uint32_t seq;
    uint32_t us;
    int16_t accel[3];
    int16_t gyro[3];
};

struct sk_cal {
    float accel_bias[3];
    float accel_scale[3];
    float gyro_bias[3];
    uint32_t revision;
};

struct sk_info {
    uint64_t hardware_id;
    uint32_t boot;
    uint16_t battery_mv;
    uint8_t side;
    uint8_t cal_bits;
    uint8_t errors;
};

enum {
    SK_DIAG_HEADER = 8,
    SK_DIAG_ENTRY = 12,
    SK_DIAG_CAPACITY = 32,
    SK_DIAG_BYTES = SK_DIAG_HEADER + SK_DIAG_ENTRY * SK_DIAG_CAPACITY,
};

enum sk_diag_type {
    SK_DIAG_BOOT = 1, SK_DIAG_LINK = 2, SK_DIAG_ERRORS = 3,
    SK_DIAG_CAL = 4, SK_DIAG_QUEUE_DROP = 5, SK_DIAG_CAPTURE = 6,
};

enum sk_diag_link { SK_DIAG_CONNECTED = 1, SK_DIAG_DISCONNECTED = 2, SK_DIAG_CONNECT_FAILED = 3 };

struct sk_diag_event {
    uint32_t us;
    uint32_t value;
    uint8_t type;
    uint8_t arg0;
    uint8_t arg1;
};

struct sk_diag_log {
    struct sk_diag_event events[SK_DIAG_CAPACITY];
    uint8_t next;
    uint8_t count;
};

void sk_diag_push(struct sk_diag_log *log, struct sk_diag_event event);
size_t sk_diag_encode(uint8_t out[SK_DIAG_BYTES], const struct sk_diag_log *log, uint32_t boot);

uint32_t sk_get_u32(const uint8_t *bytes);
void sk_put_u32(uint8_t *bytes, uint32_t value);
void sk_encode_info(uint8_t out[SK_INFO_BYTES], const struct sk_info *info);
void sk_encode_cal(uint8_t out[SK_CAL_BYTES], const struct sk_cal *cal);
void sk_decode_cal(struct sk_cal *cal, const uint8_t in[SK_CAL_BYTES]);
size_t sk_batch_limit(uint16_t mtu);
size_t sk_encode_data(uint8_t out[SK_DATA_BYTES], const struct sk_info *info,
                      int16_t temperature, const struct sk_sample *items, size_t count);

#endif

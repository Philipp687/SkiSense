#include "wire.h"

#include <float.h>
#include <string.h>

_Static_assert(sizeof(float) == 4 && FLT_RADIX == 2 && FLT_MANT_DIG == 24 &&
               FLT_MAX_EXP == 128, "Wire calibration requires binary32");

static void put_u16(uint8_t *bytes, uint16_t value)
{
    bytes[0] = (uint8_t)value;
    bytes[1] = (uint8_t)(value >> 8);
}

uint32_t sk_get_u32(const uint8_t *bytes)
{
    return (uint32_t)bytes[0] | ((uint32_t)bytes[1] << 8) |
           ((uint32_t)bytes[2] << 16) | ((uint32_t)bytes[3] << 24);
}

void sk_put_u32(uint8_t *bytes, uint32_t value)
{
    put_u16(bytes, (uint16_t)value);
    put_u16(bytes + 2, (uint16_t)(value >> 16));
}

void sk_diag_push(struct sk_diag_log *log, struct sk_diag_event event)
{
    log->events[log->next] = event;
    log->next = (log->next + 1u) % SK_DIAG_CAPACITY;
    if (log->count < SK_DIAG_CAPACITY) {
        ++log->count;
    }
}

size_t sk_diag_encode(uint8_t out[SK_DIAG_BYTES], const struct sk_diag_log *log, uint32_t boot)
{
    out[0] = 1;
    out[1] = SK_DIAG_ENTRY;
    out[2] = log->count;
    out[3] = 0;
    sk_put_u32(out + 4, boot);

    size_t index = (log->next + SK_DIAG_CAPACITY - log->count) % SK_DIAG_CAPACITY;
    for (size_t i = 0; i < log->count; ++i) {
        const struct sk_diag_event *event = &log->events[index];
        uint8_t *entry = out + SK_DIAG_HEADER + SK_DIAG_ENTRY * i;

        sk_put_u32(entry, event->us);
        entry[4] = event->type;
        entry[5] = event->arg0;
        entry[6] = event->arg1;
        entry[7] = 0;
        sk_put_u32(entry + 8, event->value);
        index = (index + 1) % SK_DIAG_CAPACITY;
    }
    return SK_DIAG_HEADER + SK_DIAG_ENTRY * log->count;
}

static void put_float(uint8_t *bytes, float value)
{
    uint32_t bits;

    memcpy(&bits, &value, sizeof(bits));
    sk_put_u32(bytes, bits);
}

static float get_float(const uint8_t *bytes)
{
    uint32_t bits = sk_get_u32(bytes);
    float value;

    memcpy(&value, &bits, sizeof(value));
    return value;
}

void sk_encode_info(uint8_t out[SK_INFO_BYTES], const struct sk_info *info)
{
    out[0] = SK_VERSION;
    out[1] = info->side;
    out[2] = 1;
    out[3] = 0;
    sk_put_u32(out + 4, (uint32_t)info->hardware_id);
    sk_put_u32(out + 8, (uint32_t)(info->hardware_id >> 32));
    sk_put_u32(out + 12, info->boot);
    put_u16(out + 16, info->battery_mv);
    out[18] = info->cal_bits;
    out[19] = info->errors;
}

void sk_encode_cal(uint8_t out[SK_CAL_BYTES], const struct sk_cal *cal)
{
    for (size_t axis = 0; axis < 3; ++axis) {
        put_float(out + axis * 4, cal->accel_bias[axis]);
        put_float(out + 12 + axis * 4, cal->accel_scale[axis]);
        put_float(out + 24 + axis * 4, cal->gyro_bias[axis]);
    }
    sk_put_u32(out + 36, cal->revision);
}

void sk_decode_cal(struct sk_cal *cal, const uint8_t in[SK_CAL_BYTES])
{
    for (size_t axis = 0; axis < 3; ++axis) {
        cal->accel_bias[axis] = get_float(in + axis * 4);
        cal->accel_scale[axis] = get_float(in + 12 + axis * 4);
        cal->gyro_bias[axis] = get_float(in + 24 + axis * 4);
    }
    cal->revision = sk_get_u32(in + 36);
}

size_t sk_batch_limit(uint16_t mtu)
{
    if (mtu < 35) {
        return 0;
    }

    size_t count = (mtu - 19u) / SK_SAMPLE_BYTES;

    return count < SK_MAX_SAMPLES ? count : SK_MAX_SAMPLES;
}

size_t sk_encode_data(uint8_t out[SK_DATA_BYTES], const struct sk_info *info,
                      int16_t temperature, const struct sk_sample *items, size_t count)
{
    if (info->side < 1 || info->side > 2 || count == 0 || count > SK_MAX_SAMPLES) {
        return 0;
    }
    for (size_t i = 1; i < count; ++i) {
        if (items[i].seq != items[i - 1].seq + UINT32_C(1)) {
            return 0;
        }
    }

    out[0] = SK_VERSION;
    out[1] = info->side;
    out[2] = (uint8_t)count;
    out[3] = info->errors;
    sk_put_u32(out + 4, info->boot);
    sk_put_u32(out + 8, items[0].seq);
    put_u16(out + 12, (uint16_t)temperature);
    out[14] = info->cal_bits;
    out[15] = 0;
    for (size_t i = 0; i < count; ++i) {
        uint8_t *sample = out + SK_DATA_HEADER + i * SK_SAMPLE_BYTES;

        sk_put_u32(sample, items[i].us);
        for (size_t axis = 0; axis < 3; ++axis) {
            put_u16(sample + 4 + axis * 2, (uint16_t)items[i].accel[axis]);
            put_u16(sample + 10 + axis * 2, (uint16_t)items[i].gyro[axis]);
        }
    }
    return SK_DATA_HEADER + count * SK_SAMPLE_BYTES;
}

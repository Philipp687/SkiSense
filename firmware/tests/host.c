#include "calibration.h"
#include "fifo_frame.h"

#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#define G 9.80665f

static const float biases[] = { 0.11f, -0.18f, 0.24f };
static const float scales[] = { 0.98f, 1.02f, 1.05f };
static const float gyro[] = { 0.019f, -0.014f, 0.006f };

static void check_wire(const char *fixture_path)
{
    FILE *fixture = fopen(fixture_path, "r");
    uint8_t expected[SK_DATA_HEADER + SK_SAMPLE_BYTES];
    const struct sk_info info = {
        .hardware_id = UINT64_C(0x0123456789abcdef), .boot = 0x12345678,
        .side = 1, .battery_mv = 3700, .cal_bits = SK_CAL_ACCEL | SK_CAL_GYRO,
    };
    struct sk_sample items[] = {
        { .seq = 42, .us = 1000000, .accel = { INT16_MIN, INT16_MAX, -1 },
          .gyro = { 0, 1, -2 } },
        { .seq = 44, .us = 1009615 },
    };
    uint8_t bytes[SK_DATA_BYTES];

    assert(fixture);
    for (size_t i = 0; i < sizeof(expected); ++i) {
        unsigned value;

        assert(fscanf(fixture, "%2x", &value) == 1);
        expected[i] = (uint8_t)value;
    }
    unsigned extra;

    assert(fscanf(fixture, "%2x", &extra) == EOF);
    assert(fclose(fixture) == 0);
    assert(sk_encode_data(bytes, &info, -256, items, 1) == sizeof(expected));
    assert(memcmp(bytes, expected, sizeof(expected)) == 0);
    assert(sk_encode_data(bytes, &info, -256, items, 2) == 0);
    items[0].seq = UINT32_MAX;
    items[1].seq = 0;
    assert(sk_encode_data(bytes, &info, SK_TEMP_MISSING, items, 2) == 48);
    assert(sk_get_u32(bytes + 8) == UINT32_MAX);
    assert(bytes[12] == 0 && bytes[13] == 0x80);
    assert(sk_batch_limit(23) == 0 && sk_batch_limit(34) == 0);
    assert(sk_batch_limit(35) == 1 && sk_batch_limit(146) == 7);
    assert(sk_batch_limit(147) == 8 && sk_batch_limit(179) == 10);
    assert(sk_batch_limit(247) == 10);

    const uint8_t info_bytes[] = {
        1, 1, 1, 0, 0xef, 0xcd, 0xab, 0x89, 0x67, 0x45, 0x23, 0x01,
        0x78, 0x56, 0x34, 0x12, 0x74, 0x0e, 3, 0,
    };

    sk_encode_info(bytes, &info);
    assert(memcmp(bytes, info_bytes, sizeof(info_bytes)) == 0);

    struct sk_cal cal;
    struct sk_cal decoded;

    sk_cal_default(&cal);
    cal.accel_bias[0] = -1.0f;
    cal.gyro_bias[2] = 0.03125f;
    cal.revision = 0xbcad1234;
    sk_encode_cal(bytes, &cal);
    assert(sk_get_u32(bytes) == UINT32_C(0xbf800000));
    assert(sk_get_u32(bytes + 12) == UINT32_C(0x3f800000));
    assert(sk_get_u32(bytes + 32) == UINT32_C(0x3d000000));
    assert(sk_get_u32(bytes + 36) == cal.revision);
    sk_decode_cal(&decoded, bytes);
    assert(decoded.accel_bias[0] == cal.accel_bias[0]);
    assert(decoded.accel_scale[0] == 1.0f);
    assert(decoded.gyro_bias[2] == cal.gyro_bias[2] && decoded.revision == cal.revision);
}

static void check_fifo(void)
{
    const uint8_t fifo[SK_FIFO_FRAME_BYTES] = {
        0x00, 0x80, 0xff, 0x7f, 0xfe, 0xff,
        0xff, 0xff, 0x00, 0x00, 0x01, 0x00,
        0xab, 0x12, 0xcc, 0xfe, 0x34, 0x56,
    };
    struct sk_sample sample;

    sk_fifo_counts(&sample, fifo);
    assert(sample.gyro[0] == INT16_MIN && sample.gyro[1] == INT16_MAX && sample.gyro[2] == -2);
    assert(sample.accel[0] == -1 && sample.accel[1] == 0 && sample.accel[2] == 1);
    assert(sk_fifo_ticks(fifo) == UINT32_C(0x12abfe));
    assert(((UINT32_C(0x000010) - UINT32_C(0xfffff0)) & SK_FIFO_TICK_MASK) *
           SK_FIFO_TICK_US == 800);
}

static struct sk_sample analytic_sample(const float true_accel[3], const float rates[3],
                                        uint32_t index)
{
    struct sk_sample sample = {
        .us = UINT32_MAX - 100000 + (uint32_t)((uint64_t)index * 1000000 / SK_RATE),
        .seq = UINT32_MAX - 46 + index,
    };

    for (size_t axis = 0; axis < 3; ++axis) {
        float nominal = true_accel[axis] / scales[axis] + biases[axis];
        int noise = (int)(index % 3) - 1;

        sample.accel[axis] = (int16_t)(lroundf(nominal / (G * 0.000488f)) + noise);
        sample.gyro[axis] = (int16_t)(lroundf(rates[axis] / 0.00122173048f) + noise);
    }
    return sample;
}

static void collect(struct sk_capture *capture, const struct sk_cal *cal, uint8_t bits,
                    const float pose[3], const float rates[3])
{
    for (uint32_t i = 0; i < 1250; ++i) {
        struct sk_sample sample = analytic_sample(pose, rates, i);
        uint8_t progress;

        if (sk_capture_add(capture, &sample, cal, bits, &progress)) {
            assert(progress == 100);
            assert(capture->last_us - capture->first_us >= 5000000);
            assert(i >= 1196);
            return;
        }
        assert(progress < 100);
    }
    assert(!"stationary capture did not complete");
}

static void check_calibration(void)
{
    struct sk_faces faces = { 0 };
    struct sk_capture capture;
    struct sk_cal cal;
    uint8_t bits = 0;
    bool changed;

    sk_cal_default(&cal);
    assert(sk_cal_valid(&cal, 0));
    assert(!sk_cal_valid(&cal, SK_CAL_VALIDATED));
    for (uint8_t face = 0; face < 6; ++face) {
        float pose[3] = { 0.0f };

        pose[face / 2] = (face % 2 ? -G : G);
        sk_capture_reset(&capture, face);
        collect(&capture, &cal, bits, pose, gyro);
        assert(sk_capture_finish(&capture, &faces, &cal, &bits, &changed) == SK_CAPTURE_COMPLETE);
        assert(changed == (face == 5));
    }
    assert(bits == SK_CAL_ACCEL && cal.revision == 1);
    for (size_t axis = 0; axis < 3; ++axis) {
        assert(fabsf(cal.accel_bias[axis] - biases[axis]) <= 0.004f);
        assert(fabsf(cal.accel_scale[axis] - scales[axis]) <= 0.0005f);
    }

    float diagonal[] = { G / sqrtf(3.0f), G / sqrtf(3.0f), G / sqrtf(3.0f) };

    sk_capture_reset(&capture, SK_FACE_VALIDATE);
    collect(&capture, &cal, bits, diagonal, gyro);
    assert(sk_capture_finish(&capture, &faces, &cal, &bits, &changed) == SK_CAPTURE_COMPLETE);
    assert(changed && bits == (SK_CAL_ACCEL | SK_CAL_VALIDATED) && cal.revision == 2);

    const float wrong_diagonal[] = { 0.68f * G, 0.52f * G, 0.52f * G };

    sk_capture_reset(&capture, SK_FACE_VALIDATE);
    collect(&capture, &cal, bits, wrong_diagonal, gyro);
    assert(sk_capture_finish(&capture, &faces, &cal, &bits, &changed) == SK_CAPTURE_FAILED);
    assert(changed && bits == SK_CAL_ACCEL && cal.revision == 3);

    const float upright[] = { 0.0f, 0.0f, G };

    sk_capture_reset(&capture, SK_FACE_GYRO);
    collect(&capture, &cal, bits, upright, gyro);
    assert(sk_capture_finish(&capture, &faces, &cal, &bits, &changed) == SK_CAPTURE_COMPLETE);
    assert(changed && bits == (SK_CAL_ACCEL | SK_CAL_GYRO) && cal.revision == 4);
    for (size_t axis = 0; axis < 3; ++axis) {
        assert(fabsf(cal.gyro_bias[axis] - gyro[axis]) <= 0.00065f);
    }
    float prior = cal.gyro_bias[0];
    const float drift[] = { 0.031f, -0.014f, 0.006f };

    sk_capture_reset(&capture, SK_FACE_AUTO);
    collect(&capture, &cal, bits, upright, drift);
    assert(sk_capture_finish(&capture, &faces, &cal, &bits, &changed) == SK_CAPTURE_COMPLETE);
    assert(changed && cal.revision == 5);
    assert(cal.gyro_bias[0] > prior && cal.gyro_bias[0] - prior <= 0.00200001f);
}

static void check_movement_and_gaps(void)
{
    const float upright[] = { 0.0f, 0.0f, G };
    const float rotated[] = { 0.0f, 0.0f, 0.5f };
    struct sk_capture capture;
    struct sk_cal cal;
    uint8_t percent;

    sk_cal_default(&cal);
    sk_capture_reset(&capture, 4);
    for (uint32_t i = 0; i < 900; ++i) {
        struct sk_sample sample = analytic_sample(upright, gyro, i);

        assert(!sk_capture_add(&capture, &sample, &cal, 0, &percent));
    }
    assert(capture.settled && percent > 60);
    struct sk_sample moved = analytic_sample(upright, rotated, 900);

    assert(!sk_capture_add(&capture, &moved, &cal, 0, &percent));
    assert(!capture.settled && percent == 0 && capture.stats.n == 0);
    for (uint32_t i = 901; i < 1600; ++i) {
        struct sk_sample sample = analytic_sample(upright, gyro, i);

        assert(!sk_capture_add(&capture, &sample, &cal, 0, &percent));
    }
    assert(capture.settled && percent > 40);
    struct sk_sample gap = analytic_sample(upright, gyro, 1601);

    assert(!sk_capture_add(&capture, &gap, &cal, 0, &percent));
    assert(!capture.settled && percent == 0 && capture.stats.n == 1);
}

static void check_diagnostics(void)
{
    struct sk_diag_log log = { 0 };
    uint8_t bytes[SK_DIAG_BYTES];
    const uint32_t boot = UINT32_C(0xa1b2c3d4);
    const uint8_t header[] = { 1, 12, 0, 0, 0xd4, 0xc3, 0xb2, 0xa1 };

    assert(sk_diag_encode(bytes, &log, boot) == sizeof(header));
    assert(memcmp(bytes, header, sizeof(header)) == 0);

    sk_diag_push(&log, (struct sk_diag_event){
        .us = UINT32_MAX, .type = SK_DIAG_ERRORS, .arg0 = 5, .arg1 = 4,
        .value = UINT32_C(0x12345678),
    });
    const uint8_t expected[] = {
        1, 12, 1, 0, 0xd4, 0xc3, 0xb2, 0xa1,
        0xff, 0xff, 0xff, 0xff, 3, 5, 4, 0, 0x78, 0x56, 0x34, 0x12,
    };

    assert(sk_diag_encode(bytes, &log, boot) == sizeof(expected));
    assert(memcmp(bytes, expected, sizeof(expected)) == 0);
    for (uint32_t i = 0; i < SK_DIAG_CAPACITY + 3; ++i) {
        sk_diag_push(&log, (struct sk_diag_event){
            .us = i, .type = SK_DIAG_QUEUE_DROP, .value = i + 1,
        });
    }
    assert(sk_diag_encode(bytes, &log, boot) == sizeof(bytes));
    assert(bytes[2] == SK_DIAG_CAPACITY);
    for (size_t i = 0; i < SK_DIAG_CAPACITY; ++i) {
        const uint8_t *entry = bytes + SK_DIAG_HEADER + SK_DIAG_ENTRY * i;

        assert(sk_get_u32(entry) == i + 3);
        assert(entry[4] == SK_DIAG_QUEUE_DROP && entry[5] == 0 && entry[6] == 0 && entry[7] == 0);
        assert(sk_get_u32(entry + 8) == i + 4);
    }
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    check_wire(argv[1]);
    check_fifo();
    check_calibration();
    check_movement_and_gaps();
    check_diagnostics();
    puts("PASS wire vector, packet limits, DS4, calibration, movement, gaps and diagnostic ring");
    return 0;
}

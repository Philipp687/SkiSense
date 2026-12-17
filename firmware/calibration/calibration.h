#ifndef SKISENSE_CALIBRATION_H
#define SKISENSE_CALIBRATION_H

#include "wire.h"

#include <stdbool.h>

enum {
    SK_FACE_VALIDATE = 6,
    SK_FACE_GYRO = 7,
    SK_FACE_AUTO = 8,
    SK_CAPTURE_RUNNING = 0,
    SK_CAPTURE_COMPLETE = 1,
    SK_CAPTURE_FAILED = 2,
};

struct sk_stats {
    unsigned n;
    float mean[6];
    float m2[6];
};

struct sk_capture {
    struct sk_stats stats;
    uint32_t first_us;
    uint32_t last_us;
    uint32_t last_seq;
    float settled_accel[3];
    float settled_gyro[3];
    uint8_t face;
    bool settled;
    bool have_sample;
};

struct sk_faces {
    float accel[6][3];
    uint8_t completed;
};

void sk_cal_default(struct sk_cal *cal);
bool sk_cal_valid(const struct sk_cal *cal, uint8_t bits);
void sk_capture_reset(struct sk_capture *capture, uint8_t face);
bool sk_capture_add(struct sk_capture *capture, const struct sk_sample *sample,
                    const struct sk_cal *cal, uint8_t bits, uint8_t *percent);
uint8_t sk_capture_finish(const struct sk_capture *capture, struct sk_faces *faces,
                          struct sk_cal *cal, uint8_t *bits, bool *changed);

#endif

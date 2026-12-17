#include "calibration.h"

#include <math.h>
#include <string.h>

#define GRAVITY 9.80665f
#define ACCEL_PER_COUNT (GRAVITY * 0.000488f)
#define GYRO_PER_COUNT (0.070f * (3.14159265358979323846f / 180.0f))
#define SETTLE_US UINT32_C(750000)
#define CAPTURE_US UINT32_C(5000000)
#define ACCEL_STD_MAX 0.09f
#define GYRO_STD_MAX 0.009f
#define ALL_FACES 0x3fu

static float norm2(const float vector[3])
{
    return vector[0] * vector[0] + vector[1] * vector[1] + vector[2] * vector[2];
}

void sk_cal_default(struct sk_cal *cal)
{
    *cal = (struct sk_cal){ .accel_scale = { 1.0f, 1.0f, 1.0f } };
}

bool sk_cal_valid(const struct sk_cal *cal, uint8_t bits)
{
    if ((bits & ~(SK_CAL_ACCEL | SK_CAL_GYRO | SK_CAL_VALIDATED)) != 0 ||
        ((bits & SK_CAL_VALIDATED) && !(bits & SK_CAL_ACCEL))) {
        return false;
    }
    for (size_t axis = 0; axis < 3; ++axis) {
        if (!isfinite(cal->accel_bias[axis]) || fabsf(cal->accel_bias[axis]) > 1.0f ||
            !isfinite(cal->accel_scale[axis]) || cal->accel_scale[axis] < 0.85f ||
            cal->accel_scale[axis] > 1.15f || !isfinite(cal->gyro_bias[axis]) ||
            fabsf(cal->gyro_bias[axis]) > 0.12f) {
            return false;
        }
        if ((!(bits & SK_CAL_ACCEL) &&
             (cal->accel_bias[axis] != 0.0f || cal->accel_scale[axis] != 1.0f)) ||
            (!(bits & SK_CAL_GYRO) && cal->gyro_bias[axis] != 0.0f)) {
            return false;
        }
    }
    return true;
}

void sk_capture_reset(struct sk_capture *capture, uint8_t face)
{
    *capture = (struct sk_capture){ .face = face };
}

static void stats_add(struct sk_stats *stats, const float values[6])
{
    ++stats->n;
    for (size_t i = 0; i < 6; ++i) {
        float delta = values[i] - stats->mean[i];

        stats->mean[i] += delta / (float)stats->n;
        stats->m2[i] += delta * (values[i] - stats->mean[i]);
    }
}

static bool quiet_variance(const struct sk_stats *stats)
{
    for (size_t i = 0; i < 6; ++i) {
        float limit = i < 3 ? ACCEL_STD_MAX : GYRO_STD_MAX;

        if (stats->m2[i] > (float)(stats->n - 1) * limit * limit) {
            return false;
        }
    }
    return true;
}

static bool plausible_pose(uint8_t face, const float accel[3])
{
    float length2 = norm2(accel);

    if (length2 < (0.85f * GRAVITY) * (0.85f * GRAVITY) ||
        length2 > (1.15f * GRAVITY) * (1.15f * GRAVITY)) {
        return false;
    }
    if (face < SK_FACE_VALIDATE) {
        size_t normal = face / 2;
        float sign = face % 2 ? -1.0f : 1.0f;

        return sign * accel[normal] > 0.85f * GRAVITY &&
               fabsf(accel[(normal + 1) % 3]) < 0.22f * GRAVITY &&
               fabsf(accel[(normal + 2) % 3]) < 0.22f * GRAVITY;
    }
    if (face == SK_FACE_VALIDATE) {
        return accel[0] > 0.35f * GRAVITY && accel[1] > 0.35f * GRAVITY &&
               accel[2] > 0.35f * GRAVITY;
    }
    return true;
}

bool sk_capture_add(struct sk_capture *capture, const struct sk_sample *sample,
                    const struct sk_cal *cal, uint8_t bits, uint8_t *percent)
{
    float values[6];
    float residual[3];
    uint8_t face = capture->face;
    float rate_limit = 0.12f;
    uint32_t delta_us = sample->us - capture->last_us;

    *percent = 0;
    if (capture->have_sample &&
        (sample->seq != capture->last_seq + UINT32_C(1) ||
         delta_us < 2000 || delta_us > 9000)) {
        sk_capture_reset(capture, face);
    }
    for (size_t axis = 0; axis < 3; ++axis) {
        values[axis] = sample->accel[axis] * ACCEL_PER_COUNT;
        values[axis + 3] = sample->gyro[axis] * GYRO_PER_COUNT;
        residual[axis] = values[axis + 3];
        if ((bits & SK_CAL_GYRO) && face != SK_FACE_GYRO) {
            residual[axis] -= cal->gyro_bias[axis];
        }
    }
    if (face == SK_FACE_AUTO) {
        rate_limit = (bits & SK_CAL_GYRO) ? 0.018f : 0.040f;
    } else if (face != SK_FACE_GYRO && (bits & SK_CAL_GYRO)) {
        rate_limit = 0.035f;
    }
    if (norm2(residual) > rate_limit * rate_limit || !plausible_pose(face, values)) {
        sk_capture_reset(capture, face);
        return false;
    }
    if (capture->settled) {
        float accel_delta[3];
        float gyro_delta[3];

        for (size_t axis = 0; axis < 3; ++axis) {
            accel_delta[axis] = values[axis] - capture->settled_accel[axis];
            gyro_delta[axis] = values[axis + 3] - capture->settled_gyro[axis];
        }
        if (norm2(accel_delta) > 0.28f * 0.28f || norm2(gyro_delta) > 0.028f * 0.028f) {
            sk_capture_reset(capture, face);
            return false;
        }
    }

    if (capture->stats.n == 0) {
        capture->first_us = sample->us;
    }
    capture->last_us = sample->us;
    capture->last_seq = sample->seq;
    capture->have_sample = true;
    stats_add(&capture->stats, values);
    if (capture->stats.n >= 24 && !quiet_variance(&capture->stats)) {
        sk_capture_reset(capture, face);
        return false;
    }

    uint32_t elapsed = sample->us - capture->first_us;

    if (!capture->settled) {
        if (elapsed >= SETTLE_US && capture->stats.n >= 145) {
            memcpy(capture->settled_accel, capture->stats.mean,
                   sizeof(capture->settled_accel));
            memcpy(capture->settled_gyro, capture->stats.mean + 3,
                   sizeof(capture->settled_gyro));
            capture->stats = (struct sk_stats){ 0 };
            capture->settled = true;
        }
        return false;
    }

    if (elapsed >= CAPTURE_US && capture->stats.n >= 990) {
        *percent = 100;
        return true;
    }
    *percent = (uint8_t)(elapsed >= CAPTURE_US ? 99 : elapsed / (CAPTURE_US / 100));
    return false;
}

static bool solve_accel(const struct sk_faces *faces, struct sk_cal *cal)
{
    for (size_t axis = 0; axis < 3; ++axis) {
        float positive = faces->accel[2 * axis][axis];
        float negative = faces->accel[2 * axis + 1][axis];
        float span = positive - negative;

        if (span < 1.7f * GRAVITY) {
            return false;
        }
        cal->accel_bias[axis] = (positive + negative) * 0.5f;
        cal->accel_scale[axis] = 2.0f * GRAVITY / span;
    }
    for (size_t face = 0; face < 6; ++face) {
        for (size_t axis = 0; axis < 3; ++axis) {
            float corrected = cal->accel_scale[axis] *
                              (faces->accel[face][axis] - cal->accel_bias[axis]);
            float expected = axis != face / 2 ? 0.0f : (face % 2 ? -GRAVITY : GRAVITY);

            if (fabsf(corrected - expected) > 0.45f) {
                return false;
            }
        }
    }
    return true;
}

uint8_t sk_capture_finish(const struct sk_capture *capture, struct sk_faces *faces,
                          struct sk_cal *cal, uint8_t *bits, bool *changed)
{
    uint8_t face = capture->face;
    struct sk_cal candidate = *cal;
    uint8_t candidate_bits = *bits;
    bool passed = true;

    *changed = false;
    if (face < SK_FACE_VALIDATE) {
        memcpy(faces->accel[face], capture->stats.mean, sizeof(faces->accel[face]));
        faces->completed |= 1u << face;
        if (faces->completed != ALL_FACES) {
            return SK_CAPTURE_COMPLETE;
        }
        /* Keep the five earlier poses available when the last pose needs a retry. */
        faces->completed &= ~(1u << face);
        if (!solve_accel(faces, &candidate)) {
            return SK_CAPTURE_FAILED;
        }
        candidate_bits = (candidate_bits | SK_CAL_ACCEL) & ~SK_CAL_VALIDATED;
    } else if (face == SK_FACE_VALIDATE) {
        float corrected[3];
        float error[3];
        const float expected = GRAVITY * 0.57735026919f;

        for (size_t axis = 0; axis < 3; ++axis) {
            corrected[axis] = cal->accel_scale[axis] *
                              (capture->stats.mean[axis] - cal->accel_bias[axis]);
            error[axis] = corrected[axis] - expected;
        }
        passed = (*bits & SK_CAL_ACCEL) && norm2(error) <= 0.40f * 0.40f &&
                 fabsf(sqrtf(norm2(corrected)) - GRAVITY) <= 0.20f;
        candidate_bits &= ~SK_CAL_VALIDATED;
        if (passed) {
            candidate_bits |= SK_CAL_VALIDATED;
        } else if (candidate_bits == *bits) {
            return SK_CAPTURE_FAILED;
        }
    } else {
        float largest_delta = 0.0f;

        for (size_t axis = 0; axis < 3; ++axis) {
            float measured = capture->stats.mean[axis + 3];
            float delta = measured - cal->gyro_bias[axis];

            if (face == SK_FACE_AUTO && (*bits & SK_CAL_GYRO)) {
                delta *= 0.25f;
                delta = fmaxf(-0.002f, fminf(0.002f, delta));
            }
            candidate.gyro_bias[axis] = cal->gyro_bias[axis] + delta;
            largest_delta = fmaxf(largest_delta, fabsf(delta));
        }
        if (face == SK_FACE_AUTO && (*bits & SK_CAL_GYRO) && largest_delta < 0.0005f) {
            return SK_CAPTURE_COMPLETE;
        }
        candidate_bits |= SK_CAL_GYRO;
    }
    if (!sk_cal_valid(&candidate, candidate_bits)) {
        return SK_CAPTURE_FAILED;
    }
    candidate.revision += UINT32_C(1);
    *cal = candidate;
    *bits = candidate_bits;
    *changed = true;
    return passed ? SK_CAPTURE_COMPLETE : SK_CAPTURE_FAILED;
}

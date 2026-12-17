#include "device.h"

#include <errno.h>
#include <zephyr/drivers/adc.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/drivers/hwinfo.h>
#include <zephyr/drivers/watchdog.h>
#include <zephyr/random/random.h>
#include <zephyr/sys/byteorder.h>

enum {
    ACTIVE_POLL_MS = 140,
    STALL_MS = 320,
    IMU_RETRY_MS = 1000,
    BATTERY_MS = 30000,
    TEMPERATURE_MS = 1000,
    GUIDED_TIMEOUT_MS = 60000,
    AUTO_UPDATE_MS = 600000,
    AUTO_RECHECK_MS = 15000,
    WATCHDOG_MS = 8000,
};

static const struct gpio_dt_spec battery_enable =
    GPIO_DT_SPEC_GET(DT_PATH(zephyr_user), battery_enable_gpios);
static const struct adc_dt_spec battery_adc = ADC_DT_SPEC_GET(DT_PATH(zephyr_user));
static const struct device *const watchdog = DEVICE_DT_GET(DT_ALIAS(watchdog0));
K_SEM_DEFINE(sk_wake, 0, 1);

struct acquisition {
    struct sk_cal cal;
    struct sk_faces faces;
    struct sk_capture guided;
    struct sk_capture automatic;
    struct sk_request request;
    int64_t guided_deadline;
    int64_t next_auto;
    uint32_t auto_stream;
    uint32_t filtered_stream;
    uint32_t sequence;
    uint8_t bits;
    uint8_t last_progress;
};

static int watchdog_start(void)
{
    const struct wdt_timeout_cfg config = {
        .window = { .min = 0, .max = WATCHDOG_MS },
        .flags = WDT_FLAG_RESET_SOC,
    };

    if (!device_is_ready(watchdog)) {
        return -ENODEV;
    }
    int channel = wdt_install_timeout(watchdog, &config);

    if (channel < 0) {
        return channel;
    }
    int rc = wdt_setup(watchdog, 0);

    return rc < 0 ? rc : channel;
}

static bool battery_init(void)
{
    /* Seeed recommends leaving P0.14 low, including during USB charging. */
    return gpio_is_ready_dt(&battery_enable) &&
           gpio_pin_configure_dt(&battery_enable, GPIO_OUTPUT_ACTIVE) == 0 &&
           adc_is_ready_dt(&battery_adc) && adc_channel_setup_dt(&battery_adc) == 0;
}

static uint16_t battery_read(void)
{
    int16_t raw;
    struct adc_sequence sequence = { .buffer = &raw, .buffer_size = sizeof(raw) };

    if (adc_sequence_init_dt(&battery_adc, &sequence) != 0 ||
        adc_read_dt(&battery_adc, &sequence) != 0) {
        return 0;
    }
    int32_t mv = raw;

    if (adc_raw_to_millivolts_dt(&battery_adc, &mv) != 0) {
        return 0;
    }
    mv = (mv * 1510 + 255) / 510;
    return mv >= 1800 && mv <= 5000 ? (uint16_t)mv : 0;
}

static void reset_windows(struct acquisition *acq)
{
    sk_capture_reset(&acq->guided, acq->request.face);
    sk_capture_reset(&acq->automatic, SK_FACE_AUTO);
}

static void report_progress(struct acquisition *acq, uint8_t percent, uint8_t status)
{
    if (status != SK_CAPTURE_RUNNING || acq->last_progress != percent) {
        sk_ble_progress(&acq->request, percent, status);
        acq->last_progress = percent;
    }
}

static void check_request(struct acquisition *acq, int64_t now)
{
    struct sk_link_state link = sk_ble_state();

    if (acq->request.ticket != link.capture_ticket) {
        acq->request.ticket = 0;
    }
    struct sk_request request;

    if (sk_ble_request(&request)) {
        acq->request = request;
        acq->guided_deadline = now + GUIDED_TIMEOUT_MS;
        acq->last_progress = UINT8_MAX;
        reset_windows(acq);
        if (request.face == SK_FACE_VALIDATE && !(acq->bits & SK_CAL_ACCEL)) {
            sk_ble_error(SK_ERR_CAL, 0);
            report_progress(acq, 0, SK_CAPTURE_FAILED);
            acq->request.ticket = 0;
        } else {
            report_progress(acq, 0, SK_CAPTURE_RUNNING);
        }
    }
    if (acq->request.ticket != 0 && now >= acq->guided_deadline) {
        sk_ble_error(SK_ERR_CAL, 0);
        report_progress(acq, acq->last_progress, SK_CAPTURE_FAILED);
        acq->request.ticket = 0;
    }
}

static uint8_t finish_capture(struct acquisition *acq, const struct sk_capture *capture,
                              int64_t now)
{
    struct sk_cal candidate = acq->cal;
    uint8_t bits = acq->bits;
    bool changed;
    uint8_t status = sk_capture_finish(capture, &acq->faces, &candidate, &bits, &changed);

    if (changed) {
        if (sk_storage_cal(&candidate, bits) != 0) {
            sk_ble_error(SK_ERR_FLASH, 0);
            return SK_CAPTURE_FAILED;
        }
        acq->cal = candidate;
        acq->bits = bits;
        if (capture->face < SK_FACE_VALIDATE) {
            acq->faces.completed = 0;
        }
        if (capture->face >= SK_FACE_GYRO) {
            acq->next_auto = now + AUTO_UPDATE_MS;
        }
        sk_ble_cal(&candidate, bits);
    }
    return status;
}

static void calibration_sample(struct acquisition *acq, const struct sk_sample *sample,
                               struct sk_link_state link, int64_t now)
{
    uint8_t percent;

    if (acq->request.ticket != 0) {
        if (sample->us - acq->request.received_us >= UINT32_C(0x80000000)) {
            return;
        }
        if (sk_capture_add(&acq->guided, sample, &acq->cal, acq->bits, &percent)) {
            if (sk_ble_state().capture_ticket == acq->request.ticket) {
                uint8_t status = finish_capture(acq, &acq->guided, now);

                sk_ble_error(status == SK_CAPTURE_FAILED ? SK_ERR_CAL : 0,
                             status == SK_CAPTURE_COMPLETE ? SK_ERR_CAL : 0);
                report_progress(acq, percent, status);
            }
            acq->request.ticket = 0;
        } else {
            report_progress(acq, percent, SK_CAPTURE_RUNNING);
        }
        return;
    }
    if (!link.streaming || now < acq->next_auto) {
        return;
    }
    if (acq->auto_stream != link.stream) {
        sk_capture_reset(&acq->automatic, SK_FACE_AUTO);
        acq->auto_stream = link.stream;
    }
    if (sk_capture_add(&acq->automatic, sample, &acq->cal, acq->bits, &percent)) {
        if (sk_ble_state().stream == link.stream) {
            acq->next_auto = now + AUTO_RECHECK_MS;
            uint8_t status = finish_capture(acq, &acq->automatic, now);

            if (status == SK_CAPTURE_FAILED) {
                acq->next_auto = now + AUTO_UPDATE_MS;
                sk_ble_error(SK_ERR_CAL, 0);
            }
        }
        sk_capture_reset(&acq->automatic, SK_FACE_AUTO);
    }
}

static void buffer_samples(struct acquisition *acq, struct sk_sample *samples, size_t count,
                           struct sk_link_state link, int16_t temperature, int64_t now)
{
    size_t first = 0;

    for (size_t i = 0; i < count; ++i) {
        samples[i].seq = acq->sequence++;
    }
    if (link.streaming) {
        if (acq->filtered_stream != link.stream) {
            while (first < count &&
                   samples[first].us - link.stream_since_us >= UINT32_C(0x80000000)) {
                ++first;
            }
        }
        if (first < count) {
            acq->filtered_stream = link.stream;
            sk_ble_samples(samples + first, count - first, link.stream, temperature);
        }
    }
    for (size_t i = 0; i < count; ++i) {
        calibration_sample(acq, &samples[i], link, now);
    }
}

int main(void)
{
    int watchdog_channel = watchdog_start();
    struct sk_info info = { .boot = sys_rand32_get() };
    struct acquisition acq = { 0 };
    uint8_t hardware_id[8];

    if (watchdog_channel < 0) {
        return watchdog_channel;
    }
    if (hwinfo_get_device_id(hardware_id, sizeof(hardware_id)) != (ssize_t)sizeof(hardware_id)) {
        return -EIO;
    }
    info.hardware_id = sys_get_be64(hardware_id);
    if (sk_storage_load(&info, &acq.cal) != 0) {
        info.errors |= SK_ERR_FLASH;
    }
    acq.bits = info.cal_bits;
    if (acq.bits & SK_CAL_GYRO) {
        acq.next_auto = k_uptime_get() + AUTO_UPDATE_MS;
    }
    reset_windows(&acq);
    bool battery_ready = battery_init();

    if (battery_ready) {
        info.battery_mv = battery_read();
    }
    int rc = sk_ble_start(&info, &acq.cal);

    if (rc != 0) {
        return rc;
    }

    int64_t next_battery = k_uptime_get() + BATTERY_MS;
    int64_t next_temperature = 0;
    int64_t last_sample = 0;
    int64_t next_imu = 0;
    int16_t temperature = SK_TEMP_MISSING;
    bool running = false;
    bool needs_stop = false;

    for (;;) {
        wdt_feed(watchdog, watchdog_channel);
        int64_t now = k_uptime_get();

        check_request(&acq, now);
        struct sk_link_state link = sk_ble_state();
        bool need_imu = link.streaming || acq.request.ticket != 0;

        if (need_imu && !running && now >= next_imu) {
            rc = sk_imu_start();
            needs_stop = true;
            if (rc == 0) {
                running = true;
                last_sample = k_uptime_get();
                next_temperature = last_sample;
            } else {
                sk_ble_error(SK_ERR_SENSOR, 0);
                next_imu = k_uptime_get() + IMU_RETRY_MS;
            }
        }

        if (running && need_imu) {
            struct sk_sample samples[SK_IMU_BURST];
            int count = sk_imu_read(samples);

            now = k_uptime_get();
            if (count < 0 || (count == 0 && now - last_sample >= STALL_MS)) {
                uint8_t fault = count == -EOVERFLOW || count == -EBADMSG ?
                                SK_ERR_FIFO : SK_ERR_SENSOR | SK_ERR_FIFO;

                sk_ble_error(fault, 0);
                next_imu = now + IMU_RETRY_MS;
                running = false;
            } else if (count > 0) {
                last_sample = now;
                if (now >= next_temperature) {
                    rc = sk_imu_temperature(&temperature);
                    sk_ble_error(rc < 0 ? SK_ERR_SENSOR : 0, rc == 0 ? SK_ERR_SENSOR : 0);
                    next_temperature = now + TEMPERATURE_MS;
                }
                buffer_samples(&acq, samples, (size_t)count, link, temperature, now);
                if (count == SK_IMU_BURST) {
                    k_sem_give(&sk_wake);
                }
            }
        }

        if ((!need_imu || !running) && needs_stop) {
            if (sk_imu_stop() == 0) {
                needs_stop = false;
            } else {
                sk_ble_error(SK_ERR_SENSOR, 0);
            }
            if (running || last_sample != 0) {
                ++acq.sequence; /* Explicit gap if lost FIFO frames cannot be counted. */
            }
            running = false;
            last_sample = 0;
            temperature = SK_TEMP_MISSING;
            reset_windows(&acq);
        }

        if (now >= next_battery) {
            if (!battery_ready) {
                battery_ready = battery_init();
            }
            sk_ble_battery(battery_ready ? battery_read() : 0);
            next_battery = now + BATTERY_MS;
        }
        int wait_ms = running ? ACTIVE_POLL_MS : IMU_RETRY_MS;

        if (need_imu && !running) {
            wait_ms = (int)CLAMP(next_imu - k_uptime_get(), 1, IMU_RETRY_MS);
        }
        k_sem_take(&sk_wake, K_MSEC(wait_ms));
    }
}

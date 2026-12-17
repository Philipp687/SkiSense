#include "device.h"
#include "fifo_frame.h"

#include <errno.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/drivers/i2c.h>
#include <zephyr/sys/byteorder.h>

#define IMU_NODE DT_NODELABEL(lsm6ds3tr_c)

enum {
    FIFO_CTRL1 = 0x06, FIFO_CTRL5 = 0x0a, INT1_CTRL = 0x0d, WHO_AM_I = 0x0f,
    CTRL1_XL = 0x10, CTRL2_G = 0x11, CTRL3_C = 0x12, CTRL10_C = 0x19,
    OUT_TEMP_L = 0x20, FIFO_STATUS1 = 0x3a, FIFO_DATA_OUT_L = 0x3e,
    TIMESTAMP0 = 0x40, WAKE_UP_DUR = 0x5c,
    FIFO_FULL_OR_OVERRUN = 0x60,
    FIFO_WATERMARK_FRAMES = 8,
};

static const struct i2c_dt_spec bus = I2C_DT_SPEC_GET(IMU_NODE);
static const struct gpio_dt_spec irq = GPIO_DT_SPEC_GET(IMU_NODE, irq_gpios);
static struct gpio_callback irq_callback;
static bool irq_installed;
static bool have_previous;
static uint32_t previous_ticks;
static uint32_t previous_us;

static void fifo_irq(const struct device *device, struct gpio_callback *callback, uint32_t pins)
{
    (void)device;
    (void)callback;
    (void)pins;
    k_sem_give(&sk_wake);
}

static int write_reg(uint8_t reg, uint8_t value)
{
    return i2c_reg_write_byte_dt(&bus, reg, value);
}

static int read_regs(uint8_t reg, uint8_t *bytes, size_t count)
{
    return i2c_burst_read_dt(&bus, reg, bytes, count);
}

int sk_imu_stop(void)
{
    if (!i2c_is_ready_dt(&bus)) {
        return -ENODEV;
    }
    int irq_rc = irq_installed ? gpio_pin_interrupt_configure_dt(&irq, GPIO_INT_DISABLE) : 0;
    int rc = write_reg(FIFO_CTRL5, 0);
    const uint8_t odr_off[] = { 0, 0 };
    int odr_rc = i2c_burst_write_dt(&bus, CTRL1_XL, odr_off, sizeof(odr_off));

    have_previous = false;
    if (irq_rc < 0) {
        return irq_rc;
    }
    return rc < 0 ? rc : odr_rc;
}

int sk_imu_start(void)
{
    uint8_t value;
    int rc;

    if (!i2c_is_ready_dt(&bus) || !gpio_is_ready_dt(&irq)) {
        return -ENODEV;
    }
    if (!irq_installed) {
        rc = gpio_pin_configure_dt(&irq, GPIO_INPUT);
        if (rc < 0) {
            return rc;
        }
        gpio_init_callback(&irq_callback, fifo_irq, BIT(irq.pin));
        rc = gpio_add_callback(irq.port, &irq_callback);
        if (rc < 0) {
            return rc;
        }
        irq_installed = true;
    }
    have_previous = false;

    rc = read_regs(WHO_AM_I, &value, 1);
    if (rc < 0 || value != 0x6a) {
        return -ENODEV;
    }
    rc = write_reg(CTRL3_C, 0x01); /* SW_RESET */
    if (rc < 0) {
        return rc;
    }
    for (unsigned attempt = 0; attempt < 20; ++attempt) {
        k_sleep(K_MSEC(1));
        rc = read_regs(CTRL3_C, &value, 1);
        if (rc < 0 || !(value & 1u)) {
            break;
        }
    }
    if (rc < 0 || (value & 1u)) {
        return rc < 0 ? rc : -ETIMEDOUT;
    }

    static const struct { uint8_t reg; uint8_t value; } setup[] = {
        { CTRL3_C, 0x44 },   /* BDU, address increment, little-endian */
        { WAKE_UP_DUR, 0x10 }, /* 25 us timestamp resolution */
        { CTRL1_XL, 0x54 },  /* 208 Hz, 16 g */
        { CTRL2_G, 0x5c },   /* 208 Hz, 2000 dps */
        { CTRL10_C, 0x34 },  /* timestamp, pedometer and embedded functions */
        { INT1_CTRL, 0x38 }, /* FIFO full, overrun and watermark */
    };
    for (size_t i = 0; i < ARRAY_SIZE(setup); ++i) {
        rc = write_reg(setup[i].reg, setup[i].value);
        if (rc < 0) {
            return rc;
        }
    }

    /* Watermark words, timestamp DS4, gyro/accel and DS4 without decimation. */
    const uint8_t fifo[] = {
        FIFO_WATERMARK_FRAMES * SK_FIFO_WORDS, 0x80, 0x09,
        0x08, /* FIFO_CTRL4 DEC_DS4_FIFO[5:3] = 001, DS3 disabled */
    };

    rc = i2c_burst_write_dt(&bus, FIFO_CTRL1, fifo, sizeof(fifo));
    if (rc < 0) {
        return rc;
    }
    k_sleep(K_MSEC(100));
    rc = gpio_pin_interrupt_configure_dt(&irq, GPIO_INT_EDGE_TO_ACTIVE);
    if (rc < 0) {
        return rc;
    }
    return write_reg(FIFO_CTRL5, 0x2e); /* 208 Hz, continuous FIFO */
}

/* Check two reads to reject a carry across the counter's byte reads. */
static int clock_pair(uint32_t *ticks, uint32_t *device_us)
{
    for (unsigned attempt = 0; attempt < 3; ++attempt) {
        uint8_t a[3];
        uint8_t b[3];
        uint32_t begin = sk_clock_us();
        int rc = read_regs(TIMESTAMP0, a, sizeof(a));
        uint32_t middle = sk_clock_us();

        if (rc < 0) {
            return rc;
        }
        rc = read_regs(TIMESTAMP0, b, sizeof(b));
        uint32_t end = sk_clock_us();

        if (rc < 0) {
            return rc;
        }

        uint32_t tick_delta = (sys_get_le24(b) - sys_get_le24(a)) & SK_FIFO_TICK_MASK;
        uint32_t elapsed = end - begin;

        if (elapsed <= 1800 && tick_delta != 0 &&
            tick_delta * SK_FIFO_TICK_US <= elapsed + 60) {
            *ticks = sys_get_le24(b);
            *device_us = middle + (end - middle) / 2;
            return 0;
        }
    }
    return -EBADMSG;
}

int sk_imu_read(struct sk_sample out[SK_IMU_BURST])
{
    uint8_t status[4];
    int rc = read_regs(FIFO_STATUS1, status, sizeof(status));

    if (rc < 0) {
        return rc;
    }
    if (status[1] & FIFO_FULL_OR_OVERRUN) {
        return -EOVERFLOW;
    }
    unsigned words = sys_get_le16(status) & 0x07ffu;
    size_t count = MIN(words / SK_FIFO_WORDS, SK_IMU_BURST);

    if (count == 0) {
        return 0;
    }
    if ((sys_get_le16(status + 2) & 0x03ffu) != 0) {
        return -EBADMSG;
    }
    uint8_t raw[SK_IMU_BURST * SK_FIFO_FRAME_BYTES];

    rc = read_regs(FIFO_DATA_OUT_L, raw, count * SK_FIFO_FRAME_BYTES);
    if (rc < 0) {
        return rc;
    }
    /* In continuous mode an overrun during the burst may have corrupted its pattern. */
    rc = read_regs(FIFO_STATUS1, status, sizeof(status));
    if (rc < 0) {
        return rc;
    }
    if ((status[1] & FIFO_FULL_OR_OVERRUN) || (sys_get_le16(status + 2) & 0x03ffu)) {
        return -EOVERFLOW;
    }

    uint32_t now_ticks;
    uint32_t now_us;

    rc = clock_pair(&now_ticks, &now_us);
    if (rc < 0) {
        return rc;
    }
    for (size_t i = 0; i < count; ++i) {
        const uint8_t *frame = raw + i * SK_FIFO_FRAME_BYTES;
        uint32_t ticks = sk_fifo_ticks(frame);
        uint32_t age_ticks = (now_ticks - ticks) & SK_FIFO_TICK_MASK;
        uint32_t spacing = (ticks - previous_ticks) & SK_FIFO_TICK_MASK;
        uint32_t stamp = now_us - age_ticks * SK_FIFO_TICK_US;
        uint32_t step_us = stamp - previous_us;

        if (age_ticks > 48000 || (have_previous &&
            (spacing < 120 || spacing > 280 || step_us < 2000 || step_us > 9000))) {
            return -EBADMSG;
        }
        sk_fifo_counts(&out[i], frame);
        out[i].us = stamp;
        previous_ticks = ticks;
        previous_us = stamp;
        have_previous = true;
    }
    return (int)count;
}

int sk_imu_temperature(int16_t *value)
{
    uint8_t bytes[2];
    int rc = read_regs(OUT_TEMP_L, bytes, sizeof(bytes));

    *value = rc < 0 ? SK_TEMP_MISSING : sk_fifo_count(bytes);
    return rc;
}

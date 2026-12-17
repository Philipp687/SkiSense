#include "device.h"

#include <errno.h>
#include <string.h>
#include <zephyr/bluetooth/att.h>
#include <zephyr/bluetooth/bluetooth.h>
#include <zephyr/bluetooth/conn.h>
#include <zephyr/bluetooth/gatt.h>
#include <zephyr/bluetooth/hci.h>
#include <zephyr/bluetooth/uuid.h>

#define SK_UUID(first) BT_UUID_128_ENCODE(first, 0x9b72, 0x4c41, 0x82a1, 0x518976ad0100)
#define SERVICE_UUID SK_UUID(0x79310000)

enum { RAW_CAPACITY = 128, ECHO_CAPACITY = 8, ECHO_LIFETIME_MS = 1000 };
enum { ROLE_OP = 1, ECHO_OP = 2, CAPTURE_OP = 3 };

struct echo {
    uint32_t us;
    int64_t deadline;
    uint8_t token;
};

struct progress {
    uint32_t serial;
    uint8_t face;
    uint8_t percent;
    uint8_t status;
    bool pending;
};

static struct {
    struct bt_conn *conn;
    struct sk_info info;
    struct sk_cal cal;
    struct sk_cal read_cal;
    struct sk_diag_log diag;
    uint8_t read_diag[SK_DIAG_BYTES];
    uint16_t read_diag_len;
    uint32_t epoch;
    uint32_t stream;
    uint32_t stream_since_us;
    uint32_t info_serial;
    uint32_t next_ticket;
    uint32_t capture_ticket;
    uint32_t control_epoch;
    uint16_t mtu;
    bool advertising;
    bool data_ccc;
    bool info_ccc;
    bool control_ccc;
    struct sk_request request;
    struct progress progress;
    struct echo echoes[ECHO_CAPACITY];
    size_t echo_head;
    size_t echo_count;
    struct sk_sample raw[RAW_CAPACITY];
    size_t raw_head;
    size_t raw_count;
    int16_t temperature;
} radio;
K_MUTEX_DEFINE(radio_lock);
BUILD_ASSERT(SK_DIAG_BYTES <= 512);

/* Producers and read snapshots share radio_lock. Startup records before bt_enable. */
static void record_event(uint8_t type, uint8_t arg0, uint8_t arg1, uint32_t value)
{
    sk_diag_push(&radio.diag, (struct sk_diag_event){
        .us = sk_clock_us(), .value = value, .type = type, .arg0 = arg0, .arg1 = arg1,
    });
}

static void record_error_change(uint8_t previous, uint8_t current)
{
    if (previous != current) {
        record_event(SK_DIAG_ERRORS, previous, current, 0);
    }
}

static void tx_handler(struct k_work *work);
K_WORK_DELAYABLE_DEFINE(tx_work, tx_handler);

static void kick_tx(void)
{
    k_work_reschedule(&tx_work, K_NO_WAIT);
}

static void new_stream(void)
{
    ++radio.stream;
    radio.stream_since_us = sk_clock_us();
    radio.raw_head = 0;
    radio.raw_count = 0;
    radio.temperature = SK_TEMP_MISSING;
}

static bool streaming(void)
{
    return radio.conn && radio.info.side != 0 && radio.data_ccc && radio.mtu >= 35;
}

static struct sk_info info_snapshot(void)
{
    struct sk_info info = radio.info;
    info.cal_bits |= (uint8_t)((radio.cal.revision & 31u) << 3);

    if (radio.conn && radio.info.side != 0 && radio.data_ccc && radio.mtu < 35) {
        info.errors |= SK_ERR_LINK;
    }
    return info;
}

void sk_ble_error(uint8_t set, uint8_t clear)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    uint8_t errors = (radio.info.errors | set) & ~clear;
    bool changed = errors != radio.info.errors;

    if (changed) {
        record_error_change(radio.info.errors, errors);
        radio.info.errors = errors;
        ++radio.info_serial;
    }
    k_mutex_unlock(&radio_lock);
    if (changed) {
        kick_tx();
    }
}

void sk_ble_battery(uint16_t mv)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    bool changed = mv != radio.info.battery_mv;

    if (changed) {
        radio.info.battery_mv = mv;
        ++radio.info_serial;
    }
    k_mutex_unlock(&radio_lock);
    if (changed) {
        kick_tx();
    }
}

void sk_ble_cal(const struct sk_cal *cal, uint8_t bits)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    radio.cal = *cal;
    radio.info.cal_bits = bits;
    record_event(SK_DIAG_CAL, bits & 7u, 0, cal->revision);
    ++radio.info_serial;
    new_stream();
    k_mutex_unlock(&radio_lock);
    kick_tx();
}

struct sk_link_state sk_ble_state(void)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    struct sk_link_state state = {
        .stream = radio.stream,
        .stream_since_us = radio.stream_since_us,
        .capture_ticket = radio.capture_ticket,
        .streaming = streaming(),
    };

    k_mutex_unlock(&radio_lock);
    return state;
}

bool sk_ble_request(struct sk_request *out)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    *out = radio.request;
    radio.request.ticket = 0;
    k_mutex_unlock(&radio_lock);
    return out->ticket != 0;
}

void sk_ble_progress(const struct sk_request *request, uint8_t percent, uint8_t status)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    bool active = request->ticket == radio.capture_ticket;

    if (active) {
        if (status != SK_CAPTURE_RUNNING) {
            record_event(SK_DIAG_CAPTURE, request->face, status, percent);
        }
        radio.progress.face = request->face;
        radio.progress.percent = percent;
        radio.progress.status = status;
        radio.progress.pending = true;
        ++radio.progress.serial;
    }
    k_mutex_unlock(&radio_lock);
    if (active) {
        kick_tx();
    }
}

void sk_ble_samples(const struct sk_sample *samples, size_t count, uint32_t stream,
                    int16_t temperature)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    bool active = stream == radio.stream && streaming();

    if (active) {
        size_t accepted = MIN(count, RAW_CAPACITY - radio.raw_count);

        for (size_t i = 0; i < accepted; ++i) {
            size_t tail = (radio.raw_head + radio.raw_count) % RAW_CAPACITY;

            radio.raw[tail] = samples[i];
            ++radio.raw_count;
        }
        radio.temperature = temperature;
        if (accepted != count) {
            record_event(SK_DIAG_QUEUE_DROP, 0, 0, (uint32_t)(count - accepted));
            if (!(radio.info.errors & SK_ERR_QUEUE)) {
                record_error_change(radio.info.errors, radio.info.errors | SK_ERR_QUEUE);
                radio.info.errors |= SK_ERR_QUEUE;
                ++radio.info_serial;
            }
        }
    }
    k_mutex_unlock(&radio_lock);
    if (active) {
        kick_tx();
    }
}

static ssize_t info_read(struct bt_conn *conn, const struct bt_gatt_attr *attr,
                         void *buf, uint16_t len, uint16_t offset)
{
    uint8_t bytes[SK_INFO_BYTES];

    k_mutex_lock(&radio_lock, K_FOREVER);
    struct sk_info info = info_snapshot();

    k_mutex_unlock(&radio_lock);
    sk_encode_info(bytes, &info);
    return bt_gatt_attr_read(conn, attr, buf, len, offset, bytes, sizeof(bytes));
}

static ssize_t cal_read(struct bt_conn *conn, const struct bt_gatt_attr *attr,
                        void *buf, uint16_t len, uint16_t offset)
{
    uint8_t bytes[SK_CAL_BYTES];

    k_mutex_lock(&radio_lock, K_FOREVER);
    if (offset == 0) {
        radio.read_cal = radio.cal;
    }
    struct sk_cal cal = radio.read_cal;

    k_mutex_unlock(&radio_lock);
    sk_encode_cal(bytes, &cal);
    return bt_gatt_attr_read(conn, attr, buf, len, offset, bytes, sizeof(bytes));
}

static ssize_t set_role(uint8_t side)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    bool same = radio.info.side == side;

    k_mutex_unlock(&radio_lock);
    if (same) {
        return 2;
    }
    if (sk_storage_side(side) != 0) {
        sk_ble_error(SK_ERR_FLASH, 0);
        return BT_GATT_ERR(BT_ATT_ERR_UNLIKELY);
    }
    k_mutex_lock(&radio_lock, K_FOREVER);
    radio.info.side = side;
    ++radio.info_serial;
    new_stream();
    k_mutex_unlock(&radio_lock);
    kick_tx();
    k_sem_give(&sk_wake);
    return 2;
}

static ssize_t control_write(struct bt_conn *conn, const struct bt_gatt_attr *attr,
                             const void *buf, uint16_t len, uint16_t offset, uint8_t flags)
{
    uint32_t receipt = sk_clock_us();
    const uint8_t *bytes = buf;

    (void)attr;
    if (offset != 0) {
        return BT_GATT_ERR(BT_ATT_ERR_INVALID_OFFSET);
    }
    if (flags != 0) {
        return BT_GATT_ERR(BT_ATT_ERR_WRITE_NOT_PERMITTED);
    }
    if (len != 2) {
        return BT_GATT_ERR(BT_ATT_ERR_INVALID_ATTRIBUTE_LEN);
    }
    if (bytes[0] == ROLE_OP) {
        return bytes[1] <= 2 ? set_role(bytes[1]) : BT_GATT_ERR(BT_ATT_ERR_VALUE_NOT_ALLOWED);
    }

    ssize_t result = len;

    k_mutex_lock(&radio_lock, K_FOREVER);
    if (conn != radio.conn || !radio.control_ccc) {
        result = BT_GATT_ERR(BT_ATT_ERR_CCC_IMPROPER_CONF);
    } else if (bytes[0] == ECHO_OP) {
        if (radio.echo_count == ECHO_CAPACITY) {
            result = BT_GATT_ERR(BT_ATT_ERR_INSUFFICIENT_RESOURCES);
        } else {
            size_t tail = (radio.echo_head + radio.echo_count) % ECHO_CAPACITY;

            radio.echoes[tail] = (struct echo){
                .us = receipt, .deadline = k_uptime_get() + ECHO_LIFETIME_MS, .token = bytes[1],
            };
            ++radio.echo_count;
        }
    } else if (bytes[0] == CAPTURE_OP && bytes[1] <= SK_FACE_GYRO) {
        if (radio.capture_ticket != 0) {
            result = BT_GATT_ERR(BT_ATT_ERR_INSUFFICIENT_RESOURCES);
        } else {
            if (++radio.next_ticket == 0) {
                ++radio.next_ticket;
            }
            radio.capture_ticket = radio.next_ticket;
            radio.request = (struct sk_request){
                .ticket = radio.capture_ticket, .received_us = receipt, .face = bytes[1],
            };
        }
    } else {
        result = BT_GATT_ERR(BT_ATT_ERR_VALUE_NOT_ALLOWED);
    }
    k_mutex_unlock(&radio_lock);

    if (result > 0) {
        if (bytes[0] == CAPTURE_OP) {
            k_sem_give(&sk_wake);
        } else {
            kick_tx();
        }
    } else if (result == BT_GATT_ERR(BT_ATT_ERR_INSUFFICIENT_RESOURCES) && bytes[0] == ECHO_OP) {
        sk_ble_error(SK_ERR_LINK, 0);
    }
    return result;
}

static void data_ccc_changed(const struct bt_gatt_attr *attr, uint16_t value)
{
    (void)attr;
    k_mutex_lock(&radio_lock, K_FOREVER);
    radio.data_ccc = value == BT_GATT_CCC_NOTIFY;
    ++radio.info_serial;
    new_stream();
    k_mutex_unlock(&radio_lock);
    k_sem_give(&sk_wake);
    kick_tx();
}

static void info_ccc_changed(const struct bt_gatt_attr *attr, uint16_t value)
{
    (void)attr;
    k_mutex_lock(&radio_lock, K_FOREVER);
    radio.info_ccc = value == BT_GATT_CCC_NOTIFY;
    ++radio.info_serial;
    k_mutex_unlock(&radio_lock);
    kick_tx();
}

static void reset_control(void)
{
    ++radio.control_epoch;
    radio.capture_ticket = 0;
    radio.request.ticket = 0;
    radio.progress.pending = false;
    radio.echo_head = 0;
    radio.echo_count = 0;
}

static void control_ccc_changed(const struct bt_gatt_attr *attr, uint16_t value)
{
    (void)attr;
    k_mutex_lock(&radio_lock, K_FOREVER);
    radio.control_ccc = value == BT_GATT_CCC_NOTIFY;
    if (!radio.control_ccc) {
        reset_control();
    }
    k_mutex_unlock(&radio_lock);
    k_sem_give(&sk_wake);
}

static ssize_t diag_read(struct bt_conn *conn, const struct bt_gatt_attr *attr,
                         void *buf, uint16_t len, uint16_t offset)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    if (conn != radio.conn || (offset != 0 && radio.read_diag_len == 0)) {
        k_mutex_unlock(&radio_lock);
        return BT_GATT_ERR(BT_ATT_ERR_INVALID_OFFSET);
    }
    if (offset == 0) {
        radio.read_diag_len = sk_diag_encode(radio.read_diag, &radio.diag, radio.info.boot);
    }
    ssize_t rc = bt_gatt_attr_read(conn, attr, buf, len, offset, radio.read_diag,
                                   radio.read_diag_len);

    k_mutex_unlock(&radio_lock);
    return rc;
}

BT_GATT_SERVICE_DEFINE(skisense_service,
    BT_GATT_PRIMARY_SERVICE(BT_UUID_DECLARE_128(SERVICE_UUID)),
    BT_GATT_CHARACTERISTIC(BT_UUID_DECLARE_128(SK_UUID(0x79310001)), BT_GATT_CHRC_NOTIFY,
                           BT_GATT_PERM_NONE, NULL, NULL, NULL),
    BT_GATT_CCC(data_ccc_changed, BT_GATT_PERM_READ | BT_GATT_PERM_WRITE),
    BT_GATT_CHARACTERISTIC(BT_UUID_DECLARE_128(SK_UUID(0x79310002)),
                           BT_GATT_CHRC_READ | BT_GATT_CHRC_NOTIFY,
                           BT_GATT_PERM_READ, info_read, NULL, NULL),
    BT_GATT_CCC(info_ccc_changed, BT_GATT_PERM_READ | BT_GATT_PERM_WRITE),
    BT_GATT_CHARACTERISTIC(BT_UUID_DECLARE_128(SK_UUID(0x79310003)),
                           BT_GATT_CHRC_WRITE | BT_GATT_CHRC_NOTIFY,
                           BT_GATT_PERM_WRITE, NULL, control_write, NULL),
    BT_GATT_CCC(control_ccc_changed, BT_GATT_PERM_READ | BT_GATT_PERM_WRITE),
    BT_GATT_CHARACTERISTIC(BT_UUID_DECLARE_128(SK_UUID(0x79310004)), BT_GATT_CHRC_READ,
                           BT_GATT_PERM_READ, cal_read, NULL, NULL),
    BT_GATT_CHARACTERISTIC(BT_UUID_DECLARE_128(SK_UUID(0x79310005)), BT_GATT_CHRC_READ,
                           BT_GATT_PERM_READ, diag_read, NULL, NULL)
);

enum { DATA_ATTR = 2, INFO_ATTR = 5, CONTROL_ATTR = 8 };

static int notify(struct bt_conn *conn, size_t attr, const uint8_t *data, size_t len)
{
    return bt_gatt_notify(conn, &skisense_service.attrs[attr], data, len);
}

static void connected(struct bt_conn *conn, uint8_t error)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    radio.advertising = false;
    ++radio.epoch;
    record_event(SK_DIAG_LINK, error == 0 ? SK_DIAG_CONNECTED : SK_DIAG_CONNECT_FAILED,
                 error, radio.epoch);
    if (error == 0) {
        radio.conn = bt_conn_ref(conn);
        radio.read_diag_len = 0;
        radio.read_cal = radio.cal;
        radio.mtu = 23;
        new_stream();
    } else {
        record_error_change(radio.info.errors, radio.info.errors | SK_ERR_LINK);
        radio.info.errors |= SK_ERR_LINK;
        ++radio.info_serial;
    }
    k_mutex_unlock(&radio_lock);
    k_sem_give(&sk_wake);
    kick_tx();
}

static void disconnected(struct bt_conn *conn, uint8_t reason)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    struct bt_conn *old = radio.conn;

    if (old == conn) {
        radio.conn = NULL;
        radio.data_ccc = false;
        radio.info_ccc = false;
        radio.control_ccc = false;
        radio.read_diag_len = 0;
        ++radio.epoch;
        record_event(SK_DIAG_LINK, SK_DIAG_DISCONNECTED, reason, radio.epoch);
        reset_control();
        new_stream();
        if (reason != BT_HCI_ERR_REMOTE_USER_TERM_CONN &&
            reason != BT_HCI_ERR_LOCALHOST_TERM_CONN) {
            record_error_change(radio.info.errors, radio.info.errors | SK_ERR_LINK);
            radio.info.errors |= SK_ERR_LINK;
            ++radio.info_serial;
        }
    }
    k_mutex_unlock(&radio_lock);

    if (old == conn) {
        bt_conn_unref(old);
        k_sem_give(&sk_wake);
        kick_tx();
    }
}

BT_CONN_CB_DEFINE(link_callbacks) = {
    .connected = connected,
    .disconnected = disconnected,
    .recycled = kick_tx,
};

static void mtu_updated(struct bt_conn *conn, uint16_t tx, uint16_t rx)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    if (conn == radio.conn) {
        radio.mtu = MIN(tx, rx);
        ++radio.info_serial;
    }
    k_mutex_unlock(&radio_lock);
    k_sem_give(&sk_wake);
    kick_tx();
}

static struct bt_gatt_cb gatt_callbacks = { .att_mtu_updated = mtu_updated };

static const struct bt_data ad[] = {
    BT_DATA_BYTES(BT_DATA_FLAGS, BT_LE_AD_GENERAL | BT_LE_AD_NO_BREDR),
    BT_DATA_BYTES(BT_DATA_UUID128_ALL, SERVICE_UUID),
    BT_DATA(BT_DATA_NAME_COMPLETE, CONFIG_BT_DEVICE_NAME, sizeof(CONFIG_BT_DEVICE_NAME) - 1),
};

static void advertise(uint32_t epoch)
{
    /* 250–350 ms connectable advertisements while the IMU is idle. */
    int rc = bt_le_adv_start(BT_LE_ADV_PARAM(BT_LE_ADV_OPT_CONN, 400, 560, NULL),
                             ad, ARRAY_SIZE(ad), NULL, 0);

    k_mutex_lock(&radio_lock, K_FOREVER);
    bool relevant = radio.epoch == epoch && radio.conn == NULL;
    bool retry = relevant && rc != 0 && rc != -EALREADY;

    if (relevant) {
        radio.advertising = !retry;
        if (retry && rc != -ENOMEM && rc != -EAGAIN) {
            record_error_change(radio.info.errors, radio.info.errors | SK_ERR_LINK);
            radio.info.errors |= SK_ERR_LINK;
            ++radio.info_serial;
        }
    }
    k_mutex_unlock(&radio_lock);
    if (retry) {
        k_work_schedule(&tx_work, K_MSEC(400));
    }
}

static bool send_echo(struct bt_conn *conn)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    if (radio.conn != conn || !radio.control_ccc || radio.echo_count == 0) {
        k_mutex_unlock(&radio_lock);
        return false;
    }
    struct echo echo = radio.echoes[radio.echo_head];
    uint32_t epoch = radio.control_epoch;

    k_mutex_unlock(&radio_lock);

    uint8_t bytes[6] = { ECHO_OP, echo.token };
    bool expired = k_uptime_get() >= echo.deadline;

    sk_put_u32(bytes + 2, echo.us);
    if (!expired && notify(conn, CONTROL_ATTR, bytes, sizeof(bytes)) != 0) {
        return true;
    }
    k_mutex_lock(&radio_lock, K_FOREVER);
    if (epoch == radio.control_epoch) {
        radio.echo_head = (radio.echo_head + 1) % ECHO_CAPACITY;
        --radio.echo_count;
    }
    bool more = radio.echo_count != 0;

    k_mutex_unlock(&radio_lock);
    if (expired) {
        sk_ble_error(SK_ERR_LINK, 0);
    }
    return more;
}

static bool send_progress(struct bt_conn *conn)
{
    k_mutex_lock(&radio_lock, K_FOREVER);
    struct progress progress = radio.progress;
    uint32_t ticket = radio.capture_ticket;
    bool ready = radio.conn == conn && radio.control_ccc && progress.pending;

    k_mutex_unlock(&radio_lock);
    if (!ready) {
        return false;
    }
    const uint8_t bytes[] = { CAPTURE_OP, progress.face, progress.percent, progress.status };

    if (notify(conn, CONTROL_ATTR, bytes, sizeof(bytes)) != 0) {
        return true;
    }
    k_mutex_lock(&radio_lock, K_FOREVER);
    if (ticket == radio.capture_ticket && progress.serial == radio.progress.serial) {
        radio.progress.pending = false;
        if (progress.status != SK_CAPTURE_RUNNING) {
            radio.capture_ticket = 0;
        }
    }
    k_mutex_unlock(&radio_lock);
    return false;
}

static bool send_info(struct bt_conn *conn)
{
    static uint32_t sent_serial;
    k_mutex_lock(&radio_lock, K_FOREVER);
    uint32_t serial = radio.info_serial;
    struct sk_info info = info_snapshot();
    bool pending = radio.conn == conn && radio.info_ccc && serial != sent_serial;

    k_mutex_unlock(&radio_lock);
    if (!pending) {
        return false;
    }

    uint8_t bytes[SK_INFO_BYTES];

    sk_encode_info(bytes, &info);
    if (notify(conn, INFO_ATTR, bytes, sizeof(bytes)) != 0) {
        return true;
    }
    sent_serial = serial;
    return false;
}

static bool send_data(struct bt_conn *conn)
{
    struct sk_sample batch[SK_TARGET_SAMPLES];
    k_mutex_lock(&radio_lock, K_FOREVER);
    if (radio.conn != conn || !streaming() || radio.raw_count == 0) {
        k_mutex_unlock(&radio_lock);
        return false;
    }
    size_t limit = MIN(MIN(sk_batch_limit(radio.mtu), SK_TARGET_SAMPLES), radio.raw_count);
    size_t count = 0;

    for (; count < limit; ++count) {
        size_t index = (radio.raw_head + count) % RAW_CAPACITY;
        struct sk_sample sample = radio.raw[index];

        if (count != 0 && sample.seq != batch[count - 1].seq + UINT32_C(1)) {
            break;
        }
        batch[count] = sample;
    }
    struct sk_info info = info_snapshot();
    int16_t temperature = radio.temperature;
    uint32_t stream = radio.stream;

    k_mutex_unlock(&radio_lock);

    uint8_t bytes[SK_DATA_BYTES];
    size_t len = sk_encode_data(bytes, &info, temperature, batch, count);
    int rc = notify(conn, DATA_ATTR, bytes, len);

    if (rc == -ENOMEM || rc == -ENOBUFS || rc == -EAGAIN) {
        return true;
    }
    k_mutex_lock(&radio_lock, K_FOREVER);
    if (stream == radio.stream) {
        radio.raw_head = (radio.raw_head + count) % RAW_CAPACITY;
        radio.raw_count -= count;
        if (rc != 0 && !(radio.info.errors & SK_ERR_LINK)) {
            record_error_change(radio.info.errors, radio.info.errors | SK_ERR_LINK);
            radio.info.errors |= SK_ERR_LINK;
            ++radio.info_serial;
        }
    }
    bool more = radio.raw_count != 0 || rc != 0;

    k_mutex_unlock(&radio_lock);
    return more;
}

static void tx_handler(struct k_work *work)
{
    (void)work;
    k_mutex_lock(&radio_lock, K_FOREVER);
    struct bt_conn *conn = radio.conn ? bt_conn_ref(radio.conn) : NULL;
    bool start_adv = conn == NULL && !radio.advertising;
    uint32_t epoch = radio.epoch;

    k_mutex_unlock(&radio_lock);
    if (!conn) {
        if (start_adv) {
            advertise(epoch);
        }
        return;
    }
    bool more_echo = send_echo(conn);
    bool more_progress = send_progress(conn);
    bool more_info = send_info(conn);
    bool more_data = send_data(conn);

    if (more_data) {
        more_data = send_data(conn);
    }
    bt_conn_unref(conn);
    if (more_echo || more_progress || more_info || more_data) {
        k_work_schedule(&tx_work, K_MSEC(8));
    }
}

int sk_ble_start(const struct sk_info *info, const struct sk_cal *cal)
{
    radio.info = *info;
    radio.cal = *cal;
    radio.temperature = SK_TEMP_MISSING;
    record_event(SK_DIAG_BOOT, info->side, info->errors, cal->revision);
    bt_gatt_cb_register(&gatt_callbacks);
    int rc = bt_enable(NULL);

    if (rc == 0) {
        kick_tx();
    }
    return rc;
}

#include "device.h"

#include <errno.h>
#include <zephyr/devicetree.h>
#include <zephyr/settings/settings.h>

#define CODE_PART DT_CHOSEN(zephyr_code_partition)
#define STORAGE_PART DT_NODELABEL(storage_partition)

BUILD_ASSERT(DT_REG_ADDR(CODE_PART) == 0x27000 && DT_REG_SIZE(CODE_PART) == 0xc5000);
BUILD_ASSERT(DT_REG_ADDR(STORAGE_PART) == 0xec000 && DT_REG_SIZE(STORAGE_PART) == 0x8000);
BUILD_ASSERT(!IS_ENABLED(CONFIG_BOOTLOADER_MCUBOOT) && IS_ENABLED(CONFIG_BUILD_OUTPUT_UF2));

enum { RECORD_VERSION = 1, CAL_RECORD_SIZE = 4 + SK_CAL_BYTES };

static struct sk_cal loaded_cal;
static uint8_t loaded_bits;
static uint8_t loaded_side;
static bool invalid_record;
static bool storage_ready;
K_MUTEX_DEFINE(flash_lock);

static int load_record(const char *name, size_t len, settings_read_cb read, void *arg)
{
    uint8_t bytes[CAL_RECORD_SIZE];
    bool side = settings_name_steq(name, "side", NULL);
    bool cal = settings_name_steq(name, "cal", NULL);

    if (!side && !cal) {
        return -ENOENT;
    }

    size_t expected = side ? 2 : CAL_RECORD_SIZE;

    if (len != expected || read(arg, bytes, expected) != (ssize_t)expected ||
        bytes[0] != RECORD_VERSION) {
        invalid_record = true;
        return 0;
    }
    if (side) {
        if (bytes[1] > 2) {
            invalid_record = true;
        } else {
            loaded_side = bytes[1];
        }
    } else {
        struct sk_cal decoded;

        sk_decode_cal(&decoded, bytes + 4);
        if (bytes[2] != 0 || bytes[3] != 0 || !sk_cal_valid(&decoded, bytes[1])) {
            invalid_record = true;
        } else {
            loaded_cal = decoded;
            loaded_bits = bytes[1];
        }
    }
    return 0;
}

SETTINGS_STATIC_HANDLER_DEFINE(skisense, "skisense", NULL, load_record, NULL, NULL);

int sk_storage_load(struct sk_info *info, struct sk_cal *cal)
{
    sk_cal_default(&loaded_cal);
    int rc = settings_subsys_init();

    if (rc == 0) {
        rc = settings_load_subtree("skisense");
    }
    if (rc == 0) {
        storage_ready = true;
        info->side = loaded_side;
        info->cal_bits = loaded_bits;
        *cal = loaded_cal;
    } else {
        sk_cal_default(cal);
    }
    return rc == 0 && invalid_record ? -EBADMSG : rc;
}

static int save(const char *key, const uint8_t *bytes, size_t len)
{
    if (!storage_ready) {
        return -EIO;
    }
    k_mutex_lock(&flash_lock, K_FOREVER);
    int rc = settings_save_one(key, bytes, len);

    k_mutex_unlock(&flash_lock);
    return rc;
}

int sk_storage_side(uint8_t side)
{
    const uint8_t bytes[] = { RECORD_VERSION, side };

    return save("skisense/side", bytes, sizeof(bytes));
}

int sk_storage_cal(const struct sk_cal *cal, uint8_t bits)
{
    uint8_t bytes[CAL_RECORD_SIZE] = { RECORD_VERSION, bits, 0, 0 };

    sk_encode_cal(bytes + 4, cal);
    return save("skisense/cal", bytes, sizeof(bytes));
}

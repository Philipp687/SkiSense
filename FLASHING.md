# SkiSense build and UF2 layout

Use upstream Zephyr 4.2.0, the provisioned Zephyr SDK and the `xiao_ble/nrf52840/sense` target. From the repository root, an example build with the separately provisioned workspace is

```sh
repo="$(pwd)"
export PATH="$repo/.venv/bin:$PATH"
export ZEPHYR_SDK_INSTALL_DIR="$repo/.build/zephyr-sdk-0.17.2"
export ZEPHYR_BASE="$repo/.build/z/zephyr"
mkdir -p "$repo/.build/target/cache" "$repo/.build/target/tmp"
export TMPDIR="$repo/.build/target/tmp" PYTHONDONTWRITEBYTECODE=1
cd "$repo/.build/z"
west build -b xiao_ble/nrf52840/sense -d ../target ../../firmware -o=-j4 -- \
  -DUSER_CACHE_DIR="$repo/.build/target/cache"
```

The application selects the stock Seeed/Adafruit UF2 partition table and the board's UF2 output. The ELF starts at `0x00027000`. The app partition ends at `0x000EC000`, where the 32 KiB internal NVS partition starts. The bootloader partition begins at `0x000F4000`. Verify the generated `zephyr/zephyr.uf2` targets the application partition and that the board identifies as `Seeed_XIAO_nRF52840_Sense` in UF2 mode. [Zephyr 4.2 UF2 partition source](https://github.com/zephyrproject-rtos/zephyr/blob/v4.2.0/dts/vendor/nordic/nrf52840_partition_uf2_sdv7.dtsi), [Zephyr 4.2 Sense runner configuration](https://github.com/zephyrproject-rtos/zephyr/blob/v4.2.0/boards/seeed/xiao_ble/board.cmake)

For an authorized bench session, the stock bootloader enters UF2 mode on a double reset. The bootloader USB drive is separate from application USB, which is disabled. See the official board procedure for the app-only UF2 transfer. The intended update path preserves the stock bootloader and calibration storage sectors. [Zephyr board guide](https://docs.zephyrproject.org/latest/boards/seeed/xiao_ble/doc/index.html)

## Local checks

Run the C11 host tests from the repository root.

```sh
mkdir -p .build/target/host
TMPDIR="$PWD/.build/target/host" cc -std=c11 -O2 -Wall -Wextra -Wpedantic -Werror \
  -Ifirmware/calibration -Ifirmware/drivers -Ifirmware/bluetooth firmware/tests/host.c firmware/calibration/calibration.c firmware/bluetooth/wire.c \
  -lm -o .build/target/host/skisense-tests
.build/target/host/skisense-tests protocol/test_vectors/data.hex
python3 tools/verify_uf2.py .build/target/zephyr/zephyr.uf2
```

The host run passed the shared wire vector, packet limits and sequence wrap, DS4 byte order, six-face fit, diagonal failure and success, gyro bias and adaptation, movement and sample gaps, and diagnostic encoding, overwrite and ordering. The host inputs are synthetic.

The target command above passed on Zephyr 4.2.0 and SDK 0.17.2 with 146,744 bytes of flash and 39,796 bytes of RAM. The generated configuration disables USB and the external QSPI NOR driver. The UF2 verifier passed all 574 blocks in `[0x27000, 0x4AE00)`. The 293,888-byte artifact is `.build/target/zephyr/zephyr.uf2` and the build log is `.build/target/fw2.log`.

Initial controller build attempts exposed an incomplete source tree, board CDC defaults, an unbound battery devicetree node and a nonconstant C11 advertising initializer. The final build uses the board CDC opt-out, the `/zephyr,user` binding and file-scope advertising data. An initial relative CMake cache path resolved at the checkout root. The cache was moved into the build directory and the final invocation uses the absolute path above. The ARM object confirms the temperature recovery path clears only the sensor bit after a valid FIFO burst. Physical fault injection and data collection remain bench checks.

## Authorized deployment on Windows

1. Confirm the exact Sense revision, existing bootloader and S140 v7 partition layout against the board documentation. Stop on any mismatch. Run the UF2 verifier above against the exact image.
2. Connect one board over USB, double-reset into its existing UF2 bootloader and inspect INFO_UF2.TXT. Open the WSL build folder from Windows Explorer and copy only `zephyr.uf2` to the bootloader drive. Wait for automatic remount or reboot. Avoid mass erase, raw HEX, SWD and bootloader update images.
3. Identify the board in Devices, set Left and mark the enclosure. Disconnect it. Repeat with the identical UF2 on the second board, assign Right and mark it. Power-cycle both and verify identities and roles in reverse connection order. Confirm calibration retention after a subsequent application-only update before field use.

No board was programmed during development.

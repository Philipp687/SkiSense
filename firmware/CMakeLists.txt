cmake_minimum_required(VERSION 3.20.0)
find_package(Zephyr 4.2 REQUIRED HINTS $ENV{ZEPHYR_BASE})
project(skisense LANGUAGES C)

if(NOT BOARD STREQUAL "xiao_ble" OR NOT BOARD_QUALIFIERS MATCHES "^/?nrf52840/sense$")
  message(FATAL_ERROR "SkiSense requires xiao_ble/nrf52840/sense")
endif()

target_include_directories(app PRIVATE app bluetooth drivers calibration storage)
set_target_properties(app PROPERTIES C_STANDARD 11 C_STANDARD_REQUIRED YES C_EXTENSIONS NO)
target_sources(app PRIVATE app/main.c drivers/imu.c bluetooth/ble.c storage/storage.c
                           calibration/calibration.c bluetooth/wire.c)

cmake_minimum_required(VERSION 3.20)

# Build (see README): cmake -B build -G Ninja -DPICO_BOARD=pico2 && ninja -C build
# Expects PICO_SDK_PATH, PICO_TINYUSB_PATH (patched TinyUSB) and PICO_PIO_USB_PATH in the environment,
# and PICO_TOOLCHAIN_PATH pointing at the Arm GNU toolchain.
set(PICO_PLATFORM rp2350 CACHE STRING "")
set(PICO_BOARD pico2 CACHE STRING "")
include($ENV{PICO_SDK_PATH}/external/pico_sdk_import.cmake)

project(xeneon_bridge C CXX ASM)
set(CMAKE_C_STANDARD 11)
pico_sdk_init()

add_subdirectory($ENV{PICO_PIO_USB_PATH} pico_pio_usb)

add_executable(xeneon_bridge
    src/main.c
    src/usb_descriptors.c
    ${PICO_TINYUSB_PATH}/src/portable/raspberrypi/pio_usb/hcd_pio_usb.c
)
target_include_directories(xeneon_bridge PRIVATE src ../Shared)
target_compile_definitions(xeneon_bridge PRIVATE PIO_USB_USE_TINYUSB)
target_link_libraries(xeneon_bridge PRIVATE pico_stdlib hardware_watchdog pico_multicore pico_util pico_pio_usb tinyusb_device tinyusb_host)
pico_add_extra_outputs(xeneon_bridge)
if(DEFINED BRIDGE_HOST_DP_PIN)
  target_compile_definitions(xeneon_bridge PRIVATE BRIDGE_HOST_DP_PIN=${BRIDGE_HOST_DP_PIN})
endif()
if(DEFINED BRIDGE_HOST_DMDP)
  target_compile_definitions(xeneon_bridge PRIVATE BRIDGE_HOST_DMDP=${BRIDGE_HOST_DMDP})
endif()
if(DEFINED BRIDGE_BUILD)
  target_compile_definitions(xeneon_bridge PRIVATE BRIDGE_BUILD=${BRIDGE_BUILD})
endif()
if(DEFINED BRIDGE_VERSION)
  target_compile_definitions(xeneon_bridge PRIVATE BRIDGE_VERSION="${BRIDGE_VERSION}")
endif()

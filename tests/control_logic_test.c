// Host tests for bridge/src/control_logic.h. Build: see scripts/test.sh.
#include <stdio.h>
#include "control_logic.h"

static int failures;
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); failures++; } } while (0)

static uint8_t out[XT_CTL_REPORT_LEN];

static bool write_ok(uint8_t group, uint8_t setting, uint8_t value)
{
    uint8_t in[XT_CTL_REPORT_LEN] = {1, XT_CTL_WRITE, 0, 0, 0, 0, group, setting, value};
    return control_request(in, sizeof in, out);
}

int main(void)
{
    const uint8_t backlight[XT_CTL_REPORT_LEN] = {1, 0x0F, 0, 0, 0, 0, 2, 0, 60};
    CHECK(write_ok(2, 0, 60) && memcmp(out, backlight, sizeof out) == 0);
    CHECK(write_ok(2, 2, 0) && write_ok(2, 1, 100) && !write_ok(2, 1, 101) && !write_ok(2, 3, 50));
    CHECK(write_ok(3, 1, 255) && write_ok(3, 3, 0) && !write_ok(3, 0, 1) && !write_ok(3, 4, 1));
    CHECK(!write_ok(0xFF, 0, 0));   // iCUE's reset
    CHECK(!write_ok(0, 0, 0) && !write_ok(1, 1, 1));

    // Commands: the three reads and the write pass, nothing else
    for (int c = 0; c < 256; c++) {
        uint8_t in[XT_CTL_REPORT_LEN] = {1, (uint8_t)c, 0, 0, 0, 0, 2, 0, 50};
        CHECK(control_request(in, sizeof in, out) == (c == 0x09 || c == 0x0E || c == 0x0F || c == 0x11));
    }
    // Bytes that aren't part of the request don't get through
    uint8_t junk[XT_CTL_REPORT_LEN];
    memset(junk, 0xAA, sizeof junk);
    junk[0] = 1; junk[1] = XT_CTL_POSITION;
    const uint8_t position[XT_CTL_REPORT_LEN] = {1, 0x11};
    CHECK(control_request(junk, sizeof junk, out) && memcmp(out, position, sizeof out) == 0);
    junk[0] = 2;
    CHECK(!control_request(junk, sizeof junk, out));
    CHECK(!control_request(position, 8, out));   // too short
    printf("bridge control logic: %s\n", failures ? "FAILED" : "ok");
    return failures ? 1 : 0;
}

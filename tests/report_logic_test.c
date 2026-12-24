// Host tests for bridge/src/report_logic.h. Build: see scripts/test.sh.
#include <stdio.h>
#include <string.h>
#include "report_logic.h"

static int failures;
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); failures++; } } while (0)

int main(void)
{
    uint8_t r[XT_MULTITOUCH_REPORT_LEN] = {XT_REPORT_MULTITOUCH};
    CHECK(!report_any_tip(r, sizeof r));
    r[1 + 9 * XT_CONTACT_SIZE] = 0x91;   // last slot, id 9, tip
    CHECK(report_any_tip(r, sizeof r));
    CHECK(!report_any_tip(r, 1 + 9 * XT_CONTACT_SIZE));   // slot beyond a short report is ignored
    r[1] = 0x01;
    report_clear_tips(r, sizeof r);
    CHECK(!report_any_tip(r, sizeof r));
    CHECK(r[1 + 9 * XT_CONTACT_SIZE] == 0x90);   // id kept
    uint8_t five[XT_MULTITOUCH_REPORT_LEN] = {XT_REPORT_MULTITOUCH};
    for (int k = 0; k < 5; k++) five[1 + k * XT_CONTACT_SIZE] = (uint8_t)(k << 4 | 1);
    CHECK(report_tip_count(five, sizeof five) == 5);
    CHECK(report_tip_count(five, 1 + 2 * XT_CONTACT_SIZE) == 2);
    uint8_t moved[XT_MULTITOUCH_REPORT_LEN];
    memcpy(moved, five, sizeof five);
    CHECK(report_fingers_still(five, moved, sizeof five, 300));
    moved[1 + 2 * XT_CONTACT_SIZE + 1] = 200;   // finger 2 moves 200 in X
    CHECK(report_fingers_still(five, moved, sizeof five, 300));
    moved[1 + 2 * XT_CONTACT_SIZE + 2] = 2;     // ... and 512 more
    CHECK(!report_fingers_still(five, moved, sizeof five, 300));
    memcpy(moved, five, sizeof five);
    moved[1 + 4 * XT_CONTACT_SIZE] = 0x40;      // finger 4 lifted
    CHECK(!report_fingers_still(five, moved, sizeof five, 300));
    /* a finger lifting mid-hold breaks the hold; a sixth finger added doesn't */
    uint8_t lifted[XT_MULTITOUCH_REPORT_LEN];
    memcpy(lifted, five, sizeof five);
    lifted[1 + 0 * XT_CONTACT_SIZE] &= (uint8_t)~1;
    CHECK(!report_fingers_still(five, lifted, sizeof five, 300));
    uint8_t six[XT_MULTITOUCH_REPORT_LEN];
    memcpy(six, five, sizeof five);
    six[1 + 5 * XT_CONTACT_SIZE] = (uint8_t)(5 << 4 | 1);
    CHECK(report_fingers_still(five, six, sizeof five, 300));
    printf("bridge report logic: %s\n", failures ? "FAILED" : "ok");
    return failures ? 1 : 0;
}

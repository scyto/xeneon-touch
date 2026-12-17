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
    printf("bridge report logic: %s\n", failures ? "FAILED" : "ok");
    return failures ? 1 : 0;
}

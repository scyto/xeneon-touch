// Host tests for Driver/TouchLogic.h. Build: see scripts/test.sh.
#include <stdio.h>
#include <stdlib.h>
#include "TouchLogic.h"

static int failures;
#define CHECK(c) do { if (!(c)) { printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #c); failures++; } } while (0)

struct Report {
    uint8_t b[XT_MULTITOUCH_REPORT_LEN] = {XT_REPORT_MULTITOUCH};
    int n = 0;
    void add(int id, bool tip, int x, int y)
    {
        uint8_t *c = b + 1 + n++ * XT_CONTACT_SIZE;
        c[0] = (uint8_t)(id << 4 | (tip ? 1 : 0));
        c[1] = x & 0xff; c[2] = x >> 8; c[3] = y & 0xff; c[4] = y >> 8;
        b[XT_CONTACT_COUNT_OFFSET] = (uint8_t)n;
    }
};

static uint32_t parse(xt::MultiTouchState &s, const Report &r, xt::Touch *out)
{
    return xt::parseMultiTouch(s, r.b, sizeof r.b, 1000, 1000, out);
}

int main()
{
    xt::Touch out[XT_CONTACT_IDS];

    // Scaling: full range maps to 1.0, out-of-range values clamp, per-mille scales.
    CHECK(xt::scale(0, XT_MAX_X, 1000) == 0);
    CHECK(xt::scale(XT_MAX_X, XT_MAX_X, 1000) == 65536);
    CHECK(xt::scale(XT_MAX_X + 500, XT_MAX_X, 1000) == 65536);
    CHECK(xt::scale(XT_MAX_Y, XT_MAX_Y, 667) == 65536 * 667 / 1000);

    // Rejects wrong report id and short reports.
    {
        xt::MultiTouchState s = {};
        Report r; r.add(1, true, 100, 100);
        CHECK(xt::parseMultiTouch(s, r.b, sizeof r.b - 1, 1000, 1000, out) == 0);
        r.b[0] = 0x0C;
        CHECK(parse(s, r, out) == 0);
    }

    // Down, move, lift.
    {
        xt::MultiTouchState s = {};
        Report down; down.add(3, true, XT_MAX_X, 0);
        CHECK(parse(s, down, out) == 1);
        CHECK(out[0].down && out[0].touchChanged && out[0].identifier >= 1 && out[0].x == 65536);
        uint32_t ident = out[0].identifier;
        Report move; move.add(3, true, 0, XT_MAX_Y);
        CHECK(parse(s, move, out) == 1);
        CHECK(out[0].identifier == ident && !out[0].touchChanged && out[0].positionChanged && out[0].y == 65536);
        Report lift; lift.add(3, false, 0, 0);
        CHECK(parse(s, lift, out) == 1);
        CHECK(!out[0].down && out[0].touchChanged && out[0].x == 0 && out[0].y == 65536);   // keeps last position
        CHECK(parse(s, lift, out) == 0);                                                      // repeated lift ignored
    }

    // Identifiers stay within 1..29 over many touches, and a quick retouch gets a new one.
    {
        xt::MultiTouchState s = {};
        uint32_t last = 0;
        for (int i = 0; i < 200; i++) {
            Report d; d.add(0, true, 10, 10);
            CHECK(parse(s, d, out) == 1);
            CHECK(out[0].identifier >= 1 && out[0].identifier <= XT_MAX_TOUCH_IDENTIFIER);
            CHECK(out[0].identifier != last);
            last = out[0].identifier;
            Report u; u.add(0, false, 10, 10);
            parse(s, u, out);
        }
    }

    // Ten fingers get ten distinct identifiers; held fingers are skipped when handing out new ones.
    {
        xt::MultiTouchState s = {};
        Report r;
        for (int id = 0; id < 10; id++) r.add(id, true, id * 100, id * 100);
        CHECK(parse(s, r, out) == 10);
        for (int i = 0; i < 10; i++)
            for (int j = i + 1; j < 10; j++) CHECK(out[i].identifier != out[j].identifier);
    }

    // Duplicate slots for one contact id count once.
    {
        xt::MultiTouchState s = {};
        Report r; r.add(5, true, 100, 100); r.add(5, true, 200, 200);
        CHECK(parse(s, r, out) == 1);
    }

    // A finger missing from a report is lifted.
    {
        xt::MultiTouchState s = {};
        Report two; two.add(1, true, 100, 100); two.add(2, true, 200, 200);
        CHECK(parse(s, two, out) == 2);
        Report one; one.add(1, true, 110, 100);
        uint32_t n = parse(s, one, out);
        CHECK(n == 2);
        bool lifted = false;
        for (uint32_t i = 0; i < n; i++) if (!out[i].down && out[i].touchChanged) lifted = true;
        CHECK(lifted);
        CHECK(!s.contacts[2].down);
    }

    // Contact count above the slot count is capped.
    {
        xt::MultiTouchState s = {};
        Report r; r.add(1, true, 1, 1); r.b[XT_CONTACT_COUNT_OFFSET] = 200;
        CHECK(parse(s, r, out) == 1);
    }

    // Single touch: changes only, last position kept on lift.
    {
        xt::SingleTouchState s = {};
        xt::Touch t;
        uint8_t down[7] = {XT_REPORT_MOUSE, 1, 0xff, 0x3f, 0, 0, 0};
        CHECK(xt::parseSingleTouch(s, down, 7, 1000, 1000, t) && t.down && t.touchChanged && t.x == 65536);
        CHECK(!xt::parseSingleTouch(s, down, 7, 1000, 1000, t));
        uint8_t up[7] = {XT_REPORT_MOUSE, 0, 0, 0, 0, 0, 0};
        CHECK(xt::parseSingleTouch(s, up, 7, 1000, 1000, t) && !t.down && t.x == 65536);
        uint8_t other[7] = {0x0D, 1, 0, 0, 0, 0, 0};
        CHECK(!xt::parseSingleTouch(s, other, 7, 1000, 1000, t));
    }

    printf("touch logic: %s\n", failures ? "FAILED" : "ok");
    return failures ? 1 : 0;
}

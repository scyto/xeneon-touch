// Contact helpers for 0x0D reports. Plain C, so tests/ builds them on any host.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include "XeneonProtocol.h"

// True if any contact in the report has its tip switch set.
static inline bool report_any_tip(const uint8_t *r, uint8_t len)
{
    for (int k = 0; k < XT_CONTACT_SLOTS && 1 + k * XT_CONTACT_SIZE < len; k++)
        if (r[1 + k * XT_CONTACT_SIZE] & 1) return true;
    return false;
}

// Clears every contact's tip switch: turns the last report into a lift for all fingers.
static inline void report_clear_tips(uint8_t *r, uint8_t len)
{
    for (int k = 0; k < XT_CONTACT_SLOTS && 1 + k * XT_CONTACT_SIZE < len; k++)
        r[1 + k * XT_CONTACT_SIZE] &= (uint8_t)~1;
}

// Number of contacts with the tip switch set.
static inline int report_tip_count(const uint8_t *r, uint8_t len)
{
    int n = 0;
    for (int k = 0; k < XT_CONTACT_SLOTS && 1 + k * XT_CONTACT_SIZE < len; k++)
        if (r[1 + k * XT_CONTACT_SIZE] & 1) n++;
    return n;
}

// True if every finger down in `start` is still down in `now` within `tol` raw units on both axes (fingers matched
// by contact id).
static inline bool report_fingers_still(const uint8_t *start, const uint8_t *now, uint8_t len, int tol)
{
    for (int k = 0; k < XT_CONTACT_SLOTS && 1 + k * XT_CONTACT_SIZE + 4 < len; k++) {
        const uint8_t *a = start + 1 + k * XT_CONTACT_SIZE;
        if (!(a[0] & 1)) continue;
        bool found = false;
        for (int j = 0; j < XT_CONTACT_SLOTS && 1 + j * XT_CONTACT_SIZE + 4 < len; j++) {
            const uint8_t *b = now + 1 + j * XT_CONTACT_SIZE;
            if (!(b[0] & 1) || (b[0] >> 4) != (a[0] >> 4)) continue;
            int dx = (b[1] | b[2] << 8) - (a[1] | a[2] << 8), dy = (b[3] | b[4] << 8) - (a[3] | a[4] << 8);
            if (dx < -tol || dx > tol || dy < -tol || dy > tol) return false;
            found = true;
        }
        if (!found) return false;
    }
    return true;
}

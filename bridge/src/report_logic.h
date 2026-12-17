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

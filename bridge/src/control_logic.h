// Which requests the bridge passes to the Xeneon Edge's control device. Plain C, so tests/ builds it on any host.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include "XeneonProtocol.h"

// Any program on the computer can write to the bridge's control interface, so only known requests pass, and they are
// built again here: nothing else from the caller reaches the Xeneon Edge. False if the request isn't one of them.
static inline bool control_request(const uint8_t *in, uint16_t len, uint8_t out[XT_CTL_REPORT_LEN])
{
    if (len < XT_CTL_DATA + 3 || in[0] != XT_CTL_REPORT_ID) return false;
    memset(out, 0, XT_CTL_REPORT_LEN);
    out[0] = XT_CTL_REPORT_ID;
    out[1] = in[1];
    if (in[1] == XT_CTL_VERSION || in[1] == XT_CTL_SETTINGS || in[1] == XT_CTL_POSITION) return true;
    if (in[1] != XT_CTL_WRITE) return false;
    uint8_t group = in[XT_CTL_DATA], setting = in[XT_CTL_DATA + 1], value = in[XT_CTL_DATA + 2];
    bool ok = (group == XT_CTL_GROUP_PICTURE && setting <= 2 && value <= 100) ||
              (group == XT_CTL_GROUP_COLOUR && setting >= 1 && setting <= 3);
    memcpy(out + XT_CTL_DATA, in + XT_CTL_DATA, 3);
    return ok;
}
